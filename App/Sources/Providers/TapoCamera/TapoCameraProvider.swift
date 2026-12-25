import Foundation
import os

/// A Tapo camera (C211 and other mains-powered Tapo cameras): live video over RTSP, pan, tilt and motion over ONVIF,
/// all with the camera account; privacy mode through the camera's own API when the TP-Link password is given.
/// "On" means the camera is watching; "off" is privacy mode, so routines, scenes and Siri can switch it like a plug.
nonisolated struct TapoCameraProvider: CameraProviding {
    let connection: Connection
    let username: String
    let password: String
    let onvif: ONVIFClient
    let control: TapoCameraControl?

    init(connection: Connection, username: String, password: String, tpLinkPassword: String?) {
        self.connection = connection
        self.username = username
        self.password = password
        onvif = ONVIFClient(host: connection.host, username: username, password: password)
        control = tpLinkPassword.flatMap { $0.isEmpty ? nil : TapoCameraControl(host: connection.host, password: $0) }
    }

    func fetchDevices() async throws -> [Device] {
        let info = try await onvif.deviceInformation()
        var capabilities: Set<Capability> = [.video, .panTilt, .motion]
        var isWatching = true
        if let control {
            do {
                isWatching = try await !control.isPrivacyOn()
                capabilities.insert(.power)
            } catch {
                Log.camera.error("Couldn't read privacy mode of '\(connection.name, privacy: .public)': \(String(describing: error), privacy: .public)")
            }
        }
        return [Device(
            connectionID: connection.id,
            nativeID: info.serialNumber ?? connection.host,
            name: connection.name,
            kind: .camera,
            capabilities: capabilities,
            state: DeviceState(isOn: isWatching),
            info: DeviceInfo(model: info.model)
        )]
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        switch command {
        case .setPower(let isOn):
            guard let control else { throw DeviceHubError.unsupported(.power) }
            try await control.setPrivacy(!isOn)
        case .move(let direction):
            try await onvif.move(direction)
        default:
            throw DeviceHubError.unsupported(command.requiredCapability)
        }
    }

    func liveStream() throws -> CameraStream {
        guard let url = URL(string: "rtsp://\(connection.host):554/stream1") else { throw ConnectionError.missingHost }
        return CameraStream(url: url, username: username, password: password)
    }

    /// Tapo's second stream is 640×360: plenty for Vision, and light on the camera and the network.
    func analysisStream() throws -> CameraStream {
        guard let url = URL(string: "rtsp://\(connection.host):554/stream2") else { throw ConnectionError.missingHost }
        return CameraStream(url: url, username: username, password: password)
    }

    func motionEvents() -> AsyncThrowingStream<Bool, any Error> {
        onvif.motionEvents()
    }

    func close() {
        onvif.close()
        control?.close()
    }
}
