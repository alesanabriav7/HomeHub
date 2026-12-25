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
        #expect(applied == ["v1_createConnectionAndDevice", "v2_createRoutine", "v3_createScene", "v4_addDeviceCustomName", "v5_addDeviceInfo", "v6_addRoutineTemperature", "v7_createCloudSync", "v8_addRoutineMotion", "v9_createSightings", "v10_createSightingEvidence"])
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

    @Test func refreshFailureRecordsWhyTheDeviceIsUnreachable() async throws {
        let factory = HostScriptedFactory(answeringHosts: [], missingCredentials: [Fixtures.hueBridge.id])
        let hub = DeviceHub(connections: connections, devices: devices, factory: factory, retryDelay: .zero)
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.hueBridge.id)
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.tapoPlug.id)

        _ = try await hub.refreshAll()

        let cached = try await cachedDevices()
        #expect(cached.filter { $0.connectionID == Fixtures.hueBridge.id }.allSatisfy { $0.state.issue == .missingCredentials })
        #expect(cached.filter { $0.connectionID == Fixtures.tapoPlug.id }.allSatisfy { $0.state.issue == .noResponse && !$0.state.isReachable })
    }

    @Test func deviceThatMovedToANewAddressIsFoundAndSaved() async throws {
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.tapoPlug.id)
        // 192.168.1.77 answers like a Tapo but is another one; 192.168.1.88 holds the known plug.
        let factory = HostScriptedFactory(answeringHosts: ["192.168.1.88"], strangers: ["192.168.1.77"])
        let finder = FixedHostFinder(hosts: [Fixtures.hueBridge.host, "192.168.1.77", "192.168.1.88"])
        let hub = DeviceHub(connections: connections, devices: devices, factory: factory, hostFinder: finder, retryDelay: .zero)

        #expect(await hub.refresh(Fixtures.tapoPlug))

        #expect(try await connections.connection(id: Fixtures.tapoPlug.id)?.host == "192.168.1.88")
        #expect(try await cachedDevices().filter { $0.connectionID == Fixtures.tapoPlug.id }.map(\.nativeID) == ["plug-1"])
        // Looked for once; the next failure within the interval doesn't sweep the network again.
        #expect(await hub.refresh(Fixtures.tapoPlug) == false)
        #expect(finder.calls.withLock { $0 } == 1)
    }

    @Test func concurrentRefreshesOfOneConnectionShareOneRead() async throws {
        let factory = SlowCountingFactory()
        let hub = DeviceHub(connections: connections, devices: devices, factory: factory)

        async let first = hub.refresh(Fixtures.hueBridge)
        async let second = hub.refresh(Fixtures.hueBridge)
        async let third = hub.refresh(Fixtures.hueBridge)

        #expect(await [first, second, third] == [true, true, true])
        #expect(factory.fetches.withLock { $0 } == 1)
    }

    @Test func aReadThatOverlapsACommandDoesntUndoIt() async throws {
        let hub = DeviceHub(connections: connections, devices: devices, factory: SlowCountingFactory())
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.hueBridge.id)
        let ceiling = try #require(try await cachedDevices().first { $0.name == "Ceiling" })

        async let refreshed = hub.refresh(Fixtures.hueBridge)
        try await Task.sleep(for: .milliseconds(20))
        try await hub.send(.setBrightness(0.25), to: ceiling)
        _ = await refreshed

        #expect(try await cachedDevices().first { $0.id == ceiling.id }?.state.brightness == 0.25)
    }

    @Test func refreshKeepsTheColorOfALightThatCantReportIt() async throws {
        let lamp = Fixtures.devices[0]
        try await devices.replaceDevices([lamp], forConnection: lamp.connectionID)
        var reread = lamp
        reread.state.color = nil

        try await devices.replaceDevices([reread], forConnection: lamp.connectionID)

        #expect(try await cachedDevices().first { $0.id == lamp.id }?.state.color == lamp.state.color)
    }

    @Test func hueEventStreamTriggersOnlyOnLightChanges() {
        #expect(HueEventStream.isLightChange(#"data: [{"creationtime":"2026-12-17T16:00:00Z","data":[{"id":"a","on":{"on":true},"type":"light"}],"type":"update"}]"#))
        #expect(HueEventStream.isLightChange(#"data: [{"data":[{"id":"g","type":"grouped_light"}],"type":"update"}]"#))
        #expect(!HueEventStream.isLightChange(#"data: [{"data":[{"id":"m","type":"motion"}],"type":"update"}]"#))
        #expect(!HueEventStream.isLightChange(": hi"))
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

/// Answers only at the hosts it's given, like a real device after the router moved it.
final class HostScriptedFactory: DeviceProviderFactory {
    let answeringHosts: Set<String>
    let strangers: Set<String>
    let missingCredentials: Set<Connection.ID>

    init(answeringHosts: Set<String>, strangers: Set<String> = [], missingCredentials: Set<Connection.ID> = []) {
        self.answeringHosts = answeringHosts
        self.strangers = strangers
        self.missingCredentials = missingCredentials
    }

    func makeProvider(for connection: Connection) throws -> any DeviceProvider {
        if missingCredentials.contains(connection.id) { throw ConnectionError.missingCredentials }
        return Provider(connection: connection, factory: self)
    }

    struct Provider: DeviceProvider {
        let connection: Connection
        let factory: HostScriptedFactory

        func fetchDevices() async throws -> [Device] {
            if factory.strangers.contains(connection.host) {
                return [Device(connectionID: connection.id, nativeID: "someone-else", name: "Other", kind: .plug, capabilities: [.power], state: DeviceState(isOn: false))]
            }
            guard factory.answeringHosts.contains(connection.host) else { throw URLError(.timedOut) }
            return Fixtures.devices.filter { $0.connectionID == connection.id }
        }

        func send(_ command: DeviceCommand, to device: Device) async throws {}
    }
}

final class FixedHostFinder: HostFinding {
    let hosts: [String]
    let calls = Mutex(0)

    init(hosts: [String]) { self.hosts = hosts }

    func hosts(answeringAs kind: ProviderKind) async -> [String] {
        calls.withLock { $0 += 1 }
        return hosts
    }
}

final class SlowCountingFactory: DeviceProviderFactory {
    let fetches = Mutex(0)

    func makeProvider(for connection: Connection) throws -> any DeviceProvider {
        Provider(connectionID: connection.id, factory: self)
    }

    struct Provider: DeviceProvider {
        let connectionID: Connection.ID
        let factory: SlowCountingFactory

        func fetchDevices() async throws -> [Device] {
            factory.fetches.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(100))
            return Fixtures.devices.filter { $0.connectionID == connectionID }
        }

        func send(_ command: DeviceCommand, to device: Device) async throws {}
    }
}
