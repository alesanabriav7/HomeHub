import Foundation

/// Something a camera saw, named by Vision's identifier: "dog", "cat", "person", or any label from its catalog.
nonisolated struct Sighting: Equatable, Sendable {
    let cameraID: Device.ID
    let label: String
    let at: Date
}

/// What one frame showed. `box` is normalized with a top-left origin; labels from whole-image classification have none.
nonisolated struct Detection: Equatable, Sendable {
    let label: String
    let confidence: Double
    let box: CGRect?
}

/// A label that held up across several frames of one motion event, with its clearest frame as proof.
nonisolated struct ConfirmedSighting: Equatable, Sendable {
    /// Which visit it belongs to: two cats at once are two.
    let visit: UUID
    let label: String
    /// Frames it appeared in, out of `looked` frames analyzed, when it was confirmed.
    let frames: Int
    let looked: Int
    let confidence: Double
    let box: CGRect?
    /// A JPEG of the clearest frame.
    let snapshot: Data?
}

/// The proof behind one counted visit: what was seen, how sure Vision was, and in how many frames.
/// Its picture stays on the Mac that saw it and is loaded separately (`SightingRepository.snapshot`).
nonisolated struct SightingEvidence: Identifiable, Hashable, Sendable {
    let id: String
    let cameraID: Device.ID
    let label: String
    let at: Date
    let confidence: Double
    let frames: Int
    let looked: Int
    let box: CGRect?
}

