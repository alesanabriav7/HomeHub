import Foundation
import Network
import Observation
import Security

/// On the Mac hub: serves the home to the user's iPhone over Tailscale, and publishes how to reach it through iCloud Keychain.
/// It listens only on this Mac's Tailscale address, so nothing on the home network or the internet can reach it.
@MainActor @Observable
final class RemoteHubHost {
    enum Status: Equatable {
        case off
        /// On, but this Mac has no Tailscale address: Tailscale isn't installed, signed in or connected.
        case needsTailscale
        case running(address: String)
        case failed(String)
    }

    private(set) var status: Status = .off

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            // Turning it off tells the iPhone at once; a Mac that never had it on leaves another Mac's access alone.
            if !isEnabled { try? secrets.setSecret(nil, for: RemoteHubAccess.account) }
            Task { await apply() }
        }
    }

    private static let enabledKey = "remoteAccess.enabled"
    private let secrets: any SecretStore
    private let server: LocalAPIServer
    private var servedAddress: String?

    init(devices: any DeviceRepository, hub: DeviceHub, secrets: any SecretStore) {
        self.secrets = secrets
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        server = LocalAPIServer(router: RemoteHubRouter(devices: devices, hub: hub) {
            guard case .remoteHub(let access) = try? secrets.secret(for: RemoteHubAccess.account) else { return nil }
            return access.token
        })
    }

    /// Follows network changes (Tailscale connecting, a new Wi-Fi address) until cancelled.
    func run() async {
        await apply()
        for await _ in NetworkInterfaces.changes(every: .seconds(30)) where isEnabled { await apply() }
    }

    func apply() async {
        guard isEnabled else {
            await server.stop()
            servedAddress = nil
            status = .off
            return
        }
        let network = NetworkInterfaces.snapshot()
        do {
            try publish(network)
        } catch {
            Log.hub.error("Publishing remote access failed: \(String(describing: error), privacy: .public)")
            status = .failed(String(localized: "Couldn't save remote access in iCloud Keychain."))
            return
        }
        guard let address = network.tailnetAddress else {
            await server.stop()
            servedAddress = nil
            status = .needsTailscale
            return
        }
        if servedAddress == address, case .running = status { return }
        do {
            try await server.start(port: RemoteHubAccess.port, allowsNetwork: true, address: address)
            servedAddress = address
            status = .running(address: address)
        } catch {
            Log.hub.error("Remote access couldn't start: \(String(describing: error), privacy: .public)")
            servedAddress = nil
            status = .failed(String(localized: "Couldn't start on port \(RemoteHubAccess.port). Another app may be using it."))
        }
    }

    /// Writes only when something changed, so iCloud Keychain isn't asked to sync every 30 seconds.
    private func publish(_ network: NetworkSnapshot) throws {
        let current: RemoteHubAccess? = if case .remoteHub(let access) = try? secrets.secret(for: RemoteHubAccess.account) { access } else { nil }
        var access = try current ?? RemoteHubAccess(macName: Self.macName, token: Self.newToken(), updatedAt: .now)
        let before = access
        access.macName = Self.macName
        access.tailnetAddress = network.tailnetAddress
        access.homeAddress = network.localAddresses.first
        guard current == nil || access != before else { return }
        access.updatedAt = .now
        try secrets.setSecret(.remoteHub(access), for: RemoteHubAccess.account)
        Log.hub.info("Published remote access (Tailscale \(access.isTailscaleConnected ? "connected" : "off", privacy: .public))")
    }

    private static var macName: String {
        let host = ProcessInfo.processInfo.hostName
        return host.hasSuffix(".local") ? String(host.dropLast(6)) : host
    }

    private static func newToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw KeychainError(status: errSecAllocate) }
        return "hhr_" + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
