import CoreGraphics
import Foundation

/// Follows what Vision finds from frame to frame and turns it into visits: one for each pet or person that arrives,
/// however long it stays, and a better picture when there is one. Two cats are told apart by being seen at once, in two
/// places; one that's lost for a moment and found elsewhere is still the same visit.
///
/// Evidence adds up instead of every frame having to be sure: a cat crossing the room is seen clearly for a moment and
/// half hidden the rest. What keeps mistakes out is that the same thing has to be found again in the same place, that
/// something moved there, and that "dog" clearly beats "cat" (Vision mixes them up in odd frames).
nonisolated struct VisitTracker<Frame> {
    typealias Instant = ContinuousClock.Instant

    struct Visit {
        /// The same for a visit's arrival and its better pictures.
        let id: UUID
        let detection: Detection
        let label: String
        /// Frames it was found in, out of those looked at since it was first noticed.
        let frames: Int
        let looked: Int
        let frame: Frame
    }

    enum Event {
        case arrived(Visit)
        /// The same visit, clearer or closer than its last picture.
        case improved(Visit)
        /// A pet that was noticed but never held up, for the log.
        case missed(label: String, confidence: Double, frames: Int, looked: Int)
    }

    /// Out of sight this long ends the visit; the next time is a new one.
    var revisit: Duration = .seconds(120)
    /// How long something can go unnoticed and still be followed. Longer than the pause between looks at a still room.
    var memory: Duration = .seconds(30)

    private struct Track {
        let id = UUID()
        var box: CGRect?
        let firstBox: CGRect?
        /// First noticed where something was moving. A pet asleep since before, or a cushion Vision takes for one, isn't
        /// a visit until it moves from its place.
        let arrived: Bool
        var votes: [String: Double] = [:]
        var frames = 0
        var looked = 0
        var strongest = 0.0
        var lastSeen: Instant
        var best: (detection: Detection, frame: Frame, score: Double)?
        /// Set once it's confirmed.
        var label: String?
        var visit: UUID?
        /// In how many frames each other track was seen at the same time as this one, somewhere else.
        var together: [UUID: Int] = [:]
    }

    private struct OpenVisit {
        let id = UUID()
        let label: String
        var lastSeen: Instant
        var score: Double
    }

    /// Frames in which two of a kind have to be seen at once to count as two: Vision sometimes draws one animal twice.
    private static var framesTogether: Int { 2 }

    private var tracks: [Track] = []
    private var visits: [OpenVisit] = []

    /// Something is being followed, so it's worth looking more often even if the picture is still.
    var isFollowing: Bool { !tracks.isEmpty }
    /// Where the pets being followed were last found, the latest first.
    var pets: [CGRect] { places(of: Self.pet) }
    var people: [CGRect] { places(of: SightingLabel.person) }

    private func places(of family: String) -> [CGRect] {
        tracks.filter { Self.family($0.best?.detection.label) == family }.sorted { $0.lastSeen > $1.lastSeen }.compactMap(\.box)
    }

    /// Adds one analyzed frame. `moved` are the areas that changed since the previous one.
    mutating func add(_ detections: [Detection], moved: [CGRect], in frame: Frame, at now: Instant) -> [Event] {
        var events: [Event] = []
        for index in tracks.indices { tracks[index].looked += 1 }
        visits.removeAll { now - $0.lastSeen >= revisit }
        var seen: [Int] = []
        for (detection, match) in zip(detections, matches(for: detections)) {
            let index = match ?? tracks.count
            if match == nil {
                let arrived = detection.box.map { box in moved.contains { $0.intersects(box) } } ?? true
                tracks.append(Track(box: detection.box, firstBox: detection.box, arrived: arrived, looked: 1, lastSeen: now))
            }
            follow(detection, on: index, in: frame, at: now)
            seen.append(index)
        }
        for index in seen {
            for other in seen where other != index && Self.areApart(tracks[index].box, tracks[other].box) {
                tracks[index].together[tracks[other].id, default: 0] += 1
            }
        }
        // Whoever already has a visit goes first, so a newcomer doesn't take it.
        for (index, detection) in zip(seen, detections).sorted(by: { tracks[$0.0].visit != nil && tracks[$1.0].visit == nil }) {
            if let event = visit(for: index, seeing: detection, among: seen, in: frame, at: now) { events.append(event) }
        }
        for track in tracks where now - track.lastSeen > memory && track.label == nil && track.arrived {
            guard let label = track.votes.max(by: { $0.value < $1.value })?.key, SightingLabel.pets.contains(label) else { continue }
            events.append(.missed(label: label, confidence: track.strongest, frames: track.frames, looked: track.looked))
        }
        tracks.removeAll { now - $0.lastSeen > memory }
        return events
    }

    /// The track each detection continues, nearest pairs first, so two cats side by side don't swap places.
    private func matches(for detections: [Detection]) -> [Int?] {
        var pairs: [(detection: Int, track: Int, distance: Double)] = []
        for (number, detection) in detections.enumerated() {
            for (index, track) in tracks.enumerated() where Self.family(track.best?.detection.label) == Self.family(detection.label) {
                guard let box = detection.box, let last = track.box else {
                    if detection.box == nil, track.box == nil { pairs.append((number, index, 0)) }
                    continue
                }
                let distance = hypot(box.midX - last.midX, box.midY - last.midY)
                guard box.intersects(last) || distance < 0.25 else { continue }
                // A dog next to a cat is more likely the dog that was there than the cat.
                pairs.append((number, index, distance + (Self.leadingLabel(of: track) == detection.label ? 0 : 0.1)))
            }
        }
        var result = [Int?](repeating: nil, count: detections.count)
        var taken = Set<Int>()
        for pair in pairs.sorted(by: { $0.distance < $1.distance }) where result[pair.detection] == nil && !taken.contains(pair.track) {
            result[pair.detection] = pair.track
            taken.insert(pair.track)
        }
        return result
    }

    private mutating func follow(_ detection: Detection, on index: Int, in frame: Frame, at now: Instant) {
        // Old votes fade, so what counts is being found several times within seconds.
        let fade = pow(0.5, (now - tracks[index].lastSeen) / .seconds(5))
        tracks[index].votes = tracks[index].votes.mapValues { $0 * fade }
        tracks[index].votes[detection.label, default: 0] += detection.confidence
        tracks[index].frames += 1
        tracks[index].strongest = max(tracks[index].strongest, detection.confidence)
        tracks[index].lastSeen = now
        tracks[index].box = detection.box
        let score = Self.score(detection)
        if score > tracks[index].best?.score ?? -1 { tracks[index].best = (detection, frame, score) }
    }

    private mutating func visit(for index: Int, seeing detection: Detection, among seen: [Int], in frame: Frame, at now: Instant) -> Event? {
        if let label = confirmedLabel(of: tracks[index]), label != tracks[index].label {
            tracks[index].label = label
            tracks[index].visit = nil
        }
        let track = tracks[index]
        guard let label = track.label, let best = track.best else { return nil }
        guard let current = visits.firstIndex(where: { $0.id == track.visit }) ?? unattendedVisit(of: label, for: track, among: seen) else {
            // Someone like it is in the picture and has a visit: wait to be sure they're two.
            let twins = seen.map { tracks[$0] }.filter { $0.id != track.id && $0.label == label && $0.visit != nil }
            guard twins.allSatisfy({ track.together[$0.id, default: 0] >= Self.framesTogether }) else { return nil }
            let new = OpenVisit(label: label, lastSeen: now, score: best.score)
            visits.append(new)
            tracks[index].visit = new.id
            return .arrived(Visit(id: new.id, detection: best.detection, label: label, frames: track.frames, looked: track.looked, frame: best.frame))
        }
        let known = visits[current]
        for other in tracks.indices where other != index && tracks[other].visit == known.id { tracks[other].visit = nil }
        tracks[index].visit = known.id
        visits[current].lastSeen = now
        let score = Self.score(detection)
        // A picture has to be clearly better to replace the last one.
        guard detection.label == label, score > known.score * 1.25 else { return nil }
        visits[current].score = score
        return .improved(Visit(id: known.id, detection: detection, label: label, frames: track.frames, looked: track.looked, frame: frame))
    }

    /// A visit under way that nobody in this frame has: whoever just showed up is most likely the one that was lost from
    /// sight, unless they've been seen together.
    private func unattendedVisit(of label: String, for track: Track, among seen: [Int]) -> Int? {
        visits.indices
            .filter { index in
                visits[index].label == label && !tracks.enumerated().contains { number, other in
                    other.visit == visits[index].id && (seen.contains(number) || track.together[other.id, default: 0] >= Self.framesTogether)
                }
            }
            .max { visits[$0].lastSeen < visits[$1].lastSeen }
    }

    private func confirmedLabel(of track: Track) -> String? {
        let ranked = track.votes.sorted { $0.value > $1.value }
        guard let first = ranked.first, first.value >= (ranked.dropFirst().first?.value ?? 0) * 1.5 else { return nil }
        let isPet = SightingLabel.pets.contains(first.key)
        let isLocated = SightingLabel.located.contains(first.key)
        guard track.frames >= (isPet ? 2 : 3), !isLocated || (track.strongest >= 0.6 && first.value >= 1.15) || first.value >= 2 else { return nil }
        guard track.label == nil else { return first.key }
        return track.arrived || Self.hasMoved(track) ? first.key : nil
    }

    private static func hasMoved(_ track: Track) -> Bool {
        guard let first = track.firstBox, let box = track.box else { return true }
        return hypot(box.midX - first.midX, box.midY - first.midY) > 0.4 * max(first.width, first.height)
    }

    /// Sure and big make a good picture, sure more than big.
    private static func score(_ detection: Detection) -> Double {
        detection.confidence * detection.confidence * (detection.box.map { sqrt($0.width * $0.height) } ?? 1)
    }

    /// Far enough from each other to be two and not one drawn twice.
    private static func areApart(_ first: CGRect?, _ second: CGRect?) -> Bool {
        guard let first, let second else { return false }
        let shared = first.intersection(second)
        guard !shared.isNull else { return true }
        return shared.width * shared.height < 0.6 * min(first.width * first.height, second.width * second.height)
    }

    private static func leadingLabel(of track: Track) -> String? {
        track.votes.max { $0.value < $1.value }?.key
    }

    private static var pet: String { "pet" }

    /// Dogs and cats are followed together, since Vision may call the same animal either from one frame to the next.
    private static func family(_ label: String?) -> String? {
        label.map { SightingLabel.pets.contains($0) ? pet : $0 }
    }
}
