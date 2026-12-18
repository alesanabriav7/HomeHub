import Foundation
import Observation
import os

@MainActor
@Observable
final class AddConnectionViewModel {
    var kind: ProviderKind = .hue
    var name = ""
    var host = ""
    var email = ""
    var password = ""
    var cameraUsername = ""
    var cameraPassword = ""
    var tpLinkPassword = ""
    private(set) var discovered: [DiscoveredDevice] = []
    private(set) var isSearching = false
    private(set) var isSaving = false
    var errorMessage: String?

    private let connections: any ConnectionRepository
    private let secrets: any SecretStore
    private let hub: DeviceHub
    private let scanner: any LocalDeviceScanning
    private let pairing: any ConnectionPairing
    private let now: @Sendable () -> Date

    init(
        connections: any ConnectionRepository,
        secrets: any SecretStore,
        hub: DeviceHub,
        scanner: any LocalDeviceScanning,
        pairing: any ConnectionPairing,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.connections = connections
        self.secrets = secrets
        self.hub = hub
        self.scanner = scanner
        self.pairing = pairing
        self.now = now
    }

    /// Shown while waiting for the user to act on the device itself.
    var pairingHint: String? {
        guard isSaving else { return nil }
        return switch kind {
        case .lgWebOS, .samsungTizen: String(localized: "Choose Allow on the TV screen.")
        case .hue: String(localized: "Waiting for the bridge…")
        case .tapoCamera: String(localized: "Signing in to the camera…")
        case .govee, .goveeBluetooth, .tapo: nil
        }
    }

    var canSave: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !isSaving
    }

    private(set) var hasScanned = false

    func scan() async {
        isSearching = true
        discovered = await scanner.scan()
        isSearching = false
        hasScanned = true
        if discovered.count == 1, let device = discovered.first { select(device) }
    }

    func select(_ device: DiscoveredDevice) {
        kind = device.kind
        host = device.host
        name = device.name
    }

    /// Returns true when the connection was saved and the sheet can close.
    func save() async -> Bool {
        isSaving = true
        defer { isSaving = false }
        do {
            let setup = ConnectionSetup(connections: connections, secrets: secrets, hub: hub, pairing: pairing, now: now)
            let camera = ConnectionSetup.CameraLogin(username: cameraUsername, password: cameraPassword, tpLinkPassword: tpLinkPassword)
            try await setup.add(kind: kind, name: name, host: host, tapoEmail: email, tapoPassword: password, camera: camera)
            return true
        } catch HuePairingError.linkButtonNotPressed {
            errorMessage = String(localized: "Press the round link button on the Hue bridge, then tap Pair again within 30 seconds.")
        } catch TVError.rejected, TVError.pairingTimedOut, LocalWebSocketError.timedOut {
            errorMessage = String(localized: "The TV didn't allow HomeHub. Turn the TV on, tap \(kind == .hue ? "Pair" : "Add") again, and choose Allow on the TV screen.")
        } catch ConnectionError.missingCredentials where kind == .tapoCamera {
            errorMessage = String(localized: "Enter the camera account you created in the Tapo app: camera → Settings → Advanced Settings → Camera Account.")
        } catch ONVIFError.unauthorized {
            errorMessage = String(localized: "The camera turned down this camera account. Check the username and password in the Tapo app: camera → Settings → Advanced Settings → Camera Account.")
        } catch ConnectionError.missingCredentials {
            errorMessage = String(localized: "This device wasn't set up with HomeHub. Enter the TP-Link account it uses.")
        } catch ConnectionError.missingHost {
            errorMessage = String(localized: "Enter the device's IP address.")
        } catch {
            Log.setup.error("Manual add failed: \(String(describing: error), privacy: .public)")
            errorMessage = String(localized: "Couldn't connect to \(host). Check the address and that it's on your Wi-Fi.")
        }
        return false
    }
}
