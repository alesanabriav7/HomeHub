import Foundation
import Synchronization
import Testing
@testable import HomeHub

struct RoutineScheduleTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Bogota")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        // December 2026: the 11th is a Friday (weekday 6).
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func nextFireIsLaterTodayWhenTheTimeHasntPassed() {
        let routine = Routine.new(hour: 19, minute: 30)
        #expect(routine.nextFire(after: date(11, 10, 0), calendar: calendar) == date(11, 19, 30))
    }

    @Test func nextFireSkipsToTheNextChosenWeekday() {
        let weekdaysOnly = Routine.new(hour: 7, minute: 0, weekdays: [2, 3, 4, 5, 6])
        // Friday 8:00 → Monday 14th 7:00.
        #expect(weekdaysOnly.nextFire(after: date(11, 8, 0), calendar: calendar) == date(14, 7, 0))
    }

    @Test func exactlyAtTheTimeCountsAsAlreadyFired() {
        let routine = Routine.new(hour: 19, minute: 0)
        #expect(routine.nextFire(after: date(11, 19, 0), calendar: calendar) == date(12, 19, 0))
    }

    @Test func noDaysNeverFiresAndIsInvalid() {
        let routine = Routine.new(weekdays: [], actions: [RoutineAction(deviceID: "x", turnOn: true)])
        #expect(routine.nextFire(after: date(11, 0, 0), calendar: calendar) == nil)
        #expect(!routine.isValid)
    }

    @Test func temperatureRoutinesHaveNoScheduledTimeAndPersist() async throws {
        let repository = GRDBRoutineRepository(database: try AppDatabase.inMemory())
        var routine = Routine.new(name: "Office Fan", actions: [RoutineAction(deviceID: "tapo:plug", turnOn: true)])
        routine.temperature = TemperatureTrigger(sensorID: "hub:S1", isAbove: true, celsius: 27)
        #expect(routine.nextFire(after: date(11, 0, 0), calendar: calendar) == nil)
        #expect(routine.isValid)
        try await repository.save(routine)
        #expect(try await repository.all() == [routine])
    }

    @Test func persistsAndReadsBack() async throws {
        let repository = GRDBRoutineRepository(database: try AppDatabase.inMemory())
        var routine = Routine.new(name: "Evening", hour: 19, weekdays: [2, 6], actions: [RoutineAction(deviceID: "hue:1", turnOn: true)])
        try await repository.save(routine)
        try await repository.markRan(id: routine.id, at: date(11, 19, 0), failures: 1)
        routine.lastRunAt = date(11, 19, 0)
        routine.lastRunFailures = 1
        #expect(try await repository.all() == [routine])
    }
}

struct RoutineRunnerTests {
    private let calendar = RoutineScheduleTests.bogota

