import SwiftUI

#if !targetEnvironment(macCatalyst)
/// Above Home: says when the home can't be reached from here and how to fix it, or quietly that it's going through the Mac.
struct RemoteAccessBanner: View {
    let model: RemoteAccessModel

    var body: some View {
        switch model.status {
        case .notSetUp, .atHome:
            EmptyView()
        case .connected(let mac):
            Label("Away from home, through \(mac)", systemImage: "network")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .tailscaleOff, .macTailscaleOff, .macUnreachable:
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text(model.status.problem ?? "")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                HStack {
                    if model.status == .tailscaleOff {
                        Link(destination: RemoteAccessPage.tailscaleForIPhone) {
                            Label("Get Tailscale", systemImage: "arrow.down.circle")
                        }
                    }
                    Button {
                        Task { await model.check() }
                    } label: {
                        if model.isChecking { ProgressView() } else { Label("Check Again", systemImage: "arrow.clockwise") }
                    }
                    .disabled(model.isChecking)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .hubCard(cornerRadius: 18)
        }
    }
}
#endif
