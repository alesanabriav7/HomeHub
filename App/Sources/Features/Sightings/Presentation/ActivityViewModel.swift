import Foundation
import Observation
import os

/// One camera's activity patterns and watch list, kept current as visits arrive (from this Mac or through iCloud).
@MainActor
@Observable
final class ActivityViewModel {
    let cameraID: Device.ID
    private(set) var days: [ActivityDay] = []
    private(set) var watchList: WatchList
    private(set) var hasLoaded = false
    private(set) var catalog: [String] = []
    /// The newest proof first: what was seen, with its picture loaded on demand.
    private(set) var evidence: [SightingEvidence] = []
    var errorMessage: String?

    private let services: SightingServices
    private let calendar: Calendar
    private let now: () -> Date

    init(cameraID: Device.ID, services: SightingServices, calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = { .now }) {
        self.cameraID = cameraID
        self.services = services
        self.calendar = calendar
        self.now = now
        watchList = .standard(for: cameraID)
    }

    /// One pattern per watched label, most active first.
    var patterns: [ActivityPattern] {
        watchList.labels
            .map { ActivityPattern(label: $0.label, days: days, now: now(), calendar: calendar) }
            .sorted { ($0.total, $1.label) > ($1.total, $0.label) }
    }

    var hasActivity: Bool { patterns.contains { $0.total > 0 } }

    func observe() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.observeDays() }
            group.addTask { await self.observeWatchList() }
            group.addTask { await self.observeEvidence() }
        }
    }

    private func observeEvidence() async {
        do {
            for try await evidence in services.repository.observeEvidence(cameraID: cameraID, limit: 24) {
                self.evidence = evidence
            }
        } catch {
            Log.camera.error("Watching sighting pictures failed: \(String(describing: error), privacy: .public)")
        }
    }

    func snapshot(for evidence: SightingEvidence) async -> Data? {
        try? await services.repository.snapshot(evidenceID: evidence.id)
    }

    /// "Not a dog": the visit leaves the pattern and its picture is deleted.
    func dismiss(_ evidence: SightingEvidence) async {
        do {
            try await services.repository.dismiss(evidence)
        } catch {
            Log.camera.error("Removing a sighting failed: \(String(describing: error), privacy: .public)")
            errorMessage = String(localized: "Couldn't remove that sighting. Try again.")
        }
    }

    private func observeDays() async {
        do {
            for try await days in services.repository.observeDays(cameraID: cameraID) {
                self.days = days
                hasLoaded = true
            }
        } catch {
            Log.camera.error("Watching activity failed: \(String(describing: error), privacy: .public)")
            errorMessage = String(localized: "Couldn't load this camera's activity.")
            hasLoaded = true
        }
    }

    private func observeWatchList() async {
        do {
            for try await list in services.repository.observeWatchList(cameraID: cameraID) { watchList = list }
        } catch {
            Log.camera.error("Watching the watch list failed: \(String(describing: error), privacy: .public)")
        }
    }

    func loadCatalog() async {
        guard catalog.isEmpty else { return }
        catalog = await services.catalog()
    }

    func add(_ label: String) async {
        guard !watchList.labels.contains(where: { $0.label == label }) else { return }
        var list = watchList
        list.labels.append(WatchedLabel(label: label, notifies: false))
        await save(list)
    }

    func remove(_ label: String) async {
        var list = watchList
        list.labels.removeAll { $0.label == label }
        await save(list)
    }

    func setNotifies(_ notifies: Bool, for label: String) async {
        var list = watchList
        guard let index = list.labels.firstIndex(where: { $0.label == label }) else { return }
        list.labels[index].notifies = notifies
        if notifies { await services.requestNotifications() }
        await save(list)
    }

    private func save(_ list: WatchList) async {
        watchList = list
        do {
            try await services.repository.save(list)
        } catch {
            Log.camera.error("Saving the watch list failed: \(String(describing: error), privacy: .public)")
            errorMessage = String(localized: "Couldn't save what this camera watches for. Try again.")
        }
    }
}
