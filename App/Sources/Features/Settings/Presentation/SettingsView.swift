import SwiftUI
import UIKit

/// Settings in a sidebar + detail layout on Mac and iPad (a single list on iPhone), with grouped cards and
/// visual tile pickers for appearance, themes and the app icon.
struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case appearance, themes, appIcon
        #if targetEnvironment(macCatalyst)
        case routines
        #endif
        case integrations
        case remoteAccess
        case iCloud
        case about
        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .appearance: "Appearance"
            case .themes: "Themes"
            case .appIcon: "App Icon"
            #if targetEnvironment(macCatalyst)
            case .routines: "Routines"
            #endif
            case .integrations: "Integrations"
            case .remoteAccess: "Remote Access"
            case .iCloud: "iCloud"
            case .about: "About"
            }
        }

        var symbol: String {
            switch self {
            case .appearance: "circle.lefthalf.filled"
            case .themes: "paintpalette.fill"
            case .appIcon: "app.badge.fill"
            #if targetEnvironment(macCatalyst)
            case .routines: "clock.fill"
            #endif
            case .integrations: "waveform.circle.fill"
            case .remoteAccess: "network"
            case .iCloud: "icloud.fill"
            case .about: "house.fill"
            }
        }

        var tint: Color {
            switch self {
            case .appearance: .indigo
            case .themes: .pink
            case .appIcon: .orange
            #if targetEnvironment(macCatalyst)
            case .routines: .blue
            #endif
            case .integrations: .teal
            case .remoteAccess: .green
            case .iCloud: .cyan
            case .about: .purple
            }
        }
    }

    let host: RoutineHost
    @State private var page: Page? = .appearance
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $page) { page in
                NavigationLink(value: page) {
                    Label {
                        Text(page.title)
                    } icon: {
                        Image(systemName: page.symbol)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(page.tint.gradient, in: .rect(cornerRadius: 7, style: .continuous))
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        } detail: {
            NavigationStack {
                Group {
                    switch page ?? .appearance {
                    case .appearance: AppearancePage()
                    case .themes: ThemesPage()
                    case .appIcon: AppIconPage()
                    #if targetEnvironment(macCatalyst)
                    case .routines: RoutinesSettingsPage(host: host)
                    #endif
                    case .integrations: IntegrationsPage()
                    case .remoteAccess: RemoteAccessPage()
                    case .iCloud: CloudSyncPage()
                    case .about: AboutPage()
                    }
                }
                .navigationTitle(Text((page ?? .appearance).title))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onAppear {
            #if DEBUG
            if let name = ProcessInfo.processInfo.environment["APP_OPEN_SETTINGS"], let requested = Page(rawValue: name) {
                page = requested
                return
            }
            #endif
            if sizeClass == .compact { page = nil }
        }
    }
}

// MARK: - Building blocks

/// A titled group: section heading above a single frosted card, like the system's grouped settings.
struct SettingsGroup<Content: View>: View {
    let title: LocalizedStringKey
    var footer: LocalizedStringKey?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(16)
                .hubCard(cornerRadius: 18)
            if let footer {
                Label(footer, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
    }
}

struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) { content }
                .padding(20)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .hubBackground()
    }
}

/// A labelled visual choice with a selection ring.
private struct ChoiceTile<Preview: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let preview: Preview

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                preview
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 3)
                    }
                HStack(spacing: 4) {
                    Text(title).fontWeight(isSelected ? .semibold : .regular)
                    if let subtitle { Text(subtitle).foregroundStyle(.tertiary) }
                }
                .font(.subheadline)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ChoiceGroupLabel: View {
    let text: LocalizedStringKey
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
    }
}

private struct MeshSwatch: View {
    let colors: [Color]
    var body: some View {
        MeshGradient(width: 3, height: 3, points: [
            [0, 0], [0.55, 0], [1, 0], [0, 0.5], [0.45, 0.55], [1, 0.45], [0, 1], [0.5, 1], [1, 1],
        ], colors: colors)
    }
}

// MARK: - Appearance

private struct AppearancePage: View {
    @AppStorage(HubAppearanceKey.scheme) private var scheme = "auto"
    @AppStorage(HubAppearanceKey.style) private var style = "glass"
    @AppStorage(HubAppearanceKey.cardMaterial) private var material = "glass"
    @AppStorage(HubAppearanceKey.tintCards) private var tintCards = false

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Appearance", footer: "Glass cards let the theme's colors show through.") {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 20) { schemeChoices; Divider(); styleChoices }
                    VStack(alignment: .leading, spacing: 20) { schemeChoices; styleChoices }
                }
                Divider().padding(.vertical, 12)
                Toggle("Tint Cards with Theme", isOn: $tintCards)
                Divider().padding(.vertical, 12)
                LabeledContent("Card Material") {
                    Picker("Card Material", selection: $material) {
                        Text("Glass").tag("glass")
                        Text("Solid").tag("solid")
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
            }
        }
    }

    private var schemeChoices: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChoiceGroupLabel(text: "Color Scheme")
            HStack(spacing: 12) {
                ChoiceTile(title: "Auto", isSelected: scheme == "auto", action: { scheme = "auto" }) { SchemePreview(mode: .auto) }
                ChoiceTile(title: "Light", isSelected: scheme == "light", action: { scheme = "light" }) { SchemePreview(mode: .light) }
                ChoiceTile(title: "Dark", isSelected: scheme == "dark", action: { scheme = "dark" }) { SchemePreview(mode: .dark) }
            }
        }
    }

    private var styleChoices: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChoiceGroupLabel(text: "Interface Style")
            HStack(spacing: 12) {
                ChoiceTile(title: "Classic", isSelected: style == "classic", action: { style = "classic" }) { StylePreview(glass: false) }
                ChoiceTile(title: "Glass", isSelected: style == "glass", action: { style = "glass" }) { StylePreview(glass: true) }
            }
        }
    }
}

