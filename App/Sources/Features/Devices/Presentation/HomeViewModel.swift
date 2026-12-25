import Foundation
import Observation
import os

nonisolated struct DeviceGroup: Identifiable, Equatable, Sendable {
    let connection: Connection
    let devices: [Device]
    var id: Connection.ID { connection.id }
}

@MainActor
@Observable
final class HomeViewModel {
    private(set) var groups: [DeviceGroup] = []
    private(set) var hasLoaded = false
    var errorMessage: String?
    /// Why the home can't be reached from here right now (away without Tailscale, the Mac asleep…), if it can't.
    var reachabilityProblem: String?

    private let connections: any ConnectionRepository
    private let devices: any DeviceRepository
    private let secrets: any SecretStore
    private let hub: DeviceHub
    private let sceneRepository: any SceneRepository
    private(set) var customScenes: [CustomScene] = []
    private(set) var runningCustomScene: CustomScene.ID?

    init(connections: any ConnectionRepository, devices: any DeviceRepository, secrets: any SecretStore, hub: DeviceHub, scenes: any SceneRepository) {
        self.connections = connections
        self.devices = devices
        self.secrets = secrets
        self.hub = hub
        self.sceneRepository = scenes
    }

    func rename(_ device: Device, to name: String) async {
        do {
            try await devices.rename(deviceID: device.id, to: name)
            Log.home.info("Renamed '\(device.name, privacy: .public)' to '\(name, privacy: .public)'")
        } catch {
            errorMessage = String(localized: "The name couldn't be saved. Try again.")
        }
    }

    func observeScenes() async {
        do {
            for try await scenes in sceneRepository.observeAll() { customScenes = scenes }
        } catch {
            Log.home.error("Observing scenes failed: \(String(describing: error), privacy: .public)")
        }
    }

    func run(_ scene: CustomScene) async {
        runningCustomScene = scene.id
        defer { runningCustomScene = nil }
        let plan = scene.plan(for: allDevices)
        Log.home.info("Running scene '\(scene.name, privacy: .public)' on \(plan.count) devices")
        await perform(plan)
    }

    func save(_ scene: CustomScene) async {
        do {
            try await sceneRepository.save(scene)
        } catch {
            errorMessage = String(localized: "The scene couldn't be saved. Try again.")
        }
    }

    func delete(_ scene: CustomScene) async {
        do {
            try await sceneRepository.delete(id: scene.id)
        } catch {
            errorMessage = String(localized: "The scene couldn't be deleted. Try again.")
        }
    }

    /// What a built-in scene would do right now, as an editable copy.
    func customizable(_ scene: HomeScene, named name: String) -> CustomScene {
        CustomScene.new(name: name, symbol: scene.symbolName, tint: scene.sceneTint, actions: scene.plan(for: allDevices).map(SceneAction.init(plan:)))
    }

    var isEmpty: Bool { groups.isEmpty }

    func device(id: Device.ID) -> Device? {
        groups.lazy.flatMap(\.devices).first { $0.id == id }
    }

