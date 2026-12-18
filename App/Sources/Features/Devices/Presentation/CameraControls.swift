import SwiftUI

/// A camera's live video, privacy mode, and pan and tilt.
struct CameraControls: View {
    let device: Device
    let facts: DeviceFacts
    let send: (DeviceCommand, Device) async -> Void
    let liveStream: (Device) async throws -> CameraStream
    @State private var stream: CameraStream?
    @State private var streamUnavailable = false

    /// "Off" is privacy mode: the lens is covered and there's no video to show.
    private var isWatching: Bool { device.state.isOn }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                video

                if device.capabilities.contains(.power) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Privacy Mode", systemImage: "eye.slash", isOn: Binding(
                            get: { !isWatching },
                            set: { isPrivate in Task { await send(.setPower(!isPrivate), device) } }
                        ))
                        Text("Covers the lens. No video, recording or motion while it's on.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .hubCard()
                }

                if device.capabilities.contains(.panTilt) && isWatching {
                    PanTiltPad { direction in
                        Task { await send(.move(direction), device) }
                    }
                }

                if !device.state.isReachable {
                    Label((device.state.issue ?? .noResponse).advice, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                DeviceInfoCard(facts: facts)
            }
            .padding()
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .hubBackground()
        .navigationTitle(device.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: device.state.isReachable) {
            stream = try? await liveStream(device)
            streamUnavailable = stream == nil
        }
    }

    @ViewBuilder
    private var video: some View {
        if !isWatching {
            placeholder {
                Label("Privacy Mode Is On", systemImage: "eye.slash")
                    .foregroundStyle(.white.opacity(0.8))
            }
        } else if let stream {
            LiveVideoView(stream: stream)
                .id(stream)
        } else if streamUnavailable {
            placeholder {
                Label("Video Unavailable", systemImage: "video.slash")
                    .foregroundStyle(.white.opacity(0.8))
            }
        } else {
            placeholder {
                ProgressView()
                    .tint(.white)
            }
        }
    }

    private func placeholder(@ViewBuilder _ content: () -> some View) -> some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(.black)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(content())
    }
}

/// Four arrows around a circle, like a camera app's pan and tilt control. Each tap moves one step.
private struct PanTiltPad: View {
    let move: (PanTiltDirection) -> Void
    @State private var taps = 0
    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 176

    var body: some View {
        ZStack {
            Circle()
                .fill(.fill.tertiary)
            VStack {
                arrow(.up, symbol: "chevron.up", label: "Tilt Up")
                Spacer()
                arrow(.down, symbol: "chevron.down", label: "Tilt Down")
            }
            HStack {
                arrow(.left, symbol: "chevron.left", label: "Pan Left")
                Spacer()
                arrow(.right, symbol: "chevron.right", label: "Pan Right")
            }
        }
        .frame(width: size, height: size)
        .sensoryFeedback(.selection, trigger: taps)
    }

    private func arrow(_ direction: PanTiltDirection, symbol: String, label: LocalizedStringKey) -> some View {
        Button {
            taps += 1
            move(direction)
        } label: {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(Text(label))
    }
}
