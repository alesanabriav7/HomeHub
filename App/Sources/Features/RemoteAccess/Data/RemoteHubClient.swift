import Foundation

nonisolated struct RemoteHubError: Error, DeviceIssueDescribing {
    let status: Int
    var deviceIssue: DeviceIssue { .noResponse }
}

/// Talks to the Mac hub over Tailscale. Plain HTTP: the tailnet already encrypts end to end (WireGuard), and the token
/// proves it's this user's iPhone.
nonisolated struct RemoteHubClient: Sendable {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func isReachable(_ access: RemoteHubAccess) async -> Bool {
        guard var request = request(access, "v1/status", method: "GET") else { return false }
        request.timeoutInterval = 4
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    func devices(of connectionID: Connection.ID, via access: RemoteHubAccess) async throws -> [Device] {
        guard let request = request(access, "v1/remote/connections/\(Self.segment(connectionID))/refresh", method: "POST") else {
            throw RemoteHubError(status: 0)
        }
        let data = try await perform(request)
        return try JSONDecoder().decode(RemoteHubRouter.DevicesResponse.self, from: data).devices
    }

    func send(_ command: DeviceCommand, to device: Device, via access: RemoteHubAccess) async throws {
        guard var request = request(access, "v1/remote/devices/\(Self.segment(device.id))/commands", method: "POST") else {
            throw RemoteHubError(status: 0)
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(command)
        _ = try await perform(request)
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw RemoteHubError(status: status) }
        return data
    }

    private func request(_ access: RemoteHubAccess, _ path: String, method: String) -> URLRequest? {
        guard let address = access.tailnetAddress,
              let url = URL(string: "http://\(address):\(RemoteHubAccess.port)/\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(access.token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Device IDs contain "/", which has to stay inside one path segment.
    private static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }
}

/// A connection's devices as the Mac hub sees them, for when this iPhone is away from home.
nonisolated struct RemoteHubProvider: DeviceProvider {
    let connection: Connection
    let access: RemoteHubAccess
    let client: RemoteHubClient

    func fetchDevices() async throws -> [Device] {
        try await client.devices(of: connection.id, via: access)
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        try await client.send(command, to: device, via: access)
    }
}

/// Picks, per connection, whether to talk to the device directly or through the Mac hub.
nonisolated struct RoutingProviderFactory: DeviceProviderFactory {
    let local: any DeviceProviderFactory
    let monitor: RemoteAccessMonitor
    let client: RemoteHubClient

    func makeProvider(for connection: Connection) throws -> any DeviceProvider {
        switch monitor.route {
        case .local: try local.makeProvider(for: connection)
        case .viaMac(let access): RemoteHubProvider(connection: connection, access: access, client: client)
        }
    }
}

/// Looks for moved devices only while talking to them directly: through the Mac, any candidate would read as a match.
nonisolated struct RoutingHostFinder: HostFinding {
    let local: any HostFinding
    let monitor: RemoteAccessMonitor

    func hosts(answeringAs kind: ProviderKind) async -> [String] {
        guard monitor.route == .local else { return [] }
        return await local.hosts(answeringAs: kind)
    }
}
