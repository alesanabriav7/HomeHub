import Foundation
import Observation
import os

/// Guided setup: find devices on the Wi-Fi, pick them, then pair each one with brand-specific guidance.
@MainActor
@Observable
final class SetupViewModel {
    enum Stage: Equatable {
        case searching, choosing, pairing, finished
    }

    enum PairingStatus: Equatable {
        case waiting
        case needsAccount
        case failed(String)
    }

    enum Outcome: Equatable {
        case added, skipped
    }

    private(set) var stage: Stage = .searching
    private(set) var found: [DiscoveredDevice] = []
    var selection: Set<DiscoveredDevice.ID> = []
    private(set) var queue: [DiscoveredDevice] = []
    private(set) var position = 0
    private(set) var status: PairingStatus = .waiting
    private(set) var outcomes: [DiscoveredDevice.ID: Outcome] = [:]
    var email = ""
    var password = ""

    private let setup: ConnectionSetup
    private let scanner: any LocalDeviceScanning
    private let buttonWindow: Duration
    private let pollInterval: Duration

    /// `buttonWindow`: how long to keep asking the Hue bridge while the person walks over to press its button.
    init(setup: ConnectionSetup, scanner: any LocalDeviceScanning, buttonWindow: Duration = .seconds(60), pollInterval: Duration = .seconds(2)) {
        self.setup = setup
        self.scanner = scanner
        self.buttonWindow = buttonWindow
        self.pollInterval = pollInterval
    }

    var current: DiscoveredDevice? {
        queue.indices.contains(position) ? queue[position] : nil
    }

    var addedCount: Int {
        outcomes.values.count { $0 == .added }
    }

    func search() async {
        stage = .searching
        let started = ContinuousClock.now
        Log.setup.info("Setup: searching")
        found = await setup.newDevices(in: await scanner.scan())
        selection = Set(found.map(\.id))
        Log.setup.info("Setup: \(self.found.count) new devices in \(started.elapsedMilliseconds) ms")
        stage = .choosing
    }

    func toggle(_ device: DiscoveredDevice) {
        if selection.contains(device.id) { selection.remove(device.id) } else { selection.insert(device.id) }
    }

    func startPairing() async {
        queue = found.filter { selection.contains($0.id) }
        position = 0
        outcomes = [:]
        await pairCurrent()
    }

    func pairCurrent() async {
        guard let device = current else {
            stage = .finished
            return
        }
        stage = .pairing
        if device.kind == .tapo, email.isEmpty || password.isEmpty {
            status = .needsAccount
            return
        }
        status = .waiting
        let deadline = ContinuousClock.now + buttonWindow
        while !Task.isCancelled {
            do {
                try await setup.add(kind: device.kind, name: device.name, host: device.host, tapoEmail: email, tapoPassword: password)
                outcomes[device.id] = .added
                Log.setup.info("Setup: added \(device.kind.rawValue, privacy: .public) '\(device.name, privacy: .public)'")
                await advance()
                return
            } catch HuePairingError.linkButtonNotPressed where ContinuousClock.now < deadline {
                try? await Task.sleep(for: pollInterval)
            } catch {
                Log.setup.error("Setup: \(device.kind.rawValue, privacy: .public) '\(device.name, privacy: .public)' failed: \(String(describing: error), privacy: .public)")
                status = .failed(Self.message(for: error, device: device))
                return
            }
        }
    }

    func skip() async {
        guard let device = current else { return }
        outcomes[device.id] = .skipped
        Log.setup.info("Setup: skipped \(device.kind.rawValue, privacy: .public) '\(device.name, privacy: .public)'")
        await advance()
    }

    private func advance() async {
        position += 1
        await pairCurrent()
    }

    static func message(for error: any Error, device: DiscoveredDevice) -> String {
        switch error {
        case HuePairingError.linkButtonNotPressed:
            String(localized: "The bridge didn't see a button press. Press the button, then try again.")
        case TVError.rejected:
            String(localized: "The TV didn't allow HomeHub. Try again and choose Allow on the TV.")
        case TVError.pairingTimedOut, LocalWebSocketError.timedOut:
            String(localized: "No answer from the TV. Make sure it's on, then try again.")
        default:
            String(localized: "Couldn't reach \(device.name). Make sure it's on and connected to your Wi-Fi.")
        }
    }
}
