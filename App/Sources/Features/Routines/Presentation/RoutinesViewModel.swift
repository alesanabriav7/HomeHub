import Foundation
import Observation

@MainActor @Observable
final class RoutinesViewModel {
    private(set) var routines: [Routine] = []
    private(set) var devices: [Device] = []
    private(set) var sensors: [Device] = []
    private(set) var cameras: [Device] = []
    /// What each camera watches for, so a routine can wait for any of it ("sees a dog").
    private(set) var watchedLabels: [Device.ID: [String]] = [:]
    private(set) var hasLoaded = false
    var errorMessage: String?

    private let repository: any RoutineRepository
    private let deviceRepository: any DeviceRepository
    private let runner: RoutineRunner
    private let sightings: (any SightingRepository)?

    init(repository: any RoutineRepository, devices: any DeviceRepository, runner: RoutineRunner, sightings: (any SightingRepository)? = nil) {
        self.repository = repository
        self.deviceRepository = devices
        self.runner = runner
        self.sightings = sightings
    }

    func observe() async {
        do {
            let all = try await deviceRepository.all()
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            devices = all.filter { $0.capabilities.contains(.power) }
            sensors = all.filter { $0.capabilities.contains(.temperature) }
            cameras = all.filter { $0.capabilities.contains(.motion) }
            if let sightings {
                for camera in cameras {
                    watchedLabels[camera.id] = ((try? await sightings.watchList(cameraID: camera.id)) ?? .standard(for: camera.id)).labels.map(\.label)
                }
            }
            for try await routines in repository.observeAll() {
                self.routines = routines
                hasLoaded = true
            }
        } catch {
            Log.routines.error("Observing routines failed: \(String(describing: error), privacy: .public)")
            errorMessage = String(localized: "Routines couldn't be loaded. Restart HomeHub.")
        }
    }

    func device(id: Device.ID) -> Device? { devices.first { $0.id == id } ?? sensors.first { $0.id == id } ?? cameras.first { $0.id == id } }

    func save(_ routine: Routine) async {
        do {
            try await repository.save(routine)
            Log.routines.info("Saved '\(routine.name, privacy: .public)' (\(routine.motion != nil ? "motion" : routine.temperature == nil ? "at \(routine.hour):\(routine.minute)" : "temperature", privacy: .public)), \(routine.actions.count) actions, enabled \(routine.isEnabled)")
        } catch {
            errorMessage = String(localized: "The routine couldn't be saved. Try again.")
        }
    }

    func setEnabled(_ enabled: Bool, for routine: Routine) async {
        var updated = routine
        updated.isEnabled = enabled
        await save(updated)
    }

    func delete(_ routine: Routine) async {
        do {
            try await repository.delete(id: routine.id)
        } catch {
            errorMessage = String(localized: "The routine couldn't be deleted. Try again.")
        }
    }

    func runNow(_ routine: Routine) async {
        await runner.execute(routine)
    }
}
