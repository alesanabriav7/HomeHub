import Foundation
import Synchronization
import Testing
@testable import HomeHub

/// Reports the given events once, then ends.
nonisolated struct ScriptedDetector: SightingDetecting {
    let events: [SightingEvent]

    static func sighting(_ label: String, visit: UUID = UUID(), confidence: Double = 0.9, picture: UInt8 = 1) -> ConfirmedSighting {
        ConfirmedSighting(visit: visit, label: label, frames: 3, looked: 4, confidence: confidence, box: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), snapshot: Data([picture]))
    }

    func watch(_ camera: Device, labels: @escaping @Sendable () async -> Set<String>, report: @escaping @Sendable (SightingEvent) async -> Void) async {
        let wanted = await labels()
        for event in events {
            switch event {
            case .arrived(let sighting), .improved(let sighting):
                if wanted.contains(sighting.label) { await report(event) }
            }
        }
    }
}

struct VisitTrackerTests {
    private let start = ContinuousClock.now
    private let floor = CGRect(x: 0.4, y: 0.6, width: 0.1, height: 0.1)

    private func pet(_ label: String, _ confidence: Double, at box: CGRect? = nil) -> Detection {
        Detection(label: label, confidence: confidence, box: box ?? floor)
    }

    /// Feeds one frame per entry, a third of a second apart unless told otherwise, and lists what came out.
    private func play(_ frames: [(at: Double, seen: [Detection], moved: [CGRect])], in tracker: inout VisitTracker<Int>) -> [String] {
        frames.enumerated().flatMap { index, frame in
            tracker.add(frame.seen, moved: frame.moved, in: index, at: start + .seconds(frame.at)).map { event in
                switch event {
                case .arrived(let visit): "\(visit.label) arrived #\(visit.frame)"
                case .improved(let visit): "\(visit.label) improved #\(visit.frame)"
                case .missed(let label, _, let frames, _): "\(label) missed \(frames)"
                }
            }
        }
    }

    @Test func aCatThatCrossesInTwoFramesCounts() {
        var tracker = VisitTracker<Int>()
        let next = floor.offsetBy(dx: 0.15, dy: 0)
        #expect(play([(0, [pet("cat", 0.77)], [floor]), (0.33, [pet("cat", 0.62, at: next)], [next])], in: &tracker) == ["cat arrived #0"])
    }

    @Test func aSingleOddFrameDoesntCountButIsReported() {
        var tracker = VisitTracker<Int>()
        #expect(play([(0, [pet("dog", 0.77)], [floor]), (0.33, [], []), (40, [], [])], in: &tracker) == ["dog missed 1"])
    }

    @Test func aCushionThatLooksLikeADogNeverCounts() {
        var tracker = VisitTracker<Int>()
        // Seen in every look at a still room, and still there when someone walks past it.
        let still = (0..<20).map { (Double($0) * 10, [pet("dog", 0.8)], [CGRect]()) }
        let passing = (0..<5).map { (200 + Double($0) / 3, [pet("dog", 0.8)], [floor]) }
        #expect(play(still + passing, in: &tracker) == [])
        // A pet that was asleep there does, once it walks away.
        let away = floor.offsetBy(dx: 0.12, dy: 0)
        #expect(play([(202, [pet("dog", 0.8, at: away)], [away])], in: &tracker).count == 1)
    }

    @Test func aDogTakenForACatInOddFramesIsStillOneDog() {
        var tracker = VisitTracker<Int>()
        let frames = ["cat", "dog", "dog", "cat", "dog", "dog"].enumerated().map { (Double($0) / 3, [pet($1, $1 == "dog" ? 0.8 : 0.61)], [floor]) }
        #expect(play(frames, in: &tracker).filter { $0.contains("arrived") }.map { $0.prefix(3) } == ["dog"])
    }

    @Test func aDogAndACatTogetherAreTwoVisits() {
        var tracker = VisitTracker<Int>()
        let far = CGRect(x: 0.05, y: 0.1, width: 0.1, height: 0.1)
        let frames = (0..<3).map { (Double($0) / 3, [pet("dog", 0.8), pet("cat", 0.7, at: far)], [floor, far]) }
        #expect(play(frames, in: &tracker).sorted() == ["cat arrived #0", "dog arrived #0"])
    }

