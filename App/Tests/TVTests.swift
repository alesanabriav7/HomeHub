import Foundation
import Testing
@testable import HomeHub

struct LGWebOSTests {
    @Test func registrationUsesUnsignedManifestAndStoredKey() throws {
        let message = try #require(JSON.object(Data(LGMessage.register(clientKey: "KEY").utf8)))
        let payload = try #require(message["payload"] as? [String: Any])
        let manifest = try #require(payload["manifest"] as? [String: Any])
        #expect(message["type"] as? String == "register")
        #expect(payload["client-key"] as? String == "KEY")
        #expect(payload["pairingType"] as? String == "PROMPT")
        #expect(manifest["signed"] == nil)
        #expect((manifest["permissions"] as? [String])?.contains("CONTROL_POWER") == true)
    }

    @Test func registrationReplies() throws {
        #expect(LGMessage.clientKey(fromRegistration: Data(#"{"type":"registered","id":"register_0","payload":{"client-key":"abc"}}"#.utf8)) == "abc")
        #expect(LGMessage.clientKey(fromRegistration: Data(#"{"type":"error","id":"register_0","error":"403 blacklisted certificate detected"}"#.utf8)) == nil)
        #expect(throws: TVError.rejected("401 insufficient permissions")) {
            try LGMessage.payload(fromResponse: Data(#"{"type":"error","id":"r1","error":"401 insufficient permissions"}"#.utf8))
        }
    }

    @Test func mapsTVStateInputsAndApps() {
        let connection = Connection(id: "tv", kind: .lgWebOS, name: "Living Room", host: "192.168.1.189", createdAt: .now)
        let device = LGMessage.device(
            connection: connection,
            power: Data(#"{"state":"Active","returnValue":true}"#.utf8),
            volume: Data(#"{"volumeStatus":{"volume":12,"muteStatus":true},"returnValue":true}"#.utf8),
            inputs: Data(#"{"devices":[{"id":"HDMI_1","label":"HDMI 1","appId":"com.webos.app.hdmi1"},{"id":"HDMI_2","label":"PS5","appId":"com.webos.app.hdmi2"}]}"#.utf8),
            apps: Data(#"{"launchPoints":[{"id":"youtube.leanback.v4","title":"YouTube"},{"id":"netflix","title":"Netflix"},{"id":"com.webos.app.hdmi2","title":"PS5"}]}"#.utf8),
            foreground: Data(#"{"appId":"com.webos.app.hdmi2"}"#.utf8),
            network: Data(#"{"wifiInfo":{"macAddress":"20:37:F0:89:35:D6"},"wiredInfo":{"macAddress":"00:A1:59:C1:69:67"}}"#.utf8)
        )
        #expect(device.nativeID == LGMessage.tvNativeID)
        #expect(device.state.media?.wakeMAC == "00:a1:59:c1:69:67")
        #expect(device.state.isOn)
        #expect(device.state.media?.volume == 12)
        #expect(device.state.media?.isMuted == true)
        #expect(device.state.media?.currentSourceID == "HDMI_2")
        #expect(device.state.media?.inputs.map(\.name) == ["HDMI 1", "PS5"])
        #expect(device.state.media?.apps.map(\.name) == ["Netflix", "YouTube"])
        #expect(device.status == "PS5")
    }

    @Test func standbyIsOffButReachable() {
        let connection = Connection(id: "tv", kind: .lgWebOS, name: "TV", host: "192.168.1.189", createdAt: .now)
        let device = LGMessage.device(
            connection: connection, power: Data(#"{"state":"Active Standby"}"#.utf8),
            volume: Data(#"{"volume":5,"muted":false}"#.utf8), inputs: nil, apps: nil, foreground: nil, network: nil
        )
        #expect(!device.state.isOn)
        #expect(device.state.media?.volume == 5)
        #expect(device.nativeID == LGMessage.tvNativeID)
        #expect(device.state.media?.wakeMAC == nil)
    }

    @Test func recognizesLGCertificateAndCastInfo() {
        #expect(LGProbe.isLGCertificate("LGE TV SSG"))
        #expect(!LGProbe.isLGCertificate("Philips Hue"))
        let info = LGProbe.castInfo(from: Data(#"{"name":"LG webOS TV OLED55C3","ip_address":"192.168.1.189"}"#.utf8))
        #expect(info?.name == "LG webOS TV OLED55C3")
        #expect(info?.ip == "192.168.1.189")
    }
}

import Synchronization

final class FakeTVPower: TVPowerControlling {
    let state: Mutex<Bool?>
    let calls = Mutex<[Bool]>([])
    init(isOn: Bool?) { state = Mutex(isOn) }

    func isOn(tvNamed name: String) async throws -> Bool {
        guard let value = state.withLock({ $0 }) else { throw HomeKitTVError.notFound }
        return value
    }

    func setPower(_ on: Bool, tvNamed name: String) async throws {
        calls.withLock { $0.append(on) }
        guard state.withLock({ $0 }) != nil else { throw HomeKitTVError.notFound }
        state.withLock { $0 = on }
    }
}

/// SSAP points at a closed local port, so every request fails fast, like an LG asleep.
struct LGHomeKitFallbackTests {
    static let connection = Connection(id: "lg", kind: .lgWebOS, name: "LG OLED55", host: "127.0.0.1:9", createdAt: .now)
    static let asleep = LGMessage.asleepDevice(connection: connection, isOn: false)

    func provider(_ homeKit: FakeTVPower?) -> LGWebOSProvider {
        LGWebOSProvider(connection: Self.connection, session: SSAPSession(host: Self.connection.host, clientKey: "k"), homeKit: homeKit)
    }

    @Test func asleepTVStillGetsARowFromHomeKit() async throws {
        let devices = try await provider(FakeTVPower(isOn: false)).fetchDevices()
        let tv = try #require(devices.first)
        #expect(tv.id == "lg/tv")
        #expect(!tv.state.isOn)
        #expect(tv.canControl)
        #expect(tv.status == "Off")
    }

    @Test func withoutHomeKitAnAsleepTVFailsLikeBefore() async {
        await #expect(throws: (any Error).self) { try await provider(nil).fetchDevices() }
    }

    @Test func powerOnGoesThroughHomeKit() async throws {
        let homeKit = FakeTVPower(isOn: false)
        try await provider(homeKit).send(.setPower(true), to: Self.asleep)
        #expect(homeKit.calls.withLock { $0 } == [true])
        #expect(try await homeKit.isOn(tvNamed: "LG OLED55"))
    }

    @Test func powerOffFallsBackToHomeKitWhenSSAPIsDown() async throws {
        let homeKit = FakeTVPower(isOn: true)
        try await provider(homeKit).send(.setPower(false), to: Self.asleep)
        #expect(homeKit.calls.withLock { $0 } == [false])
    }

    @Test func noHomeKitAccessoryAndNoKnownMACCannotWake() async {
        await #expect(throws: TVError.cannotWake) {
            try await provider(FakeTVPower(isOn: nil)).send(.setPower(true), to: Self.asleep)
        }
    }
}

struct SamsungTizenTests {
    /// Shape of a real `api/v2` reply, with placeholder values.
    static let apiV2 = #"{"device":{"OS":"Tizen","PowerState":"on","name":"Living Room TV","type":"Samsung SmartTV","wifiMac":"02:00:00:00:00:01","modelName":"QN55Q80C","networkType":"wireless"},"type":"Samsung SmartTV"}"#

    @Test func parsesDeviceInfo() throws {
        let info = try SamsungMessage.deviceInfo(from: Data(Self.apiV2.utf8))
        #expect(info == SamsungMessage.DeviceInfo(name: #"Living Room TV"#, isOn: true, mac: "02:00:00:00:00:01", model: "QN55Q80C"))
        #expect(throws: TVError.self) { try SamsungMessage.deviceInfo(from: Data(#"{"device":{"type":"Other"}}"#.utf8)) }
    }

    @Test func remoteChannelURLAndKeys() throws {
        let url = try #require(SamsungMessage.remoteURL(host: "192.168.1.130", token: "123"))
        #expect(url.absoluteString == "wss://192.168.1.130:8002/api/v2/channels/samsung.remote.control?name=SG9tZUh1Yg%3D%3D&token=123"
            || url.absoluteString == "wss://192.168.1.130:8002/api/v2/channels/samsung.remote.control?name=SG9tZUh1Yg==&token=123")
        let key = try #require(JSON.object(Data(SamsungMessage.key("KEY_VOLUP").utf8)))
        #expect((key["params"] as? [String: Any])?["DataOfCmd"] as? String == "KEY_VOLUP")
        #expect(SamsungMessage.token(fromConnect: Data(#"{"event":"ms.channel.connect","data":{"token":"98765","clients":[]}}"#.utf8)) == "98765")
    }

    @Test func parsesInstalledApps() {
        let reply = #"{"event":"ed.installedApp.get","data":{"data":[{"appId":"111299001912","name":"YouTube","app_type":2},{"appId":"3201907018807","name":"Netflix","app_type":2}]}}"#
        #expect(SamsungMessage.apps(from: Data(reply.utf8)).map(\.name) == ["Netflix", "YouTube"])
    }

    @Test func upnpEnvelopeAndValues() {
        #expect(UPnPRenderingControl.envelope("SetVolume", extra: "<DesiredVolume>20</DesiredVolume>").contains("<u:SetVolume xmlns:u=\"urn:schemas-upnp-org:service:RenderingControl:1\"><InstanceID>0</InstanceID><Channel>Master</Channel><DesiredVolume>20</DesiredVolume></u:SetVolume>"))
        #expect(UPnPRenderingControl.value("CurrentVolume", in: "<s:Body><u:GetVolumeResponse><CurrentVolume>7</CurrentVolume></u:GetVolumeResponse>") == "7")
    }
}

struct WakeOnLANTests {
    @Test func magicPacketIsSixFFsThenSixteenMACs() throws {
        let packet = try #require(WakeOnLAN.packet(mac: "00:a1:59:c1:69:67"))
        #expect(packet.count == 102)
        #expect(packet.prefix(6) == Data(repeating: 0xFF, count: 6))
        #expect(packet.suffix(6) == Data([0x00, 0xA1, 0x59, 0xC1, 0x69, 0x67]))
        #expect(WakeOnLAN.packet(mac: "not-a-mac") == nil)
    }

    @Test func targetsBroadcastSubnetAndHost() {
        #expect(WakeOnLAN.targets(host: "192.168.1.189") == ["255.255.255.255", "192.168.1.255", "192.168.1.189"])
    }
}

struct TVCommandStateTests {
    @Test func mediaCommandsUpdateCachedState() {
        let state = DeviceState(isOn: true, media: MediaState(volume: 10, isMuted: false))
        #expect(DeviceCommand.setVolume(150).applied(to: state).media?.volume == 100)
        #expect(DeviceCommand.stepVolume(up: false).applied(to: state).media?.volume == 9)
        #expect(DeviceCommand.setMuted(true).applied(to: state).media?.isMuted == true)
        #expect(DeviceCommand.selectInput("HDMI_2").applied(to: state).media?.currentSourceID == "HDMI_2")
    }

    @Test func unreachableTVReadsAsOffButStaysControllable() {
        let tv = Device(connectionID: "c", nativeID: "m", name: "TV", kind: .tv, capabilities: [.power],
                        state: DeviceState(isOn: true, isReachable: false))
        #expect(!tv.isOnForDisplay)
        #expect(tv.canControl)
        #expect(tv.status == "Off")
    }
}

/// Real TVs, opt-in: `TEST_RUNNER_HOMEHUB_LG_HOST` / `TEST_RUNNER_HOMEHUB_SAMSUNG_HOST`. Accept the prompt on each screen.
/// Read-only after pairing: no power, volume, or input changes.
@Suite(.serialized)
struct RealTVTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMEHUB_LG_HOST"] != nil), .timeLimit(.minutes(2)))
    func lgPairsAndReadsState() async throws {
        let host = try #require(ProcessInfo.processInfo.environment["HOMEHUB_LG_HOST"])
        let key = try await SSAPSession(host: host, clientKey: nil).register(timeout: .seconds(75))
        print("LG_PAIRED key_length=\(key.count)")
        let connection = Connection(id: "lg", kind: .lgWebOS, name: "LG", host: host, createdAt: .now)
        let device = try #require(try await LGWebOSProvider(connection: connection, session: SSAPSession(host: host, clientKey: key)).fetchDevices().first)
        Self.report("LG", device)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMEHUB_SAMSUNG_HOST"] != nil), .timeLimit(.minutes(2)))
    func samsungPairsAndReadsState() async throws {
        let host = try #require(ProcessInfo.processInfo.environment["HOMEHUB_SAMSUNG_HOST"])
        let token = try await SamsungRemoteSession(host: host, token: nil).pair(timeout: .seconds(75))
        print("SAMSUNG_PAIRED token_length=\(token.count)")
        let connection = Connection(id: "samsung", kind: .samsungTizen, name: "Samsung", host: host, createdAt: .now)
        let device = try #require(try await SamsungTizenProvider(connection: connection, remote: SamsungRemoteSession(host: host, token: token)).fetchDevices().first)
        Self.report("SAMSUNG", device)
    }

    static func report(_ tag: String, _ device: Device) {
        let media = device.state.media
        print("\(tag)_STATE mac=\(device.nativeID) on=\(device.state.isOn) volume=\(media?.volume.map(String.init) ?? "nil") muted=\(media?.isMuted.map(String.init) ?? "nil") source=\(media?.currentSourceID ?? "nil")")
        print("\(tag)_CAPS \(device.capabilities.map(\.rawValue).sorted())")
        print("\(tag)_INPUTS \(media?.inputs.map { "\($0.id)=\($0.name)" } ?? [])")
        print("\(tag)_APPS count=\(media?.apps.count ?? 0) first=\(media?.apps.prefix(6).map(\.name) ?? [])")
    }
}

/// Real commands, opt-in: `TEST_RUNNER_HOMEHUB_COMMANDS=1`. Every change is verified by reading back, then restored.
/// Keys are cached in `HOMEHUB_KEYS_FILE` so only the first run needs the link button / on-screen prompts.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HOMEHUB_COMMANDS"] == "1"))
struct RealCommandTests {
    static let env = ProcessInfo.processInfo.environment
    static let keysFile = URL(filePath: env["HOMEHUB_KEYS_FILE"] ?? NSTemporaryDirectory() + "homehub-keys.json")

    static func cachedKey(_ name: String, pair: () async throws -> String) async throws -> String {
        var keys = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: keysFile))) ?? [:]
        if let key = keys[name] { return key }
        let key = try await pair()
        keys[name] = key
        try JSONEncoder().encode(keys).write(to: keysFile)
        return key
    }

    static func settle() async throws { try await Task.sleep(for: .milliseconds(1500)) }

    @Test(.timeLimit(.minutes(3)))
    func hueDimsAndTogglesAndRestores() async throws {
        let host = Self.env["HOMEHUB_HUE_HOST"] ?? "192.168.1.199"
        let key = try await Self.cachedKey("hue") {
            let deadline = ContinuousClock.now + .seconds(90)
            while ContinuousClock.now < deadline {
                do { return try await HueLinkButtonPairing().pair(host: host) }
                catch HuePairingError.linkButtonNotPressed { try await Task.sleep(for: .seconds(2)) }
            }
            throw HuePairingError.linkButtonNotPressed
        }
        let provider = HueProvider(connection: Connection(id: "h", kind: .hue, name: "Hue", host: host, createdAt: .now), applicationKey: key)
        func light() async throws -> Device {
            try #require(try await provider.fetchDevices().first { $0.name == "Hue Play 1" })
        }
        let original = try await light()
        print("HUE_BEFORE on=\(original.state.isOn) brightness=\(original.state.brightness ?? -1)")

        try await provider.send(.setBrightness(0.1), to: original)
        try await Self.settle()
        let dimmed = try await light()
        print("HUE_DIMMED brightness=\(dimmed.state.brightness ?? -1)")
        #expect(abs((dimmed.state.brightness ?? 0) - 0.1) < 0.02)

        try await provider.send(.setPower(false), to: original)
        try await Self.settle()
        #expect(try await light().state.isOn == false)

        try await provider.send(.setBrightness(original.state.brightness ?? 1), to: original)
        try await provider.send(.setPower(original.state.isOn), to: original)
        try await Self.settle()
        let restored = try await light()
        print("HUE_RESTORED on=\(restored.state.isOn) brightness=\(restored.state.brightness ?? -1)")
        #expect(restored.state.isOn == original.state.isOn)
        #expect(abs((restored.state.brightness ?? 0) - (original.state.brightness ?? 0)) < 0.02)
    }

    @Test(.timeLimit(.minutes(3)))
    func lgStepsVolumeAndMuteThenRestores() async throws {
        let host = Self.env["HOMEHUB_LG_HOST"] ?? "192.168.1.189"
        let key = try await Self.cachedKey("lg") { try await SSAPSession(host: host, clientKey: nil).register(timeout: .seconds(75)) }
        let provider = LGWebOSProvider(
            connection: Connection(id: "lg", kind: .lgWebOS, name: "LG", host: host, createdAt: .now),
            session: SSAPSession(host: host, clientKey: key)
        )
        func media() async throws -> MediaState { try #require(try await provider.fetchDevices().first?.state.media) }
        let tv = try #require(try await provider.fetchDevices().first)
        let original = try await media()
        let volume = try #require(original.volume)
        print("LG_BEFORE volume=\(volume) muted=\(original.isMuted.map(String.init) ?? "nil")")

        try await provider.send(.stepVolume(up: false), to: tv)
        try await Self.settle()
        let lowered = try await media().volume
        print("LG_STEP_DOWN volume=\(lowered ?? -1)")
        #expect(lowered == volume - 1)

        try await provider.send(.stepVolume(up: true), to: tv)
        try await Self.settle()
        #expect(try await media().volume == volume)

        let wasMuted = original.isMuted ?? false
        try await provider.send(.setMuted(!wasMuted), to: tv)
        try await Self.settle()
        let toggled = try await media().isMuted
        print("LG_MUTE_TOGGLED muted=\(toggled.map(String.init) ?? "nil")")
        #expect(toggled == !wasMuted)

        try await provider.send(.setMuted(wasMuted), to: tv)
        try await Self.settle()
        let restored = try await media()
        print("LG_RESTORED volume=\(restored.volume ?? -1) muted=\(restored.isMuted.map(String.init) ?? "nil")")
        #expect(restored.volume == volume && restored.isMuted == wasMuted)
    }

    @Test(.timeLimit(.minutes(3)))
    func samsungRemoteKeysAndUPnPMuteThenRestores() async throws {
        let host = Self.env["HOMEHUB_SAMSUNG_HOST"] ?? "192.168.1.130"
        let token = try await Self.cachedKey("samsung") { try await SamsungRemoteSession(host: host, token: nil).pair(timeout: .seconds(75)) }
        let provider = SamsungTizenProvider(
            connection: Connection(id: "s", kind: .samsungTizen, name: "Samsung", host: host, createdAt: .now),
            remote: SamsungRemoteSession(host: host, token: token)
        )
        func media() async throws -> MediaState { try #require(try await provider.fetchDevices().first?.state.media) }
        let screen = try #require(try await provider.fetchDevices().first)
        let original = try await media()
        let volume = try #require(original.volume)
        print("SAMSUNG_BEFORE volume=\(volume) muted=\(original.isMuted.map(String.init) ?? "nil")")

        try await provider.send(.stepVolume(up: true), to: screen)
        try await Self.settle()
        let raised = try await media().volume
        print("SAMSUNG_KEY_VOLUP volume=\(raised ?? -1)")
        #expect(raised == volume + 1)

        try await provider.send(.setVolume(volume), to: screen)
        try await Self.settle()
        #expect(try await media().volume == volume)

        let wasMuted = original.isMuted ?? false
        try await provider.send(.setMuted(!wasMuted), to: screen)
        try await Self.settle()
        let toggled = try await media().isMuted
        print("SAMSUNG_MUTE_TOGGLED muted=\(toggled.map(String.init) ?? "nil")")
        #expect(toggled == !wasMuted)

        try await provider.send(.setMuted(wasMuted), to: screen)
        try await Self.settle()
        let restored = try await media()
        print("SAMSUNG_RESTORED volume=\(restored.volume ?? -1) muted=\(restored.isMuted.map(String.init) ?? "nil")")
        #expect(restored.volume == volume && restored.isMuted == wasMuted)
    }
}

/// Real power cycle, opt-in: `TEST_RUNNER_HOMEHUB_LG_POWER=1`. Uses the cached LG key (no prompt).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HOMEHUB_LG_POWER"] == "1"))
struct RealLGPowerTests {
    @Test(.timeLimit(.minutes(3)))
    func turnsOffThenWakesOverLAN() async throws {
        let host = RealCommandTests.env["HOMEHUB_LG_HOST"] ?? "192.168.1.189"
        let keys = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: RealCommandTests.keysFile))
        let key = try #require(keys["lg"], "Run the LG command test first to cache a key")
        let connection = Connection(id: "lg", kind: .lgWebOS, name: "LG", host: host, createdAt: .now)
        let provider = LGWebOSProvider(connection: connection, session: SSAPSession(host: host, clientKey: key))

        /// nil = not answering (asleep).
        func isOn() async -> Bool? {
            let fresh = LGWebOSProvider(connection: connection, session: SSAPSession(host: host, clientKey: key))
            return try? await fresh.fetchDevices().first?.state.isOn
        }
        func wait(upTo seconds: Int, until done: (Bool?) -> Bool) async -> (Bool?, Int) {
            for elapsed in stride(from: 0, through: seconds, by: 2) {
                let state = await isOn()
                if done(state) { return (state, elapsed) }
                try? await Task.sleep(for: .seconds(2))
            }
            return (await isOn(), seconds)
        }

        let tv = try #require(try await provider.fetchDevices().first)
        #expect(tv.state.isOn)
        print("LG_POWER_BEFORE on=\(tv.state.isOn) mac=\(tv.nativeID)")

        try await provider.send(.setPower(false), to: tv)
        let (offState, offAfter) = await wait(upTo: 30) { $0 != true }
        print("LG_POWER_OFF state=\(offState.map(String.init) ?? "not answering") after=\(offAfter)s")
        #expect(offState != true)

        try await Task.sleep(for: .seconds(5))
        try await provider.send(.setPower(true), to: tv)
        let (onState, onAfter) = await wait(upTo: 60) { $0 == true }
        print("LG_POWER_ON state=\(onState.map(String.init) ?? "not answering") after=\(onAfter)s")
        #expect(onState == true, "TV didn't wake: enable 'Turn on via Wi-Fi' / 'Mobile TV On' on the TV")
    }
}
