import AVFoundation
import Foundation
import Testing
import VideoToolbox
@testable import HomeHub

@MainActor
struct ClipRecorderTests {
    /// Real H.264 through the same path as the camera's, across an RTP timestamp wraparound.
    @Test func writesAPlayableClip() async throws {
        let units = try TestVideo.accessUnits(count: 30, firstTimestamp: UInt32.max - 30_000)
        let sets = try #require(units[0].parameterSets)
        let format = try #require(H264Samples.formatDescription(for: sets))
        let recorder = try ClipRecorder(format: format)
        for unit in units {
            let sample = try #require(H264Samples.sampleBuffer(for: unit, format: format))
            recorder.append(sample, timestamp: unit.timestamp)
        }
        let url = try await recorder.finish()
        defer { try? FileManager.default.removeItem(at: url) }

        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 640, height: 360))
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.15)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        #expect(reader.startReading())
        var decoded = 0
        while let sample = output.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(sample) != nil { decoded += 1 } }
        #expect(reader.status == .completed)
        #expect(decoded == 30)
    }

    @Test func aClipWithNoFramesFails() async throws {
        let units = try TestVideo.accessUnits(count: 1, firstTimestamp: 0)
        let sets = try #require(units[0].parameterSets)
        let format = try #require(H264Samples.formatDescription(for: sets))
        let recorder = try ClipRecorder(format: format)
        await #expect(throws: ClipRecorder.Failure.self) { try await recorder.finish() }
        #expect(!FileManager.default.fileExists(atPath: recorder.url.path))
    }
}

/// Encodes gray frames at 15 fps into the access units the depacketizer would produce.
private nonisolated enum TestVideo {
    final class Output: @unchecked Sendable { var samples: [CMSampleBuffer] = [] }

    static func accessUnits(count: Int, firstTimestamp: UInt32) throws -> [H264AccessUnit] {
        var created: VTCompressionSession?
        VTCompressionSessionCreate(allocator: nil, width: 640, height: 360, codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        let session = try #require(created)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        let output = Output()
        for index in 0..<count {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            let image = try #require(buffer)
            CVPixelBufferLockBaseAddress(image, [])
            memset(CVPixelBufferGetBaseAddress(image), Int32(index * 8), CVPixelBufferGetDataSize(image))
            CVPixelBufferUnlockBaseAddress(image, [])
            VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: 15), duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { _, _, sample in
                if let sample { output.samples.append(sample) }
            }
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)

        return try output.samples.enumerated().map { index, sample in
            let data = try #require(CMSampleBufferGetDataBuffer(sample)).dataBytes()
            var nals: [Data] = []
            var offset = 0
            while offset + 4 <= data.count {
                let size = data[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
                nals.append(Data(data[offset + 4..<offset + 4 + size]))
                offset += 4 + size
            }
            nals = nals.filter { (1...5).contains($0[0] & 0x1F) }
            var sets: H264ParameterSets?
            if index == 0 {
                let format = try #require(CMSampleBufferGetFormatDescription(sample))
                sets = H264ParameterSets(sps: try parameterSet(0, format), pps: try parameterSet(1, format))
            }
            return H264AccessUnit(nalUnits: nals, timestamp: firstTimestamp &+ UInt32(index * 6000), isKeyFrame: nals.contains { $0[0] & 0x1F == 5 }, parameterSets: sets)
        }
    }

    private static func parameterSet(_ index: Int, _ format: CMFormatDescription) throws -> Data {
        var pointer: UnsafePointer<UInt8>?
        var size = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
        return Data(bytes: try #require(pointer), count: size)
    }
}