    private func makeRunner(factory: ScriptedFactory = ScriptedFactory(), now: Date, clock: (@Sendable () -> Date)? = nil) async throws -> (RoutineRunner, GRDBRoutineRepository, ScriptedFactory) {
        let database = try AppDatabase.inMemory()
        let connections = GRDBConnectionRepository(database: database)
        let devices = GRDBDeviceRepository(database: database)
        try await connections.save(Fixtures.hueBridge)
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.hueBridge.id)
        let routines = GRDBRoutineRepository(database: database)
        let hub = DeviceHub(connections: connections, devices: devices, factory: factory)
        let runner = RoutineRunner(
            routines: routines, devices: devices, connections: connections, hub: hub,
            calendar: calendar, retryDelays: [.zero, .zero], now: clock ?? { now }
        )
        return (runner, routines, factory)
    }

    private func at(_ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: hour, minute: minute))!
    }

    private var sofaOn: Routine {
        let sofa = Fixtures.devices.first { $0.name == "Sofa Lamp" }!
        return Routine.new(name: "Evening", hour: 19, minute: 0, actions: [RoutineAction(deviceID: sofa.id, turnOn: false)])
    }

    @Test func runsADueRoutineExactlyOnce() async throws {
        let (runner, routines, factory) = try await makeRunner(now: at(19, 0))
        try await routines.save(sofaOn)
        let first = await runner.runDue(since: at(18, 59), until: at(19, 0))
        // An overlapping check (e.g. after a restart looking back) must not run it again.
        let second = await runner.runDue(since: at(18, 55), until: at(19, 1))
        #expect(first.count == 1)
        #expect(second.isEmpty)
        #expect(factory.sent.withLock { $0 } == [.init(command: .setPower(false), nativeID: "1")])
        #expect(try await routines.all().first?.lastRunFailures == 0)
    }

    @Test func catchesUpALittleLateButSkipsLongMissedRuns() async throws {
        let (runner, routines, factory) = try await makeRunner(now: at(19, 5))
        try await routines.save(sofaOn)
        #expect(await runner.runDue(since: at(18, 0), until: at(19, 5)).count == 1)

        let (lateRunner, lateRoutines, lateFactory) = try await makeRunner(now: at(21, 0))
        try await lateRoutines.save(sofaOn)
        #expect(await lateRunner.runDue(since: at(18, 0), until: at(21, 0)).isEmpty)
        #expect(lateFactory.sent.withLock { $0 }.isEmpty)
        #expect(factory.sent.withLock { $0 }.count == 1)
    }

    @Test func retriesADeviceThatDidntRespond() async throws {
        let factory = ScriptedFactory()
        factory.sendFailuresRemaining.withLock { $0 = 2 }
        let (runner, routines, _) = try await makeRunner(factory: factory, now: at(19, 0))
        try await routines.save(sofaOn)
        await runner.runDue(since: at(18, 59), until: at(19, 0))
        #expect(factory.sent.withLock { $0 }.count == 1)
        #expect(try await routines.all().first?.lastRunFailures == 0)
    }

    @Test func recordsFailureWhenRetriesRunOut() async throws {
        let factory = ScriptedFactory()
        factory.sendFailuresRemaining.withLock { $0 = 10 }
        let (runner, routines, _) = try await makeRunner(factory: factory, now: at(19, 0))
        try await routines.save(sofaOn)
        await runner.runDue(since: at(18, 59), until: at(19, 0))
        #expect(try await routines.all().first?.lastRunFailures == 1)
    }

    private var fanOnAbove27: Routine {
        let plug = Fixtures.devices.first { $0.name == "Sofa Lamp" }!
        var routine = Routine.new(name: "Office Fan", actions: [RoutineAction(deviceID: plug.id, turnOn: true)])
        routine.temperature = TemperatureTrigger(sensorID: "sensor", isAbove: true, celsius: 27)
        return routine
    }

    @Test func temperatureRoutineRunsOncePerCrossing() async throws {
        let (runner, routines, factory) = try await makeRunner(now: at(15, 0))
        try await routines.save(fanOnAbove27)

        #expect(await runner.evaluate(["sensor": 26]).isEmpty)
        #expect(await runner.evaluate(["sensor": 28]).count == 1)
        #expect(await runner.evaluate(["sensor": 29]).isEmpty)
        #expect(await runner.evaluate(["sensor": 25]).isEmpty)
        #expect(await runner.evaluate(["sensor": 27.5]).count == 1)
        #expect(factory.sent.withLock { $0 } == [.init(command: .setPower(true), nativeID: "1"), .init(command: .setPower(true), nativeID: "1")])
    }

    @Test func temperatureAlreadyPastTheThresholdAtStartRuns() async throws {
        let (runner, routines, _) = try await makeRunner(now: at(15, 0))
        try await routines.save(fanOnAbove27)
        #expect(await runner.evaluate(["sensor": 29]).count == 1)
    }

    @Test func temperatureRoutineWaitsForItsDays() async throws {
        let (runner, routines, factory) = try await makeRunner(now: at(15, 0))
        var routine = fanOnAbove27
        routine.weekdays = [2] // Mondays; the 11th is a Friday.
        try await routines.save(routine)
        #expect(await runner.evaluate(["sensor": 29]).isEmpty)
        #expect(factory.sent.withLock { $0 }.isEmpty)
    }

    private var lampOnMotion: Routine {
        let plug = Fixtures.devices.first { $0.name == "Sofa Lamp" }!
        var routine = Routine.new(name: "Hallway", actions: [RoutineAction(deviceID: plug.id, turnOn: true)])
        routine.motion = MotionTrigger(cameraID: "camera")
        return routine
    }

    @Test func motionRoutinesHaveNoScheduledTimeAndPersist() async throws {
        let repository = GRDBRoutineRepository(database: try AppDatabase.inMemory())
        let routine = lampOnMotion
        #expect(routine.nextFire(after: at(0, 0), calendar: calendar) == nil)
        #expect(routine.isValid)
        try await repository.save(routine)
        #expect(try await repository.all() == [routine])
        var noCamera = routine
        noCamera.motion = MotionTrigger(cameraID: "")
        #expect(!noCamera.isValid)
    }

    @Test func motionRunsOncePerCooldown() async throws {
        let clock = Mutex(at(15, 0))
        let (runner, routines, factory) = try await makeRunner(now: at(15, 0), clock: { clock.withLock { $0 } })
        try await routines.save(lampOnMotion)

        #expect(await runner.motionStarted(on: "camera").count == 1)
        clock.withLock { $0 = at(15, 3) }
        #expect(await runner.motionStarted(on: "camera").isEmpty)
        #expect(await runner.motionStarted(on: "other camera").isEmpty)
        clock.withLock { $0 = at(15, 10) }
        #expect(await runner.motionStarted(on: "camera").count == 1)
        #expect(factory.sent.withLock { $0 }.count == 2)
    }

    @Test func motionRoutineWaitsForItsDays() async throws {
        let (runner, routines, factory) = try await makeRunner(now: at(15, 0))
        var routine = lampOnMotion
        routine.weekdays = [2] // Mondays; the 11th is a Friday.
        try await routines.save(routine)
        #expect(await runner.motionStarted(on: "camera").isEmpty)
        #expect(factory.sent.withLock { $0 }.isEmpty)
    }

    @Test func disabledRoutinesDontRun() async throws {
        let (runner, routines, factory) = try await makeRunner(now: at(19, 0))
        var routine = sofaOn
        routine.isEnabled = false
        try await routines.save(routine)
        #expect(await runner.runDue(since: at(18, 59), until: at(19, 0)).isEmpty)
        #expect(factory.sent.withLock { $0 }.isEmpty)
    }
}

