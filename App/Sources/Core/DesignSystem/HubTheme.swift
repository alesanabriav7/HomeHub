import SwiftUI
import UIKit

/// A backdrop palette plus the accent that goes with it. One is chosen for light mode and one for dark.
struct HubTheme: Identifiable, Equatable {
    let id: String
    let name: LocalizedStringResource
    let isDark: Bool
    /// 3×3 mesh, row by row from the top-left.
    let mesh: [Color]
    let accent: Color

    static let defaultLight = "sunset"
    static let defaultDark = "twilight"

    static func named(_ id: String, dark: Bool) -> HubTheme {
        let pool = dark ? darkThemes : lightThemes
        return pool.first { $0.id == id } ?? pool[0]
    }

    static let lightThemes: [HubTheme] = [
        HubTheme(id: "sunset", name: "Sunset", isDark: false, mesh: [
            rgb(0.78, 0.66, 1.00), rgb(1.00, 0.74, 0.70), rgb(1.00, 0.88, 0.62),
            rgb(0.86, 0.72, 1.00), rgb(0.97, 0.86, 0.94), rgb(1.00, 0.80, 0.66),
            rgb(0.66, 0.86, 1.00), rgb(0.80, 0.78, 1.00), rgb(0.96, 0.74, 0.94),
        ], accent: rgb(0.62, 0.29, 0.96)),
        HubTheme(id: "lagoon", name: "Lagoon", isDark: false, mesh: [
            rgb(0.62, 0.90, 0.92), rgb(0.70, 0.84, 1.00), rgb(0.78, 0.96, 0.86),
            rgb(0.66, 0.86, 0.98), rgb(0.90, 0.97, 0.98), rgb(0.72, 0.92, 0.90),
            rgb(0.60, 0.78, 1.00), rgb(0.74, 0.94, 0.96), rgb(0.66, 0.88, 0.84),
        ], accent: rgb(0.00, 0.52, 0.72)),
        HubTheme(id: "blossom", name: "Blossom", isDark: false, mesh: [
            rgb(1.00, 0.78, 0.86), rgb(1.00, 0.86, 0.78), rgb(1.00, 0.92, 0.82),
            rgb(0.98, 0.80, 0.92), rgb(1.00, 0.94, 0.95), rgb(1.00, 0.82, 0.80),
            rgb(0.92, 0.80, 1.00), rgb(1.00, 0.84, 0.90), rgb(1.00, 0.76, 0.82),
        ], accent: rgb(0.86, 0.22, 0.50)),
        HubTheme(id: "meadow", name: "Meadow", isDark: false, mesh: [
            rgb(0.80, 0.96, 0.74), rgb(0.94, 0.98, 0.72), rgb(0.76, 0.92, 1.00),
            rgb(0.74, 0.94, 0.82), rgb(0.95, 0.99, 0.92), rgb(0.86, 0.96, 0.78),
            rgb(0.70, 0.90, 0.86), rgb(0.82, 0.94, 0.98), rgb(0.88, 0.98, 0.80),
        ], accent: rgb(0.16, 0.56, 0.30)),
        HubTheme(id: "amber", name: "Amber", isDark: false, mesh: [
            rgb(1.00, 0.80, 0.56), rgb(1.00, 0.70, 0.46), rgb(1.00, 0.86, 0.60),
            rgb(1.00, 0.76, 0.58), rgb(1.00, 0.93, 0.84), rgb(1.00, 0.66, 0.44),
            rgb(0.98, 0.72, 0.52), rgb(1.00, 0.84, 0.66), rgb(0.96, 0.62, 0.42),
        ], accent: rgb(0.86, 0.40, 0.04)),
        HubTheme(id: "slate", name: "Slate", isDark: false, mesh: [
            rgb(0.80, 0.84, 0.89), rgb(0.86, 0.88, 0.91), rgb(0.76, 0.81, 0.87),
            rgb(0.84, 0.87, 0.90), rgb(0.94, 0.95, 0.96), rgb(0.80, 0.84, 0.88),
            rgb(0.74, 0.79, 0.85), rgb(0.86, 0.88, 0.91), rgb(0.78, 0.82, 0.87),
        ], accent: rgb(0.20, 0.34, 0.50)),
        HubTheme(id: "graphite", name: "Graphite", isDark: false, mesh: [
            rgb(0.84, 0.84, 0.85), rgb(0.89, 0.89, 0.90), rgb(0.82, 0.82, 0.83),
            rgb(0.88, 0.88, 0.89), rgb(0.95, 0.95, 0.95), rgb(0.85, 0.85, 0.86),
            rgb(0.80, 0.80, 0.81), rgb(0.88, 0.88, 0.89), rgb(0.83, 0.83, 0.84),
        ], accent: rgb(0.22, 0.22, 0.25)),
        HubTheme(id: "sandstone", name: "Sandstone", isDark: false, mesh: [
            rgb(0.89, 0.85, 0.78), rgb(0.92, 0.89, 0.83), rgb(0.86, 0.82, 0.74),
            rgb(0.90, 0.87, 0.81), rgb(0.96, 0.94, 0.91), rgb(0.88, 0.84, 0.77),
            rgb(0.84, 0.80, 0.73), rgb(0.91, 0.88, 0.82), rgb(0.86, 0.81, 0.73),
        ], accent: rgb(0.52, 0.38, 0.20)),
    ]

