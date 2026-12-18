import Foundation

/// Where a camera's live video is and how to sign in to it.
nonisolated struct CameraStream: Hashable, Sendable {
    /// `rtsp://host:554/stream1`
    let url: URL
    let username: String
    let password: String
}

nonisolated enum PanTiltDirection: String, Codable, CaseIterable, Sendable {
    case left, right, up, down
}

/// A provider whose device is a camera: live video and motion, on top of the usual commands.
nonisolated protocol CameraProviding: DeviceProvider {
    func liveStream() throws -> CameraStream
    /// Yields `true` when the camera starts seeing motion and `false` when it stops; ends or throws when the subscription drops.
    func motionEvents() -> AsyncThrowingStream<Bool, any Error>
}