extension RoutineScheduleTests {
    static var bogota: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Bogota")!
        return calendar
    }
}

struct CustomSceneTests {
    private var lights: [Device] { Fixtures.devices.filter { $0.kind == .light } }

    @Test func turnsChosenLightsOnWithBrightnessAndColorTheySupport() {
        let sofa = lights.first { $0.name == "Sofa Lamp" }!
        let ceiling = lights.first { $0.name == "Ceiling" }!
        let scene = CustomScene.new(name: "Office", actions: [
            SceneAction(deviceID: sofa.id, turnOn: true, brightness: 0.6, color: HomeScene.coolWhite),
            SceneAction(deviceID: ceiling.id, turnOn: true, brightness: 0.6, color: HomeScene.coolWhite),
        ])
        let plan = scene.plan(for: Fixtures.devices)
        #expect(plan.map(\.device.id) == [sofa.id, ceiling.id])
        #expect(plan[0].commands == [.setPower(true), .setBrightness(0.6), .setColor(HomeScene.coolWhite)])
        // Ceiling has no color capability: no color command.
        #expect(plan[1].commands == [.setPower(true), .setBrightness(0.6)])
    }

    @Test func skipsRemovedAndUnreachableDevicesAndTurnsOthersOff() {
        let plug = Fixtures.devices.first { $0.kind == .plug }!
        let sofa = lights.first { $0.name == "Sofa Lamp" }!
        let scene = CustomScene.new(name: "Leave", actions: [
            SceneAction(deviceID: "gone/1", turnOn: true),
            SceneAction(deviceID: plug.id, turnOn: true),
            SceneAction(deviceID: sofa.id, turnOn: false),
        ])
        let plan = scene.plan(for: Fixtures.devices)
        #expect(plan.map(\.device.id) == [sofa.id])
        #expect(plan[0].commands == [.setPower(false)])
    }

    @Test func customizingABuiltInKeepsWhatItWouldDo() {
        let actions = HomeScene.relax.plan(for: Fixtures.devices).map(SceneAction.init(plan:))
        let sofa = lights.first { $0.name == "Sofa Lamp" }!
        let sofaAction = actions.first { $0.deviceID == sofa.id }
        #expect(sofaAction == SceneAction(deviceID: sofa.id, turnOn: true, brightness: 0.4, color: HomeScene.warmWhite))
    }

    @Test func persistsAndReadsBack() async throws {
        let repository = GRDBSceneRepository(database: try AppDatabase.inMemory())
        let scene = CustomScene.new(name: "Office", symbol: "desktopcomputer", tint: .blue, actions: [SceneAction(deviceID: "hue/1", turnOn: true, brightness: 0.5)], now: Date(timeIntervalSince1970: 1_000))
        try await repository.save(scene)
        var iterator = repository.observeAll().makeAsyncIterator()
        #expect(try await iterator.next() == [scene])
    }
}

