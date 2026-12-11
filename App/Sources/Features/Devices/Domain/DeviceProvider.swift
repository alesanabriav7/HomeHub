import Foundation

/// The extension point: one adapter per ecosystem. Add a provider by conforming to this and registering it in the factory.
nonisolated protocol DeviceProvider: Sendable {
    func fetchDevices() async throws -> [Device]
    func send(_ command: DeviceCommand, to device: Device) async throws
}

nonisolated protocol DeviceProviderFactory: Sendable {
    func makeProvider(for connection: Connection) throws -> any DeviceProvider
}

nonisolated protocol DeviceRepository: Sendable {
    func observeAll() -> any AsyncSequence<[Device], any Error>
    func all() async throws -> [Device]
    /// Replaces the cached devices of one connection in a single transaction.
    func replaceDevices(_ devices: [Device], forConnection connectionID: Connection.ID) async throws
    func markUnreachable(connectionID: Connection.ID) async throws
    func updateState(_ state: DeviceState, deviceID: Device.ID) async throws
    /// A name the user chose; kept across refreshes. Nil or blank goes back to the brand's name.
    func rename(deviceID: Device.ID, to name: String?) async throws
}
