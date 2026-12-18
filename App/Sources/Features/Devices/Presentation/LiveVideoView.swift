import AVFoundation
import CoreMedia
import SwiftUI
import UIKit

/// Live H.264 video from a camera's RTSP stream.
struct LiveVideoView: View {
    let stream: CameraStream

    @State private var model = LiveVideoModel()
    @State private var attempt = 0

    private struct Run: Hashable {
        let stream: CameraStream
        let attempt: Int
    }

    var body: some View {
        ZStack {
            Color.black
            VideoLayerRepresentable(model: model)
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
        .task(id: Run(stream: stream, attempt: attempt)) { await model.run(stream) }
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

    @ObservationIgnored fileprivate var renderer: AVSampleBufferVideoRenderer?
    @ObservationIgnored private var format: CMVideoFormatDescription?
    @ObservationIgnored private var waitingForKeyFrame = true

    func run(_ stream: CameraStream) async {
        state = .connecting
        format = nil
        waitingForKeyFrame = true
        renderer?.flush()
        let session = RTSPSession(stream: stream)
        do {
            for try await unit in await session.play() {
                show(unit)
            }
            if !Task.isCancelled { state = .failed(Self.message(for: RTSPError.closed)) }
        } catch {
            if !Task.isCancelled { state = .failed(Self.message(for: error)) }
        }
        await session.stop()
    }

    private func show(_ unit: H264AccessUnit) {
        guard let renderer else { return }
        if let sets = unit.parameterSets { format = Self.formatDescription(for: sets) ?? format }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding || !renderer.isReadyForMoreMediaData {
            renderer.flush()
            waitingForKeyFrame = true
        }
        if waitingForKeyFrame {
            guard unit.isKeyFrame else { return }
            waitingForKeyFrame = false
        }
        guard let format, let sample = Self.sampleBuffer(for: unit, format: format) else { return }
        renderer.enqueue(sample)
        if state != .playing { state = .playing }
    }

    private static func message(for error: any Error) -> String {
        if (error as? RTSPError) == .unauthorized {
            return String(localized: "The camera turned down its camera account. Check the username and password in the Tapo app → camera → Advanced Settings → Camera Account.")
        }
        return String(localized: "Couldn't reach the camera's video. Make sure it's on and on the same network, or connected through your VPN.")
    }

    private static func formatDescription(for sets: H264ParameterSets) -> CMVideoFormatDescription? {
        let sps = [UInt8](sets.sps)
        let pps = [UInt8](sets.pps)
        var description: CMFormatDescription?
        let status = sps.withUnsafeBufferPointer { spsBuffer in
            pps.withUnsafeBufferPointer { ppsBuffer in
                let pointers = [spsBuffer.baseAddress!, ppsBuffer.baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &description
                )
            }
        }
        return status == noErr ? description : nil
    }

    private static func sampleBuffer(for unit: H264AccessUnit, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var avcc = Data()
        for nal in unit.nalUnits {
            var length = UInt32(nal.count).bigEndian
            avcc.append(Data(bytes: &length, count: 4))
            avcc.append(nal)
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = avcc.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(unit.timestamp), timescale: 90_000),
            decodeTimeStamp: .invalid
        )
        var size = avcc.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}

private final class VideoLayerView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

private struct VideoLayerRepresentable: UIViewRepresentable {
    let model: LiveVideoModel

    func makeUIView(context: Context) -> UIView {
        let view = VideoLayerView()
        view.backgroundColor = .black
        view.displayLayer.videoGravity = .resizeAspect
        model.renderer = view.displayLayer.sampleBufferRenderer
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
