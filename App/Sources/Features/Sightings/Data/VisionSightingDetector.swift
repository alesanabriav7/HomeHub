import CoreImage
import ImageIO
import CoreMedia
import CoreVideo
import Foundation
import Vision
import VideoToolbox

/// A decoded frame that crosses into Vision's work. Pixel buffers are immutable once decoded.
nonisolated struct VideoFrame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

/// The parts of a picture to enlarge, as normalized rectangles with a top-left origin.
nonisolated struct CloseUps: Equatable, Sendable {
    /// Snug windows over what moved and where pets were last found. Snug matters: the same cat Vision is 80% sure of in a
    /// tight window can go unseen in one twice as wide.
    var pets: [CGRect] = []
    /// Windows with room for someone from head to toe.
    var people: [CGRect] = []

    init() {}

    init(moved areas: [CGRect], pets petPlaces: [CGRect] = [], people peoplePlaces: [CGRect] = []) {
        let perArea = (petPlaces.prefix(4) + areas.prefix(5)).map(Self.snugWindows)
        // One window for each before a second for any, so nobody goes without.
        for turn in 0..<(perArea.map(\.count).max() ?? 0) {
            for windows in perArea where turn < windows.count { Self.add(windows[turn], to: &pets, limit: 8) }
        }
        for area in peoplePlaces.prefix(3) + areas.prefix(3) {
            let side = max(0.3, 1.3 * max(area.width, area.height))
            if side <= 0.8 { Self.add(Self.window(side: side, around: CGPoint(x: area.midX, y: area.midY)), to: &people, limit: 4) }
        }
    }

    /// What moved since the last look spans where a pet was and where it is, so long areas get a window at each end and
    /// one between.
    private static func snugWindows(over area: CGRect) -> [CGRect] {
        let side = max(0.2, 1.15 * min(area.width, area.height))
        // Nearly the whole picture: that look is already done.
        guard side <= 0.7 else { return [] }
        let isWide = area.width >= area.height
        let reach = max(0, (1.1 * max(area.width, area.height) - side) / 2)
        return (reach < side * 0.1 ? [0] : reach < side * 0.5 ? [-reach, reach] : [0, -reach, reach]).map { offset in
            window(side: side, around: isWide ? CGPoint(x: area.midX + offset, y: area.midY) : CGPoint(x: area.midX, y: area.midY + offset))
        }
    }

    private static func window(side: Double, around center: CGPoint) -> CGRect {
        CGRect(x: min(max(0, center.x - side / 2), 1 - side), y: min(max(0, center.y - side / 2), 1 - side), width: side, height: side)
    }

    private static func add(_ window: CGRect, to windows: inout [CGRect], limit: Int) {
        guard windows.count < limit, !windows.contains(where: { VisionFrameAnalyzer.overlap($0, window) > 0.8 }) else { return }
        windows.append(window)
    }
}

