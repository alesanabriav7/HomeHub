import Foundation
import GRDB

nonisolated struct SceneRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "scene"

    var id: String
    var name: String
    var symbol: String
    var tint: SceneTint
    var actions: [SceneAction]
    var createdAt: Date

    init(_ scene: CustomScene) {
        id = scene.id
        name = scene.name
        symbol = scene.symbol
        tint = scene.tint
        actions = scene.actions
        createdAt = scene.createdAt
    }

    var scene: CustomScene {
        CustomScene(id: id, name: name, symbol: symbol, tint: tint, actions: actions, createdAt: createdAt)
    }
}

nonisolated struct GRDBSceneRepository: SceneRepository {
    let database: AppDatabase

    func observeAll() -> any AsyncSequence<[CustomScene], any Error> {
        ValueObservation
            .tracking { db in try SceneRecord.order(Column("createdAt")).fetchAll(db).map(\.scene) }
            .values(in: database.reader)
    }

    func save(_ scene: CustomScene) async throws {
        try await database.writer.write { db in try SceneRecord(scene).save(db) }
    }

    func delete(id: CustomScene.ID) async throws {
        try await database.writer.write { db in _ = try SceneRecord.deleteOne(db, key: id) }
    }
}
