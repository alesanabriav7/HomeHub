import AVFoundation
import CoreMedia
import SwiftUI
import UIKit

/// Live H.264 video from a camera's RTSP stream.
struct LiveVideoView: View {
    let stream: CameraStream
    /// The video is what the screen is for: buttons under it save a photo or a clip, and the display stays on.
    var showsCapture = false

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isOnScreen) private var isOnScreen
    @State private var model = LiveVideoModel()
    @State private var attempt = 0

    private struct Run: Hashable {
        let stream: CameraStream
        let attempt: Int
        let isActive: Bool
    }

    /// Nobody sees the video while the app is off screen, but a clip being recorded goes on.
    private var isActive: Bool { isOnScreen || model.recordingStart != nil }

    var body: some View {
        VStack(spacing: 16) {
            video
            if showsCapture { CaptureButtons(model: model) }
        }
        .task(id: Run(stream: stream, attempt: attempt, isActive: isActive)) {
            if isActive { await model.run(stream, keepsRecentFrames: showsCapture) }
        }
        .task(id: isActive) {
            if isActive { await model.watchForObjects() }
        }
        .onChange(of: scenePhase) { _, phase in
            // The stream stops in the background, so keep what's been recorded.
            if phase == .background { model.stopRecording() }
        }
    }

    private var video: some View {
        ZStack {
            Color.black
            VideoLayerRepresentable(model: model, keepsDisplayOn: showsCapture)
            DetectionOverlay(detections: model.detections)
            switch model.state {
            case .connecting:
                ProgressView().tint(.white)
            case .playing:
                EmptyView()
            case .failed(let message):
                ContentUnavailableView {
                    Label(String(localized: "Video unavailable"), systemImage: "video.slash")
                } description: {
                    Text(message)
                } actions: {
                    Button(String(localized: "Retry")) { attempt += 1 }
                        .buttonStyle(.bordered)
                }
                .environment(\.colorScheme, .dark)
                .background(Color.black)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 20, style: .continuous))
        .accessibilityLabel(String(localized: "Live camera video"))
        // After the label, so VoiceOver reads these as themselves.
        .overlay(alignment: .topTrailing) {
            if let start = model.recordingStart { RecordingBadge(start: start).padding(10) }
        }
        .overlay(alignment: .bottom) { CaptureStatus(model: model).padding(10) }
    }
}

/// Take a photo or record a clip of the live video.
private struct CaptureButtons: View {
    let model: LiveVideoModel
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Button { Task { await model.takePhoto() } } label: {
                Label("Take Photo", systemImage: "camera")
                    .frame(maxWidth: .infinity)
            }
            .disabled(model.state != .playing || model.isSavingPhoto)

            if model.recordingStart != nil {
                Button { model.stopRecording() } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(.red)
                .accessibilityLabel(Text("Stop Recording"))
            } else {
                Button { Task { await model.startRecording() } } label: {
                    Label("Record", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.state != .playing || model.isSavingClip)
                .accessibilityLabel(Text("Record Video"))
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .sensoryFeedback(.success, trigger: model.savedID) { _, saved in saved != nil }
        .alert(
            model.captureProblem?.title ?? "",
            isPresented: Binding(get: { model.captureProblem != nil }, set: { if !$0 { model.captureProblem = nil } }),
            presenting: model.captureProblem
        ) { problem in
            if problem == .notAllowed {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { Text($0.message) }
    }
}

/// "Saved to Photos" over the video, where it doesn't move the controls below.
private struct CaptureStatus: View {
    let model: LiveVideoModel

    var body: some View {
        Group {
            if model.isSavingClip {
                Label { Text("Saving Video…") } icon: { ProgressView().controlSize(.small).tint(.white) }
                    .modifier(StatusCapsule())
            } else if let saved = model.savedID {
                Label("Saved to Photos", systemImage: "checkmark.circle.fill")
                    .modifier(StatusCapsule())
                    .task(id: saved) {
                        AccessibilityNotification.Announcement(String(localized: "Saved to Photos")).post()
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { model.savedID = nil }
                    }
            }
        }
        .animation(.smooth(duration: 0.3), value: model.savedID)
        .animation(.smooth(duration: 0.3), value: model.isSavingClip)
    }

    private struct StatusCapsule: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.6), in: .capsule)
                .transition(.opacity)
        }
    }
}

