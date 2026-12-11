import Foundation
import GRDB

nonisolated struct DeviceRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "device"

    var id: String
    var connectionId: String
    var nativeId: String
    var name: String
    var kind: DeviceKind
    var capabilities: [Capability]
    var state: DeviceState
    /// Set by the user; `name` stays what the device reports.
    var customName: String?
    var info: DeviceInfo?

    init(_ device: Device) {
        info = device.info
        id = device.id
        connectionId = device.connectionID
        nativeId = device.nativeID
        name = device.name
        kind = device.kind
        capabilities = device.capabilities.sorted { $0.rawValue < $1.rawValue }
        state = device.state
    }

    var device: Device {
        var device = Device(
            connectionID: connectionId,
            nativeID: nativeId,
            name: customName ?? name,
            kind: kind,
            capabilities: Set(capabilities),
            state: state,
            info: info ?? DeviceInfo()
        )
        device.reportedName = customName == nil ? nil : name
        return device
    }
}

nonisolated struct GRDBDeviceRepository: DeviceRepository {
    let database: AppDatabase

    func observeAll() -> any AsyncSequence<[Device], any Error> {
        ValueObservation
            .tracking { db in
                try DeviceRecord.fetchAll(db).map(\.device)
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            .values(in: database.reader)
    }

    func all() async throws -> [Device] {
        try await database.reader.read { db in try DeviceRecord.fetchAll(db).map(\.device) }
    }

    func replaceDevices(_ devices: [Device], forConnection connectionID: Connection.ID) async throws {
        try await database.writer.write { db in
            let existing = try DeviceRecord.filter(Column("connectionId") == connectionID).fetchAll(db)
            let customNames = Dictionary(existing.compactMap { record in record.customName.map { (record.id, $0) } }) { first, _ in first }
            let knownInfo = Dictionary(existing.compactMap { record in record.info.map { (record.id, $0) } }) { first, _ in first }
            _ = try DeviceRecord.filter(Column("connectionId") == connectionID).deleteAll(db)
            for device in devices where device.connectionID == connectionID {
                var record = DeviceRecord(device)
                record.customName = customNames[record.id]
                if let known = knownInfo[record.id] {
                    record.info = DeviceInfo(
                        model: record.info?.model ?? known.model,
                        archetype: record.info?.archetype ?? known.archetype
                    )
                }
                try record.insert(db)
            }
        }
    }

    func markUnreachable(connectionID: Connection.ID) async throws {
        try await database.writer.write { db in
            for var record in try DeviceRecord.filter(Column("connectionId") == connectionID).fetchAll(db) {
                record.state.isReachable = false
                try record.update(db)
            }
        }
    }

    func rename(deviceID: Device.ID, to name: String?) async throws {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        try await database.writer.write { db in
            guard var record = try DeviceRecord.fetchOne(db, key: deviceID) else { return }
            record.customName = (trimmed?.isEmpty ?? true) ? nil : trimmed
            try record.update(db)
        }
    }

    func updateState(_ state: DeviceState, deviceID: Device.ID) async throws {
        try await database.writer.write { db in
            guard var record = try DeviceRecord.fetchOne(db, key: deviceID) else { return }
            record.state = state
            try record.update(db)
        }
    }
}