/// One camera, one label, one day: how many times it was seen in each hour. Small, so it syncs instead of photos.
nonisolated struct ActivityDay: Codable, Hashable, Sendable, Identifiable {
    let cameraID: Device.ID
    let label: String
    /// The local calendar day, `yyyy-MM-dd`.
    let day: String
    var hourCounts: [Int]
    var lastSeenAt: Date

    var id: String { Self.key(cameraID: cameraID, label: label, day: day) }
    var total: Int { hourCounts.reduce(0, +) }

    static func key(cameraID: Device.ID, label: String, day: String) -> String { "\(cameraID)|\(label)|\(day)" }

    static func dayKey(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func empty(for sighting: Sighting, calendar: Calendar) -> ActivityDay {
        ActivityDay(cameraID: sighting.cameraID, label: sighting.label, day: dayKey(for: sighting.at, calendar: calendar), hourCounts: Array(repeating: 0, count: 24), lastSeenAt: sighting.at)
    }

    mutating func record(_ sighting: Sighting, calendar: Calendar) {
        hourCounts[calendar.component(.hour, from: sighting.at)] += 1
        lastSeenAt = max(lastSeenAt, sighting.at)
    }

    /// Two devices' copies of the same day: each hour keeps the higher count.
    func merged(with other: ActivityDay) -> ActivityDay {
        var result = self
        result.hourCounts = zip(hourCounts, other.hourCounts).map(max)
        result.lastSeenAt = max(lastSeenAt, other.lastSeenAt)
        return result
    }
}

/// What a camera watches for, and which of those deserve a notification.
nonisolated struct WatchList: Codable, Hashable, Sendable {
    let cameraID: Device.ID
    var labels: [WatchedLabel]

    /// Until someone edits it, every camera looks for pets and people, so patterns build up with no setup.
    static func standard(for cameraID: Device.ID) -> WatchList {
        WatchList(cameraID: cameraID, labels: SightingLabel.standard.map { WatchedLabel(label: $0, notifies: false) })
    }
}

nonisolated struct WatchedLabel: Codable, Hashable, Sendable, Identifiable {
    var label: String
    var notifies: Bool
    var id: String { label }
}

nonisolated enum SightingLabel {
    static let dog = "dog"
    static let cat = "cat"
    static let person = "person"
    static let standard = [dog, cat, person]
    static let pets: Set<String> = [dog, cat]
    /// Labels Vision finds with a box, so they can be drawn on live video.
    static let located: Set<String> = [dog, cat, person]

    static func displayName(_ label: String) -> String {
        switch label {
        case dog: String(localized: "Dog")
        case cat: String(localized: "Cat")
        case person: String(localized: "Person")
        default: label.replacing("_", with: " ").capitalized
        }
    }

    static func symbol(_ label: String) -> String {
        switch label {
        case dog: "dog.fill"
        case cat: "cat.fill"
        case person: "figure.walk"
        case "bird": "bird.fill"
        case "car", "vehicle": "car.fill"
        case "bicycle": "bicycle"
        case "package", "box", "carton": "shippingbox.fill"
        default: "eye.fill"
        }
    }
}

/// When a label tends to show up, from its recent days: the "patterns" people look for.
nonisolated struct ActivityPattern: Equatable, Sendable {
    let label: String
    /// Sightings per hour of the day over the span.
    let hourly: [Int]
    let today: Int
    let lastSeen: Date?
    /// The two-hour window with the most sightings, once there are enough to call it a habit.
    let peakStartHour: Int?

    var total: Int { hourly.reduce(0, +) }

    init(label: String, days: [ActivityDay], now: Date, calendar: Calendar, spanDays: Int = 7) {
        self.label = label
        let todayKey = ActivityDay.dayKey(for: now, calendar: calendar)
        let earliest = calendar.date(byAdding: .day, value: -(spanDays - 1), to: calendar.startOfDay(for: now)) ?? now
        let earliestKey = ActivityDay.dayKey(for: earliest, calendar: calendar)
        let recent = days.filter { $0.label == label && $0.day >= earliestKey && $0.day <= todayKey }
        var hourly = Array(repeating: 0, count: 24)
        for day in recent {
            for (hour, count) in day.hourCounts.enumerated() where hour < 24 { hourly[hour] += count }
        }
        self.hourly = hourly
        today = recent.filter { $0.day == todayKey }.reduce(0) { $0 + $1.total }
        lastSeen = days.filter { $0.label == label }.map(\.lastSeenAt).max()
        let windows = (0..<24).map { (hour: $0, count: hourly[$0] + hourly[($0 + 1) % 24]) }
        let best = windows.max { ($0.count, -$0.hour) < ($1.count, -$1.hour) }
        peakStartHour = (best?.count ?? 0) >= 3 ? best?.hour : nil
    }
}

nonisolated protocol SightingRepository: Sendable {
    /// Counts the visit and, with `evidence`, keeps its proof and picture.
    func record(_ sighting: Sighting, evidence: SightingEvidence?, snapshot: Data?) async throws
    /// Replaces a visit's proof and picture with a better one; nothing if it was dismissed meanwhile.
    func improve(_ evidence: SightingEvidence, snapshot: Data?) async throws
    func days(cameraID: Device.ID) async throws -> [ActivityDay]
    func observeDays(cameraID: Device.ID) -> any AsyncSequence<[ActivityDay], any Error>
    func observeAllDays() -> any AsyncSequence<[ActivityDay], any Error>
    func watchList(cameraID: Device.ID) async throws -> WatchList
    func observeWatchList(cameraID: Device.ID) -> any AsyncSequence<WatchList, any Error>
    func allWatchLists() async throws -> [WatchList]
    func save(_ list: WatchList) async throws
    /// Forgets days before `day` (`yyyy-MM-dd`).
    func prune(before day: String) async throws
    /// The newest proof first, without pictures.
    func observeEvidence(cameraID: Device.ID, limit: Int) -> any AsyncSequence<[SightingEvidence], any Error>
    func snapshot(evidenceID: SightingEvidence.ID) async throws -> Data?
    /// "Not a dog": forgets the proof and takes the visit back out of its day.
    func dismiss(_ evidence: SightingEvidence) async throws
    func pruneEvidence(before date: Date) async throws
}

extension SightingRepository {
    func record(_ sighting: Sighting) async throws {
        try await record(sighting, evidence: nil, snapshot: nil)
    }
}

nonisolated enum SightingEvent: Sendable {
    case arrived(ConfirmedSighting)
    /// The visit under way, with a better picture.
    case improved(ConfirmedSighting)
}

/// Watches a camera until cancelled, and reports each visit the moment it holds up. `labels` is asked again while
/// watching, so changes to the watch list apply without starting over.
nonisolated protocol SightingDetecting: Sendable {
    func watch(
        _ camera: Device,
        labels: @escaping @Sendable () async -> Set<String>,
        report: @escaping @Sendable (SightingEvent) async -> Void
    ) async
}

/// What the camera page and the routine editor need: the activity, Vision's catalog and notification permission.
nonisolated struct SightingServices: Sendable {
    let repository: any SightingRepository
    let catalog: @Sendable () async -> [String]
    let requestNotifications: @Sendable () async -> Void
}

/// On the Mac hub: watches the cameras all the time and counts the visits of what it recognizes.
actor CameraIntelligence {
    private let detector: any SightingDetecting
    private let sightings: any SightingRepository
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let keepDays: Int
    private let keepEvidenceDays: Int
    /// The proof of the visits that may still be under way, to give them a better picture.
    private var recent: [UUID: SightingEvidence] = [:]

    init(
        detector: any SightingDetecting,
        sightings: any SightingRepository,
        calendar: Calendar = .autoupdatingCurrent,
        keepDays: Int = 60,
        keepEvidenceDays: Int = 14,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.detector = detector
        self.sightings = sightings
        self.calendar = calendar
        self.keepDays = keepDays
        self.keepEvidenceDays = keepEvidenceDays
        self.now = now
    }

    /// Watches until cancelled. `also` adds labels routines wait for, even if not on the watch list. `seen` hears each
    /// visit the moment it's counted.
    func watch(_ camera: Device, also extra: @escaping @Sendable () async -> Set<String> = { [] }, seen: @escaping @Sendable (String) async -> Void = { _ in }) async {
        await detector.watch(camera, labels: { [sightings] in
            let watched = (try? await sightings.watchList(cameraID: camera.id)) ?? .standard(for: camera.id)
            return await Set(watched.labels.map(\.label)).union(extra())
        }, report: { event in
            switch event {
            case .arrived(let sighting):
                if await self.count(sighting, on: camera) { await seen(sighting.label) }
            case .improved(let sighting):
                await self.improve(sighting, on: camera)
            }
        })
    }

    private func count(_ sighting: ConfirmedSighting, on camera: Device) async -> Bool {
        let evidence = evidence(sighting, on: camera, id: UUID().uuidString, at: now())
        do {
            try await sightings.record(Sighting(cameraID: camera.id, label: sighting.label, at: evidence.at), evidence: evidence, snapshot: sighting.snapshot)
        } catch {
            Log.camera.error("Couldn't save a sighting: \(String(describing: error), privacy: .public)")
            return false
        }
        recent[sighting.visit] = evidence
        // Notice level stays in the system log, so every visit can be checked later with `log show`.
        Log.camera.notice("'\(camera.name, privacy: .public)' saw \(sighting.label, privacy: .public): \(sighting.frames)/\(sighting.looked) frames, \(Int(sighting.confidence * 100))% sure, picture \(sighting.snapshot?.count ?? 0) bytes")
        return true
    }

    private func improve(_ sighting: ConfirmedSighting, on camera: Device) async {
        guard let first = recent[sighting.visit] else { return }
        do {
            try await sightings.improve(evidence(sighting, on: camera, id: first.id, at: first.at), snapshot: sighting.snapshot)
        } catch {
            Log.camera.error("Couldn't save a better picture: \(String(describing: error), privacy: .public)")
        }
    }

    private func evidence(_ sighting: ConfirmedSighting, on camera: Device, id: String, at date: Date) -> SightingEvidence {
        SightingEvidence(
            id: id, cameraID: camera.id, label: sighting.label, at: date,
            confidence: sighting.confidence, frames: sighting.frames, looked: sighting.looked, box: sighting.box
        )
    }

    func prune() async {
        guard let cutoff = calendar.date(byAdding: .day, value: -keepDays, to: now()) else { return }
        recent = recent.filter { now().timeIntervalSince($0.value.at) < 86_400 }
        try? await sightings.prune(before: ActivityDay.dayKey(for: cutoff, calendar: calendar))
        if let evidenceCutoff = calendar.date(byAdding: .day, value: -keepEvidenceDays, to: now()) {
            try? await sightings.pruneEvidence(before: evidenceCutoff)
        }
    }
}
