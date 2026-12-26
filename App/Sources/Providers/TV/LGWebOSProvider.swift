import Foundation
import os

/// LG webOS TV over SSAP (`wss://<tv>:3001`). Registration uses an unsigned manifest: since late-2026 firmware,
/// the signed manifest from lgtv2 is rejected with "403 blacklisted certificate", while an unsigned one prompts on the TV.
/// Asleep, the TV ignores SSAP and often Wake-on-LAN, but keeps its HomeKit channel alive: HomeKit wakes it and reports its state.
nonisolated struct LGWebOSProvider: DeviceProvider {
    let connection: Connection
    let session: SSAPSession
    var homeKit: (any TVPowerControlling)?

    func fetchDevices() async throws -> [Device] {
        let power: Data
        do {
            power = try await session.request("ssap://com.webos.service.tvpower/power/getPowerState")
        } catch {
            guard let homeKit, let isOn = try? await homeKit.isOn(tvNamed: connection.name) else { throw error }
            return [LGMessage.asleepDevice(connection: connection, isOn: isOn)]
        }
        async let volume = try? session.request("ssap://audio/getVolume")
        async let inputs = try? session.request("ssap://tv/getExternalInputList")
        async let apps = try? session.request("ssap://com.webos.applicationManager/listLaunchPoints")
        async let foreground = try? session.request("ssap://com.webos.applicationManager/getForegroundAppInfo")
        async let network = try? session.request("ssap://com.webos.service.connectionmanager/getinfo")
        async let system = try? session.request("ssap://system/getSystemInfo")

        let device = LGMessage.device(
            connection: connection,
            power: power,
            volume: await volume,
            inputs: await inputs,
            apps: await apps,
            foreground: await foreground,
            network: await network,
            system: await system
        )
        return [device]
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        switch command {
        case .setPower(true):
            if let homeKit, (try? await homeKit.setPower(true, tvNamed: connection.name)) != nil { return }
            guard let mac = device.state.media?.wakeMAC, WakeOnLAN.wake(mac: mac, host: connection.host) else {
                throw TVError.cannotWake
            }
        case .setPower(false):
            do {
                _ = try await session.request("ssap://system/turnOff")
            } catch {
                guard let homeKit else { throw error }
                try await homeKit.setPower(false, tvNamed: connection.name)
            }
        case .setVolume(let volume):
            _ = try await session.request("ssap://audio/setVolume", payload: ["volume": min(max(volume, 0), 100)])
        case .stepVolume(let up):
            _ = try await session.request(up ? "ssap://audio/volumeUp" : "ssap://audio/volumeDown")
        case .setMuted(let isMuted):
            _ = try await session.request("ssap://audio/setMute", payload: ["mute": isMuted])
        case .selectInput(let id):
            _ = try await session.request("ssap://tv/switchInput", payload: ["inputId": id])
        case .launchApp(let id):
            _ = try await session.request("ssap://system.launcher/launch", payload: ["id": id])
        case .press(let key):
            try await session.press(LGMessage.buttonName(key))
        case .setBrightness, .setColor, .setColorTemperature, .move:
            throw DeviceHubError.unsupported(command.requiredCapability)
        }
    }
}

/// Power control through another channel than SSAP (HomeKit on iOS).
nonisolated protocol TVPowerControlling: Sendable {
    func isOn(tvNamed name: String) async throws -> Bool
    func setPower(_ on: Bool, tvNamed name: String) async throws
}

nonisolated enum TVError: Error, Equatable {
    case cannotWake
    case rejected(String)
    case pairingTimedOut
}

