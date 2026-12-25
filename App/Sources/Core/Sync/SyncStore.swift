import Foundation
import GRDB

/// What HomeHub keeps in iCloud. Device state isn't here: every device reads it from the home network itself.
nonisolated enum SyncedType: String, CaseIterable, Sendable {
    case connection = "Connection"
    case scene = "Scene"
    case routine = "Routine"
    /// A name the person gave a device. The device itself comes from refreshing its connection.
    case deviceName = "DeviceName"
    /// A camera's visits by hour for one label and day: the patterns, without any image.
    case activityDay = "ActivityDay"
    /// What a camera watches for and what notifies.
    case watchList = "WatchList"
}

nonisolated struct SyncedItem: Equatable, Sendable {
    let type: SyncedType
    let id: String
    let payload: Data

    var recordName: String { Self.recordName(type, id) }

    static func recordName(_ type: SyncedType, _ id: String) -> String { "\(type.rawValue)/\(id)" }

    /// Device IDs contain "/" too, so only the first one separates the type.
    static func parse(_ recordName: String) -> (type: SyncedType, id: String)? {
        guard let slash = recordName.firstIndex(of: "/"),
              let type = SyncedType(rawValue: String(recordName[..<slash])) else { return nil }
        return (type, String(recordName[recordName.index(after: slash)...]))
    }
}

/// Record names to upload or delete so iCloud matches this device.
nonisolated struct SyncChanges: Equatable, Sendable {
    var saves: Set<String> = []
    var deletes: Set<String> = []
    /// Names from iCloud waiting for a device that's now here, ready for `applyPendingNames()`.
    var namesReady: Set<String> = []
}

nonisolated struct SyncRecordRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "syncRecord"

    var recordName: String
    /// What iCloud holds. Empty when only the record's system fields are known (after a conflict).
    var payload: Data
    /// CloudKit's change tag and metadata, so the next save of this record isn't a conflict.
    var systemFields: Data?
    /// A device name that arrived before this device has seen the device it names.
    var isPendingApply: Bool
}

private nonisolated struct SyncEngineStateRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "syncEngineState"
    var id = 1
    var data: Data
}

nonisolated struct ConnectionPayload: Codable, Equatable {
    var kind: ProviderKind
    var name: String
    var host: String
    var createdAt: Date
}

/// A routine without this device's run history, with its days in order so the same routine always encodes the same.
nonisolated struct RoutinePayload: Codable, Equatable {
    var name: String
    var isEnabled: Bool
    var hour: Int
    var minute: Int
    var weekdays: [Int]
    var actions: [RoutineAction]
    var temperature: TemperatureTrigger?
    var motion: MotionTrigger?

    init(_ routine: Routine) {
        name = routine.name
        isEnabled = routine.isEnabled
        hour = routine.hour
        minute = routine.minute
        weekdays = routine.weekdays.sorted()
        actions = routine.actions
        temperature = routine.temperature
        motion = routine.motion
    }

    func routine(id: Routine.ID) -> Routine {
        Routine(id: id, name: name, isEnabled: isEnabled, hour: hour, minute: minute, weekdays: Set(weekdays), actions: actions, lastRunAt: nil, lastRunFailures: nil, temperature: temperature, motion: motion)
    }
}

nonisolated struct DeviceNamePayload: Codable, Equatable {
    var name: String
}

