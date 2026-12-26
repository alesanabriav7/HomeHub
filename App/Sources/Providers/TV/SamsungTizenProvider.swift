import Foundation
import os

/// Samsung Tizen TVs and smart monitors. Three local APIs:
/// - `http://<tv>:8001/api/v2/`: device info and power state, no auth.
/// - `wss://<tv>:8002/.../samsung.remote.control`: remote keys, token issued after "Allow" on screen.
/// - UPnP RenderingControl on 9197: absolute volume and mute, no auth.
nonisolated struct SamsungTizenProvider: DeviceProvider {
    let connection: Connection
    let remote: SamsungRemoteSession
    let session: URLSession

    init(connection: Connection, remote: SamsungRemoteSession) {
        self.connection = connection
        self.remote = remote
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        self.session = URLSession(configuration: configuration)
    }

    func fetchDevices() async throws -> [Device] {
        let info = try await deviceInfo()
        async let volume = try? UPnPRenderingControl(host: connection.host, session: session).volume()
        async let muted = try? UPnPRenderingControl(host: connection.host, session: session).isMuted()
        async let apps = info.isOn ? (try? remote.installedApps()) : nil

        var media = MediaState(volume: await volume, isMuted: await muted)
        media.apps = await apps ?? []
        var capabilities: Set<Capability> = [.power, .volume, .remote]
        if media.isMuted != nil { capabilities.insert(.mute) }
        if !media.apps.isEmpty { capabilities.insert(.apps) }

        return [
            Device(
                connectionID: connection.id,
                nativeID: info.mac ?? connection.host,
                name: connection.name,
                kind: .tv,
                capabilities: capabilities,
                state: DeviceState(isOn: info.isOn, isReachable: true, media: media),
                info: HomeHub.DeviceInfo(model: info.model)
            ),
        ]
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        let upnp = UPnPRenderingControl(host: connection.host, session: session)
        switch command {
        case .setPower(let on):
            let info = try? await deviceInfo()
            if let info {
                guard info.isOn != on else { return }
                try await remote.press("KEY_POWER")
            } else if on {
                guard WakeOnLAN.wake(mac: device.nativeID, host: connection.host) else { throw TVError.cannotWake }
            }
        case .setVolume(let volume):
            try await upnp.setVolume(volume)
        case .stepVolume(let up):
            try await remote.press(up ? "KEY_VOLUP" : "KEY_VOLDOWN")
        case .setMuted(let isMuted):
            try await upnp.setMuted(isMuted)
        case .launchApp(let id):
            try await launch(appID: id)
        case .press(let key):
            try await remote.press(SamsungMessage.keyCode(key))
        case .setBrightness, .setColor, .setColorTemperature, .selectInput, .move:
            throw DeviceHubError.unsupported(command.requiredCapability)
        }
    }

    private func deviceInfo() async throws -> SamsungMessage.DeviceInfo {
        guard let url = URL(string: "http://\(connection.host):8001/api/v2/") else { throw HueAPIError.invalidHost }
        let (data, _) = try await session.data(from: url)
        return try SamsungMessage.deviceInfo(from: data)
    }

    private func launch(appID: String) async throws {
        guard let url = URL(string: "http://\(connection.host):8001/api/v2/applications/\(appID)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw TVError.rejected("launch failed") }
    }
}

/// Remote-control channel. The token survives reconnects; a new one may be issued and is kept in memory.
actor SamsungRemoteSession {
    private let host: String
    private var token: String?
    private var socket: LocalWebSocket?

    init(host: String, token: String?) {
        self.host = host
        self.token = token
    }

    /// Pairing: shows "Allow" on the TV and returns the token once the user accepts.
    func pair(timeout: Duration) async throws -> String {
        try await connect(timeout: timeout)
        guard let token else {
            Log.samsung.error("No token from \(self.host, privacy: .public): the TV prompt wasn't answered in time")
            throw TVError.pairingTimedOut
        }
        Log.samsung.info("Remote access granted by \(self.host, privacy: .public)")
        return token
    }

    func press(_ key: String) async throws {
        let socket = try await connected()
        try await socket.send(SamsungMessage.key(key))
    }

    func installedApps() async throws -> [MediaSource] {
        let socket = try await connected()
        let reply = try await socket.exchange(SamsungMessage.installedAppsRequest, timeout: .seconds(4)) { data in
            JSON.object(data)?["event"] as? String == "ed.installedApp.get"
        }
        return SamsungMessage.apps(from: reply)
    }

    private func connected() async throws -> LocalWebSocket {
        if let socket, await socket.isOpen { return socket }
        try await connect(timeout: .seconds(5))
        guard let socket else { throw LocalWebSocketError.closed }
        return socket
    }

    private func connect(timeout: Duration) async throws {
        guard let url = SamsungMessage.remoteURL(host: host, token: token) else { throw HueAPIError.invalidHost }
        let socket = LocalWebSocket(url: url)
        let reply = try await socket.exchange(nil, timeout: timeout) { data in
            let event = JSON.object(data)?["event"] as? String
            return event == "ms.channel.connect" || event == "ms.channel.unauthorized" || event == "ms.channel.timeOut"
        }
        guard JSON.object(reply)?["event"] as? String == "ms.channel.connect" else {
            await socket.close()
            throw TVError.rejected("remote access was denied on the TV")
        }
        if let issued = SamsungMessage.token(fromConnect: reply) { token = issued }
        self.socket = socket
    }
}

nonisolated enum SamsungMessage {
    struct DeviceInfo: Equatable {
        let name: String
        let isOn: Bool
        let mac: String?
        var model: String? = nil
    }

    static func remoteURL(host: String, token: String?) -> URL? {
        let name = Data("HomeHub".utf8).base64EncodedString()
        var components = URLComponents(string: "wss://\(host):8002/api/v2/channels/samsung.remote.control")
        components?.queryItems = [URLQueryItem(name: "name", value: name)] + (token.map { [URLQueryItem(name: "token", value: $0)] } ?? [])
        return components?.url
    }

    static func deviceInfo(from data: Data) throws -> DeviceInfo {
        guard let device = JSON.object(data)?["device"] as? [String: Any],
              (device["type"] as? String)?.contains("Samsung") == true
        else { throw TVError.rejected("not a Samsung TV") }
        let mac = (device["wifiMac"] as? String).flatMap { WakeOnLAN.packet(mac: $0) != nil ? $0.lowercased() : nil }
        return DeviceInfo(
            name: htmlUnescaped(device["name"] as? String ?? "Samsung TV"),
            isOn: (device["PowerState"] as? String).map { $0 == "on" } ?? true,
            mac: mac,
            model: (device["modelName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    static func token(fromConnect data: Data) -> String? {
        ((JSON.object(data)?["data"] as? [String: Any])?["token"] as? String)
    }

    static func key(_ code: String) -> String {
        JSON.string([
            "method": "ms.remote.control",
            "params": ["Cmd": "Click", "DataOfCmd": code, "Option": "false", "TypeOfRemote": "SendRemoteKey"],
        ])
    }

    static let installedAppsRequest = JSON.string([
        "method": "ms.channel.emit",
        "params": ["event": "ed.installedApp.get", "to": "host"],
    ])

    static func apps(from data: Data) -> [MediaSource] {
        guard let list = (JSON.object(data)?["data"] as? [String: Any])?["data"] as? [[String: Any]] else { return [] }
        return list
            .compactMap { app in
                guard let id = app["appId"] as? String, let name = app["name"] as? String else { return nil }
                return MediaSource(id: id, name: name)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func keyCode(_ key: RemoteKey) -> String {
        switch key {
        case .up: "KEY_UP"
        case .down: "KEY_DOWN"
        case .left: "KEY_LEFT"
        case .right: "KEY_RIGHT"
        case .select: "KEY_ENTER"
        case .back: "KEY_RETURN"
        case .home: "KEY_HOME"
        case .play: "KEY_PLAY"
        case .pause: "KEY_PAUSE"
        }
    }

    static func htmlUnescaped(_ text: String) -> String {
        [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}

/// UPnP RenderingControl (SOAP) for absolute volume and mute.
nonisolated struct UPnPRenderingControl {
    let host: String
    let session: URLSession

    func volume() async throws -> Int {
        let reply = try await call("GetVolume")
        guard let value = Self.value("CurrentVolume", in: reply).flatMap(Int.init) else { throw TVError.rejected("no volume") }
        return value
    }

    func isMuted() async throws -> Bool {
        let reply = try await call("GetMute")
        guard let value = Self.value("CurrentMute", in: reply) else { throw TVError.rejected("no mute") }
        return value == "1" || value == "true"
    }

    func setVolume(_ volume: Int) async throws {
        _ = try await call("SetVolume", extra: "<DesiredVolume>\(min(max(volume, 0), 100))</DesiredVolume>")
    }

    func setMuted(_ isMuted: Bool) async throws {
        _ = try await call("SetMute", extra: "<DesiredMute>\(isMuted ? 1 : 0)</DesiredMute>")
    }

    static func envelope(_ action: String, extra: String = "") -> String {
        """
        <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) \
        xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1"><InstanceID>0</InstanceID>\
        <Channel>Master</Channel>\(extra)</u:\(action)></s:Body></s:Envelope>
        """
    }

    static func value(_ tag: String, in xml: String) -> String? {
        guard let start = xml.range(of: "<\(tag)>"), let end = xml.range(of: "</\(tag)>", range: start.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[start.upperBound..<end.lowerBound])
    }

    private func call(_ action: String, extra: String = "") async throws -> String {
        guard let url = URL(string: "http://\(host):9197/upnp/control/RenderingControl1") else { throw HueAPIError.invalidHost }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:schemas-upnp-org:service:RenderingControl:1#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(Self.envelope(action, extra: extra).utf8)
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw TVError.rejected("\(action) failed") }
        return String(decoding: data, as: UTF8.self)
    }
}
