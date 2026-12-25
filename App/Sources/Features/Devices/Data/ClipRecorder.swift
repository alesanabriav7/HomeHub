import AVFoundation
import CoreMedia

/// Writes a camera's H.264 to an MP4 as it arrives, without decoding or compressing it again.
/// The first sample must be a key frame.
@MainActor
final class ClipRecorder {
    enum Failure: Error { case nothingRecorded, writing((any Error)?) }

    let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    /// Samples the writer wasn't ready for. Dropping one would break every frame up to the next key frame.
    private var pending: [CMSampleBuffer] = []
    private var lastTimestamp: UInt32?
    private var time: CMTimeValue = 0

    init(format: CMVideoFormatDescription, url: URL = .temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writing(writer.error) }
        writer.startSession(atSourceTime: .zero)
    }

    /// `timestamp` is the frame's RTP time (90 kHz), which starts anywhere and wraps around.
    func append(_ sample: CMSampleBuffer, timestamp: UInt32) {
        if let lastTimestamp {
            time += max(1, CMTimeValue(Int32(bitPattern: timestamp &- lastTimestamp)))
        }
        lastTimestamp = timestamp
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: time, timescale: 90_000), decodeTimeStamp: .invalid)
        guard let retimed = try? CMSampleBuffer(copying: sample, withNewTiming: [timing]) else { return }
        pending.append(retimed)
        drain()
    }

    /// Closes the file and returns where it is. On failure the file is gone.
    func finish() async throws -> URL {
        while writer.status == .writing, !pending.isEmpty {
            drain()
            // Not cancellable: leaving the screen ends the recording but must not lose it.
            if !pending.isEmpty { await Task { try? await Task.sleep(for: .milliseconds(10)) }.value }
        }
        guard lastTimestamp != nil else {
            writer.cancelWriting()
            throw Failure.nothingRecorded
        }
        if writer.status == .writing {
            input.markAsFinished()
            await writer.finishWriting()
        }
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw Failure.writing(writer.error)
        }
        return url
    }

    private func drain() {
        var written = 0
        while written < pending.count, input.isReadyForMoreMediaData, input.append(pending[written]) { written += 1 }
        pending.removeFirst(written)
    }
}
