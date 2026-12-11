import Foundation
#if targetEnvironment(macCatalyst)
import ServiceManagement
#endif

/// Keeps the Mac hub able to run routines on time: while any routine is enabled it stops App Nap from delaying
/// timers and stops the Mac idle-sleeping (the display can still sleep). It also manages Open at Login.
@MainActor @Observable
final class RoutineHost {
    private(set) var opensAtLogin = false
    private(set) var loginNeedsApproval = false
    private var activity: (any NSObjectProtocol)?

    func keepAwake(_ needed: Bool) {
        if needed, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Running HomeHub routines on schedule"
            )
            Log.routines.info("Keeping the Mac awake for routines")
        } else if !needed, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
            Log.routines.info("No enabled routines; the Mac may sleep normally")
        }
    }

    #if targetEnvironment(macCatalyst)
    func readLoginStatus() {
        let status = SMAppService.mainApp.status
        opensAtLogin = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.routines.error("Open at Login \(enabled ? "on" : "off", privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
        readLoginStatus()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
    #endif
}