    static let darkThemes: [HubTheme] = [
        HubTheme(id: "twilight", name: "Twilight", isDark: true, mesh: [
            rgb(0.20, 0.08, 0.42), rgb(0.36, 0.09, 0.27), rgb(0.40, 0.20, 0.06),
            rgb(0.18, 0.07, 0.36), rgb(0.10, 0.07, 0.16), rgb(0.34, 0.12, 0.16),
            rgb(0.04, 0.18, 0.34), rgb(0.12, 0.09, 0.32), rgb(0.26, 0.06, 0.30),
        ], accent: rgb(0.78, 0.56, 1.00)),
        HubTheme(id: "abyss", name: "Abyss", isDark: true, mesh: [
            rgb(0.02, 0.12, 0.26), rgb(0.02, 0.22, 0.30), rgb(0.04, 0.10, 0.20),
            rgb(0.03, 0.16, 0.24), rgb(0.03, 0.06, 0.12), rgb(0.02, 0.20, 0.24),
            rgb(0.06, 0.08, 0.26), rgb(0.02, 0.14, 0.22), rgb(0.00, 0.26, 0.28),
        ], accent: rgb(0.36, 0.86, 0.86)),
        HubTheme(id: "ember", name: "Ember", isDark: true, mesh: [
            rgb(0.30, 0.10, 0.04), rgb(0.40, 0.18, 0.04), rgb(0.26, 0.06, 0.06),
            rgb(0.22, 0.08, 0.06), rgb(0.10, 0.06, 0.05), rgb(0.36, 0.14, 0.06),
            rgb(0.28, 0.06, 0.10), rgb(0.18, 0.08, 0.04), rgb(0.34, 0.20, 0.04),
        ], accent: rgb(1.00, 0.66, 0.30)),
        HubTheme(id: "aurora", name: "Aurora", isDark: true, mesh: [
            rgb(0.02, 0.24, 0.18), rgb(0.10, 0.10, 0.30), rgb(0.02, 0.28, 0.22),
            rgb(0.06, 0.16, 0.24), rgb(0.04, 0.07, 0.10), rgb(0.16, 0.08, 0.30),
            rgb(0.02, 0.20, 0.14), rgb(0.12, 0.06, 0.26), rgb(0.04, 0.22, 0.26),
        ], accent: rgb(0.45, 0.95, 0.66)),
    ]

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
}

/// User appearance choices, persisted in UserDefaults (not secrets, so AppStorage is fine).
enum HubAppearanceKey {
    static let scheme = "appearance.scheme"          // auto | light | dark
    static let style = "appearance.style"            // glass | classic
    static let cardMaterial = "appearance.cardMaterial" // glass | solid
    static let tintCards = "appearance.tintCards"
    static let lightTheme = "appearance.lightTheme"
    static let darkTheme = "appearance.darkTheme"
    static let tileSpans = "appearance.tileSpans"   // JSON: device ID → columns
    static let sectionOrder = "appearance.sectionOrder" // device kinds, comma-separated
}

/// Applied once at the root: chosen color scheme and the active theme's accent.
struct HubAppearance: ViewModifier {
    @AppStorage(HubAppearanceKey.scheme) private var scheme = "auto"
    @AppStorage(HubAppearanceKey.lightTheme) private var lightTheme = HubTheme.defaultLight
    @AppStorage(HubAppearanceKey.darkTheme) private var darkTheme = HubTheme.defaultDark
    @Environment(\.colorScheme) private var systemScheme

    func body(content: Content) -> some View {
        let preferred: ColorScheme? = switch scheme {
        case "light": .light
        case "dark": .dark
        default: nil
        }
        let effectiveDark = (preferred ?? systemScheme) == .dark
        let accent = HubTheme.named(effectiveDark ? darkTheme : lightTheme, dark: effectiveDark).accent
        content
            .tint(accent)
            .preferredColorScheme(preferred)
            // System-drawn chrome (the Mac toolbar, alerts, menus) reads the window's tint, not SwiftUI's.
            .onAppear { Self.applyWindowTint(accent) }
            .onChange(of: accent) { _, newAccent in Self.applyWindowTint(newAccent) }
    }
}

extension HubAppearance {
    @MainActor static func applyWindowTint(_ color: Color) {
        let tint = UIColor(color)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.tintColor = tint }
        }
    }
}

extension View {
    func hubAppearance() -> some View { modifier(HubAppearance()) }
}
