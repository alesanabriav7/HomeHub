import Foundation
import GRDB

nonisolated struct ConnectionRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "connection"

    var id: String
    var kind: ProviderKind
    var name: String
    var host: String
    var createdAt: Date

    init(_ connection: Connection) {
        id = connection.id
        kind = connection.kind
        name = connection.name
        host = connection.host
        createdAt = connection.createdAt
    }

    var connection: Connection {
        Connection(id: id, kind: kind, name: name, host: host, createdAt: createdAt)
    }
}

nonisolated struct GRDBConnectionRepository: ConnectionRepository {
    let database: AppDatabase

    func observeAll() -> any AsyncSequence<[Connection], any Error> {
        ValueObservation
            .tracking { db in try Self.fetchAll(db) }
            .values(in: database.reader)
    }

    func all() async throws -> [Connection] {
        try await database.reader.read { db in try Self.fetchAll(db) }
    }

    func connection(id: Connection.ID) async throws -> Connection? {
        try await database.reader.read { db in try ConnectionRecord.fetchOne(db, key: id)?.connection }
    }

    func save(_ connection: Connection) async throws {
        try await database.writer.write { db in try ConnectionRecord(connection).save(db) }
    }

    func delete(id: Connection.ID) async throws {
        _ = try await database.writer.write { db in try ConnectionRecord.deleteOne(db, key: id) }
    }

    private static func fetchAll(_ db: Database) throws -> [Connection] {
        try ConnectionRecord.order(Column("name")).fetchAll(db).map(\.connection)
    }
}