    @Test func aCatADogAndTwoPeopleAtOnceAreFourVisits() {
        var tracker = VisitTracker<Int>()
        let boxes = [0.05, 0.3, 0.55, 0.8].map { CGRect(x: $0, y: 0.3, width: 0.15, height: 0.5) }
        let frames = (0..<6).map { (Double($0) / 3, zip(["cat", "dog", "person", "person"], boxes).map { pet($0, 0.8, at: $1) }, boxes) }
        #expect(play(frames, in: &tracker).filter { $0.contains("arrived") }.map { $0.split(separator: " ")[0] }.sorted() == ["cat", "dog", "person", "person"])
    }

    @Test func theSecondCatCountsWhileTheFirstIsStillThere() {
        var tracker = VisitTracker<Int>()
        let far = CGRect(x: 0.8, y: 0.6, width: 0.1, height: 0.1)
        #expect(play((0..<9).map { (Double($0) / 3, [pet("cat", 0.8)], [floor]) }, in: &tracker) == ["cat arrived #0"])
        #expect(play((0..<3).map { (3 + Double($0) / 3, [pet("cat", 0.8), pet("cat", 0.7, at: far)], [far]) }, in: &tracker) == ["cat arrived #0"])
        // One leaves and comes back within two minutes: still the same two.
        #expect(play((0..<9).map { (4 + Double($0) * 5, [pet("cat", 0.8)], []) }, in: &tracker) == [])
        #expect(play((0..<3).map { (50 + Double($0) / 3, [pet("cat", 0.8), pet("cat", 0.7, at: far)], [far]) }, in: &tracker) == [])
    }

    @Test func someoneLostFromSightAndFoundElsewhereIsOneVisit() {
        var tracker = VisitTracker<Int>()
        let left = CGRect(x: 0.05, y: 0.2, width: 0.1, height: 0.6), right = CGRect(x: 0.8, y: 0.2, width: 0.1, height: 0.6)
        let path: [CGRect] = [left, left, left, right, right, right]
        let frames = path.enumerated().map { second, box in (Double(second), [pet("person", 0.8, at: box)], [box]) }
        #expect(play(frames, in: &tracker) == ["person arrived #0"])
    }

    @Test func onePersonDrawnTwiceIsOne() {
        var tracker = VisitTracker<Int>()
        let whole = CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.7), top = CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.3)
        let frames = (0..<8).map { (Double($0) / 3, [pet("person", 0.8, at: whole), pet("person", 0.7, at: top)], [whole]) }
        #expect(play(frames, in: &tracker).filter { $0.contains("arrived") }.count == 1)
    }

    @Test func aLongStayIsOneVisitUntilItLeavesAndKeepsTheBestPicture() {
        var tracker = VisitTracker<Int>()
        let close = CGRect(x: 0.35, y: 0.5, width: 0.3, height: 0.3)
        let stay = (0..<60).map { (Double($0) * 10, [pet("dog", 0.8)], $0 < 3 ? [floor] : []) }
        #expect(play([(-0.3, [pet("dog", 0.8)], [floor])] + stay, in: &tracker) == ["dog arrived #0"])
        #expect(play([(591, [pet("dog", 0.8, at: close)], [close])], in: &tracker) == ["dog improved #0"])
        // Back after more than two minutes out of sight: another visit.
        #expect(play([(800, [pet("dog", 0.8)], [floor]), (800.3, [pet("dog", 0.8)], [floor])], in: &tracker) == ["dog arrived #0"])
    }
}

struct CloseUpTests {
    @Test func aLongTrailGetsSnugWindowsThatCoverItAndStayInThePicture() {
        let trail = CGRect(x: 0.6, y: 0.7, width: 0.4, height: 0.2)
        let windows = CloseUps(moved: [trail]).pets
        #expect(windows.count == 2)
        #expect(windows.allSatisfy { $0.width < 0.25 && CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -0.001, dy: -0.001).contains($0) })
        #expect(windows.map(\.minX).min()! <= trail.minX && windows.map(\.maxX).max()! >= trail.maxX - 0.001)
        // Something that fills the picture needs no close-up.
        #expect(CloseUps(moved: [CGRect(x: 0, y: 0, width: 1, height: 0.9)]) == CloseUps())
    }

