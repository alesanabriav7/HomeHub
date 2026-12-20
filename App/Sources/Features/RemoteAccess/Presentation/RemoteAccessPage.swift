import SwiftUI

/// Settings → Remote Access. On the Mac: serve the home over Tailscale. On iPhone and iPad: the steps to control it
/// away from home, and whether it works right now.
struct RemoteAccessPage: View {
    #if targetEnvironment(macCatalyst)
    @Environment(RemoteHubHost.self) private var host
    #else
    @Environment(RemoteAccessModel.self) private var model: RemoteAccessModel?
    #endif

    static let tailscaleForIPhone = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!
    static let tailscaleForMac = URL(string: "https://tailscale.com/download/mac")!

    var body: some View {
        SettingsPage {
            #if targetEnvironment(macCatalyst)
            macGroup
            #else
            if let model { PhoneRemoteAccess(model: model) }
            #endif
        }
    }

    #if targetEnvironment(macCatalyst)
    @ViewBuilder private var macGroup: some View {
        @Bindable var host = host
        SettingsGroup(
            title: "Remote Access",
            footer: "Your iPhone and iPad control your home through this Mac when they're away. It uses Tailscale, a private network between your own devices. Only devices signed in to your Tailscale account can reach it."
        ) {
            Toggle("Control From iPhone and iPad Away From Home", isOn: $host.isEnabled)
            if host.isEnabled {
                Divider().padding(.vertical, 12)
                LabeledContent("Status") { macStatus }
                if host.status == .needsTailscale {
                    Divider().padding(.vertical, 12)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Install Tailscale on this Mac, sign in and connect. HomeHub notices on its own.")
                            .foregroundStyle(.secondary)
                        Link(destination: Self.tailscaleForMac) {
                            Label("Get Tailscale for Mac", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        if host.isEnabled {
            SettingsGroup(title: "On Your iPhone and iPad", footer: "Keep this Mac on and awake with HomeHub open. Routines keep it awake while one is on.") {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Install Tailscale and sign in with the same account as this Mac.", systemImage: "1.circle")
                    Label("Open HomeHub → Settings → Remote Access to check it works.", systemImage: "2.circle")
                }
            }
        }
    }

    @ViewBuilder private var macStatus: some View {
        switch host.status {
        case .off:
            Text("Off").foregroundStyle(.secondary)
        case .needsTailscale:
            Label("Tailscale isn't connected", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .running(let address):
            Label("Ready at \(address)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
    #endif
}

#if !targetEnvironment(macCatalyst)
private struct PhoneRemoteAccess: View {
    let model: RemoteAccessModel

    var body: some View {
        SettingsGroup(title: "Status") {
            RemoteAccessStatusRow(status: model.status)
            Divider().padding(.vertical, 12)
            Button {
                Task { await model.check() }
            } label: {
                if model.isChecking {
                    ProgressView()
                } else {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .disabled(model.isChecking)
        }
        SettingsGroup(
            title: "Set Up",
            footer: "Tailscale is a private network between your own devices. Once it's on, it stays connected by itself."
        ) {
            step(1, done: model.status != .notSetUp, title: "Turn On Remote Access on Your Mac", detail: "On your Mac, open HomeHub → Settings → Remote Access.")
            Divider().padding(.vertical, 12)
            step(2, done: model.hasTailscale, title: "Install Tailscale on This Device", detail: "Sign in with the same account you use on your Mac, then turn it on.") {
                Link(destination: RemoteAccessPage.tailscaleForIPhone) {
                    Label("Get Tailscale", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func step(
        _ number: Int,
        done: Bool,
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title2)
                .foregroundStyle(done ? .green : .secondary)
                .accessibilityLabel(done ? Text("Done") : Text("Step \(number)"))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
                if !done { action() }
            }
        }
    }
}
#endif

/// The remote access status in words, with a symbol and color that match.
struct RemoteAccessStatusRow: View {
    let status: RemoteAccessStatus

    var body: some View {
        switch status {
        case .notSetUp:
            Label("Not set up", systemImage: "circle.dashed").foregroundStyle(.secondary)
        case .atHome:
            Label("At home: devices are controlled directly", systemImage: "house.fill").foregroundStyle(.green)
        case .connected(let mac):
            Label("Away from home, through \(mac)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .tailscaleOff, .macTailscaleOff, .macUnreachable:
            Label(status.problem ?? "", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}