/// Runs Apple's on-device Vision models on one frame: pets and people with their boxes, and any other label from
/// Vision's image classification catalog. Nothing leaves the device.
nonisolated struct VisionFrameAnalyzer: Sendable {
    /// For boxes drawn on live video, where nothing else backs up a frame.
    var animalConfidence: Double = 0.6
    var personConfidence: Double = 0.7
    /// While watching, a weaker glimpse still helps: `VisitTracker` decides when they add up.
    var glimpseConfidence: Double = 0.3

    /// Pets and people sure enough to draw a box around on live video.
    func detections(in frame: VideoFrame, closeUps: CloseUps = CloseUps()) async -> [Detection] {
        await look(at: frame, for: SightingLabel.located, closeUps: closeUps)
            .filter { $0.confidence >= ($0.label == SightingLabel.person ? personConfidence : animalConfidence) }
    }

    /// Looks for `labels` in the whole picture and again, enlarged, in `closeUps`: Vision shrinks what it's given, and a
    /// cat at the far end of the room is a handful of pixels unless it gets that corner alone.
    func look(at frame: VideoFrame, for labels: Set<String>, closeUps: CloseUps = CloseUps()) async -> [Detection] {
        let pets = labels.intersection(SightingLabel.pets)
        var animals: [Detection] = []
        if !pets.isEmpty {
            var looks = [await self.animals(in: frame)]
            for area in closeUps.pets { looks.append(await self.animals(in: frame, area: area)) }
            animals = Self.distinct(looks).filter { $0.confidence >= glimpseConfidence }
        }
        var people: [Detection] = []
        if labels.contains(SightingLabel.person) {
            var looks = [await self.people(in: frame)]
            for area in closeUps.people {
                let whole = await self.people(in: frame, area: area)
                // Legs behind a dog or a table: the upper half is enough.
                looks.append(whole.isEmpty ? await self.people(in: frame, area: area, upperBodyOnly: true) : whole)
            }
            people = Self.distinct(looks)
            // A person lying down or crouching sometimes passes for a pet, and then both boxes are the same. A pet in
            // front of someone has its own, smaller one.
            animals.removeAll { pet in people.contains { $0.confidence > pet.confidence && Self.likeness($0.box, pet.box) > 0.5 } }
        }
        if !pets.isEmpty {
            // For pets the animal detector misses: curled up, partly hidden, or in the night picture.
            for area in closeUps.pets where !(animals + people).contains(where: { $0.box?.intersects(area) ?? false }) {
                animals += await classes(in: frame, among: SightingLabel.pets, area: area).prefix(1)
            }
            // With only dogs to watch for, any pet is the dog.
            if pets.count == 1 { animals = animals.map { Detection(label: pets.first!, confidence: $0.confidence, box: $0.box) } }
        }
        let others = labels.subtracting(SightingLabel.located)
        return animals + people + (others.isEmpty ? [] : await classes(in: frame, among: others))
    }

    private func animals(in frame: VideoFrame, area: CGRect? = nil) async -> [Detection] {
        var request = RecognizeAnimalsRequest()
        if let area { request.regionOfInterest = Self.region(area) }
        let found = (try? await request.perform(on: frame.pixelBuffer)) ?? []
        // Vision reports "Cat" for a body and "CatHead" for a head, which is all there is of a cat behind the sofa.
        let all = found.compactMap { animal in
            animal.labels.first.map { (label: $0.identifier.lowercased(), confidence: Double($0.confidence), box: Self.box(animal.boundingBox)) }
        }
        let bodies = all.filter { SightingLabel.pets.contains($0.label) }
        let heads = all.filter { head in
            head.label.hasSuffix("head") && !bodies.contains { $0.box.insetBy(dx: -0.02, dy: -0.02).contains(CGPoint(x: head.box.midX, y: head.box.midY)) }
        }
        return bodies.map { Detection(label: $0.label, confidence: $0.confidence, box: $0.box) }
            + heads.map { Detection(label: String($0.label.dropLast("head".count)), confidence: $0.confidence, box: $0.box) }
    }

    private func people(in frame: VideoFrame, area: CGRect? = nil, upperBodyOnly: Bool = false) async -> [Detection] {
        var request = DetectHumanRectanglesRequest()
        request.upperBodyOnly = upperBodyOnly
        if let area { request.regionOfInterest = Self.region(area) }
        let found = (try? await request.perform(on: frame.pixelBuffer)) ?? []
        return found.filter { Double($0.confidence) >= glimpseConfidence }
            .map { Detection(label: SightingLabel.person, confidence: Double($0.confidence), box: Self.box($0.boundingBox)) }
            // Half a person at the edge of a close-up isn't another person.
            .filter { person in area.map { !Self.isCut(person.box!, by: $0) } ?? true }
    }

    private func classes(in frame: VideoFrame, among labels: Set<String>, area: CGRect? = nil) async -> [Detection] {
        var request = ClassifyImageRequest()
        if let area { request.regionOfInterest = Self.region(area) }
        let found = (try? await request.perform(on: frame.pixelBuffer)) ?? []
        // In a close-up of what moved, half sure says a lot: without an animal there it's next to nothing.
        return found.filter { labels.contains($0.identifier) && (area != nil ? $0.confidence >= 0.45 : $0.hasPrecisionRecallCurve ? $0.hasMinimumPrecision(0.7, forRecall: 0.5) : $0.confidence >= 0.6) }
            .map { Detection(label: $0.identifier, confidence: Double($0.confidence), box: area) }
    }

    /// Every label Vision's classifier knows, for the "Watch For" list.
    static func catalog() -> [String] {
        Array(Set(ClassifyImageRequest().supportedIdentifiers + SightingLabel.standard)).sorted()
    }

    /// Something found in the whole picture and again in a close-up counts once, with the surest reading. Two boxes from
    /// the same look are two animals or people side by side, unless they're nearly on top of each other.
    static func distinct(_ looks: [[Detection]]) -> [Detection] {
        looks.enumerated().flatMap { look, found in found.map { (look: look, detection: $0) } }
            .sorted { $0.detection.confidence > $1.detection.confidence }
            .reduce(into: [(look: Int, detection: Detection)]()) { kept, next in
                let isKnown = kept.contains { one in
                    if one.look == next.look { return overlap(one.detection.box, next.detection.box) > 0.7 }
                    // A close-up may find just the head or the legs of someone already found.
                    if next.detection.label == SightingLabel.person { return coverage(one.detection.box, next.detection.box) > 0.5 }
                    return overlap(one.detection.box, next.detection.box) > 0.4
                }
                if !isKnown { kept.append(next) }
            }
            .map(\.detection)
    }

    /// The box ends where the close-up does, and the picture goes on.
    private static func isCut(_ box: CGRect, by area: CGRect) -> Bool {
        let margin = 0.02 * area.width
        return (box.minX < area.minX + margin && area.minX > 0.001) || (box.maxX > area.maxX - margin && area.maxX < 0.999)
            || (box.minY < area.minY + margin && area.minY > 0.001) || (box.maxY > area.maxY - margin && area.maxY < 0.999)
    }

    /// How much of the smaller box the other one covers.
    static func coverage(_ first: CGRect?, _ second: CGRect?) -> Double {
        guard let first, let second else { return 0 }
        let shared = first.intersection(second)
        guard !shared.isNull, !shared.isEmpty else { return 0 }
        return shared.width * shared.height / min(first.width * first.height, second.width * second.height)
    }

    /// `coverage`, scaled down when their sizes are very different.
    static func overlap(_ first: CGRect?, _ second: CGRect?) -> Double {
        guard let first, let second else { return 0 }
        let areas = [first.width * first.height, second.width * second.height].sorted()
        return coverage(first, second) * min(1, 3 * areas[0] / areas[1])
    }

    /// What two boxes share, out of all they cover together: 1 when they're the same.
    static func likeness(_ first: CGRect?, _ second: CGRect?) -> Double {
        guard let first, let second else { return 0 }
        let shared = first.intersection(second)
        guard !shared.isNull, !shared.isEmpty else { return 0 }
        let area = shared.width * shared.height
        return area / (first.width * first.height + second.width * second.height - area)
    }

    /// Vision's rectangles start at the bottom left; SwiftUI's at the top left.
    private static func region(_ area: CGRect) -> NormalizedRect {
        NormalizedRect(x: area.minX, y: 1 - area.maxY, width: area.width, height: area.height)
    }

    /// Always within the whole picture, even when Vision was given only a part of it.
    private static func box(_ rect: NormalizedRect) -> CGRect {
        let box = rect.cgRect
        return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
}

/// Decodes an H.264 stream into pixel buffers with VideoToolbox, starting at the first key frame.
nonisolated final class H264FrameDecoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private(set) var waitingForKeyFrame = true

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    /// Every frame has to be decoded, since the next ones build on it, but only the wanted ones cost a picture.
    func decode(_ unit: H264AccessUnit, wantsPicture: Bool = true) -> VideoFrame? {
        if let sets = unit.parameterSets, let described = H264Samples.formatDescription(for: sets),
           format.map({ !CMFormatDescriptionEqual($0, otherFormatDescription: described) }) ?? true {
            reset(with: described)
        }
        if waitingForKeyFrame {
            guard unit.isKeyFrame else { return nil }
            waitingForKeyFrame = false
        }
        guard let session, let format, let sample = H264Samples.sampleBuffer(for: unit, format: format) else { return nil }
        // Without the asynchronous flag the handler runs before DecodeFrame returns, on this thread.
        let output = DecodedFrame()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: wantsPicture ? [] : ._DoNotOutputFrame, infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr { output.buffer = image }
        }
        if status != noErr { waitingForKeyFrame = true }
        return output.buffer.map(VideoFrame.init)
    }

    private func reset(with described: CMVideoFormatDescription) {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = described
        waitingForKeyFrame = true
        // The decoder's own format, which Vision and Core Image read as is: no conversion per frame.
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: described,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &created
        )
        if status == noErr { session = created }
    }
}

