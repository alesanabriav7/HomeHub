import SwiftUI

/// Layered surfaces in the spirit of the app icon:
/// a softly tinted backdrop → frosted cards floating on it → glass controls on top (system toolbars and buttons).

/// The base layer: the icon's gradient, heavily softened by a material so content stays the hero.
struct HubBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(HubAppearanceKey.style) private var style = "glass"
    @AppStorage(HubAppearanceKey.lightTheme) private var lightTheme = HubTheme.defaultLight
    @AppStorage(HubAppearanceKey.darkTheme) private var darkTheme = HubTheme.defaultDark

    var body: some View {
        let isDark = scheme == .dark
        ZStack {
            Color(.systemGroupedBackground)
            if style == "glass" {
                MeshGradient(width: 3, height: 3, points: [
                    [0, 0], [0.55, 0], [1, 0], [0, 0.5], [0.45, 0.55], [1, 0.45], [0, 1], [0.5, 1], [1, 1],
                ], colors: HubTheme.named(isDark ? darkTheme : lightTheme, dark: isDark).mesh)
                .opacity(isDark ? 0.55 : 0.35)
                Rectangle().fill(.ultraThinMaterial)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The card layer: frosted and near-opaque, a hairline highlight on the lit edge, a shadow you feel more than see.
struct HubCardFill: View {
    var cornerRadius: CGFloat = 22
    var isRecessed = false
    @Environment(\.colorScheme) private var scheme
    @AppStorage(HubAppearanceKey.cardMaterial) private var material = "glass"
    @AppStorage(HubAppearanceKey.tintCards) private var tintCards = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(material == "solid" ? AnyShapeStyle(Color(.secondarySystemGroupedBackground)) : AnyShapeStyle(.regularMaterial))
            .overlay { if tintCards { shape.fill(.tint.opacity(scheme == .dark ? 0.12 : 0.07)) } }
            .overlay {
                shape.fill(scheme == .dark ? Color.white.opacity(isRecessed ? 0.03 : 0.04) : Color.white.opacity(isRecessed ? 0.25 : 0.6))
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(scheme == .dark ? 0.16 : 0.9), Color.white.opacity(0)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75
                )
            }
            .opacity(isRecessed ? (scheme == .dark ? 0.85 : 0.7) : 1)
            .shadow(color: Color.black.opacity(isRecessed ? 0 : (scheme == .dark ? 0.25 : 0.05)), radius: 10, y: 3)
    }
}

/// Row background for inset-grouped lists and forms: the same card material without its own corners or shadow
/// (the list draws the section shape).
struct HubRowFill: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(HubAppearanceKey.cardMaterial) private var material = "glass"

    var body: some View {
        Rectangle()
            .fill(material == "solid" ? AnyShapeStyle(Color(.secondarySystemGroupedBackground)) : AnyShapeStyle(.regularMaterial))
            .overlay(Color.white.opacity(scheme == .dark ? 0.04 : 0.6))
    }
}

extension View {
    func hubCard(cornerRadius: CGFloat = 22, recessed: Bool = false) -> some View {
        background { HubCardFill(cornerRadius: cornerRadius, isRecessed: recessed) }
    }

    /// Puts a screen on the tinted backdrop. Lists and forms drop their opaque background so it shows through.
    func hubBackground() -> some View {
        scrollContentBackground(.hidden)
            .background { HubBackdrop() }
    }

    func hubRow() -> some View {
        listRowBackground(HubRowFill())
    }
}