/// A tiny Home screen: two cards on a backdrop, in light, dark, or split for Auto.
private struct SchemePreview: View {
    enum Mode { case auto, light, dark }
    let mode: Mode

    var body: some View {
        ZStack {
            MeshSwatch(colors: HubTheme.lightThemes[0].mesh)
            switch mode {
            case .light: miniWindow(dark: false)
            case .dark: miniWindow(dark: true)
            case .auto:
                ZStack {
                    miniWindow(dark: false)
                    miniWindow(dark: true).mask {
                        GeometryReader { proxy in
                            Path { p in
                                p.move(to: CGPoint(x: proxy.size.width * 0.62, y: 0))
                                p.addLine(to: CGPoint(x: proxy.size.width, y: 0))
                                p.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height))
                                p.addLine(to: CGPoint(x: proxy.size.width * 0.38, y: proxy.size.height))
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 84, height: 64)
    }

    private func miniWindow(dark: Bool) -> some View {
        let base = dark ? Color(white: 0.12) : Color(white: 0.97)
        let card = dark ? Color(white: 0.24) : Color.white
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 4, height: 4) }
            }
            RoundedRectangle(cornerRadius: 3).fill(card).frame(height: 12)
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 3).fill(card)
                RoundedRectangle(cornerRadius: 3).fill(card)
            }
            .frame(height: 12)
        }
        .padding(6)
        .frame(width: 58, height: 44)
        .background(base, in: .rect(cornerRadius: 6, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
    }
}

private struct StylePreview: View {
    let glass: Bool
    var body: some View {
        ZStack {
            if glass { MeshSwatch(colors: HubTheme.lightThemes[0].mesh) } else { Color(.systemGray4) }
            Circle()
                .fill(glass ? AnyShapeStyle(.white.opacity(0.55)) : AnyShapeStyle(Color.white))
                .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1))
                .frame(width: 34, height: 34)
                .shadow(color: .black.opacity(glass ? 0.12 : 0.08), radius: 4, y: 2)
        }
        .frame(width: 84, height: 64)
    }
}

// MARK: - Themes

