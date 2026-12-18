import Foundation
import GRDB

/// Owns the connection and the schema. Inject it; never reach for a global.
nonisolated struct AppDatabase: Sendable {
    let writer: any DatabaseWriter
    var reader: any DatabaseReader { writer }

    init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    static func onDisk(fileName: String = "homehub.sqlite") throws -> AppDatabase {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return try onDisk(at: directory.appending(path: fileName))
    }

    /// `path(percentEncoded: false)`: "Application Support" must stay a space, not "%20".
    static func onDisk(at url: URL) throws -> AppDatabase {
        try AppDatabase(DatabasePool(path: url.path(percentEncoded: false)))
    }

    static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue())
    }

    /// Append-only: never edit, rename, or reorder a shipped migration.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_createConnectionAndDevice") { db in
            try db.create(table: "connection") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("name", .text).notNull()
                t.column("host", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "device") { t in
                t.primaryKey("id", .text)
                t.column("connectionId", .text).notNull().indexed()
                    .references("connection", onDelete: .cascade)
                t.column("nativeId", .text).notNull()
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("capabilities", .jsonText).notNull()
                t.column("state", .jsonText).notNull()
            }
        }
        migrator.registerMigration("v2_createRoutine") { db in
            try db.create(table: "routine") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("isEnabled", .boolean).notNull()
                t.column("hour", .integer).notNull()
                t.column("minute", .integer).notNull()
                t.column("weekdays", .jsonText).notNull()
                t.column("actions", .jsonText).notNull()
                t.column("lastRunAt", .datetime)
                t.column("lastRunFailures", .integer)
            }
        }
        migrator.registerMigration("v3_createScene") { db in
            try db.create(table: "scene") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("symbol", .text).notNull()
                t.column("tint", .text).notNull()
                t.column("actions", .jsonText).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v4_addDeviceCustomName") { db in
            try db.alter(table: "device") { t in t.add(column: "customName", .text) }
        }
        migrator.registerMigration("v5_addDeviceInfo") { db in
            try db.alter(table: "device") { t in t.add(column: "info", .jsonText) }
        }
        migrator.registerMigration("v6_addRoutineTemperature") { db in
            try db.alter(table: "routine") { t in t.add(column: "temperature", .jsonText) }
        }
        migrator.registerMigration("v7_createCloudSync") { db in
            // What iCloud holds, as last sent or received, so local edits can be told apart from synced ones.
            try db.create(table: "syncRecord") { t in
                t.primaryKey("recordName", .text)
                t.column("payload", .blob).notNull()
                t.column("systemFields", .blob)
                t.column("isPendingApply", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "syncEngineState") { t in
                t.primaryKey("id", .integer)
                t.column("data", .blob).notNull()
            }
        }
        migrator.registerMigration("v8_addRoutineMotion") { db in
            try db.alter(table: "routine") { t in t.add(column: "motion", .jsonText) }
        }
        return migrator
    }
}
