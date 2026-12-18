import Foundation
import Observation
import Security

/// Runs the local API on this Mac and owns its settings and access token.
@MainActor @Observable
final class IntegrationsController {
    /// The Keychain account of the local API token. It stays on this Mac; it never syncs.
    nonisolated static let tokenAccount = "homehub.local-api"
    enum APIStatus: Equatable {
        case off
        case starting
        case running
        case failed(String)
    }

    private(set) var apiStatus: APIStatus = .off
    private(set) var token = ""

    var isAPIEnabled: Bool {
        didSet {
            defaults.set(isAPIEnabled, forKey: Keys.enabled)
            Task { await applyAPISettings() }
        }
    }

    var allowsNetwork: Bool {
        didSet {
            defaults.set(allowsNetwork, forKey: Keys.network)
            Task { await applyAPISettings() }
        }
    }

    let port = LocalAPIServer.defaultPort
    var localURL: String { "http://127.0.0.1:\(port)" }
    var networkURL: String { "http://\(ProcessInfo.processInfo.hostName):\(port)" }

    var claudeCodeCommand: String {
        "claude mcp add --transport http homehub \(localURL)/mcp --header \"Authorization: Bearer \(token)\""
    }

    var curlExample: String {
        "curl -H \"Authorization: Bearer \(token)\" \(localURL)/v1/devices"
    }

    private let server: LocalAPIServer
    #if DEBUG
    private var debugToken: String?
    #endif
    private let secrets: any SecretStore
    private let defaults: UserDefaults

    private enum Keys {
        static let enabled = "integrations.localAPI.enabled"
        static let network = "integrations.localAPI.allowsNetwork"
        static let tokenAccount = IntegrationsController.tokenAccount
    }

    init(control: HomeControl, secrets: any SecretStore, defaults: UserDefaults = .standard) {
        self.secrets = secrets
        self.defaults = defaults
        isAPIEnabled = defaults.bool(forKey: Keys.enabled)
        allowsNetwork = defaults.bool(forKey: Keys.network)
        let account = Keys.tokenAccount
        #if DEBUG
        // Test hook: serve with a throwaway token for this launch only. Nothing is saved.
        let debugToken = ProcessInfo.processInfo.environment["APP_LOCAL_API_TOKEN"]
        self.debugToken = debugToken
        #else
        let debugToken: String? = nil
        #endif
        server = LocalAPIServer(router: LocalAPIRouter(control: control) {
            if let debugToken { return debugToken }
            guard case .accessToken(let token) = try? secrets.secret(for: account) else { return nil }
            return token
        })
        if case .accessToken(let stored) = try? secrets.secret(for: account) { token = stored }
    }

    func applyAPISettings() async {
        #if DEBUG
        if debugToken != nil {
            try? await server.start(port: port, allowsNetwork: false)
            apiStatus = .running
            return
        }
        #endif
        guard isAPIEnabled else {
            await server.stop()
            apiStatus = .off
            return
        }
        apiStatus = .starting
        do {
            if token.isEmpty { try makeNewToken() }
            try await server.start(port: port, allowsNetwork: allowsNetwork)
            apiStatus = .running
        } catch {
            Log.hub.error("Local API couldn't start: \(String(describing: error), privacy: .public)")
            apiStatus = .failed(String(localized: "Couldn't start on port \(port). Another app may be using it."))
        }
    }

    /// Anything using the old token stops working at once.
    func regenerateToken() {
        do {
            try makeNewToken()
        } catch {
            Log.hub.error("Saving the API token failed: \(String(describing: error), privacy: .public)")
            apiStatus = .failed(String(localized: "Couldn't save a new token in the Keychain."))
        }
    }

    private func makeNewToken() throws {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw KeychainError(status: errSecAllocate)
        }
        let newToken = "hh_" + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        try secrets.setSecret(.accessToken(newToken), for: Keys.tokenAccount)
        token = newToken
    }
}
