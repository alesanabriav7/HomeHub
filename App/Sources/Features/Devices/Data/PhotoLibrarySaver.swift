import CoreImage
import Photos

/// Adds camera photos and clips to the person's photo library. Only asks to add, never to read it.
nonisolated enum PhotoLibrarySaver {
    enum Failure: Error { case notAllowed, encoding }

    static func requestAccess() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Failure.notAllowed }
    }

    @concurrent static func savePhoto(_ frame: VideoFrame) async throws {
        let image = CIImage(cvPixelBuffer: frame.pixelBuffer)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = CIContext().jpegRepresentation(of: image, colorSpace: space)
        else { throw Failure.encoding }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    /// Moves the file into the library; it's gone from `url` afterwards either way.
    static func saveVideo(at url: URL) async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
        }
    }
}
