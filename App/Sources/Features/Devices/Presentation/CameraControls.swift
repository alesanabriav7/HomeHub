import SwiftUI

/// A camera's live video, privacy mode, and pan and tilt.
struct CameraControls: View {
    let device: Device
    let facts: DeviceFacts
    let send: (DeviceCommand, Device) async -> Void
    let liveStream: (Device) async throws -> CameraStream
    var sightings: SightingServices?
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

                if let sightings {
                    ActivityCard(cameraID: device.id, services: sightings)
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
            LiveVideoView(stream: stream, showsCapture: true)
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

/// A camera on Home: its live video with the name on top, like Apple Home's camera tiles. Tapping opens its controls.
/// The stream stops when the tile leaves the screen, so opening the camera never holds two streams.
/// It plays the camera's lighter stream: a tile is too small to show the full one, which costs far more to receive and decode.
struct CameraTile: View {
    let device: Device
    let previewStream: (Device) async throws -> CameraStream
    @State private var stream: CameraStream?
    @State private var streamUnavailable = false

    private var isWatching: Bool { device.state.isOn && device.state.isReachable }

    var body: some View {
        NavigationLink(value: device.id) {
            preview
                .allowsHitTesting(false)
                .overlay(alignment: .bottom) {
                    // Keeps the name readable over bright video and the camera's own watermark.
                    LinearGradient(colors: [.black.opacity(0), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 72)
                }
                .overlay(alignment: .bottomLeading) { caption }
                .overlay(alignment: .topTrailing) {
                    if isWatching && stream != nil {
                        LiveBadge()
                            .padding(10)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                .clipShape(.rect(cornerRadius: 20, style: .continuous))
                .animation(.smooth(duration: 0.4), value: stream)
                .animation(.smooth(duration: 0.4), value: isWatching)
                .contentShape(.rect(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(TilePressStyle())
        .accessibilityLabel(Text("\(device.name), \(statusText)"))
        .accessibilityHint(Text("Shows controls"))
        .task(id: isWatching) {
            guard isWatching else { stream = nil; return }
            stream = try? await previewStream(device)
            streamUnavailable = stream == nil
        }
    }

    @ViewBuilder
    private var preview: some View {
        if isWatching, let stream {
            LiveVideoView(stream: stream)
                .id(stream)
                .transition(.opacity)
        } else {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.black)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if isWatching && !streamUnavailable {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: device.state.isReachable ? (device.state.isOn ? "video.slash" : "eye.slash") : "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(device.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if !isWatching || streamUnavailable {
                Text(statusText)
                    .font(.footnote)
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 4)
        .padding(12)
    }

    private var statusText: String {
        if !device.state.isReachable { return (device.state.issue ?? .noResponse).advice }
        if !device.state.isOn { return String(localized: "Privacy Mode") }
        return streamUnavailable ? String(localized: "Video Unavailable") : String(localized: "Live")
    }
}

/// A red dot that breathes next to "LIVE", like a camera recording.
private struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            BreathingDot()
                .frame(width: 7, height: 7)
            Text("LIVE")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.45), in: .capsule)
        .accessibilityHidden(true)
    }
}

/// Animated by Core Animation at a low frame rate. A repeating SwiftUI effect redraws at the display's full rate for as
/// long as it's on screen, which cost more than receiving and decoding the video next to it.
private struct BreathingDot: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> UIView {
        let view = DotView()
        view.backgroundColor = .systemRed
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard !reduceMotion else { return view.layer.removeAllAnimations() }
        guard view.layer.animation(forKey: "breathing") == nil else { return }
        let breathing = CABasicAnimation(keyPath: "opacity")
        breathing.fromValue = 1
        breathing.toValue = 0.35
        breathing.duration = 1
        breathing.autoreverses = true
        breathing.repeatCount = .infinity
        breathing.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breathing.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 15)
        // Otherwise it's gone after the app comes back from the background.
        breathing.isRemovedOnCompletion = false
        view.layer.add(breathing, forKey: "breathing")
    }

    private final class DotView: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = bounds.height / 2
        }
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