    @Test func aPetStillGetsItsCloseUpWithPeopleWalkingAround() {
        let people = [CGRect(x: 0.3, y: 0.1, width: 0.12, height: 0.7), CGRect(x: 0.6, y: 0.1, width: 0.12, height: 0.7), CGRect(x: 0.82, y: 0.1, width: 0.12, height: 0.7)]
        let pet = CGRect(x: 0.02, y: 0.85, width: 0.08, height: 0.08)
        let closeUps = CloseUps(moved: people + [pet], people: people)
        #expect(closeUps.pets.contains { $0.contains(pet) })
        #expect(CloseUps(moved: [CGRect(x: 0.5, y: 0.4, width: 0.06, height: 0.3)]).people.contains { $0.contains(CGRect(x: 0.5, y: 0.4, width: 0.06, height: 0.3)) })
    }

    @Test func twoCatsSideBySideAreTwoAndACloseUpOfOneIsNot() {
        func cat(_ x: Double, _ width: Double = 0.2) -> Detection { Detection(label: "cat", confidence: 0.8, box: CGRect(x: x, y: 0.5, width: width, height: 0.2)) }
        #expect(VisionFrameAnalyzer.distinct([[cat(0.2), cat(0.31)]]).count == 2)
        #expect(VisionFrameAnalyzer.distinct([[cat(0.2)], [cat(0.21, 0.15)]]).count == 1)
    }
}

struct ActivityPatternTests {
    private let calendar = RoutineScheduleTests.bogota

    private func at(day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func aDayCountsVisitsByLocalHour() {
        let first = Sighting(cameraID: "cam", label: "dog", at: at(day: 20, 7, 10))
        var day = ActivityDay.empty(for: first, calendar: calendar)
        day.record(first, calendar: calendar)
        day.record(Sighting(cameraID: "cam", label: "dog", at: at(day: 20, 7, 50)), calendar: calendar)
        day.record(Sighting(cameraID: "cam", label: "dog", at: at(day: 20, 19, 5)), calendar: calendar)

        #expect(day.day == "2026-12-20")
        #expect(day.hourCounts[7] == 2)
        #expect(day.hourCounts[19] == 1)
        #expect(day.total == 3)
        #expect(day.lastSeenAt == at(day: 20, 19, 5))
    }

    @Test func twoCopiesOfADayKeepTheHigherCountPerHour() {
        var counts = Array(repeating: 0, count: 24)
        counts[7] = 3
        let mac = ActivityDay(cameraID: "cam", label: "dog", day: "2026-12-20", hourCounts: counts, lastSeenAt: at(day: 20, 7))
        var other = counts
        other[7] = 1
        other[9] = 2
        let phone = ActivityDay(cameraID: "cam", label: "dog", day: "2026-12-20", hourCounts: other, lastSeenAt: at(day: 20, 9))

        let merged = mac.merged(with: phone)
        #expect(merged.hourCounts[7] == 3)
        #expect(merged.hourCounts[9] == 2)
        #expect(merged.lastSeenAt == at(day: 20, 9))
    }

    @Test func thePatternSumsTheLastWeekAndFindsTheBusiestTwoHours() {
        func day(_ key: String, _ hours: [Int: Int]) -> ActivityDay {
            var counts = Array(repeating: 0, count: 24)
            for (hour, count) in hours { counts[hour] = count }
            return ActivityDay(cameraID: "cam", label: "dog", day: key, hourCounts: counts, lastSeenAt: at(day: 20, 8))
        }
        let days = [
            day("2026-12-20", [7: 2, 8: 1]),
            day("2026-12-18", [8: 2, 19: 1]),
            day("2026-12-10", [22: 9]), // older than a week: left out
        ]

        let pattern = ActivityPattern(label: "dog", days: days, now: at(day: 20, 12), calendar: calendar)

        #expect(pattern.hourly[7] == 2)
        #expect(pattern.hourly[8] == 3)
        #expect(pattern.hourly[22] == 0)
        #expect(pattern.today == 3)
        #expect(pattern.peakStartHour == 7)
    }

    @Test func aFewVisitsDontMakeAHabitYet() {
        var counts = Array(repeating: 0, count: 24)
        counts[14] = 2
        let only = ActivityDay(cameraID: "cam", label: "cat", day: "2026-12-20", hourCounts: counts, lastSeenAt: at(day: 20, 14))
        #expect(ActivityPattern(label: "cat", days: [only], now: at(day: 20, 15), calendar: calendar).peakStartHour == nil)
        #expect(ActivityPattern(label: "dog", days: [only], now: at(day: 20, 15), calendar: calendar).lastSeen == nil)
    }
}

struct SightingRepositoryTests {
    @Test func recordingAddsToTheDayAndAWatchListStartsWithPetsAndPeople() async throws {
        let calendar = RoutineScheduleTests.bogota
        let repository = GRDBSightingRepository(database: try AppDatabase.inMemory(), calendar: calendar)
        let morning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 7, minute: 5))!
        try await repository.record(Sighting(cameraID: "cam", label: "dog", at: morning))
        try await repository.record(Sighting(cameraID: "cam", label: "dog", at: morning.addingTimeInterval(600)))

