import Foundation
import Testing
@testable import HomeHub

struct DiscoveryTests {
    @Test func subnetSweepExcludesSelfNetworkAndBroadcast() {
        let subnet = LocalSubnet(address: 0xC0A8_019B, mask: 0xFFFF_FF00) // 192.168.1.155/24
        let hosts = subnet.hosts
        #expect(hosts.count == 253)
        #expect(hosts.first == "192.168.1.1")
        #expect(hosts.last == "192.168.1.254")
        #expect(!hosts.contains("192.168.1.155"))
    }

    @Test func wideSubnetsAreCappedAtSlash24() {
        #expect(LocalSubnet(address: 0x0A00_0105, mask: 0xFF00_0000).hosts.count == 253)
    }

    @Test func tapoFingerprintIsTheExact48ByteHandshake() {
        #expect(TapoProbe.isKLAPHandshake(status: 200, body: Data(count: 48)))
        #expect(!TapoProbe.isKLAPHandshake(status: 200, body: Data(count: 749)))
        #expect(!TapoProbe.isKLAPHandshake(status: 404, body: Data(count: 48)))
    }

    @Test func tapoCameraFingerprintIsItsLoginChallenge() {
        // A C211's real reply to an unsigned login.
        let c211 = #"{"error_code":-40413,"result":{"data":{"code":-40101,"time":0,"max_time":10,"encrypt_type":["3"],"nonce":"2EE4BEDDAA48C0F3","device_confirm":"DE8D"}}}"#
        #expect(TapoCameraProbe.isCameraChallenge(Data(c211.utf8)))
        #expect(!TapoCameraProbe.isCameraChallenge(Data(#"{"error_code":0,"result":{}}"#.utf8)))
        #expect(!TapoCameraProbe.isCameraChallenge(Data("<html></html>".utf8)))
    }

    @Test func hueFingerprintNeedsABridgeID() {
        #expect(HueProbe.config(from: Data(#"{"name":"Hue Bridge","bridgeid":"001788FFFE123456"}"#.utf8)) == "Hue Bridge")
        #expect(HueProbe.config(from: Data(#"{"name":"Router"}"#.utf8)) == nil)
    }

    @Test func scanTrustIsLimitedToPrivateAddresses() {
        #expect(LocalBridgeTrustDelegate.isPrivateIPv4("192.168.1.20"))
        #expect(LocalBridgeTrustDelegate.isPrivateIPv4("10.0.0.4"))
        #expect(LocalBridgeTrustDelegate.isPrivateIPv4("172.20.1.1"))
        #expect(!LocalBridgeTrustDelegate.isPrivateIPv4("8.8.8.8"))
        #expect(!LocalBridgeTrustDelegate.isPrivateIPv4("example.com"))
    }
}

/// Real network, opt-in: `TEST_RUNNER_HOMEHUB_LAN_SCAN=1 xcodebuild test …` (the simulator shares the Mac's Wi-Fi).
struct LocalNetworkScanIntegrationTests {
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["HOMEHUB_LAN_SCAN"] == "1"),
        .timeLimit(.minutes(1))
    )
    func scansTheRealNetwork() async throws {
        let subnet = try #require(LocalSubnet.current(), "No IPv4 address on en0")
        let started = ContinuousClock.now
        let found = await LocalNetworkScanner(hueBonjour: BonjourHueDiscovery(), goveeTransport: GoveeLANTransport()).scan()
        let elapsed = ContinuousClock.now - started

        let report = found.map { "\($0.kind.rawValue) \($0.host) \($0.name)" }.joined(separator: "\n")
        print("LAN_SCAN subnet=\(LocalSubnet.string(subnet.address)) hosts=\(subnet.hosts.count) elapsed=\(elapsed) found=\(found.count)\n\(report)")

        #expect(elapsed < .seconds(30))
        #expect(!found.contains { $0.host == LocalSubnet.string((subnet.address & 0xFFFF_FF00) | 1) && $0.kind == .tapo })
        if let expected = ProcessInfo.processInfo.environment["HOMEHUB_EXPECTED"] {
            let expectedIDs = Set(expected.split(separator: ",").map(String.init))
            #expect(Set(found.map(\.id)) == expectedIDs)
        }
    }
}

