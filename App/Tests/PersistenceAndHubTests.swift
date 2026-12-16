import Foundation
import GRDB
import Testing
@testable import HomeHub

struct AppDatabaseTests {
    @Test func migratingTwiceIsANoOp() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue)
        try AppDatabase.migrator.migrate(queue)
        let applied = try queue.read { try AppDatabase.migrator.appliedIdentifiers($0) }
        #expect(applied == ["v1_createConnectionAndDevice", "v2_createRoutine", "v3_createScene", "v4_addDeviceCustomName", "v5_addDeviceInfo", "v6_addRoutineTemperature"])
    }

    @Test func opensOnDiskInAFolderWithSpaces() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Application Support \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let database = try AppDatabase.onDisk(at: folder.appending(path: "homehub.sqlite"))
        try database.writer.write { try ConnectionRecord(Fixtures.hueBridge).insert($0) }
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "homehub.sqlite").path(percentEncoded: false)))
    }

    @Test func deletingAConnectionRemovesItsDevices() async throws {
        let database = try AppDatabase.inMemory()
        let connections = GRDBConnectionRepository(database: database)
        let devices = GRDBDeviceRepository(database: database)
        try await connections.save(Fixtures.hueBridge)
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.hueBridge.id)

        try await connections.delete(id: Fixtures.hueBridge.id)

        let remaining = try await database.reader.read { try DeviceRecord.fetchCount($0) }
        #expect(remaining == 0)
    }
}

struct DeviceHubTests {
    let database: AppDatabase
    let connections: GRDBConnectionRepository
    let devices: GRDBDeviceRepository

    init() async throws {
        database = try AppDatabase.inMemory()
        connections = GRDBConnectionRepository(database: database)
        devices = GRDBDeviceRepository(database: database)
        for connection in Fixtures.connections { try await connections.save(connection) }
    }

    @Test func refreshCachesDevicesAndReportsFailures() async throws {
        let hub = DeviceHub(connections: connections, devices: devices, factory: ScriptedFactory(failing: [Fixtures.tapoPlug.id]))
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.tapoPlug.id)

        let failed = try await hub.refreshAll()

        #expect(failed == [Fixtures.tapoPlug])
        let cached = try await cachedDevices()
        #expect(cached.filter { $0.connectionID == Fixtures.hueBridge.id }.map(\.name) == ["Ceiling", "Sofa Lamp"])
        #expect(cached.filter { $0.connectionID == Fixtures.tapoPlug.id }.allSatisfy { !$0.state.isReachable })
    }

    @Test func sendRoutesToProviderAndUpdatesCache() async throws {
        let factory = ScriptedFactory()
        let hub = DeviceHub(connections: connections, devices: devices, factory: factory)
        _ = try await hub.refreshAll()
        let lamp = try #require(try await cachedDevices().first { $0.name == "Ceiling" })

        try await hub.send(.setBrightness(0.25), to: lamp)

        #expect(factory.sent.withLock { $0 } == [.init(command: .setBrightness(0.25), nativeID: "2")])
        let updated = try #require(try await cachedDevices().first { $0.id == lamp.id })
        #expect(updated.state.brightness == 0.25)
        #expect(updated.state.isOn)
    }

    @Test func unsupportedCommandNeverReachesTheProvider() async throws {
        let factory = ScriptedFactory()
        let hub = DeviceHub(connections: connections, devices: devices, factory: factory)
        let ceiling = Fixtures.devices[1]

        await #expect(throws: DeviceHubError.unsupported(.color)) {
            try await hub.send(.setColor(RGBColor(red: 1, green: 0, blue: 0)), to: ceiling)
        }
        #expect(factory.sent.withLock { $0 }.isEmpty)
    }

    private func cachedDevices() async throws -> [Device] {
        try await database.reader.read { try DeviceRecord.order(Column("name")).fetchAll($0).map(\.device) }
    }
}

import Synchronization

final class ScriptedFactory: DeviceProviderFactory {
    struct Sent: Equatable { let command: DeviceCommand; let nativeID: String }
    struct Unreachable: Error {}

    let failing: Set<Connection.ID>
    let sent = Mutex<[Sent]>([])
    /// Sends to fail before succeeding, to exercise retries.
    let sendFailuresRemaining = Mutex(0)

    init(failing: Set<Connection.ID> = []) {
        self.failing = failing
    }

    func makeProvider(for connection: Connection) throws -> any DeviceProvider {
        Provider(connectionID: connection.id, fails: failing.contains(connection.id), factory: self)
    }

    struct Provider: DeviceProvider {
        let connectionID: Connection.ID
        let fails: Bool
        let factory: ScriptedFactory

        func fetchDevices() async throws -> [Device] {
            if fails { throw Unreachable() }
            return Fixtures.devices.filter { $0.connectionID == connectionID }
        }

        func send(_ command: DeviceCommand, to device: Device) async throws {
            if factory.sendFailuresRemaining.withLock({ remaining in defer { remaining = max(remaining - 1, 0) }; return remaining > 0 }) {
                throw Unreachable()
            }
            factory.sent.withLock { $0.append(Sent(command: command, nativeID: device.nativeID)) }
        }
    }
}