        let days = try await repository.days(cameraID: "cam")
        #expect(days.count == 1)
        #expect(days[0].hourCounts[7] == 2)
        #expect(try await repository.watchList(cameraID: "cam").labels.map(\.label) == ["dog", "cat", "person"])

        try await repository.prune(before: "2026-12-21")
        #expect(try await repository.days(cameraID: "cam").isEmpty)
    }
}

struct CameraIntelligenceTests {
    private let camera = Device(connectionID: "c", nativeID: "1", name: "Living Room", kind: .camera, capabilities: [.video, .motion], state: DeviceState(isOn: true))

    @Test func onlyWhatTheCameraWatchesForIsCounted() async throws {
        let repository = GRDBSightingRepository(database: try AppDatabase.inMemory())
        let events: [SightingEvent] = [.arrived(ScriptedDetector.sighting("dog")), .arrived(ScriptedDetector.sighting("bicycle"))]
        await CameraIntelligence(detector: ScriptedDetector(events: events), sightings: repository).watch(camera)
        #expect(try await repository.days(cameraID: camera.id).map(\.label) == ["dog"])
    }

    @Test func aVisitKeepsItsBestPictureAndNotADogTakesItBack() async throws {
        let repository = GRDBSightingRepository(database: try AppDatabase.inMemory())
        let visit = UUID()
        let events: [SightingEvent] = [.arrived(ScriptedDetector.sighting("dog", visit: visit, confidence: 0.7, picture: 1)), .improved(ScriptedDetector.sighting("dog", visit: visit, confidence: 0.92, picture: 2))]
        let intelligence = CameraIntelligence(detector: ScriptedDetector(events: events), sightings: repository)
        let seen = Mutex<[String]>([])
        await intelligence.watch(camera, seen: { label in seen.withLock { $0.append(label) } })
        #expect(seen.withLock { $0 } == ["dog"])

        var iterator = repository.observeEvidence(cameraID: camera.id, limit: 10).makeAsyncIterator()
        let all = try #require(try await iterator.next())
        let evidence = try #require(all.first)
        #expect(all.count == 1)
        #expect(evidence.confidence == 0.92)
        #expect(try await repository.snapshot(evidenceID: evidence.id) == Data([2]))
        #expect(try await repository.days(cameraID: camera.id).reduce(0) { $0 + $1.total } == 1)

        try await repository.dismiss(evidence)
        #expect(try await repository.days(cameraID: camera.id).reduce(0) { $0 + $1.total } == 0)
        // A better picture that arrives later doesn't bring it back.
        try await repository.improve(evidence, snapshot: Data([3]))
        #expect(try await repository.snapshot(evidenceID: evidence.id) == nil)
    }

    @Test func twoDogsAtOnceKeepTheirOwnPictures() async throws {
        let repository = GRDBSightingRepository(database: try AppDatabase.inMemory())
        let first = UUID(), second = UUID()
        let events: [SightingEvent] = [
            .arrived(ScriptedDetector.sighting("dog", visit: first, picture: 1)), .arrived(ScriptedDetector.sighting("dog", visit: second, picture: 2)),
            .improved(ScriptedDetector.sighting("dog", visit: first, picture: 3)),
        ]
        await CameraIntelligence(detector: ScriptedDetector(events: events), sightings: repository).watch(camera)
        var iterator = repository.observeEvidence(cameraID: camera.id, limit: 10).makeAsyncIterator()
        var pictures: [Data?] = []
        for evidence in try #require(try await iterator.next()) { pictures.append(try await repository.snapshot(evidenceID: evidence.id)) }
        #expect(Set(pictures) == [Data([3]), Data([2])])
        #expect(try await repository.days(cameraID: camera.id).reduce(0) { $0 + $1.total } == 2)
    }