/// Compares the home's setup with what iCloud last held, and applies what arrives from iCloud.
/// The comparison is by content, so applying a change from iCloud never echoes it back.
nonisolated struct SyncStore: Sendable {
    let database: AppDatabase

    // MARK: Local → iCloud

    func changes() async throws -> SyncChanges {
        try await database.reader.read(Self.changes)
    }

    func observeChanges() -> any AsyncSequence<SyncChanges, any Error> {
        ValueObservation.tracking(Self.changes).removeDuplicates().values(in: database.reader)
    }

    /// The items to put in records, with the system fields of their last known iCloud version.
    func outgoing(_ recordNames: Set<String>) async throws -> [String: (item: SyncedItem, systemFields: Data?)] {
        try await database.reader.read { db in
            let rows = try SyncRecordRow.filter(keys: Array(recordNames)).fetchAll(db)
            let fields = Dictionary(rows.map { ($0.recordName, $0.systemFields) }) { first, _ in first }
            var outgoing: [String: (item: SyncedItem, systemFields: Data?)] = [:]
            for item in try Self.localItems(db) where recordNames.contains(item.recordName) {
                outgoing[item.recordName] = (item, fields[item.recordName] ?? nil)
            }
            return outgoing
        }
    }

    func didSave(recordName: String, payload: Data, systemFields: Data?) async throws {
        try await database.writer.write { db in
            try SyncRecordRow(recordName: recordName, payload: payload, systemFields: systemFields, isPendingApply: false).save(db)
        }
    }

    func didDelete(recordName: String) async throws {
        try await database.writer.write { db in _ = try SyncRecordRow.deleteOne(db, key: recordName) }
    }

    /// Keeps iCloud's newer system fields after a conflict, so the next save overwrites it (the latest edit wins).
    func setSystemFields(_ systemFields: Data?, recordName: String) async throws {
        try await database.writer.write { db in
            if var row = try SyncRecordRow.fetchOne(db, key: recordName) {
                row.systemFields = systemFields
                try row.update(db)
            } else if let systemFields {
                try SyncRecordRow(recordName: recordName, payload: Data(), systemFields: systemFields, isPendingApply: false).insert(db)
            }
        }
    }

    // MARK: iCloud → local

    /// Applies a record from iCloud. Returns the connection to refresh when one was added or changed.
    @discardableResult
    func applyRemote(recordName: String, payload: Data, systemFields: Data?) async throws -> Connection.ID? {
        guard let (type, id) = SyncedItem.parse(recordName) else { return nil }
        return try await database.writer.write { db in
            var isPendingApply = false
            var changedConnection: Connection.ID?
            switch type {
            case .connection:
                let incoming = try Self.decode(ConnectionPayload.self, payload)
                let connection = Connection(id: id, kind: incoming.kind, name: incoming.name, host: incoming.host, createdAt: incoming.createdAt)
                // The same device added on two of the person's devices before they synced: keep the older one everywhere.
                let twins = try ConnectionRecord
                    .filter(Column("kind") == incoming.kind.rawValue && Column("host") == incoming.host && Column("id") != id)
                    .fetchAll(db)
                    .map(\.connection)
                if !twins.contains(where: { Self.isKept($0, over: connection) }) {
                    for twin in twins { _ = try ConnectionRecord.deleteOne(db, key: twin.id) }
                    try ConnectionRecord(connection).save(db)
                    changedConnection = id
                }
            case .scene:
                try SceneRecord(Self.decode(CustomScene.self, payload)).save(db)
            case .routine:
                var routine = try Self.decode(RoutinePayload.self, payload).routine(id: id)
                // When it last ran is this device's own business.
                let existing = try RoutineRecord.fetchOne(db, key: id)
                routine.lastRunAt = existing?.lastRunAt
                routine.lastRunFailures = existing?.lastRunFailures
                try RoutineRecord(routine).save(db)
            case .deviceName:
                let name = try Self.decode(DeviceNamePayload.self, payload).name
                if var device = try DeviceRecord.fetchOne(db, key: id) {
                    device.customName = name
                    try device.update(db)
                } else {
                    isPendingApply = true
                }
            case .activityDay:
                var day = try Self.decode(ActivityDay.self, payload)
                if let local = try ActivityDayRecord.fetchOne(db, key: id)?.activityDay { day = day.merged(with: local) }
                try ActivityDayRecord(day).save(db)
            case .watchList:
                try WatchListRecord(Self.decode(WatchList.self, payload)).save(db)
            }
            try SyncRecordRow(recordName: recordName, payload: payload, systemFields: systemFields, isPendingApply: isPendingApply).save(db)
            return changedConnection
        }
    }

    func applyRemoteDeletion(recordName: String) async throws {
        guard let (type, id) = SyncedItem.parse(recordName) else { return }
        try await database.writer.write { db in
            switch type {
            case .connection: _ = try ConnectionRecord.deleteOne(db, key: id)
            case .scene: _ = try SceneRecord.deleteOne(db, key: id)
            case .routine: _ = try RoutineRecord.deleteOne(db, key: id)
            case .deviceName:
                if var device = try DeviceRecord.fetchOne(db, key: id) {
                    device.customName = nil
                    try device.update(db)
                }
            case .activityDay: _ = try ActivityDayRecord.deleteOne(db, key: id)
            case .watchList: _ = try WatchListRecord.deleteOne(db, key: id)
            }
            _ = try SyncRecordRow.deleteOne(db, key: recordName)
        }
    }

    /// Names devices that arrived from iCloud before this device first saw them. A name given here wins.
    func applyPendingNames() async throws {
        try await database.writer.write { db in
            for var row in try SyncRecordRow.filter(Column("isPendingApply") == true).fetchAll(db) {
                guard let (_, id) = SyncedItem.parse(row.recordName), var device = try DeviceRecord.fetchOne(db, key: id) else { continue }
                if device.customName == nil {
                    device.customName = try Self.decode(DeviceNamePayload.self, row.payload).name
                    try device.update(db)
                }
                row.isPendingApply = false
                try row.update(db)
            }
        }
    }

    // MARK: Engine state

    func engineState() async throws -> Data? {
        try await database.reader.read { db in try SyncEngineStateRow.fetchOne(db, key: 1)?.data }
    }

    func saveEngineState(_ data: Data) async throws {
        try await database.writer.write { db in try SyncEngineStateRow(data: data).save(db) }
    }

    /// Forgets what iCloud holds (another account, or its data was deleted). The home stays; it uploads again.
    func forgetCloud() async throws {
        try await database.writer.write { db in
            _ = try SyncRecordRow.deleteAll(db)
            _ = try SyncEngineStateRow.deleteAll(db)
        }
    }

    // MARK: Snapshot

    static func changes(_ db: Database) throws -> SyncChanges {
        let local = Dictionary(try localItems(db).map { ($0.recordName, $0.payload) }) { first, _ in first }
        let synced = try SyncRecordRow.fetchAll(db)
        let syncedPayloads = Dictionary(synced.map { ($0.recordName, $0.payload) }) { first, _ in first }
        let deviceIDs = Set(try String.fetchAll(db, sql: "SELECT id FROM device"))
        var changes = SyncChanges()
        changes.namesReady = Set(synced.filter { row in
            guard row.isPendingApply, let (_, id) = SyncedItem.parse(row.recordName) else { return false }
            return deviceIDs.contains(id)
        }.map(\.recordName))
        changes.saves = Set(local.filter { syncedPayloads[$0.key] != $0.value }.keys)
        changes.deletes = Set(synced.filter { row in
            guard local[row.recordName] == nil, let (type, id) = SyncedItem.parse(row.recordName) else { return false }
            // A name for a device this device hasn't seen yet isn't a deletion.
            if type == .deviceName { return deviceIDs.contains(id) && !row.isPendingApply }
            return true
        }.map(\.recordName))
        return changes
    }

    /// The home's setup as it should be in iCloud.
    static func localItems(_ db: Database) throws -> [SyncedItem] {
        var items: [SyncedItem] = []
        // Govee Bluetooth lights are found by an identifier that differs on every device, so each pairs its own.
        for record in try ConnectionRecord.filter(Column("kind") != ProviderKind.goveeBluetooth.rawValue).fetchAll(db) {
            let payload = ConnectionPayload(kind: record.kind, name: record.name, host: record.host, createdAt: record.createdAt)
            items.append(SyncedItem(type: .connection, id: record.id, payload: try encode(payload)))
        }
        for record in try SceneRecord.fetchAll(db) {
            items.append(SyncedItem(type: .scene, id: record.id, payload: try encode(record.scene)))
        }
        for record in try RoutineRecord.fetchAll(db) {
            items.append(SyncedItem(type: .routine, id: record.id, payload: try encode(RoutinePayload(record.routine))))
        }
        for record in try ActivityDayRecord.fetchAll(db) {
            items.append(SyncedItem(type: .activityDay, id: record.id, payload: try encode(record.activityDay)))
        }
        for record in try WatchListRecord.fetchAll(db) {
            items.append(SyncedItem(type: .watchList, id: record.cameraId, payload: try encode(record.watchList)))
        }
        let localOnly = Set(try String.fetchAll(db, sql: "SELECT id FROM connection WHERE kind = ?", arguments: [ProviderKind.goveeBluetooth.rawValue]))
        for record in try DeviceRecord.filter(Column("customName") != nil).fetchAll(db) {
            guard let name = record.customName, !localOnly.contains(record.connectionId) else { continue }
            items.append(SyncedItem(type: .deviceName, id: record.id, payload: try encode(DeviceNamePayload(name: name))))
        }
        return items
    }

    static func isKept(_ connection: Connection, over other: Connection) -> Bool {
        (connection.createdAt, connection.id) < (other.createdAt, other.id)
    }

    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        try JSONDecoder().decode(type, from: data)
    }
}
