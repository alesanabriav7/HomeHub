import Foundation
import GRDB

nonisolated struct RoutineRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "routine"

    var id: String
    var name: String
    var isEnabled: Bool
    var hour: Int
    var minute: Int
    var weekdays: [Int]
    var actions: [RoutineAction]
    var lastRunAt: Date?
    var lastRunFailures: Int?
    var temperature: TemperatureTrigger?
    var motion: MotionTrigger?

    init(_ routine: Routine) {
        id = routine.id
        name = routine.name
        isEnabled = routine.isEnabled
        hour = routine.hour
        minute = routine.minute
        weekdays = routine.weekdays.sorted()
        actions = routine.actions
        lastRunAt = routine.lastRunAt
        lastRunFailures = routine.lastRunFailures
        temperature = routine.temperature
        motion = routine.motion
    }

    var routine: Routine {
        Routine(id: id, name: name, isEnabled: isEnabled, hour: hour, minute: minute, weekdays: Set(weekdays), actions: actions, lastRunAt: lastRunAt, lastRunFailures: lastRunFailures, temperature: temperature, motion: motion)
    }
}

nonisolated struct GRDBRoutineRepository: RoutineRepository {
    let database: AppDatabase

    private static let ordered = RoutineRecord.order(Column("hour"), Column("minute"), Column("name"))

    func observeAll() -> any AsyncSequence<[Routine], any Error> {
        ValueObservation
            .tracking { db in try Self.ordered.fetchAll(db).map(\.routine) }
            .values(in: database.reader)
    }

    func all() async throws -> [Routine] {
        try await database.reader.read { db in try Self.ordered.fetchAll(db).map(\.routine) }
    }

    func save(_ routine: Routine) async throws {
        try await database.writer.write { db in try RoutineRecord(routine).save(db) }
    }

    func delete(id: Routine.ID) async throws {
        try await database.writer.write { db in _ = try RoutineRecord.deleteOne(db, key: id) }
    }

    func markRan(id: Routine.ID, at date: Date, failures: Int) async throws {
        try await database.writer.write { db in
            guard var record = try RoutineRecord.fetchOne(db, key: id) else { return }
            record.lastRunAt = date
            record.lastRunFailures = failures
            try record.update(db)
        }
    }
}
