import Foundation

/// Turns devices on or off at a time of day, when a sensor crosses a temperature, or when a camera sees motion, on chosen weekdays.
/// Runs on whichever device hosts the hub (the Mac).
nonisolated struct Routine: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var name: String
    var isEnabled: Bool
    var hour: Int
    var minute: Int
    /// `Calendar` weekdays: 1 = Sunday … 7 = Saturday.
    var weekdays: Set<Int>
    var actions: [RoutineAction]
    var lastRunAt: Date?
    /// Actions that still failed after every retry on the last run; 0 means everything worked.
    var lastRunFailures: Int?
    /// Set for temperature routines, which ignore `hour` and `minute` and use `weekdays` as the days they're active.
    var temperature: TemperatureTrigger?
    /// Set for motion routines, which, like temperature routines, ignore `hour` and `minute`.
    var motion: MotionTrigger?

    static let everyDay: Set<Int> = Set(1...7)

    static func new(name: String = "", hour: Int = 19, minute: Int = 0, weekdays: Set<Int> = everyDay, actions: [RoutineAction] = []) -> Routine {
        Routine(id: UUID().uuidString, name: name, isEnabled: true, hour: hour, minute: minute, weekdays: weekdays, actions: actions, lastRunAt: nil, lastRunFailures: nil)
    }

    var isValid: Bool { !weekdays.isEmpty && !actions.isEmpty && temperature?.sensorID.isEmpty != true && motion?.cameraID.isEmpty != true }

    /// The first time this routine fires strictly after `date`. Temperature and motion routines have no scheduled time.
    func nextFire(after date: Date, calendar: Calendar) -> Date? {
        guard temperature == nil, motion == nil else { return nil }
        let startOfDay = calendar.startOfDay(for: date)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfDay),
                  weekdays.contains(calendar.component(.weekday, from: day)),
                  let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                  fire > date
            else { continue }
            return fire
        }
        return nil
    }

    /// A scheduled time in `(start, end]`, if one exists. Used to decide whether to run on this tick.
    func fireTime(after start: Date, upTo end: Date, calendar: Calendar) -> Date? {
        guard let fire = nextFire(after: start, calendar: calendar), fire <= end else { return nil }
        return fire
    }
}

/// Fires when a sensor's reading crosses `celsius`, upward (`isAbove`) or downward.
nonisolated struct TemperatureTrigger: Hashable, Codable, Sendable {
    var sensorID: Device.ID
    var isAbove: Bool
    var celsius: Double

    func isMet(by reading: Double) -> Bool {
        isAbove ? reading > celsius : reading < celsius
    }
}

/// Fires when a camera starts seeing motion, or, with a label, when it recognizes that (a dog, a person…).
nonisolated struct MotionTrigger: Hashable, Codable, Sendable {
    var cameraID: Device.ID
    /// A Vision label such as "dog". Nil runs on any motion.
    var label: String? = nil
}

nonisolated struct RoutineAction: Hashable, Codable, Sendable {
    var deviceID: Device.ID
    var turnOn: Bool
}

nonisolated protocol RoutineRepository: Sendable {
    func observeAll() -> any AsyncSequence<[Routine], any Error>
    func all() async throws -> [Routine]
    func save(_ routine: Routine) async throws
    func delete(id: Routine.ID) async throws
    func markRan(id: Routine.ID, at date: Date, failures: Int) async throws
}
