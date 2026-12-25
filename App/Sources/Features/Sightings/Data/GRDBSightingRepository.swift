import Foundation
import GRDB

nonisolated struct ActivityDayRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "activityDay"

    var id: String
    var cameraId: String
    var label: String
    var day: String
    var hourCounts: [Int]
    var lastSeenAt: Date

    init(_ day: ActivityDay) {
        id = day.id
        cameraId = day.cameraID
        label = day.label
        self.day = day.day
        hourCounts = day.hourCounts
        lastSeenAt = day.lastSeenAt
    }

    var activityDay: ActivityDay {
        ActivityDay(cameraID: cameraId, label: label, day: day, hourCounts: hourCounts, lastSeenAt: lastSeenAt)
    }
}

nonisolated struct WatchListRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "watchList"

    var cameraId: String
    var labels: [WatchedLabel]

    init(_ list: WatchList) {
        cameraId = list.cameraID
        labels = list.labels
    }

    var watchList: WatchList { WatchList(cameraID: cameraId, labels: labels) }
}

/// Proof of one visit. Stays on the device that saw it: pictures are too big to sync.
nonisolated struct SightingEvidenceRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "sightingEvidence"
    /// Everything but the picture, for lists.
    static let summaryColumns = ["id", "cameraId", "label", "at", "confidence", "frames", "looked", "boxX", "boxY", "boxWidth", "boxHeight"].map { Column($0) }

    var id: String
    var cameraId: String
    var label: String
    var at: Date
    var confidence: Double
    var frames: Int
    var looked: Int
    var boxX: Double?
    var boxY: Double?
    var boxWidth: Double?
    var boxHeight: Double?
    var snapshot: Data?

    init(_ evidence: SightingEvidence, snapshot: Data?) {
        id = evidence.id
        cameraId = evidence.cameraID
        label = evidence.label
        at = evidence.at
        confidence = evidence.confidence
        frames = evidence.frames
        looked = evidence.looked
        boxX = evidence.box.map { Double($0.minX) }
        boxY = evidence.box.map { Double($0.minY) }
        boxWidth = evidence.box.map { Double($0.width) }
        boxHeight = evidence.box.map { Double($0.height) }
        self.snapshot = snapshot
    }

    static func evidence(_ row: Row) -> SightingEvidence {
        let box: CGRect? = if let x: Double = row["boxX"], let y: Double = row["boxY"], let width: Double = row["boxWidth"], let height: Double = row["boxHeight"] {
            CGRect(x: x, y: y, width: width, height: height)
        } else {
            nil
        }
        return SightingEvidence(id: row["id"], cameraID: row["cameraId"], label: row["label"], at: row["at"], confidence: row["confidence"], frames: row["frames"], looked: row["looked"], box: box)
    }
}

