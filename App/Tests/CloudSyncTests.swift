import Foundation
import GRDB
import Testing
@testable import HomeHub

@Suite struct CloudSyncTests {
    let database: AppDatabase
    let store: SyncStore
    let connections: GRDBConnectionRepository
    let devices: GRDBDeviceRepository
    let routines: GRDBRoutineRepository
    let scenes: GRDBSceneRepository

    init() throws {
        database = try AppDatabase.inMemory()
        store = SyncStore(database: database)
        connections = GRDBConnectionRepository(database: database)
        devices = GRDBDeviceRepository(database: database)
        routines = GRDBRoutineRepository(database: database)
        scenes = GRDBSceneRepository(database: database)
    }

    private var hue: Connection { Fixtures.hueBridge }
    private var sofa: Device { Fixtures.devices.first { $0.name == "Sofa Lamp" }! }

    /// What a successful upload of everything pending looks like.
    private func uploadAll() async throws {
        let changes = try await store.changes()
        for (name, entry) in try await store.outgoing(changes.saves) {
            try await store.didSave(recordName: name, payload: entry.item.payload, systemFields: nil)
        }
        for name in changes.deletes { try await store.didDelete(recordName: name) }
    }

    @Test func theWholeSetupUploadsOnceThenNothingIsPending() async throws {
        try await connections.save(hue)
        try await routines.save(Routine.new(name: "Evening", actions: [RoutineAction(deviceID: sofa.id, turnOn: true)]))
        let first = try await store.changes()
        #expect(first.saves == ["Connection/hue", "Routine/\(try await routines.all()[0].id)"])
        try await uploadAll()
        #expect(try await store.changes() == SyncChanges())
    }

    @Test func goveeBluetoothStaysOnThisDevice() async throws {
        try await connections.save(Connection(id: "ble", kind: .goveeBluetooth, name: "Strip", host: "UUID-ON-THIS-MAC", createdAt: .now))
        #expect(try await store.changes().saves.isEmpty)
    }

    @Test func editsUploadButRunHistoryDoesNot() async throws {
        var routine = Routine.new(name: "Evening", actions: [RoutineAction(deviceID: sofa.id, turnOn: true)])
        try await routines.save(routine)
        try await uploadAll()

        try await routines.markRan(id: routine.id, at: .now, failures: 0)
        #expect(try await store.changes() == SyncChanges())

        routine.minute = 30
        try await routines.save(routine)
        #expect(try await store.changes().saves == ["Routine/\(routine.id)"])
    }

    @Test func deletingUploadsADeletion() async throws {
        let scene = CustomScene.new(name: "Office", symbol: "desktopcomputer", tint: .blue, actions: [], now: .now)
        try await scenes.save(scene)
        try await uploadAll()
        try await scenes.delete(id: scene.id)
        #expect(try await store.changes() == SyncChanges(deletes: ["Scene/\(scene.id)"]))
    }

    @Test func whatArrivesFromICloudIsAppliedWithoutEchoingBack() async throws {
        let payload = try SyncStore.encode(ConnectionPayload(kind: .hue, name: "Bridge", host: "192.168.1.199", createdAt: .distantPast))
        let refresh = try await store.applyRemote(recordName: "Connection/remote", payload: payload, systemFields: nil)
        #expect(refresh == "remote")
        #expect(try await connections.connection(id: "remote")?.host == "192.168.1.199")
        #expect(try await store.changes() == SyncChanges())

        try await store.applyRemoteDeletion(recordName: "Connection/remote")
        #expect(try await connections.connection(id: "remote") == nil)
        #expect(try await store.changes() == SyncChanges())
    }

    @Test func aRoutineFromICloudKeepsThisDevicesRunHistory() async throws {
        let routine = Routine.new(name: "Evening", actions: [RoutineAction(deviceID: sofa.id, turnOn: true)])
        try await routines.save(routine)
        let ranAt = Date(timeIntervalSince1970: 1_000)
        try await routines.markRan(id: routine.id, at: ranAt, failures: 0)
        var edited = routine
        edited.hour = 21
        try await store.applyRemote(recordName: "Routine/\(routine.id)", payload: SyncStore.encode(RoutinePayload(edited)), systemFields: nil)
        let saved = try #require(try await routines.all().first)
        #expect(saved.hour == 21)
        #expect(saved.lastRunAt == ranAt)
        #expect(try await store.changes() == SyncChanges())
    }

