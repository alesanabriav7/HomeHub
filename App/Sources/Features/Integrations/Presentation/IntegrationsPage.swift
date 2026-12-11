import AppIntents
import SwiftUI
import UIKit

/// Settings → Integrations: Siri and Shortcuts everywhere; on the Mac hub also the local API for scripts and AI agents.
struct IntegrationsPage: View {
    #if targetEnvironment(macCatalyst)
    @Environment(IntegrationsController.self) private var integrations
    @State private var confirmsNewToken = false
    @State private var copied: String?
    #endif

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Siri & Shortcuts", footer: "Your scenes and devices also show up in Spotlight.") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Say things like:")
                        .foregroundStyle(.secondary)
                    Label("“Run Office in HomeHub”", systemImage: "waveform")
                    Label("“Turn off Desk Strip in HomeHub”", systemImage: "waveform")
                    Label("“Turn off all lights in HomeHub”", systemImage: "waveform")
                }
                Divider().padding(.vertical, 12)
                ShortcutsLink()
                    .shortcutsLinkStyle(.automaticOutline)
            }
            #if targetEnvironment(macCatalyst)
            localAPIGroup
            #endif
        }
    }

    #if targetEnvironment(macCatalyst)
    @ViewBuilder private var localAPIGroup: some View {
        @Bindable var integrations = integrations
        SettingsGroup(
            title: "Local API & AI Agents",
            footer: "Scripts, Raycast, Stream Deck and AI agents such as Claude can control your home through HomeHub on this Mac. Each request needs the token."
        ) {
            Toggle("Allow Apps on This Mac", isOn: $integrations.isAPIEnabled)
            if integrations.isAPIEnabled {
                Divider().padding(.vertical, 12)
                Toggle("Also Allow Other Devices on My Network", isOn: $integrations.allowsNetwork)
                Divider().padding(.vertical, 12)
                LabeledContent("Status") { statusText }
                Divider().padding(.vertical, 12)
                LabeledContent("Address") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(integrations.localURL)
                        if integrations.allowsNetwork { Text(integrations.networkURL) }
                    }
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                }
                Divider().padding(.vertical, 12)
                LabeledContent("Token") {
                    Text(integrations.token.isEmpty ? "—" : String(integrations.token.prefix(10)) + "…")
                        .font(.body.monospaced())
                        .foregroundStyle(.secondary)
                }
                Divider().padding(.vertical, 12)
                HStack {
                    copyButton("Copy Token", value: integrations.token)
                    copyButton("Copy Claude Setup", value: integrations.claudeCodeCommand)
                    copyButton("Copy curl Example", value: integrations.curlExample)
                    Spacer()
                    Button("New Token…", role: .destructive) { confirmsNewToken = true }
                }
                .buttonStyle(.bordered)
                .disabled(integrations.token.isEmpty)
            }
        }
        .confirmationDialog("Make a new token?", isPresented: $confirmsNewToken, titleVisibility: .visible) {
            Button("New Token", role: .destructive) { integrations.regenerateToken() }
        } message: {
            Text("Anything using the current token stops working until you give it the new one.")
        }
    }

    @ViewBuilder private var statusText: some View {
        switch integrations.apiStatus {
        case .off: Text("Off").foregroundStyle(.secondary)
        case .starting: Text("Starting…").foregroundStyle(.secondary)
        case .running: Label("Running", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func copyButton(_ title: LocalizedStringKey, value: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            copied = value
        } label: {
            Label(copied == value ? "Copied" : title, systemImage: copied == value ? "checkmark" : "doc.on.doc")
        }
    }
    #endif
}
