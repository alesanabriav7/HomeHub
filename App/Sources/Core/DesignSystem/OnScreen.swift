import SwiftUI

extension EnvironmentValues {
    /// Whether someone could be looking at the app. Live video, polling and animations stop while it's false.
    @Entry var isOnScreen = true
}

/// Sets `isOnScreen`. On iPhone and iPad that's the foreground. A Mac app stays active while its window is covered,
/// minimized, hidden, on another Space or behind the lock screen, so there it follows the window itself.
struct OnScreenTracking: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    #if targetEnvironment(macCatalyst)
    @State private var isCovered = false
    @State private var isAway = false

    func body(content: Content) -> some View {
        content
            .environment(\.isOnScreen, !isAway)
            .task {
                // A window that opens hidden never changes its occlusion, and there's none to ask until it's open.
                try? await Task.sleep(for: .seconds(2))
                isCovered = !MacWindows.isAnyVisible
            }
            .onReceive(NotificationCenter.default.publisher(for: MacWindows.occlusionDidChange)) { _ in
                isCovered = !MacWindows.isAnyVisible
            }
            .task(id: isHidden) {
                // Passing through another Space or window shouldn't drop the video and connect again.
                if isHidden { try? await Task.sleep(for: .seconds(5)) }
                if !Task.isCancelled { isAway = isHidden }
            }
    }

    private var isHidden: Bool { isCovered || scenePhase == .background }
    #else
    func body(content: Content) -> some View {
        content.environment(\.isOnScreen, scenePhase != .background)
    }
    #endif
}

#if targetEnvironment(macCatalyst)
/// AppKit's window occlusion, which Mac Catalyst has no API of its own for.
private enum MacWindows {
    static let occlusionDidChange = Notification.Name("NSWindowDidChangeOcclusionStateNotification")
    /// `NSWindow.OcclusionState.visible`
    private static let visible: UInt = 1 << 1

    /// True when it can't tell, so the app never goes quiet by mistake.
    static var isAnyVisible: Bool {
        guard let application = NSClassFromString("NSApplication") as AnyObject?,
              let windows = application.value(forKeyPath: "sharedApplication.windows") as? [NSObject], !windows.isEmpty
        else { return true }
        return windows.contains { window in
            (window.value(forKey: "occlusionState") as? UInt).map { $0 & visible != 0 } ?? true
        }
    }
}
#endif
