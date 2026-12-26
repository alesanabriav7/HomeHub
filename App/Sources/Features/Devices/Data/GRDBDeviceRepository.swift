import Foundation
import GRDB

nonisolated struct DeviceRecord: Codable, Equatable, FetchableRecord, PersistableRecord {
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
            .removeDuplicates()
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
            // Govee over Bluetooth can't read its color back: keep the last one set instead of blanking it on every refresh.
            let knownColors = Dictionary(existing.compactMap { record in record.state.color.map { (record.id, $0) } }) { first, _ in first }
            let records = devices.filter { $0.connectionID == connectionID }.map { device in
                var record = DeviceRecord(device)
                record.customName = customNames[record.id]
                if record.state.color == nil, device.capabilities.contains(.color) {
                    record.state.color = knownColors[record.id]
                }
                if let known = knownInfo[record.id] {
                    record.info = DeviceInfo(
                        model: record.info?.model ?? known.model,
                        archetype: record.info?.archetype ?? known.archetype,
                        colorTemperatureRange: record.info?.colorTemperatureRange ?? known.colorTemperatureRange
                    )
                }
                return record
            }
            // Most reads find nothing new. Not writing then spares the disk and every observer of this table.
            guard records.sorted(by: { $0.id < $1.id }) != existing.sorted(by: { $0.id < $1.id }) else { return }
            _ = try DeviceRecord.filter(Column("connectionId") == connectionID).deleteAll(db)
            for record in records { try record.insert(db) }
        }
    }

    func markUnreachable(connectionID: Connection.ID, issue: DeviceIssue) async throws {
        try await database.writer.write { db in
            for var record in try DeviceRecord.filter(Column("connectionId") == connectionID).fetchAll(db) {
                guard record.state.isReachable || record.state.issue != issue else { continue }
                record.state.isReachable = false
                record.state.issue = issue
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
            guard var record = try DeviceRecord.fetchOne(db, key: deviceID), record.state != state else { return }
            record.state = state
            try record.update(db)
        }
    }
}