nonisolated struct GRDBSightingRepository: SightingRepository {
    let database: AppDatabase
    var calendar: Calendar = .autoupdatingCurrent
    /// Pictures kept per camera, newest first; older ones go even before `pruneEvidence`.
    var evidencePerCamera = 300

    func record(_ sighting: Sighting, evidence: SightingEvidence?, snapshot: Data?) async throws {
        try await database.writer.write { [calendar, evidencePerCamera] db in
            let key = ActivityDay.key(cameraID: sighting.cameraID, label: sighting.label, day: ActivityDay.dayKey(for: sighting.at, calendar: calendar))
            var day = try ActivityDayRecord.fetchOne(db, key: key)?.activityDay ?? .empty(for: sighting, calendar: calendar)
            day.record(sighting, calendar: calendar)
            try ActivityDayRecord(day).save(db)
            guard let evidence else { return }
            try SightingEvidenceRecord(evidence, snapshot: snapshot).insert(db)
            try db.execute(
                sql: """
                DELETE FROM sightingEvidence WHERE cameraId = ? AND id NOT IN
                    (SELECT id FROM sightingEvidence WHERE cameraId = ? ORDER BY at DESC LIMIT ?)
                """,
                arguments: [evidence.cameraID, evidence.cameraID, evidencePerCamera]
            )
        }
    }

    func improve(_ evidence: SightingEvidence, snapshot: Data?) async throws {
        try await database.writer.write { db in
            let record = SightingEvidenceRecord(evidence, snapshot: snapshot)
            if try record.exists(db) { try record.update(db) }
        }
    }

    func observeEvidence(cameraID: Device.ID, limit: Int) -> any AsyncSequence<[SightingEvidence], any Error> {
        ValueObservation.tracking { db in
            try Row.fetchAll(
                db,
                SightingEvidenceRecord.select(SightingEvidenceRecord.summaryColumns)
                    .filter(Column("cameraId") == cameraID)
                    .order(Column("at").desc)
                    .limit(limit)
            ).map(SightingEvidenceRecord.evidence)
        }
        .values(in: database.reader)
    }

    func snapshot(evidenceID: SightingEvidence.ID) async throws -> Data? {
        try await database.reader.read { db in
            try Data.fetchOne(db, sql: "SELECT snapshot FROM sightingEvidence WHERE id = ?", arguments: [evidenceID])
        }
    }

    func dismiss(_ evidence: SightingEvidence) async throws {
        try await database.writer.write { [calendar] db in
            guard try SightingEvidenceRecord.deleteOne(db, key: evidence.id) else { return }
            let key = ActivityDay.key(cameraID: evidence.cameraID, label: evidence.label, day: ActivityDay.dayKey(for: evidence.at, calendar: calendar))
            guard var day = try ActivityDayRecord.fetchOne(db, key: key)?.activityDay else { return }
            let hour = calendar.component(.hour, from: evidence.at)
            day.hourCounts[hour] = max(0, day.hourCounts[hour] - 1)
            try ActivityDayRecord(day).save(db)
        }
    }

    func pruneEvidence(before date: Date) async throws {
        try await database.writer.write { db in _ = try SightingEvidenceRecord.filter(Column("at") < date).deleteAll(db) }
    }

    func days(cameraID: Device.ID) async throws -> [ActivityDay] {
        try await database.reader.read { db in try Self.days(db, cameraID: cameraID) }
    }

    func observeDays(cameraID: Device.ID) -> any AsyncSequence<[ActivityDay], any Error> {
        ValueObservation.tracking { db in try Self.days(db, cameraID: cameraID) }.values(in: database.reader)
    }

    func observeAllDays() -> any AsyncSequence<[ActivityDay], any Error> {
        ValueObservation.tracking { db in try ActivityDayRecord.fetchAll(db).map(\.activityDay) }.values(in: database.reader)
    }

    func watchList(cameraID: Device.ID) async throws -> WatchList {
        try await database.reader.read { db in try Self.watchList(db, cameraID: cameraID) }
    }

    func observeWatchList(cameraID: Device.ID) -> any AsyncSequence<WatchList, any Error> {
        ValueObservation.tracking { db in try Self.watchList(db, cameraID: cameraID) }.values(in: database.reader)
    }

    func allWatchLists() async throws -> [WatchList] {
        try await database.reader.read { db in try WatchListRecord.fetchAll(db).map(\.watchList) }
    }

    func save(_ list: WatchList) async throws {
        try await database.writer.write { db in try WatchListRecord(list).save(db) }
    }

    func prune(before day: String) async throws {
        try await database.writer.write { db in _ = try ActivityDayRecord.filter(Column("day") < day).deleteAll(db) }
    }

    private static func days(_ db: Database, cameraID: Device.ID) throws -> [ActivityDay] {
        try ActivityDayRecord.filter(Column("cameraId") == cameraID).order(Column("day")).fetchAll(db).map(\.activityDay)
    }

    private static func watchList(_ db: Database, cameraID: Device.ID) throws -> WatchList {
        try WatchListRecord.fetchOne(db, key: cameraID)?.watchList ?? .standard(for: cameraID)
    }
}