/// Positive control against fake devices on this Mac (python-kasa KLAP + Govee LAN responder):
/// `TEST_RUNNER_HOMEHUB_FAKE_DEVICES=1 xcodebuild test …` while the fake-device script runs.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HOMEHUB_FAKE_DEVICES"] == "1"))
struct FakeDeviceIntegrationTests {
    static let tapoHost = "127.0.0.1:18080"
    static let connection = Connection(id: "fake", kind: .tapo, name: "Fallback", host: tapoHost, createdAt: .now)

    @Test func tapoProbeRecognizesARealKLAPHandshake() async {
        let found = await TapoProbe.probe(host: Self.tapoHost, session: URLSession(configuration: .ephemeral))
        #expect(found?.kind == .tapo)
    }

    @Test func tapoReadsAndControlsOverKLAP() async throws {
        let provider = TapoProvider(
            connection: Self.connection,
            session: KLAPSession(host: Self.tapoHost, email: "test@example.com", password: "secret")
        )
        let before = try #require(try await provider.fetchDevices().first)
        #expect(before.name == "Fake Plug")
        #expect(before.kind == .plug)

        try await provider.send(.setPower(!before.state.isOn), to: before)
        let after = try #require(try await provider.fetchDevices().first)
        #expect(after.state.isOn == !before.state.isOn)
    }

    @Test func tapoRejectsWrongCredentials() async {
        let provider = TapoProvider(
            connection: Self.connection,
            session: KLAPSession(host: Self.tapoHost, email: "test@example.com", password: "wrong")
        )
        await #expect(throws: KLAPError.handshakeRejected) { try await provider.fetchDevices() }
    }

    @Test func goveeSweepFindsAndControlsOverLAN() async throws {
        let transport = GoveeLANTransport()
        let replies = try await transport.sweep(["127.0.0.1"], timeout: .seconds(1))
        #expect(replies.keys.contains("127.0.0.1"))

        let provider = GoveeLANProvider(
            connection: Connection(id: "g", kind: .govee, name: "Fake Strip", host: "127.0.0.1", createdAt: .now),
            transport: transport
        )
        let strip = try #require(try await provider.fetchDevices().first)
        try await provider.send(.setPower(true), to: strip)
        try await provider.send(.setBrightness(0.3), to: strip)
        try await provider.send(.setColor(RGBColor(red: 0, green: 0, blue: 1)), to: strip)
        let device = try #require(try await provider.fetchDevices().first)
        #expect(device.state.isOn)
        #expect(abs((device.state.brightness ?? 0) - 0.31) < 0.02)
        #expect(device.state.color == RGBColor(red: 0, green: 0, blue: 1))
    }
}

/// Real Hue bridge, opt-in: `TEST_RUNNER_HOMEHUB_HUE_HOST=<ip>`. Press the bridge's link button while it waits.
struct RealHueBridgeTests {
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["HOMEHUB_HUE_HOST"] != nil),
        .timeLimit(.minutes(2))
    )
    func pairsAndReadsLights() async throws {
        let host = try #require(ProcessInfo.processInfo.environment["HOMEHUB_HUE_HOST"])
        var key: String?
        let deadline = ContinuousClock.now + .seconds(90)
        while key == nil, ContinuousClock.now < deadline {
            do {
                key = try await HueLinkButtonPairing().pair(host: host)
            } catch HuePairingError.linkButtonNotPressed {
                try await Task.sleep(for: .seconds(2))
            }
        }
        let applicationKey = try #require(key, "Link button was not pressed within 90 s")
        print("HUE_PAIRED key_length=\(applicationKey.count)")

        let connection = Connection(id: "real-hue", kind: .hue, name: "Bridge", host: host, createdAt: .now)
        let devices = try await HueProvider(connection: connection, applicationKey: applicationKey).fetchDevices()
        print("HUE_LIGHTS count=\(devices.count)")
        for device in devices {
            print("HUE_LIGHT \(device.name) on=\(device.state.isOn) caps=\(device.capabilities.map(\.rawValue).sorted())")
        }
    }
}
