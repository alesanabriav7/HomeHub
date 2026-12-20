import Foundation
import Synchronization

/// Knows, on the iPhone and iPad, whether the home is reachable and by which route. `check()` looks again;
/// `route` is read synchronously when a provider is made.
nonisolated final class RemoteAccessMonitor: Sendable {
    private let secrets: any SecretStore
    private let client: RemoteHubClient
    /// Debug hook: act as if away from home, to try remote access from the home network.
    private let forcesAway: Bool
    private let state = Mutex<(status: RemoteAccessStatus, route: RemoteRoute)>((.notSetUp, .local))

    init(secrets: any SecretStore, client: RemoteHubClient, forcesAway: Bool = false) {
        self.secrets = secrets
        self.client = client
        self.forcesAway = forcesAway
    }

    var route: RemoteRoute { state.withLock { $0.route } }
    var status: RemoteAccessStatus { state.withLock { $0.status } }

    /// Returns the new status, and whether the route changed (cached providers then need replacing).
    func check() async -> (status: RemoteAccessStatus, routeChanged: Bool) {
        let access: RemoteHubAccess? = if case .remoteHub(let access) = try? secrets.secret(for: RemoteHubAccess.account) { access } else { nil }
        var network = NetworkInterfaces.snapshot()
        if forcesAway { network.localAddresses = [] }
        var status = RemoteAccessStatus.evaluate(access: access, network: network, macAnswered: nil)
        if case .macUnreachable = status, let access {
            status = .evaluate(access: access, network: network, macAnswered: await client.isReachable(access))
        }
        let route: RemoteRoute = if case .connected = status, let access { .viaMac(access) } else { .local }
        let changed = state.withLock { current in
            defer { current = (status, route) }
            return current.route != route
        }
        if changed { Log.hub.info("Home route: \(route == .local ? "direct" : "through the Mac", privacy: .public)") }
        return (status, changed)
    }
}