/// One registered SSAP connection, reopened on demand.
actor SSAPSession {
    private let host: String
    private var clientKey: String?
    private var socket: LocalWebSocket?
    private var pointer: LocalWebSocket?
    private var counter = 0

    init(host: String, clientKey: String?) {
        self.host = host
        self.clientKey = clientKey
    }

    /// Pairing: shows the prompt on the TV and returns the client key once the user accepts.
    func register(timeout: Duration = .seconds(5)) async throws -> String {
        let socket = try open()
        let reply = try await socket.exchange(LGMessage.register(clientKey: clientKey), timeout: timeout) { data in
            guard let message = JSON.object(data), message["id"] as? String == "register_0" else { return false }
            return message["type"] as? String == "registered" || message["type"] as? String == "error"
        }
        guard let key = LGMessage.clientKey(fromRegistration: reply) else {
            Log.lg.error("Registration at \(self.host, privacy: .public) refused: \(LGMessage.errorText(reply) ?? "no key", privacy: .public)")
            self.socket = nil
            await socket.close()
            throw TVError.rejected(LGMessage.errorText(reply) ?? "registration failed")
        }
        clientKey = key
        Log.lg.info("Registered with \(self.host, privacy: .public)")
        return key
    }

    /// Returns the reply's `payload` as JSON data. Reconnects once if the socket was dropped.
    func request(_ uri: String, payload: [String: any Sendable]? = nil) async throws -> Data {
        do {
            return try await send(uri, payload: payload)
        } catch LocalWebSocketError.closed {
            socket = nil
            return try await send(uri, payload: payload)
        }
    }

    func press(_ button: String) async throws {
        let pointerIsOpen = await pointer?.isOpen ?? false
        if !pointerIsOpen {
            let reply = try await request("ssap://com.webos.service.networkinput/getPointerInputSocket")
            guard let path = JSON.object(reply)?["socketPath"] as? String, let url = URL(string: path) else {
                throw TVError.rejected("no pointer socket")
            }
            pointer = LocalWebSocket(url: url)
        }
        try await pointer?.send("type:button\nname:\(button)\n\n")
    }

    private func send(_ uri: String, payload: [String: any Sendable]?) async throws -> Data {
        let socketIsOpen = await socket?.isOpen ?? false
        if !socketIsOpen {
            socket = nil
            _ = try await register()
        }
        guard let socket else { throw LocalWebSocketError.closed }
        counter += 1
        let id = "r\(counter)"
        var message: [String: Any] = ["type": "request", "id": id, "uri": uri]
        if let payload { message["payload"] = payload }
        let reply = try await socket.exchange(JSON.string(message), timeout: .seconds(5)) { data in
            guard let message = JSON.object(data), message["id"] as? String == id else { return false }
            return message["type"] as? String == "response" || message["type"] as? String == "error"
        }
        return try LGMessage.payload(fromResponse: reply)
    }

    private func open() throws -> LocalWebSocket {
        if let socket { return socket }
        guard let url = URL(string: "wss://\(host):3001") else { throw HueAPIError.invalidHost }
        let socket = LocalWebSocket(url: url)
        self.socket = socket
        return socket
    }
}