struct DeviceRenameTests {
    @Test func customNameSurvivesRefreshAndClearsBackToTheDevicesName() async throws {
        let database = try AppDatabase.inMemory()
        let connections = GRDBConnectionRepository(database: database)
        let devices = GRDBDeviceRepository(database: database)
        try await connections.save(Fixtures.hueBridge)
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.hueBridge.id)
        let sofa = Fixtures.devices.first { $0.name == "Sofa Lamp" }!

        try await devices.rename(deviceID: sofa.id, to: "  Office Left  ")
        // A refresh brings the bridge's own name back in; the user's name must win.
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.hueBridge.id)
        #expect(try await devices.all().first { $0.id == sofa.id }?.name == "Office Left")

        try await devices.rename(deviceID: sofa.id, to: " ")
        #expect(try await devices.all().first { $0.id == sofa.id }?.name == "Sofa Lamp")
    }
}

struct DeviceInfoTests {
    private func light(archetype: String? = nil, model: String? = nil) -> Device {
        Device(connectionID: "c", nativeID: "1", name: "L", kind: .light, capabilities: [.power], state: DeviceState(isOn: true), info: DeviceInfo(model: model, archetype: archetype))
    }

    @Test func typeComesFromHueArchetypeOrMakerModel() {
        #expect(light(archetype: "hue_lightstrip").productType == .strip)
        #expect(light(archetype: "sultan_bulb").productType == .bulb)
        #expect(light(archetype: "floor_shade").productType == .floorLamp)
        #expect(light(model: "H617A").productType == .strip)
        #expect(light(model: "H6076").productType == .floorLamp)
        #expect(light(model: "L530").productType == .bulb)
        #expect(light().productType == .light)
    }

    @Test func goveeModelIsFoundInItsName() {
        #expect(GoveeModel.find(in: "Govee_H6076_1A2B") == "H6076")
        #expect(GoveeModel.find(in: "Govee H617A 3C4D") == "H617A")
        #expect(GoveeModel.find(in: "Desk Strip") == nil)
    }

    @Test func infoAndReportedNameSurviveStorage() async throws {
        let database = try AppDatabase.inMemory()
        try await GRDBConnectionRepository(database: database).save(Fixtures.hueBridge)
        let devices = GRDBDeviceRepository(database: database)
        let strip = Device(connectionID: Fixtures.hueBridge.id, nativeID: "9", name: "Hue lightstrip 1", kind: .light, capabilities: [.power], state: DeviceState(isOn: false), info: DeviceInfo(archetype: "hue_lightstrip"))
        try await devices.replaceDevices([strip], forConnection: Fixtures.hueBridge.id)
        try await devices.rename(deviceID: strip.id, to: "Desk Glow")
        let stored = try await devices.all().first
        #expect(stored?.name == "Desk Glow")
        #expect(stored?.reportedName == "Hue lightstrip 1")
        #expect(stored?.productType == .strip)
    }
}

struct TVModelTests {
    @Test func lgModelComesFromSystemInfo() {
        #expect(LGMessage.modelName(fromSystemInfo: Data(#"{"returnValue":true,"modelName":"OLED55C3PUA","receiverType":"dvb"}"#.utf8)) == "OLED55C3PUA")
        #expect(LGMessage.modelName(fromSystemInfo: nil) == nil)
    }

    @Test func modelIsKeptWhileTheTVAsleepCantReportIt() async throws {
        let database = try AppDatabase.inMemory()
        try await GRDBConnectionRepository(database: database).save(Fixtures.livingRoomTV)
        let devices = GRDBDeviceRepository(database: database)
        let awake = Device(connectionID: Fixtures.livingRoomTV.id, nativeID: "tv", name: "TV", kind: .tv, capabilities: [.power], state: DeviceState(isOn: true), info: DeviceInfo(model: "OLED55C3PUA"))
        try await devices.replaceDevices([awake], forConnection: Fixtures.livingRoomTV.id)
        let asleep = LGMessage.asleepDevice(connection: Fixtures.livingRoomTV, isOn: false)
        try await devices.replaceDevices([asleep], forConnection: Fixtures.livingRoomTV.id)
        #expect(try await devices.all().first?.info.model == "OLED55C3PUA")
    }
}
