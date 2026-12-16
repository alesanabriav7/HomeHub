import Foundation

/// The one path every "add" flow uses: pair, keep the secret in the Keychain, save, then load devices.
nonisolated struct ConnectionSetup: Sendable {
    let connections: any ConnectionRepository
    let secrets: any SecretStore
    let hub: DeviceHub
    let pairing: any ConnectionPairing
    var now: @Sendable () -> Date = { .now }
    /// Whether a Tapo device at a host accepts an account; injectable so tests stay off the network.
    var tapoAccepts: @Sendable (TapoAccount, String) async -> Bool = { await TapoOnboarding.accepts($0, host: $1) }

    @discardableResult
    func add(kind: ProviderKind, name: String, host: String, tapoEmail: String = "", tapoPassword: String = "") async throws -> Connection {
        let connection = try Connection.new(kind: kind, name: name, host: host, now: now())
        let secret: ConnectionSecret?
        if kind == .tapo {
            let account = try await tapoAccount(host: connection.host, email: tapoEmail, password: tapoPassword)
            secret = .tapoAccount(email: account.email, password: account.password)
        } else {
            secret = try await pairing.pair(kind, host: connection.host)
        }
        try secrets.setSecret(secret, for: connection.id)
        try await connections.save(connection)
        await hub.refresh(connection)
        return connection
    }

    /// HomeHub's own local account first, so devices it set up never ask for credentials; then the one typed in.
    private func tapoAccount(host: String, email: String, password: String) async throws -> TapoAccount {
        if let local = try? TapoAccount.local(in: secrets), await tapoAccepts(local, host) {
            return local
        }
        let email = email.trimmingCharacters(in: .whitespaces)
        guard !email.isEmpty, !password.isEmpty else { throw ConnectionError.missingCredentials }
        return TapoAccount(email: email, password: password)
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
