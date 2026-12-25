import Foundation
import os

/// Runs routines on time, once, and keeps trying when a device doesn't answer.
///
/// - Wakes for the next scheduled time, and at least once a minute (picks up edits, clock and time-zone changes).
/// - On launch it looks back `grace`, so a run due just before a restart still happens.
/// - Each scheduled time runs at most once (`lastRunAt`), even if checks overlap.
/// - A run more than `grace` late (the Mac was asleep) is skipped and logged rather than surprising anyone hours later.
/// - Failed actions are retried after refreshing their connection, on the `retryDelays` schedule.
/// - Temperature routines read their sensors every `sensorInterval` and run when the reading crosses the threshold,
///   once per crossing. A reading that already meets the condition when HomeHub starts counts as a crossing.
/// - Motion routines listen to their cameras and run when motion starts, at most once per `motionCooldown`,
///   so a pet walking around doesn't switch things over and over.
/// - With `intelligence`, every camera is watched all the time: each visit is counted for the activity patterns, and
///   routines waiting for that label ("sees a dog") run, with the same cooldown.
actor RoutineRunner {
    private let routines: any RoutineRepository
    private let devices: any DeviceRepository
    private let connections: any ConnectionRepository
    private let hub: DeviceHub
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let grace: TimeInterval
    private let retryDelays: [Duration]
    private let sensorInterval: Duration
    private let motionCooldown: TimeInterval
    private let intelligence: CameraIntelligence?
    /// Whether each temperature routine's condition held at the last reading, to run only when it starts holding.
    private var temperatureMet: [Routine.ID: Bool] = [:]

    init(
        routines: any RoutineRepository,
        devices: any DeviceRepository,
        connections: any ConnectionRepository,
        hub: DeviceHub,
        calendar: Calendar = .current,
        grace: TimeInterval = 10 * 60,
        retryDelays: [Duration] = [.seconds(20), .seconds(60), .seconds(180)],
        sensorInterval: Duration = .seconds(60),
        motionCooldown: TimeInterval = 5 * 60,
        intelligence: CameraIntelligence? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.intelligence = intelligence
        self.sensorInterval = sensorInterval
        self.motionCooldown = motionCooldown
        self.routines = routines
        self.devices = devices
        self.connections = connections
        self.hub = hub
        self.calendar = calendar
        self.grace = grace
        self.retryDelays = retryDelays
        self.now = now
    }

    func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.runSchedule() }
            group.addTask { await self.watchTemperatures() }
            group.addTask { await self.watchMotion() }
            group.addTask { await self.watchCameras() }
            if let intelligence = self.intelligence {
                group.addTask {
                    while !Task.isCancelled {
                        await intelligence.prune()
                        try? await Task.sleep(for: .seconds(6 * 60 * 60), tolerance: .seconds(10 * 60))
                    }
                }
            }
        }
    }

    private func runSchedule() async {
        Log.routines.info("Routine runner started")
        var lastCheck = now().addingTimeInterval(-grace)
        while !Task.isCancelled {
            let enabled = ((try? await routines.all()) ?? []).filter(\.isEnabled)
            let next = enabled.compactMap { $0.nextFire(after: lastCheck, calendar: calendar) }.min()
            if let next { Log.routines.debug("Next routine at \(next, privacy: .public)") }
            let wait = min(max(next.map { $0.timeIntervalSince(now()) } ?? 60, 0.5), 60)
            // Precise when a routine is near; otherwise the minute check can wait for the system to be awake anyway.
            let isNear = next.map { $0.timeIntervalSince(now()) < 70 } ?? false
            try? await Task.sleep(for: .seconds(wait), tolerance: isNear ? .zero : .seconds(5))
            let current = now()
            // Not awaited: a routine still retrying a device must not hold up the next check.
            let window = (lastCheck, current)
            Task { await self.runDue(since: window.0, until: window.1) }
            lastCheck = current
        }
    }

    /// Starts every enabled routine scheduled in `(start, end]` that hasn't run for that time yet.
    /// Routines run concurrently, so one slow device doesn't delay another routine. Returns the ones started.
    @discardableResult
    func runDue(since start: Date, until end: Date) async -> [Routine] {
        let all = (try? await routines.all()) ?? []
        var due: [Routine] = []
        for routine in all where routine.isEnabled {
            guard let fire = routine.fireTime(after: start, upTo: end, calendar: calendar) else { continue }
            if let lastRun = routine.lastRunAt, lastRun >= fire { continue }
            guard end.timeIntervalSince(fire) <= grace else {
                Log.routines.error("Skipped '\(routine.name, privacy: .public)': due \(fire, privacy: .public), \(Int(end.timeIntervalSince(fire) / 60)) min late (this device was asleep or HomeHub wasn't running)")
                continue
            }
            // Claim the run before acting, so an overlapping check can't start it twice.
            try? await routines.markRan(id: routine.id, at: end, failures: 0)
            due.append(routine)
        }
        await withTaskGroup(of: Void.self) { group in
            for routine in due { group.addTask { await self.execute(routine) } }
        }
        return due
    }

    private func watchTemperatures() async {
        while !Task.isCancelled {
            await checkTemperatures()
            try? await Task.sleep(for: sensorInterval, tolerance: sensorInterval / 10)
        }
    }

    /// Reads the sensors that enabled temperature routines watch, then runs the routines whose condition just started holding.
    @discardableResult
    func checkTemperatures() async -> [Routine] {
        let watching = ((try? await routines.all()) ?? []).filter { $0.isEnabled && $0.temperature != nil }
        guard !watching.isEmpty else { return [] }
        let sensorIDs = Set(watching.compactMap(\.temperature?.sensorID))
        let before = (try? await devices.all()) ?? []
        for id in Set(before.filter { sensorIDs.contains($0.id) }.map(\.connectionID)) {
            if let connection = try? await connections.connection(id: id) { await hub.refresh(connection) }
        }
        let readings = Dictionary(((try? await devices.all()) ?? []).compactMap { device in
            sensorIDs.contains(device.id) && device.state.isReachable ? device.state.climate?.celsius.map { (device.id, $0) } : nil
        }) { first, _ in first }
        return await evaluate(readings)
    }

    /// Runs each enabled temperature routine, active today, whose condition holds now but didn't at the last reading.
    @discardableResult
    func evaluate(_ readings: [Device.ID: Double]) async -> [Routine] {
        let all = (try? await routines.all()) ?? []
        let today = calendar.component(.weekday, from: now())
        var due: [Routine] = []
        for routine in all where routine.isEnabled {
            guard let trigger = routine.temperature, let reading = readings[trigger.sensorID] else { continue }
            let met = trigger.isMet(by: reading)
            let wasMet = temperatureMet[routine.id]
            temperatureMet[routine.id] = met
            guard met, wasMet != true, routine.weekdays.contains(today) else { continue }
            Log.routines.info("'\(routine.name, privacy: .public)': \(reading, privacy: .public) °C is \(trigger.isAbove ? "above" : "below", privacy: .public) \(trigger.celsius, privacy: .public) °C")
            try? await routines.markRan(id: routine.id, at: now(), failures: 0)
            due.append(routine)
        }
        await withTaskGroup(of: Void.self) { group in
            for routine in due { group.addTask { await self.execute(routine) } }
        }
        return due
    }

    /// Keeps one motion subscription per camera that an enabled routine waits for any motion on.
    private func watchMotion() async {
        await keepOneTask(per: {
            Set(((try? await self.routines.all()) ?? []).filter { $0.isEnabled && $0.motion?.label == nil }.compactMap(\.motion?.cameraID))
        }) { await self.watchCamera($0) }
    }

    /// Has Vision watch every camera.
    private func watchCameras() async {
        guard let intelligence else { return }
        await keepOneTask(per: {
            Set(((try? await self.devices.all()) ?? []).filter { $0.capabilities.contains(.video) }.map(\.id))
        }) { id in
            guard let camera = ((try? await self.devices.all()) ?? []).first(where: { $0.id == id }) else { return }
            await intelligence.watch(camera, also: { await self.labels(awaitedOn: id) }) { label in
                // Not awaited: a routine still retrying a device must not hold up the watching.
                Task { await self.sighted(label, on: id) }
            }
        }
    }

    /// Runs `body` for each camera `wanted` lists, until it's no longer there; checks for changes every minute.
    private func keepOneTask(per wanted: () async -> Set<Device.ID>, body: @escaping @Sendable (Device.ID) async -> Void) async {
        var tasks: [Device.ID: Task<Void, Never>] = [:]
        while !Task.isCancelled {
            let cameras = await wanted()
            for (id, task) in tasks where !cameras.contains(id) {
                task.cancel()
                tasks[id] = nil
            }
            for id in cameras where tasks[id] == nil {
                tasks[id] = Task { await body(id) }
            }
            try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
        }
        for task in tasks.values { task.cancel() }
    }

    /// Listens to one camera, subscribing again (with growing pauses) whenever it stops answering.
    private func watchCamera(_ id: Device.ID) async {
        var failures = 0
        var isMoving = false
        while !Task.isCancelled {
            if let camera = ((try? await devices.all()) ?? []).first(where: { $0.id == id }) {
                do {
                    for try await isMotion in try await hub.motionEvents(of: camera) {
                        failures = 0
                        guard isMotion != isMoving else { continue }
                        isMoving = isMotion
                        Log.camera.notice("'\(camera.name, privacy: .public)' motion \(isMotion ? "started" : "stopped", privacy: .public)")
                        guard isMotion else { continue }
                        await motionStarted(on: id)
                    }
                } catch {
                    isMoving = false
                    failures += 1
                    Log.routines.error("Motion from '\(camera.name, privacy: .public)' stopped (\(failures)): \(String(describing: error), privacy: .public)")
                }
            }
            try? await Task.sleep(for: .seconds(min(300, 5 << min(failures, 6))))
        }
    }

    /// Runs each enabled motion routine for this camera that's active today and hasn't run within the cooldown.
    @discardableResult
    func motionStarted(on cameraID: Device.ID) async -> [Routine] {
        let all = (try? await routines.all()) ?? []
        let current = now()
        let today = calendar.component(.weekday, from: current)
        var due: [Routine] = []
        for routine in all where routine.isEnabled && routine.motion?.cameraID == cameraID && routine.motion?.label == nil && routine.weekdays.contains(today) {
            if let lastRun = routine.lastRunAt, current.timeIntervalSince(lastRun) < motionCooldown { continue }
            Log.routines.info("'\(routine.name, privacy: .public)': motion")
            try? await routines.markRan(id: routine.id, at: current, failures: 0)
            due.append(routine)
        }
        await withTaskGroup(of: Void.self) { group in
            for routine in due { group.addTask { await self.execute(routine) } }
        }
        return due
    }

    /// Runs each enabled routine waiting for `label` on this camera that's active today and outside the cooldown.
    @discardableResult
    func sighted(_ label: String, on cameraID: Device.ID) async -> [Routine] {
        let all = (try? await routines.all()) ?? []
        let current = now()
        let today = calendar.component(.weekday, from: current)
        var due: [Routine] = []
        for routine in all where routine.isEnabled && routine.motion?.cameraID == cameraID && routine.motion?.label == label && routine.weekdays.contains(today) {
            if let lastRun = routine.lastRunAt, current.timeIntervalSince(lastRun) < motionCooldown { continue }
            Log.routines.info("'\(routine.name, privacy: .public)': saw \(label, privacy: .public)")
            try? await routines.markRan(id: routine.id, at: current, failures: 0)
            due.append(routine)
        }
        await withTaskGroup(of: Void.self) { group in
            for routine in due { group.addTask { await self.execute(routine) } }
        }
        return due
    }

    private func labels(awaitedOn cameraID: Device.ID) async -> Set<String> {
        Set(((try? await routines.all()) ?? []).filter { $0.isEnabled && $0.motion?.cameraID == cameraID }.compactMap(\.motion?.label))
    }

    func execute(_ routine: Routine) async {
        let started = ContinuousClock.now
        Log.routines.info("Running '\(routine.name, privacy: .public)' (\(routine.actions.count) actions)")
        var pending = routine.actions
        var attempt = 0
        while true {
            pending = await attemptActions(pending, of: routine)
            guard !pending.isEmpty, attempt < retryDelays.count, !Task.isCancelled else { break }
            Log.routines.info("'\(routine.name, privacy: .public)': \(pending.count) actions failed; retry \(attempt + 1) of \(self.retryDelays.count) in \(String(describing: self.retryDelays[attempt]), privacy: .public)")
            try? await Task.sleep(for: retryDelays[attempt])
            attempt += 1
            await refreshConnections(of: pending)
        }
        let failures = pending.count
        if failures == 0 {
            Log.routines.info("'\(routine.name, privacy: .public)' done: all \(routine.actions.count) actions succeeded in \(started.elapsedMilliseconds) ms")
        } else {
            Log.routines.error("'\(routine.name, privacy: .public)' finished with \(failures) of \(routine.actions.count) actions failing after \(attempt) retries")
        }
        try? await routines.markRan(id: routine.id, at: now(), failures: failures)
    }

    /// Returns the actions that didn't succeed.
    private func attemptActions(_ actions: [RoutineAction], of routine: Routine) async -> [RoutineAction] {
        let known = Dictionary(((try? await devices.all()) ?? []).map { ($0.id, $0) }) { first, _ in first }
        return await withTaskGroup(of: RoutineAction?.self) { group in
            for action in actions {
                group.addTask { [hub] in
                    guard let device = known[action.deviceID] else {
                        Log.routines.error("'\(routine.name, privacy: .public)': device \(action.deviceID, privacy: .public) no longer exists")
                        return action
                    }
                    do {
                        try await hub.send(.setPower(action.turnOn), to: device)
                        return nil
                    } catch {
                        return action
                    }
                }
            }
            var failed: [RoutineAction] = []
            for await action in group { if let action { failed.append(action) } }
            return failed
        }
    }

    /// A device that failed may have changed address or dropped its session; re-reading its connection rebuilds both.
    private func refreshConnections(of actions: [RoutineAction]) async {
        let known = Dictionary(((try? await devices.all()) ?? []).map { ($0.id, $0) }) { first, _ in first }
        let ids = Set(actions.compactMap { known[$0.deviceID]?.connectionID })
        for id in ids {
            if let connection = try? await connections.connection(id: id) { await hub.refresh(connection) }
        }
    }
}
