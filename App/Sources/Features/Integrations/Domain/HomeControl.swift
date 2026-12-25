import Foundation

nonisolated enum HomeControlError: Error, Equatable {
    case deviceNotFound(String)
    case sceneNotFound(String)
    case unsupported(device: String, capability: Capability)
}

/// A scene anyone outside the app can run: the user's own, or a built-in one (id `builtin.<name>`).
nonisolated struct SceneSummary: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let symbol: String
    let isBuiltIn: Bool

    static let builtInPrefix = "builtin."
}

nonisolated struct SceneRunResult: Equatable, Sendable {
    let sceneName: String
    let deviceCount: Int
    let failedDevices: [String]
}

/// One way in for everything outside the app's own screens: Siri, Shortcuts, Spotlight, the local API and MCP.
nonisolated struct HomeControl: Sendable {
    let devices: any DeviceRepository
    let scenes: any SceneRepository
    let hub: DeviceHub

    func allDevices() async throws -> [Device] {
        try await devices.all()
    }

    /// Every device, reading again first the ones out of date: Home only polls while it's on screen.
    /// A device that takes too long to answer keeps its last known state.
    func currentDevices() async throws -> [Device] {
        await withDeadline(.seconds(3), fallback: ()) { try? await hub.refreshDue() }
        return try await allDevices()
    }

    /// Matches a device ID first, then a name (ignoring case and accents).
    func device(matching idOrName: String) async throws -> Device {
        let all = try await allDevices()
        if let device = all.first(where: { $0.id == idOrName }) { return device }
        let wanted = Self.normalized(idOrName)
        guard let device = all.first(where: { Self.normalized($0.name) == wanted }) else {
            throw HomeControlError.deviceNotFound(idOrName)
        }
        return device
    }

    /// The device as it is right now: its connection is read again before answering.
    func refreshed(matching idOrName: String) async throws -> Device {
        await hub.refresh(connectionOf: try await device(matching: idOrName))
        return try await device(matching: idOrName)
    }

    func allScenes() async throws -> [SceneSummary] {
        let custom = try await customScenes().map {
            SceneSummary(id: $0.id, name: $0.name, symbol: $0.symbol, isBuiltIn: false)
        }
        let builtIn = HomeScene.allCases.map {
            SceneSummary(id: SceneSummary.builtInPrefix + $0.rawValue, name: String(localized: $0.titleResource), symbol: $0.symbolName, isBuiltIn: true)
        }
        return custom + builtIn
    }

    func scene(matching idOrName: String) async throws -> SceneSummary {
        let all = try await allScenes()
        if let scene = all.first(where: { $0.id == idOrName }) { return scene }
        let wanted = Self.normalized(idOrName)
        guard let scene = all.first(where: { Self.normalized($0.name) == wanted }) else {
            throw HomeControlError.sceneNotFound(idOrName)
        }
        return scene
    }

    /// Sends commands to one device in order and returns it as it is afterwards.
    @discardableResult
    func send(_ commands: [DeviceCommand], to device: Device) async throws -> Device {
        var device = device
        for command in commands {
            guard device.capabilities.contains(command.requiredCapability) else {
                throw HomeControlError.unsupported(device: device.name, capability: command.requiredCapability)
            }
            try await hub.send(command, to: device)
            device.state = command.applied(to: device.state)
        }
        return device
    }

    func runScene(_ idOrName: String) async throws -> SceneRunResult {
        let summary = try await scene(matching: idOrName)
        let devices = try await allDevices()
        let plan: [DevicePlan]
        if summary.isBuiltIn, let builtIn = HomeScene(rawValue: String(summary.id.dropFirst(SceneSummary.builtInPrefix.count))) {
            plan = builtIn.plan(for: devices)
        } else if let custom = try await customScenes().first(where: { $0.id == summary.id }) {
            plan = custom.plan(for: devices)
        } else {
            throw HomeControlError.sceneNotFound(idOrName)
        }
        Log.hub.info("Running scene '\(summary.name, privacy: .public)' from outside the app on \(plan.count) devices")
        let failed = await perform(plan)
        return SceneRunResult(sceneName: summary.name, deviceCount: plan.count, failedDevices: failed)
    }

    /// Turns every light (not plugs or TVs) on or off. Returns the names of lights that didn't respond.
    func setAllLights(on isOn: Bool) async throws -> [String] {
        let lights = try await allDevices().filter { $0.kind == .light && $0.canControl }
        return await perform(lights.map { DevicePlan(device: $0, commands: [.setPower(isOn)]) })
    }

    /// Devices run in parallel; each one gets its commands in order.
    private func perform(_ plan: [DevicePlan]) async -> [String] {
        await withTaskGroup(of: String?.self) { group in
            for step in plan {
                group.addTask {
                    do {
                        try await send(step.commands, to: step.device)
                        return nil
                    } catch {
                        return step.device.name
                    }
                }
            }
            var failed: [String] = []
            for await name in group {
                if let name { failed.append(name) }
            }
            return failed.sorted()
        }
    }

    private func customScenes() async throws -> [CustomScene] {
        for try await scenes in scenes.observeAll() { return scenes }
        return []
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
