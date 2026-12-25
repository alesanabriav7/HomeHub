import Foundation

/// The extension point: one adapter per ecosystem. Add a provider by conforming to this and registering it in the factory.
nonisolated protocol DeviceProvider: Sendable {
    func fetchDevices() async throws -> [Device]
    func send(_ command: DeviceCommand, to device: Device) async throws
    /// Releases the provider's network session; it isn't used again after this.
    func close()
}

extension DeviceProvider {
    func close() {}
}

/// A provider whose device pushes its changes, so the app updates without polling.
nonisolated protocol ChangeStreaming: DeviceProvider {
    /// Calls `changed` once the stream opens (something may have changed before it did) and whenever a device changes;
    /// returns or throws when the stream ends.
    func streamChanges(_ changed: @escaping @Sendable () -> Void) async throws
}

/// Finds where a device moved to after the router gave it a new address.
nonisolated protocol HostFinding: Sendable {
    /// Addresses on the home network that answer like `kind`; empty for kinds it can't look for.
    func hosts(answeringAs kind: ProviderKind) async -> [String]
}

nonisolated protocol DeviceProviderFactory: Sendable {
    func makeProvider(for connection: Connection) throws -> any DeviceProvider
}

nonisolated protocol DeviceRepository: Sendable {
    func observeAll() -> any AsyncSequence<[Device], any Error>
    func all() async throws -> [Device]
    /// Replaces the cached devices of one connection in a single transaction.
    func replaceDevices(_ devices: [Device], forConnection connectionID: Connection.ID) async throws
    func markUnreachable(connectionID: Connection.ID, issue: DeviceIssue) async throws
    func updateState(_ state: DeviceState, deviceID: Device.ID) async throws
    /// A name the user chose; kept across refreshes. Nil or blank goes back to the brand's name.
    func rename(deviceID: Device.ID, to name: String?) async throws
}