    @Test func aDeviceNameWaitsForTheDeviceThenApplies() async throws {
        let payload = try SyncStore.encode(DeviceNamePayload(name: "Reading Lamp"))
        try await store.applyRemote(recordName: "DeviceName/\(sofa.id)", payload: payload, systemFields: nil)
        // The device isn't here yet: nothing to delete, nothing to upload.
        #expect(try await store.changes() == SyncChanges())

        try await connections.save(hue)
        try await devices.replaceDevices(Fixtures.devices.filter { $0.connectionID == hue.id }, forConnection: hue.id)
        // The device's arrival is itself a change the sync engine sees, so it applies the name.
        #expect(try await store.changes().namesReady == ["DeviceName/\(sofa.id)"])
        try await store.applyPendingNames()
        #expect(try await devices.all().first { $0.id == sofa.id }?.name == "Reading Lamp")
        // Only the bridge added here goes up; the name came from iCloud.
        #expect(try await store.changes() == SyncChanges(saves: ["Connection/hue"]))
    }

    @Test func renamingADeviceUploadsItsName() async throws {
        try await connections.save(hue)
        try await devices.replaceDevices(Fixtures.devices.filter { $0.connectionID == hue.id }, forConnection: hue.id)
        try await uploadAll()
        try await devices.rename(deviceID: sofa.id, to: "Reading Lamp")
        #expect(try await store.changes().saves == ["DeviceName/\(sofa.id)"])
        try await uploadAll()
        try await devices.rename(deviceID: sofa.id, to: nil)
        #expect(try await store.changes().deletes == ["DeviceName/\(sofa.id)"])
    }

    @Test func theSameBridgeAddedOnTwoDevicesEndsUpOnce() async throws {
        // This device added it later than the other one did.
        let mine = Connection(id: "mine", kind: .hue, name: "Bridge", host: "192.168.1.199", createdAt: Date(timeIntervalSince1970: 2_000))
        try await connections.save(mine)
        try await uploadAll()
        let older = try SyncStore.encode(ConnectionPayload(kind: .hue, name: "Bridge", host: "192.168.1.199", createdAt: Date(timeIntervalSince1970: 1_000)))
        try await store.applyRemote(recordName: "Connection/theirs", payload: older, systemFields: nil)
        #expect(try await connections.all().map(\.id) == ["theirs"])
        #expect(try await store.changes() == SyncChanges(deletes: ["Connection/mine"]))
    }

    @Test func aNewerTwinFromICloudIsDroppedEverywhere() async throws {
        let mine = Connection(id: "mine", kind: .hue, name: "Bridge", host: "192.168.1.199", createdAt: Date(timeIntervalSince1970: 1_000))
        try await connections.save(mine)
        try await uploadAll()
        let newer = try SyncStore.encode(ConnectionPayload(kind: .hue, name: "Bridge", host: "192.168.1.199", createdAt: Date(timeIntervalSince1970: 2_000)))
        #expect(try await store.applyRemote(recordName: "Connection/theirs", payload: newer, systemFields: nil) == nil)
        #expect(try await connections.all().map(\.id) == ["mine"])
        #expect(try await store.changes() == SyncChanges(deletes: ["Connection/theirs"]))
    }

    @Test func namesOfBluetoothLightsStayOnThisDevice() async throws {
        let strip = Connection(id: "ble", kind: .goveeBluetooth, name: "Strip", host: "UUID-ON-THIS-MAC", createdAt: .now)
        try await connections.save(strip)
        let light = Device(connectionID: strip.id, nativeID: strip.host, name: "Strip", kind: .light, capabilities: [.power], state: DeviceState(isOn: false))
        try await devices.replaceDevices([light], forConnection: strip.id)
        try await devices.rename(deviceID: light.id, to: "Desk Strip")
        #expect(try await store.changes() == SyncChanges())
    }

    @Test func forgettingICloudUploadsEverythingAgain() async throws {
        try await connections.save(hue)
        try await uploadAll()
        try await store.forgetCloud()
        #expect(try await store.changes().saves == ["Connection/hue"])
        #expect(try await connections.all().count == 1)
    }

    @Test func recordNamesKeepDeviceIDsWithSlashes() {
        let parsed = SyncedItem.parse("DeviceName/hue/1")
        #expect(parsed?.type == .deviceName)
        #expect(parsed?.id == "hue/1")
    }
}