nonisolated enum LGMessage {
    static let permissions = [
        "LAUNCH", "LAUNCH_WEBAPP", "APP_TO_APP", "CONTROL_AUDIO", "CONTROL_DISPLAY", "CONTROL_INPUT_JOYSTICK",
        "CONTROL_INPUT_MEDIA_PLAYBACK", "CONTROL_INPUT_TV", "CONTROL_POWER", "CONTROL_TV_SCREEN", "CONTROL_MOUSE_AND_KEYBOARD",
        "READ_APP_STATUS", "READ_CURRENT_CHANNEL", "READ_INPUT_DEVICE_LIST", "READ_NETWORK_STATE", "READ_RUNNING_APPS",
        "READ_INSTALLED_APPS", "READ_POWER_STATE", "READ_TV_CHANNEL_LIST", "READ_SETTINGS", "WRITE_NOTIFICATION_TOAST",
    ]

    static func register(clientKey: String?) -> String {
        var payload: [String: Any] = [
            "forcePairing": false,
            "pairingType": "PROMPT",
            "manifest": ["manifestVersion": 1, "appVersion": "1.0", "permissions": permissions],
        ]
        if let clientKey { payload["client-key"] = clientKey }
        return JSON.string(["type": "register", "id": "register_0", "payload": payload])
    }

    static func clientKey(fromRegistration data: Data) -> String? {
        guard let message = JSON.object(data), message["type"] as? String == "registered" else { return nil }
        return (message["payload"] as? [String: Any])?["client-key"] as? String
    }

    static func errorText(_ data: Data) -> String? {
        JSON.object(data)?["error"] as? String
    }

    static func payload(fromResponse data: Data) throws -> Data {
        guard let message = JSON.object(data) else { throw TVError.rejected("invalid reply") }
        if message["type"] as? String == "error" { throw TVError.rejected(message["error"] as? String ?? "error") }
        let payload = message["payload"] as? [String: Any] ?? [:]
        if payload["returnValue"] as? Bool == false {
            throw TVError.rejected(payload["errorText"] as? String ?? "request failed")
        }
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    }

    static func buttonName(_ key: RemoteKey) -> String {
        switch key {
        case .up: "UP"
        case .down: "DOWN"
        case .left: "LEFT"
        case .right: "RIGHT"
        case .select: "ENTER"
        case .back: "BACK"
        case .home: "HOME"
        case .play: "PLAY"
        case .pause: "PAUSE"
        }
    }

    static func device(
        connection: Connection,
        power: Data,
        volume: Data?,
        inputs: Data?,
        apps: Data?,
        foreground: Data?,
        network: Data?,
        system: Data? = nil
    ) -> Device {
        let state = JSON.object(power)?["state"] as? String
        let isOn = state.map { $0 == "Active" || $0 == "Screen Off" } ?? true

        var media = MediaState()
        if let volume = volume.flatMap(JSON.object) {
            let status = volume["volumeStatus"] as? [String: Any] ?? volume
            media.volume = (status["volume"] as? NSNumber)?.intValue
            media.isMuted = (status["muteStatus"] as? Bool) ?? (status["muted"] as? Bool)
        }

        var inputAppIDs: [String: String] = [:]
        if let devices = inputs.flatMap(JSON.object)?["devices"] as? [[String: Any]] {
            media.inputs = devices.compactMap { device in
                guard let id = device["id"] as? String else { return nil }
                if let appID = device["appId"] as? String { inputAppIDs[appID] = id }
                return MediaSource(id: id, name: device["label"] as? String ?? id)
            }
        }
        if let points = apps.flatMap(JSON.object)?["launchPoints"] as? [[String: Any]] {
            media.apps = points
                .compactMap { point in
                    guard let id = point["id"] as? String, let title = point["title"] as? String else { return nil }
                    return MediaSource(id: id, name: title)
                }
                .filter { source in !inputAppIDs.keys.contains(source.id) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        if let appID = foreground.flatMap(JSON.object)?["appId"] as? String {
            media.currentSourceID = inputAppIDs[appID] ?? appID
        }

        media.wakeMAC = macAddress(fromNetworkInfo: network)
        return Device(
            connectionID: connection.id,
            nativeID: tvNativeID,
            name: connection.name,
            kind: .tv,
            capabilities: capabilities,
            state: DeviceState(isOn: isOn, isReachable: true, media: media),
            info: DeviceInfo(model: modelName(fromSystemInfo: system))
        )
    }

    /// `ssap://system/getSystemInfo` → e.g. "OLED55C3PUA".
    static func modelName(fromSystemInfo data: Data?) -> String? {
        guard let name = data.flatMap(JSON.object)?["modelName"] as? String else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// One TV per connection: a fixed ID keeps the row (and an open detail screen) stable whether it's awake or asleep.
    static let tvNativeID = "tv"
    static let capabilities: Set<Capability> = [.power, .volume, .mute, .inputs, .apps, .remote]

    /// Known only through HomeKit: power works, media controls wait until SSAP answers again.
    static func asleepDevice(connection: Connection, isOn: Bool) -> Device {
        Device(
            connectionID: connection.id,
            nativeID: tvNativeID,
            name: connection.name,
            kind: .tv,
            capabilities: capabilities,
            state: DeviceState(isOn: isOn, isReachable: true, media: nil)
        )
    }

    /// Prefers the wired MAC: Wake-on-LAN is most reliable over Ethernet.
    static func macAddress(fromNetworkInfo data: Data?) -> String? {
        guard let info = data.flatMap(JSON.object) else { return nil }
        for key in ["wiredInfo", "wifiInfo"] {
            if let mac = (info[key] as? [String: Any])?["macAddress"] as? String, WakeOnLAN.packet(mac: mac) != nil {
                return mac.lowercased()
            }
        }
        return nil
    }
}