    /// Call from `.task`: cancelling the view's task ends both observations.
    func observe() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.observeConnections() }
            group.addTask { await self.observeDevices() }
        }
    }

    private var latestConnections: [Connection]?
    private var latestDevices: [Device]?

    private func observeConnections() async {
        do {
            for try await connections in connections.observeAll() {
                latestConnections = connections
                regroup()
            }
        } catch {
            handleObservationError(error)
        }
    }

    private func observeDevices() async {
        do {
            for try await devices in devices.observeAll() {
                latestDevices = devices
                regroup()
            }
        } catch {
            handleObservationError(error)
        }
    }

    private func regroup() {
        guard let latestConnections, let latestDevices else { return }
        let byConnection = Dictionary(grouping: latestDevices, by: \.connectionID)
        groups = latestConnections.map { DeviceGroup(connection: $0, devices: byConnection[$0.id] ?? []) }
        hasLoaded = true
    }

    private func handleObservationError(_ error: any Error) {
        guard !(error is CancellationError) else { return }
        Log.home.error("Observing home failed: \(String(describing: error), privacy: .public)")
        errorMessage = String(localized: "Couldn't load your devices.")
        hasLoaded = true
    }

    func refresh() async {
        // A device that doesn't answer shows "No Response" on its tile and explains why in its detail,
        // like Apple Home: a TV that's off isn't worth an alert every time Home refreshes.
        await reportingFailure { _ = try await self.hub.refreshAll() }
    }

    private func reportingFailure(_ refresh: () async throws -> Void) async {
        do {
            try await refresh()
        } catch {
            Log.home.error("Refresh failed: \(String(describing: error), privacy: .public)")
            errorMessage = String(localized: "Couldn't refresh your devices.")
        }
    }

    /// How often Home looks for devices due for another read (`DeviceHub.pollInterval`).
    static let pollInterval: Duration = .seconds(30)

    /// Keeps Home current while it's on screen: reads what's out of date now, then polls, which also picks up
    /// a key that arrived late from iCloud Keychain. Returns when the task is cancelled.
    func keepFresh() async {
        while !Task.isCancelled {
            await reportingFailure { try await self.hub.refreshDue() }
            // The tolerance lets the system wake up once for this and other timers.
            try? await Task.sleep(for: Self.pollInterval, tolerance: .seconds(5))
        }
    }

    /// Hue's pushed changes (Hue app, wall switches) as they happen, until cancelled.
    func streamChanges() async {
        await hub.streamChanges()
    }

    func send(_ command: DeviceCommand, to device: Device) async {
        do {
            try await hub.send(command, to: device)
            if device.kind == .tv, case .setPower = command {
                Task { await refreshAfterTVPowerChange(device) }
            }
        } catch {
            Log.home.error("Command failed: \(String(describing: error), privacy: .public)")
            errorMessage = reachabilityProblem ?? String(localized: "\(device.name) didn't respond. Try again.")
        }
    }

    func liveStream(of device: Device) async throws -> CameraStream {
        try await hub.liveStream(of: device)
    }

    /// The lighter stream, for a tile on Home.
    func previewStream(of device: Device) async throws -> CameraStream {
        try await hub.analysisStream(of: device)
    }

    /// TVs take a few seconds to wake or sleep; read their real state once they settle.
    private func refreshAfterTVPowerChange(_ device: Device) async {
        guard let connection = groups.first(where: { $0.id == device.connectionID })?.connection else { return }
        try? await Task.sleep(for: .seconds(8))
        await hub.refresh(connection)
    }

    private(set) var runningScene: HomeScene?

    var allDevices: [Device] { groups.flatMap(\.devices) }

    func run(_ scene: HomeScene) async {
        runningScene = scene
        defer { runningScene = nil }
        await perform(scene.plan(for: allDevices))
    }

    func setPower(_ isOn: Bool, for devices: [Device]) async {
        await perform(devices.filter { $0.canControl && $0.isOnForDisplay != isOn }.map { DevicePlan(device: $0, commands: [.setPower(isOn)]) })
    }

    /// Each device gets its commands in order; different devices (and brands) run in parallel.
    private func perform(_ plan: [DevicePlan]) async {
        await withTaskGroup(of: Void.self) { group in
            for step in plan {
                group.addTask { await self.perform(step) }
            }
        }
    }

    private func perform(_ step: DevicePlan) async {
        var device = step.device
        for command in step.commands {
            await send(command, to: device)
            device.state = command.applied(to: device.state)
        }
    }

    func removeConnection(_ connection: Connection) async {
        do {
            try await connections.delete(id: connection.id)
            try secrets.setSecret(nil, for: connection.id)
            await hub.forget(connection.id)
        } catch {
            Log.home.error("Removing connection failed: \(String(describing: error), privacy: .public)")
            errorMessage = String(localized: "Couldn't remove \(connection.name).")
        }
    }
}
