import Foundation
import Observation

/// Turns iCloud sync on or off for this device and shows how it's doing.
@MainActor @Observable
final class CloudSyncController {
    private static let enabledKey = "cloudSync.enabled"

    private let sync: CloudSync?
    private(set) var status: CloudSyncStatus = .off
    private(set) var isEnabled: Bool
    @ObservationIgnored private var lastFetch: ContinuousClock.Instant?

    /// False in builds that can't use iCloud, such as the portable Mac download.
    var isAvailable: Bool { sync != nil }

    init(sync: CloudSync?) {
        self.sync = sync
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func run() async {
        guard let sync else { return }
        if isEnabled { await sync.start() }
        for await status in sync.statuses { self.status = status }
    }

    func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled { await sync?.start() } else { await sync?.stop() }
    }

    /// On every return to the app, at most once a minute: pushes bring the rest.
    func fetchNow() async {
        guard isEnabled, lastFetch.map({ ContinuousClock.now - $0 > .seconds(60) }) ?? true else { return }
        lastFetch = .now
        await sync?.fetchNow()
    }
}