/// How long the clip has been recording, like the Camera app's timer.
private struct RecordingBadge: View {
    let start: Date

    var body: some View {
        Text(start, style: .timer)
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.red, in: .capsule)
            .accessibilityLabel(Text("Recording"))
    }
}

/// Boxes around the pets and people Vision finds in the picture, labeled, following them as they move.
private struct DetectionOverlay: View {
    let detections: [Detection]

    var body: some View {
        GeometryReader { geometry in
            ForEach(Array(detections.enumerated()), id: \.offset) { _, detection in
                if let box = detection.box {
                    let frame = CGRect(
                        x: box.minX * geometry.size.width, y: box.minY * geometry.size.height,
                        width: box.width * geometry.size.width, height: box.height * geometry.size.height
                    )
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.yellow, lineWidth: 2)
                        .frame(width: frame.width, height: frame.height)
                        .overlay(alignment: .topLeading) {
                            Label(SightingLabel.displayName(detection.label), systemImage: SightingLabel.symbol(detection.label))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.yellow, in: .capsule)
                                .fixedSize()
                                .offset(x: 4, y: 4)
                        }
                        .position(x: frame.midX, y: frame.midY)
                        .transition(.opacity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(Text(detections.map { SightingLabel.displayName($0.label) }.joined(separator: ", ")))
        .accessibilityHidden(detections.isEmpty)
    }
}

@MainActor @Observable
final class LiveVideoModel {
    enum State: Equatable {
        case connecting
        case playing
        case failed(String)
    }

    private(set) var state: State = .connecting
    /// What Vision sees in the picture right now, with boxes.
    private(set) var detections: [Detection] = []
    @ObservationIgnored private let analyzer = VisionFrameAnalyzer()
    @ObservationIgnored private let changes = PictureChangeDetector()

    @ObservationIgnored fileprivate var renderer: AVSampleBufferVideoRenderer?
    @ObservationIgnored private var format: CMVideoFormatDescription?
    @ObservationIgnored private var waitingForKeyFrame = true

    enum CaptureProblem {
        case notAllowed, photo, clip

        var title: String {
            switch self {
            case .notAllowed: String(localized: "HomeHub Can't Add to Photos")
            case .photo: String(localized: "The Photo Wasn't Saved")
            case .clip: String(localized: "The Video Wasn't Saved")
            }
        }

        var message: String {
            switch self {
            case .notAllowed: String(localized: "Allow HomeHub to add to Photos in Settings, then try again.")
            case .photo, .clip: String(localized: "Check that this device has free space, then try again.")
            }
        }
    }

    /// When the clip being recorded started; nil while not recording.
    private(set) var recordingStart: Date?
    private(set) var isSavingPhoto = false
    private(set) var isSavingClip = false
    /// Set for a moment after a photo or clip is saved, new for each one.
    var savedID: UUID?
    var captureProblem: CaptureProblem?
    @ObservationIgnored private var recorder: ClipRecorder?
    /// Everything since the last key frame, so a clip can start right away instead of at the next one.
    /// Kept only where clips can be recorded.
    @ObservationIgnored private var sinceKeyFrame: [(sample: CMSampleBuffer, timestamp: UInt32)] = []
    @ObservationIgnored private var keepsRecentFrames = false

    func run(_ stream: CameraStream, keepsRecentFrames: Bool) async {
        self.keepsRecentFrames = keepsRecentFrames
        state = .connecting
        format = nil
        waitingForKeyFrame = true
        sinceKeyFrame = []
        renderer?.flush()
        do {
            for try await unit in await CameraFeeds.shared.play(stream) {
                show(unit)
            }
            if !Task.isCancelled { state = .failed(Self.message(for: RTSPError.closed)) }
        } catch {
            if !Task.isCancelled { state = .failed(Self.message(for: error)) }
        }
        stopRecording()
    }

    /// Saves the picture on screen, without the detection boxes.
    func takePhoto() async {
        guard !isSavingPhoto, let buffer = renderer?.displayedPixelBuffer() else { return }
        isSavingPhoto = true
        defer { isSavingPhoto = false }
        do {
            try await PhotoLibrarySaver.requestAccess()
            try await PhotoLibrarySaver.savePhoto(VideoFrame(pixelBuffer: buffer))
            savedID = UUID()
        } catch {
            report(error, as: .photo)
        }
    }

    func startRecording() async {
        do {
            // Asked before recording, so a clip is never lost to a "Don't Allow".
            try await PhotoLibrarySaver.requestAccess()
            guard recorder == nil, !isSavingClip, state == .playing, let format, !sinceKeyFrame.isEmpty else { return }
            let recorder = try ClipRecorder(format: format)
            for frame in sinceKeyFrame { recorder.append(frame.sample, timestamp: frame.timestamp) }
            self.recorder = recorder
            recordingStart = .now
            savedID = nil
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            report(error, as: .clip)
        }
    }

    /// Ends the clip and saves it, even if the video or the app goes away meanwhile.
    func stopRecording() {
        guard let recorder else { return }
        self.recorder = nil
        recordingStart = nil
        isSavingClip = true
        UIApplication.shared.isIdleTimerDisabled = false
        let background = UIApplication.shared.beginBackgroundTask(withName: "Save camera clip")
        Task {
            do {
                try await PhotoLibrarySaver.saveVideo(at: recorder.finish())
                savedID = UUID()
            } catch {
                report(error, as: .clip)
            }
            isSavingClip = false
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    private func report(_ error: any Error, as problem: CaptureProblem) {
        Log.camera.error("Saving to Photos failed: \(String(describing: error), privacy: .public)")
        if case PhotoLibrarySaver.Failure.notAllowed = error { captureProblem = .notAllowed } else { captureProblem = problem }
    }

    /// Twice a second, looks at the frame on screen (already decoded for display) for pets and people, if it changed.
    /// While nothing moves, the last boxes are still right.
    func watchForObjects() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500), tolerance: .milliseconds(100))
            guard state == .playing, let buffer = renderer?.displayedPixelBuffer() else {
                if !detections.isEmpty { detections = [] }
                continue
            }
            let frame = VideoFrame(pixelBuffer: buffer)
            guard let moved = await changes.areasWorthLooking(in: frame) else { continue }
            let closeUps = CloseUps(
                moved: moved,
                pets: detections.filter { SightingLabel.pets.contains($0.label) }.compactMap(\.box),
                people: detections.filter { $0.label == SightingLabel.person }.compactMap(\.box)
            )
            let found = await analyzer.detections(in: frame, closeUps: closeUps)
            guard !Task.isCancelled, found != detections else { continue }
            withAnimation(.smooth(duration: 0.3)) { detections = found }
        }
    }

