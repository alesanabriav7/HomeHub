import Foundation
import UserNotifications

/// Posts "Dog in Living Room" when a watched label set to notify is seen. It watches the activity itself, so it works
/// the same on the Mac that saw it and on an iPhone that receives the visit through iCloud.
nonisolated struct SightingNotifier: Sendable {
    let sightings: any SightingRepository
    let devices: any DeviceRepository
    /// Visits older than this (an iPhone catching up after a while) don't notify.
    var freshness: TimeInterval = 15 * 60
    var now: @Sendable () -> Date = { .now }

    /// HomeHub stays open on the Mac hub, so its notifications show as banners even while it's in front.
    static let foregroundPresenter = ForegroundPresenter()

    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func run() async {
        UNUserNotificationCenter.current().delegate = Self.foregroundPresenter
        // The first reading is the baseline: what was already there when HomeHub opened never notifies.
        var lastSeen: [String: Date]?
        do {
            for try await days in sightings.observeAllDays() {
                let current = Dictionary(days.map { ($0.id, $0.lastSeenAt) }) { first, _ in first }
                defer { lastSeen = current }
                guard let previous = lastSeen else { continue }
                let fresh = days.filter { day in
                    (previous[day.id].map { day.lastSeenAt > $0 } ?? true) && now().timeIntervalSince(day.lastSeenAt) < freshness
                }
                guard !fresh.isEmpty else { continue }
                await notify(fresh)
            }
        } catch {
            Log.camera.error("Watching sightings for notifications stopped: \(String(describing: error), privacy: .public)")
        }
    }

    private func notify(_ days: [ActivityDay]) async {
        let lists = Dictionary(((try? await sightings.allWatchLists()) ?? []).map { ($0.cameraID, $0) }) { first, _ in first }
        let names = Dictionary(((try? await devices.all()) ?? []).map { ($0.id, $0.name) }) { first, _ in first }
        for day in days {
            let list = lists[day.cameraID] ?? .standard(for: day.cameraID)
            guard list.labels.contains(where: { $0.label == day.label && $0.notifies }) else { continue }
            let content = UNMutableNotificationContent()
            let place = names[day.cameraID] ?? String(localized: "Camera")
            content.title = String(localized: "\(SightingLabel.displayName(day.label)) in \(place)")
            content.body = String(localized: "Seen at \(day.lastSeenAt.formatted(date: .omitted, time: .shortened))")
            content.sound = .default
            content.threadIdentifier = day.cameraID
            // One notification per visit: the same label and camera replace the last one instead of piling up.
            let request = UNNotificationRequest(identifier: "\(day.cameraID)|\(day.label)", content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
}

nonisolated final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