private struct ThemesPage: View {
    @AppStorage(HubAppearanceKey.lightTheme) private var lightTheme = HubTheme.defaultLight
    @AppStorage(HubAppearanceKey.darkTheme) private var darkTheme = HubTheme.defaultDark
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SettingsPage {
            themeGroup(dark: false, selection: $lightTheme)
            themeGroup(dark: true, selection: $darkTheme)
        }
    }

    private func themeGroup(dark: Bool, selection: Binding<String>) -> some View {
        let isActive = (scheme == .dark) == dark
        return SettingsGroup(title: dark ? (isActive ? "Dark Mode — Active" : "Dark Mode") : (isActive ? "Light Mode — Active" : "Light Mode")) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    let themes = dark ? HubTheme.darkThemes : HubTheme.lightThemes
                    ForEach(themes) { theme in
                        ChoiceTile(
                            title: "\(theme.name)",
                            subtitle: theme.id == themes[0].id ? "Default" : nil,
                            isSelected: selection.wrappedValue == theme.id,
                            action: { selection.wrappedValue = theme.id }
                        ) {
                            ThemePreview(theme: theme)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// "Aa", a sample on/off card and the palette as dots, on the theme's own backdrop.
private struct ThemePreview: View {
    let theme: HubTheme

    var body: some View {
        let ink = theme.isDark ? Color.white : Color.black
        ZStack {
            MeshSwatch(colors: theme.mesh)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Aa").font(.title2.weight(.medium)).foregroundStyle(ink)
                    Spacer()
                    Image(systemName: "lightbulb.fill")
                        .font(.footnote)
                        .foregroundStyle(theme.accent)
                        .frame(width: 26, height: 26)
                        .background((theme.isDark ? Color.white.opacity(0.12) : Color.white.opacity(0.8)), in: .circle)
                    Capsule().fill(theme.accent).frame(width: 12, height: 26)
                }
                HStack(spacing: -4) {
                    ForEach(Array(theme.mesh.enumerated()), id: \.offset) { _, color in
                        Circle().fill(color.mix(with: theme.accent, by: 0.35))
                            .overlay(Circle().strokeBorder(ink.opacity(0.15), lineWidth: 0.5))
                            .frame(width: 18, height: 18)
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 176, height: 96)
    }
}

// MARK: - App icon

private struct AppIconPage: View {
    @State private var current: String? = UIApplication.shared.alternateIconName
    @State private var failed = false

    private let alternates: [(name: String, title: LocalizedStringKey, preview: String)] = [
        ("AppIcon-Bright", "Bright", "IconPreviewBright"),
        ("AppIcon-Twilight", "Twilight", "IconPreviewTwilight"),
    ]

    var body: some View {
        SettingsPage {
            SettingsGroup(
                title: "App Icon",
                footer: UIApplication.shared.supportsAlternateIcons ? nil : "On Mac the icon follows your Dock's light, dark, or tinted look."
            ) {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            ChoiceGroupLabel(text: "Dynamic")
                            ChoiceTile(title: "HomeHub", subtitle: "Default", isSelected: current == nil, action: { set(nil) }) {
                                HStack(spacing: 8) {
                                    ForEach(["IconPreviewDefault", "IconPreviewDark", "IconPreviewTinted"], id: \.self) { iconImage($0) }
                                }
                                .padding(10)
                                .background(MeshSwatch(colors: HubTheme.lightThemes[1].mesh))
                            }
                        }
                        if UIApplication.shared.supportsAlternateIcons {
                            Divider()
                            VStack(alignment: .leading, spacing: 10) {
                                ChoiceGroupLabel(text: "Alternates")
                                HStack(spacing: 14) {
                                    ForEach(alternates, id: \.name) { icon in
                                        ChoiceTile(title: icon.title, isSelected: current == icon.name, action: { set(icon.name) }) {
                                            iconImage(icon.preview)
                                                .padding(10)
                                                .background(MeshSwatch(colors: HubTheme.lightThemes[1].mesh))
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
            }
        }
        .alert("The icon couldn't be changed.", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }

    private func iconImage(_ name: String) -> some View {
        Image(name)
            .resizable()
            .frame(width: 60, height: 60)
            .accessibilityHidden(true)
    }

    private func set(_ name: String?) {
        guard name != current else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(name)
                current = name
            } catch {
                Log.home.error("Changing the app icon failed: \(String(describing: error), privacy: .public)")
                failed = true
            }
        }
    }
}

// MARK: - Routines (Mac) and About

#if targetEnvironment(macCatalyst)
private struct RoutinesSettingsPage: View {
    let host: RoutineHost

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Routines", footer: "This Mac runs your routines. HomeHub keeps it from sleeping on its own while a routine is on.") {
                Toggle("Open HomeHub at Login", isOn: Binding(get: { host.opensAtLogin }, set: { host.setOpensAtLogin($0) }))
                if host.loginNeedsApproval {
                    Divider().padding(.vertical, 12)
                    Button("Allow in Login Items Settings…") { host.openLoginItemsSettings() }
                }
            }
        }
        .onAppear { host.readLoginStatus() }
    }
}
#endif

private struct CloudSyncPage: View {
    @Environment(CloudSyncController.self) private var cloudSync: CloudSyncController?

    var body: some View {
        SettingsPage {
            SettingsGroup(
                title: "iCloud Sync",
                footer: "Your connections, device names, scenes and routines stay the same on every iPhone, iPad and Mac signed in to your iCloud, and device keys sync through iCloud Keychain. It's end-to-end encrypted, and HomeHub has no server. Each device still talks to your lights and plugs on your Wi-Fi."
            ) {
                if let cloudSync, cloudSync.isAvailable {
                    Toggle("Sync with iCloud", isOn: Binding(get: { cloudSync.isEnabled }, set: { enabled in Task { await cloudSync.setEnabled(enabled) } }))
                    Divider().padding(.vertical, 12)
                    LabeledContent("Status") { Text(statusText(cloudSync.status)) }
                } else {
                    Text("iCloud sync isn't available in this version of HomeHub.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func statusText(_ status: CloudSyncStatus) -> String {
        switch status {
        case .off: String(localized: "Off")
        case .noAccount: String(localized: "Sign in to iCloud to sync.")
        case .syncing: String(localized: "Syncing…")
        case .upToDate(let date): String(localized: "Up to date, \(date.formatted(date: .omitted, time: .shortened))")
        case .failed(let message): message
        }
    }
}

private struct AboutPage: View {
    var body: some View {
        SettingsPage {
            VStack(spacing: 10) {
                Image("IconPreviewDefault").resizable().frame(width: 96, height: 96)
                Text("HomeHub").font(.title2.weight(.semibold))
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            SettingsGroup(title: "Privacy") {
                Label("Everything runs on your Wi-Fi and Bluetooth. No HomeHub account or server.", systemImage: "lock.shield")
                Divider().padding(.vertical, 12)
                Label("Device keys stay in your Keychain. With iCloud sync, they sync through iCloud Keychain, end-to-end encrypted.", systemImage: "key")
            }
            SettingsGroup(title: "Troubleshooting") {
                Text("Diagnostic logs are in Console under the subsystem \(Log.subsystem).")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}