private nonisolated final class DecodedFrame: @unchecked Sendable {
    var buffer: CVPixelBuffer?
}

/// Watches a camera's light stream for as long as it's asked to. Following the video costs little; Vision only looks
/// where the picture changed, up to three times a second, and now and then at the still room.
nonisolated struct VisionSightingDetector: SightingDetecting {
    let hub: DeviceHub
    var analyzer = VisionFrameAnalyzer()

    private static let checkEvery: Duration = .milliseconds(250)
    private static let lookEvery: Duration = .milliseconds(330)
    /// Looks without any change: soon for a pet lying still, rarely for an empty room.
    private static let restingLook: Duration = .seconds(10)
    private static let idleLook: Duration = .seconds(20)
    private static let longestRetry: Duration = .seconds(30)

    func watch(
        _ camera: Device,
        labels: @escaping @Sendable () async -> Set<String>,
        report: @escaping @Sendable (SightingEvent) async -> Void
    ) async {
        // Outlives a dropped connection, so a pet that's still there isn't a new visit.
        var tracker = VisitTracker<VideoFrame>()
        var summary = WatchSummary()
        var retry: Duration = .seconds(1)
        while !Task.isCancelled {
            let started = ContinuousClock.now
            do {
                try await follow(camera, labels: labels, tracker: &tracker, summary: &summary, report: report)
            } catch {
                if !Task.isCancelled { Log.camera.error("'\(camera.name, privacy: .public)' stopped sending video: \(String(describing: error), privacy: .public)") }
            }
            retry = ContinuousClock.now - started > .seconds(60) ? .seconds(1) : min(retry * 2, Self.longestRetry)
            try? await Task.sleep(for: retry)
        }
    }

    private func follow(
        _ camera: Device,
        labels: @Sendable () async -> Set<String>,
        tracker: inout VisitTracker<VideoFrame>,
        summary: inout WatchSummary,
        report: @Sendable (SightingEvent) async -> Void
    ) async throws {
        var wanted = await labels()
        guard !wanted.isEmpty else { return }
        let stream = try await hub.analysisStream(of: camera)
        let changes = PictureChangeDetector()
        let decoder = H264FrameDecoder()
        var nextCheck = ContinuousClock.now
        var lastLook: ContinuousClock.Instant?
        var labelsReadAt = nextCheck
        Log.camera.notice("Watching '\(camera.name, privacy: .public)' for \(wanted.sorted().joined(separator: ", "), privacy: .public)")
        for try await unit in await CameraFeeds.shared.play(stream) {
            let now = ContinuousClock.now
            guard let frame = decoder.decode(unit, wantsPicture: now >= nextCheck) else { continue }
            nextCheck = now + Self.checkEvery
            if now - labelsReadAt > .seconds(30) {
                wanted = await labels()
                labelsReadAt = now
                guard !wanted.isEmpty else { return }
            }
            summary.checked(at: now, camera: camera.name)

            let sinceLook = lastLook.map { now - $0 } ?? .seconds(3600)
            guard sinceLook >= Self.lookEvery else { continue }
            let change = await changes.change(in: frame)
            let areas = change?.areas ?? []
            guard !areas.isEmpty || change?.isWholePicture != false || sinceLook >= (tracker.isFollowing ? Self.restingLook : Self.idleLook) else { continue }
            await changes.looked()
            lastLook = now

            let closeUps = CloseUps(moved: areas, pets: tracker.pets, people: tracker.people)
            let found = await analyzer.look(at: frame, for: wanted, closeUps: closeUps)
            summary.looks += 1
            for event in tracker.add(found.filter { wanted.contains($0.label) }, moved: areas, in: frame, at: now) {
                switch event {
                case .arrived(let visit): await report(.arrived(Self.sighting(visit)))
                case .improved(let visit): await report(.improved(Self.sighting(visit)))
                case .missed(let label, let confidence, let frames, let looked):
                    Log.camera.notice("'\(camera.name, privacy: .public)' maybe saw \(label, privacy: .public): \(frames)/\(looked) frames, \(Int(confidence * 100))% sure; not counted")
                }
            }
        }
    }

    private static func sighting(_ visit: VisitTracker<VideoFrame>.Visit) -> ConfirmedSighting {
        ConfirmedSighting(
            visit: visit.id, label: visit.label, frames: visit.frames, looked: visit.looked,
            confidence: visit.detection.confidence, box: visit.detection.box, snapshot: SnapshotEncoder.jpeg(visit.frame)
        )
    }
}

/// A line in the log every ten minutes: proof that the camera is being watched, and what it costs.
private nonisolated struct WatchSummary {
    private var since: ContinuousClock.Instant?
    private var checks = 0
    var looks = 0

    mutating func checked(at now: ContinuousClock.Instant, camera: String) {
        checks += 1
        guard let since else { return since = now }
        guard now - since > .seconds(600) else { return }
        let (checks, looks) = (checks, looks)
        Log.camera.notice("'\(camera, privacy: .public)': \(checks) pictures checked and \(looks) analyzed in 10 min")
        self = WatchSummary()
        self.since = now
    }
}

/// Small JPEGs of the low-resolution stream (about 20–100 KB each).
nonisolated enum SnapshotEncoder {
    private nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false])

    static func jpeg(_ frame: VideoFrame, quality: Double = 0.6) -> Data? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let option = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: CIImage(cvPixelBuffer: frame.pixelBuffer), colorSpace: colorSpace, options: [option: quality])
    }
}
