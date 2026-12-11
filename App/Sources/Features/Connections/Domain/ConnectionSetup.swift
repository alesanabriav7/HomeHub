import Foundation

/// The one path every "add" flow uses: pair, keep the secret in the Keychain, save, then load devices.
nonisolated struct ConnectionSetup: Sendable {
    let connections: any ConnectionRepository
    let secrets: any SecretStore
    let hub: DeviceHub
    let pairing: any ConnectionPairing
    var now: @Sendable () -> Date = { .now }

    @discardableResult
    func add(kind: ProviderKind, name: String, host: String, tapoEmail: String = "", tapoPassword: String = "") async throws -> Connection {
        let connection = try Connection.new(kind: kind, name: name, host: host, now: now())
        let secret: ConnectionSecret? = switch kind {
        case .tapo: .tapoAccount(email: tapoEmail.trimmingCharacters(in: .whitespaces), password: tapoPassword)
        default: try await pairing.pair(kind, host: connection.host)
        }
        try secrets.setSecret(secret, for: connection.id)
        try await connections.save(connection)
        await hub.refresh(connection)
        return connection
    }

    /// Devices already in the home (by address, or by TV name), so a scan only offers what's new.
    func newDevices(in found: [DiscoveredDevice]) async -> [DiscoveredDevice] {
        let existing = ((try? await connections.all()) ?? []).map { DiscoveredDevice(kind: $0.kind, host: $0.host, name: $0.name) }
        let known = Set(existing.map(\.id) + existing.compactMap(\.sameTVKey))
        return found.uniqued().filter { device in
            !known.contains(device.id) && !(device.sameTVKey.map(known.contains) ?? false)
        }
    }
}