    @Test func oldPicturesAreDropped() async throws {
        let repository = GRDBSightingRepository(database: try AppDatabase.inMemory(), evidencePerCamera: 2)
        for minute in 0..<3 {
            let at = Date(timeIntervalSince1970: 1_000_000 + Double(minute) * 60)
            let evidence = SightingEvidence(id: "\(minute)", cameraID: "cam", label: "cat", at: at, confidence: 0.9, frames: 3, looked: 3, box: nil)
            try await repository.record(Sighting(cameraID: "cam", label: "cat", at: at), evidence: evidence, snapshot: Data([1]))
        }
        var iterator = repository.observeEvidence(cameraID: "cam", limit: 10).makeAsyncIterator()
        #expect(try await iterator.next()?.map(\.id) == ["2", "1"])
        try await repository.pruneEvidence(before: Date(timeIntervalSince1970: 1_000_000 + 90))
        #expect(try await repository.snapshot(evidenceID: "1") == nil)
        #expect(try await repository.snapshot(evidenceID: "2") == Data([1]))
    }

    @Test func labelsARoutineWaitsForAreLookedForToo() async throws {
        let repository = GRDBSightingRepository(database: try AppDatabase.inMemory())
        let intelligence = CameraIntelligence(detector: ScriptedDetector(events: [.arrived(ScriptedDetector.sighting("bicycle"))]), sightings: repository)
        await intelligence.watch(camera, also: { ["bicycle"] })
        #expect(try await repository.days(cameraID: camera.id).map(\.label) == ["bicycle"])
    }
}

struct SightingRoutineTests {
    private let calendar = RoutineScheduleTests.bogota

    @Test func aRoutineForADogRunsOnlyWhenADogIsSeen() async throws {
        let database = try AppDatabase.inMemory()
        let connections = GRDBConnectionRepository(database: database)
        let devices = GRDBDeviceRepository(database: database)
        try await connections.save(Fixtures.hueBridge)
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.hueBridge.id)
        let routines = GRDBRoutineRepository(database: database)
        let factory = ScriptedFactory()
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 15))!
        let runner = RoutineRunner(
            routines: routines, devices: devices, connections: connections,
            hub: DeviceHub(connections: connections, devices: devices, factory: factory),
            calendar: calendar, retryDelays: [], now: { now }
        )
        let lamp = Fixtures.devices.first { $0.name == "Sofa Lamp" }!
        var routine = Routine.new(name: "Dog Light", actions: [RoutineAction(deviceID: lamp.id, turnOn: true)])
        routine.motion = MotionTrigger(cameraID: "camera", label: "dog")
        try await routines.save(routine)

        #expect(await runner.motionStarted(on: "camera").isEmpty)
        #expect(await runner.sighted("cat", on: "camera").isEmpty)
        #expect(await runner.sighted("dog", on: "camera").count == 1)
        #expect(factory.sent.withLock { $0 }.count == 1)
    }
}

struct SightingSyncTests {
    @Test func activityAndWatchListsSyncAndArrivingDaysMerge() async throws {
        let database = try AppDatabase.inMemory()
        let store = SyncStore(database: database)
        let repository = GRDBSightingRepository(database: database)
        try await repository.record(Sighting(cameraID: "cam/1", label: "dog", at: .now))
        var list = WatchList.standard(for: "cam/1")
        list.labels[0].notifies = true
        try await repository.save(list)

        let day = try await repository.days(cameraID: "cam/1")[0]
        #expect(try await store.changes().saves == ["ActivityDay/\(day.id)", "WatchList/cam/1"])

        var remote = day
        remote.hourCounts = remote.hourCounts.map { $0 + 1 }
        try await store.applyRemote(recordName: "ActivityDay/\(day.id)", payload: SyncStore.encode(remote), systemFields: nil)
        #expect(try await repository.days(cameraID: "cam/1")[0].total == day.total + 24)
    }
}