    private func show(_ unit: H264AccessUnit) {
        if let sets = unit.parameterSets, let described = H264Samples.formatDescription(for: sets) {
            // One file holds one format: a change of resolution ends the clip.
            if let format, !CMFormatDescriptionEqual(format, otherFormatDescription: described) {
                stopRecording()
                sinceKeyFrame = []
            }
            format = described
        }
        guard let format, let sample = H264Samples.sampleBuffer(for: unit, format: format) else { return }
        if keepsRecentFrames {
            if unit.isKeyFrame { sinceKeyFrame = [] }
            if unit.isKeyFrame || !sinceKeyFrame.isEmpty { sinceKeyFrame.append((sample, unit.timestamp)) }
        }
        recorder?.append(sample, timestamp: unit.timestamp)

        guard let renderer else { return }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding || !renderer.isReadyForMoreMediaData {
            renderer.flush()
            waitingForKeyFrame = true
        }
        if waitingForKeyFrame {
            guard unit.isKeyFrame else { return }
            waitingForKeyFrame = false
        }
        renderer.enqueue(sample)
        if state != .playing { state = .playing }
    }

    private static func message(for error: any Error) -> String {
        if (error as? RTSPError) == .unauthorized {
            return String(localized: "The camera turned down its camera account. Check the username and password in the Tapo app → camera → Advanced Settings → Camera Account.")
        }
        return String(localized: "Couldn't reach the camera's video. Make sure it's on and on the same network, or connected through your VPN.")
    }
}

private final class VideoLayerView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

private struct VideoLayerRepresentable: UIViewRepresentable {
    let model: LiveVideoModel
    let keepsDisplayOn: Bool

    func makeUIView(context: Context) -> UIView {
        let view = VideoLayerView()
        view.backgroundColor = .black
        view.displayLayer.videoGravity = .resizeAspect
        // On by default: a camera on Home would keep the iPhone from locking and the Mac's display from sleeping.
        view.displayLayer.preventsDisplaySleepDuringVideoPlayback = keepsDisplayOn
        model.renderer = view.displayLayer.sampleBufferRenderer
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
