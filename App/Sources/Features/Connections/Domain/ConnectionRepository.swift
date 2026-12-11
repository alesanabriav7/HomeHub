import Foundation

nonisolated protocol ConnectionRepository: Sendable {
    func observeAll() -> any AsyncSequence<[Connection], any Error>
    func all() async throws -> [Connection]
    func connection(id: Connection.ID) async throws -> Connection?
    func save(_ connection: Connection) async throws
    func delete(id: Connection.ID) async throws
}

nonisolated protocol SecretStore: Sendable {
    func secret(for connectionID: Connection.ID) throws -> ConnectionSecret?
    func setSecret(_ secret: ConnectionSecret?, for connectionID: Connection.ID) throws
}

/// Brand-specific first contact: Hue link button, or the TV's on-screen "Allow" prompt.
nonisolated protocol ConnectionPairing: Sendable {
    /// Returns nil when the brand needs no pairing secret.
    func pair(_ kind: ProviderKind, host: String) async throws -> ConnectionSecret?
}
