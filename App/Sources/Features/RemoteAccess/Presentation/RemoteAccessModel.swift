import Foundation
import Network
import Observation

/// On the iPhone and iPad: keeps the remote access status current and switches the home's route when it changes.
@MainActor @Observable
final class RemoteAccessModel {
    private(set) var status: RemoteAccessStatus = .notSetUp
    private(set) var isChecking = false
    /// Tailscale is connected on this device.
    private(set) var hasTailscale = false

    private let monitor: RemoteAccessMonitor
    private let hub: DeviceHub

    init(monitor: RemoteAccessMonitor, hub: DeviceHub) {
        self.monitor = monitor
        self.hub = hub
    }

    /// Checks now, then on every network change and every 30 seconds, until cancelled. Run it while in the foreground.
    func run() async {
        await check()
        for await _ in NetworkInterfaces.changes(every: .seconds(30)) { await check() }
    }

    func check() async {
        isChecking = true
        defer { isChecking = false }
        let (status, routeChanged) = await monitor.check()
        self.status = status
        hasTailscale = NetworkInterfaces.snapshot().tailnetAddress != nil
        guard routeChanged else { return }
        await hub.forgetAll()
        _ = try? await hub.refreshAll()
    }
}
