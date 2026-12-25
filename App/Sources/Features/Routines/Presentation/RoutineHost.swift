import Foundation
import UIKit
#if targetEnvironment(macCatalyst)
import ServiceManagement
#endif

/// Keeps the Mac hub able to run routines on time and to watch the cameras: it stops App Nap from delaying timers and
/// the Mac from idle-sleeping (the display can still sleep). It also manages Open at Login.
@MainActor @Observable
final class RoutineHost {
    private(set) var opensAtLogin = false
    private(set) var loginNeedsApproval = false
    private var activity: (any NSObjectProtocol)?
    private var options: ProcessInfo.ActivityOptions?

    /// Routines keep the Mac awake always; cameras only while it's plugged in, so they don't drain a closed-up battery.
    func keepAwake(forRoutines hasRoutines: Bool, cameras hasCameras: Bool, isPluggedIn: Bool) {
        let needed: ProcessInfo.ActivityOptions? = if hasRoutines || (hasCameras && isPluggedIn) {
            [.userInitiated, .idleSystemSleepDisabled]
        } else if hasCameras {
            .userInitiatedAllowingIdleSystemSleep
        } else {
            nil
        }
        guard needed != options else { return }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = needed.map { ProcessInfo.processInfo.beginActivity(options: $0, reason: "Running HomeHub routines and watching the cameras") }
        options = needed
        Log.routines.info("Keeping the Mac awake: \(needed?.contains(.idleSystemSleepDisabled) == true, privacy: .public) (routines \(hasRoutines, privacy: .public), cameras \(hasCameras, privacy: .public), plugged in \(isPluggedIn, privacy: .public))")
    }

    #if targetEnvironment(macCatalyst)
    /// Follows the routines, the cameras and the charger until cancelled.
    func run(routines: any RoutineRepository, devices: any DeviceRepository) async {
        UIDevice.current.isBatteryMonitoringEnabled = true
        while !Task.isCancelled {
            let hasRoutines = ((try? await routines.all()) ?? []).contains(where: \.isEnabled)
            let hasCameras = ((try? await devices.all()) ?? []).contains { $0.capabilities.contains(.video) }
            // A Mac without a battery reports `unknown`.
            keepAwake(forRoutines: hasRoutines, cameras: hasCameras, isPluggedIn: UIDevice.current.batteryState != .unplugged)
            try? await Task.sleep(for: .seconds(30), tolerance: .seconds(10))
        }
    }
    #endif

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
