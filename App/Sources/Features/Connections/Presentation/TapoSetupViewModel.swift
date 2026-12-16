import Foundation
import Observation
import os

/// Sets up a factory-reset Tapo device without the Tapo app: join its setup Wi-Fi, hand it the home Wi-Fi, find it again.
@MainActor
@Observable
final class TapoSetupViewModel {
    enum Stage: Equatable {
        case prepare, connecting, chooseNetwork, joining, finished
        case failed(String)
    }

    private(set) var stage: Stage = .prepare
    private(set) var device: TapoSetupDevice?
    private(set) var networks: [TapoWiFiNetwork] = []
    private(set) var connection: Connection?
    var selectedSSID: String?
    var wifiPassword = ""

    private let setup: ConnectionSetup
    private let secrets: any SecretStore
    private var onboarding: TapoOnboarding?

    init(setup: ConnectionSetup, secrets: any SecretStore) {
        self.setup = setup
        self.secrets = secrets
    }

    var selectedNetwork: TapoWiFiNetwork? { networks.first { $0.ssid == selectedSSID } }

    var canJoin: Bool {
        guard let selectedNetwork else { return false }
        return selectedNetwork.keyType == "none" || wifiPassword.count >= 8
    }

    func connect() async {
        stage = .connecting
        do {
            let onboarding = TapoOnboarding(account: try TapoAccount.local(in: secrets))
            self.onboarding = onboarding
            if TapoSetupNetwork.joinsAutomatically { try await TapoSetupNetwork.join() }
            // On a Mac the person switches Wi-Fi by hand, so keep asking for a while.
            let patience: Duration = TapoSetupNetwork.joinsAutomatically ? .seconds(30) : .seconds(300)
            device = try await Self.retrying(for: patience) { try await onboarding.identify() }
            networks = try await onboarding.networks()
            selectedSSID = networks.first?.ssid
            Log.setup.info("Tapo setup: found \(self.device?.model ?? "?", privacy: .public), it hears \(self.networks.count) networks")
            stage = .chooseNetwork
        } catch is CancellationError {
            stage = .prepare
        } catch {
            Log.setup.error("Tapo setup: no device on the setup network: \(String(describing: error), privacy: .public)")
            stage = .failed(String(localized: "HomeHub couldn't reach the device. Make sure its light is blinking and that this device is connected to the Tapo_ network, then try again."))
        }
    }

    func join() async {
        guard let onboarding, let device, let network = selectedNetwork else { return }
        stage = .joining
        do {
            try await onboarding.join(network, password: wifiPassword)
            await TapoSetupNetwork.leave()
            let host = try await Self.retrying(for: .seconds(150), every: .seconds(5)) {
                guard let hosts = LocalSubnet.current()?.hosts,
                      let host = await TapoOnboarding.locate(deviceID: device.deviceID, account: onboarding.account, hosts: hosts)
                else { throw TapoSetupError.notFoundOnHomeNetwork }
                return host
            }
            connection = try await setup.add(
                kind: .tapo, name: "Tapo \(device.model)", host: host,
                tapoEmail: onboarding.account.email, tapoPassword: onboarding.account.password
            )
            Log.setup.info("Tapo setup: \(device.model, privacy: .public) is on the home Wi-Fi at \(host, privacy: .public)")
            stage = .finished
        } catch is CancellationError {
            stage = .chooseNetwork
        } catch {
            Log.setup.error("Tapo setup: joining \(network.ssid, privacy: .private) failed: \(String(describing: error), privacy: .public)")
            stage = .failed(String(localized: "The device didn't show up on \(network.ssid). Check the Wi-Fi password. If the device's light blinks again, start over."))
        }
    }

    func startOver() {
        stage = .prepare
        device = nil
        networks = []
        wifiPassword = ""
    }

    private static func retrying<T: Sendable>(for window: Duration, every interval: Duration = .seconds(2), _ attempt: () async throws -> T) async throws -> T {
        let deadline = ContinuousClock.now + window
        while true {
            do {
                return try await attempt()
            } catch {
                guard ContinuousClock.now + interval < deadline else { throw error }
                try await Task.sleep(for: interval)
            }
        }
    }
}

/// Adds sensors to a Tapo hub: the hub listens while the person holds the sensor's button.
@MainActor
@Observable
final class TapoSensorPairingViewModel {
    enum Stage: Equatable {
        case ready, listening, added(Int), noneFound
        case failed(String)
    }

    private(set) var stage: Stage = .ready
    let connection: Connection
    private let secrets: any SecretStore
    private let hub: DeviceHub

    init(connection: Connection, secrets: any SecretStore, hub: DeviceHub) {
        self.connection = connection
        self.secrets = secrets
        self.hub = hub
    }

    func listen() async {
        stage = .listening
        do {
            guard case .tapoAccount(let email, let password) = try secrets.secret(for: connection.id) else { throw ConnectionError.missingCredentials }
            let added = try await TapoHubPairing(host: connection.host, account: TapoAccount(email: email, password: password)).pairSensors()
            _ = await hub.refresh(connection)
            stage = added > 0 ? .added(added) : .noneFound
        } catch is CancellationError {
            stage = .ready
        } catch {
            Log.setup.error("Tapo pairing on \(self.connection.host, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            stage = .failed(String(localized: "Couldn't reach \(connection.name). Make sure it's plugged in and on your Wi-Fi."))
        }
    }

    /// The Tapo connections that are hubs, so setup can offer to add sensors to them.
    static func hubs(connections: any ConnectionRepository, secrets: any SecretStore) async -> [Connection] {
        let tapo = ((try? await connections.all()) ?? []).filter { $0.kind == .tapo }
        return await withTaskGroup(of: Connection?.self) { group in
            for connection in tapo {
                group.addTask {
                    guard case .tapoAccount(let email, let password) = try? secrets.secret(for: connection.id) else { return nil }
                    return await TapoHubPairing(host: connection.host, account: TapoAccount(email: email, password: password)).isHub() ? connection : nil
                }
            }
            var hubs: [Connection] = []
            for await hub in group { if let hub { hubs.append(hub) } }
            return hubs
        }
    }
}
