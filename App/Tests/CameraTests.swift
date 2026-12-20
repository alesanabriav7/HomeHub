import Foundation
import Testing
@testable import HomeHub

struct ONVIFMessageTests {
    @Test func signsWithUsernameTokenDigest() {
        let created = Date(timeIntervalSince1970: 1_797_501_600) // 2026-12-17T10:00:00Z
        let header = ONVIFMessage.security(username: "cam", password: "pass", nonce: Data(0..<16), created: created)
        #expect(header.contains("<Username>cam</Username>"))
        #expect(header.contains(">OTxz9LYseQNkqF9kvDNLYh6wSC4=</Password>"))
        #expect(header.contains(">AAECAwQFBgcICQoLDA0ODw==</Nonce>"))
        #expect(header.contains(">2026-12-17T10:00:00Z</Created>"))
    }

    @Test func readsDeviceInformationWhateverThePrefix() {
        let xml = """
        <SOAP-ENV:Envelope><SOAP-ENV:Body><tds:GetDeviceInformationResponse>
        <tds:Manufacturer>tp-link</tds:Manufacturer><tds:Model>C211</tds:Model>
        <tds:FirmwareVersion>1.4.7 Build 250625</tds:FirmwareVersion><tds:SerialNumber>2a8b3c</tds:SerialNumber>
        </tds:GetDeviceInformationResponse></SOAP-ENV:Body></SOAP-ENV:Envelope>
        """
        #expect(ONVIFMessage.deviceInformation(from: xml) == ONVIFDeviceInformation(manufacturer: "tp-link", model: "C211", firmware: "1.4.7 Build 250625", serialNumber: "2a8b3c"))
    }

    @Test func findsServiceAddressesAndProfile() {
        let capabilities = """
        <tds:Capabilities><tt:Device><tt:XAddr>http://192.168.1.40:2020/onvif/device_service</tt:XAddr></tt:Device>
        <tt:Events><tt:XAddr>http://192.168.1.40:2020/onvif/service</tt:XAddr><tt:WSPullPointSupport>true</tt:WSPullPointSupport></tt:Events>
        <tt:Media><tt:XAddr>http://192.168.1.40:2020/onvif/service</tt:XAddr></tt:Media>
        <tt:PTZ><tt:XAddr>http://192.168.1.40:2020/onvif/ptz</tt:XAddr></tt:PTZ></tds:Capabilities>
        """
        let services = ONVIFMessage.services(from: capabilities)
        #expect(services.media?.absoluteString == "http://192.168.1.40:2020/onvif/service")
        #expect(services.ptz?.absoluteString == "http://192.168.1.40:2020/onvif/ptz")
        #expect(services.events?.absoluteString == "http://192.168.1.40:2020/onvif/service")

        let profiles = #"<trt:GetProfilesResponse><trt:Profiles fixed="true" token="profile_1"><tt:Name>mainStream</tt:Name></trt:Profiles><trt:Profiles fixed="true" token="profile_2"></trt:Profiles></trt:GetProfilesResponse>"#
        #expect(ONVIFMessage.firstProfileToken(from: profiles) == "profile_1")
    }

    @Test func readsMotionNotificationsInOrder() {
        let xml = """
        <tev:PullMessagesResponse>
        <wsnt:NotificationMessage><wsnt:Topic Dialect="http://www.onvif.org/ver10/tev/topicExpression/ConcreteSet">tns1:RuleEngine/CellMotionDetector/Motion</wsnt:Topic>
        <wsnt:Message><tt:Message UtcTime="2026-12-17T10:00:01Z" PropertyOperation="Changed"><tt:Source><tt:SimpleItem Name="VideoSourceConfigurationToken" Value="vsconf"/></tt:Source>
        <tt:Data><tt:SimpleItem Name="IsMotion" Value="true"/></tt:Data></tt:Message></wsnt:Message></wsnt:NotificationMessage>
        <wsnt:NotificationMessage><wsnt:Topic>tns1:RuleEngine/TamperDetector/Tamper</wsnt:Topic>
        <wsnt:Message><tt:Message><tt:Data><tt:SimpleItem Name="IsTamper" Value="true"/></tt:Data></tt:Message></wsnt:Message></wsnt:NotificationMessage>
        <wsnt:NotificationMessage><wsnt:Topic>tns1:RuleEngine/CellMotionDetector/Motion</wsnt:Topic>
        <wsnt:Message><tt:Message><tt:Data><tt:SimpleItem Value="false" Name="IsMotion"/></tt:Data></tt:Message></wsnt:Message></wsnt:NotificationMessage>
        </tev:PullMessagesResponse>
        """
        #expect(ONVIFMessage.motionStates(from: xml) == [true, false])
    }

    @Test func readsSubscriptionClockAndFaults() {
        let created = "<tev:CreatePullPointSubscriptionResponse><tev:SubscriptionReference><wsa5:Address>http://192.168.1.40:2020/event-0_2020</wsa5:Address></tev:SubscriptionReference></tev:CreatePullPointSubscriptionResponse>"
        #expect(ONVIFMessage.subscriptionAddress(from: created) == "http://192.168.1.40:2020/event-0_2020")

        let time = "<tt:UTCDateTime><tt:Time><tt:Hour>10</tt:Hour><tt:Minute>0</tt:Minute><tt:Second>5</tt:Second></tt:Time><tt:Date><tt:Year>2026</tt:Year><tt:Month>12</tt:Month><tt:Day>17</tt:Day></tt:Date></tt:UTCDateTime>"
        #expect(ONVIFMessage.systemDate(from: time) == Date(timeIntervalSince1970: 1_797_501_605))

        let fault = "<SOAP-ENV:Fault><SOAP-ENV:Code><SOAP-ENV:Value>SOAP-ENV:Sender</SOAP-ENV:Value><SOAP-ENV:Subcode><SOAP-ENV:Value>ter:NotAuthorized</SOAP-ENV:Value></SOAP-ENV:Subcode></SOAP-ENV:Code><SOAP-ENV:Reason><SOAP-ENV:Text xml:lang=\"en\">Sender not Authorized</SOAP-ENV:Text></SOAP-ENV:Reason></SOAP-ENV:Fault>"
        #expect(ONVIFMessage.isNotAuthorized(fault))
        #expect(ONVIFMessage.fault(in: fault) == "Sender not Authorized")
        #expect(ONVIFMessage.fault(in: created) == nil)
    }

    @Test func movesAreRightAndUpPositive() {
        #expect(ONVIFMessage.vector(for: .left) == (-1, 0))
        #expect(ONVIFMessage.vector(for: .up) == (0, 1))
        #expect(ONVIFMessage.relativeMove(profile: "profile_1", x: -0.1, y: 0).contains(#"<PanTilt x="-0.1" y="0.0""#))
    }
}

/// Expected values come from a separate Python implementation of the same handshake (as in pytapo).
struct TapoCameraKeysTests {
    private let cnonce = "0123456789ABCDEF"
    private let nonce = "NONCE123"

    @Test func tellsWhichHashTheCameraKeepsFromItsProof() {
        let sha = "C99946147FEB3E67742CF0822FA0100701EA68A1CE0FEB450ED7A7B07FF783B5NONCE1230123456789ABCDEF"
        let md5 = "5657CF3F8E4503BF64CF2F59448B7B576303D698EFEBCA951A1142F3FF29351ANONCE1230123456789ABCDEF"
        #expect(TapoCameraKeys.hashedPassword("secret", cnonce: cnonce, nonce: nonce, deviceConfirm: sha) == TapoCameraKeys.sha256Hex("secret"))
        #expect(TapoCameraKeys.hashedPassword("secret", cnonce: cnonce, nonce: nonce, deviceConfirm: md5) == TapoCameraKeys.md5("secret"))
        #expect(TapoCameraKeys.hashedPassword("wrong", cnonce: cnonce, nonce: nonce, deviceConfirm: sha) == nil)
    }

    @Test func derivesDigestKeysAndTag() throws {
        let hashed = TapoCameraKeys.sha256Hex("secret")
        #expect(TapoCameraKeys.digestPassword(hashed: hashed, cnonce: cnonce, nonce: nonce)
            == "EA39348A3ADE7D53913C6227FF43B08259984FBAD3516C798C4E57D33D1503920123456789ABCDEFNONCE123")
        let keys = TapoCameraKeys(hashedPassword: hashed, cnonce: cnonce, nonce: nonce, sequence: 5)
        #expect(keys.key.map { String(format: "%02x", $0) }.joined() == "d066ea44ad0c963a709f22d054129c9d")
        #expect(keys.iv.map { String(format: "%02x", $0) }.joined() == "4687dd2183ff2c27c1d621952e01a14a")
        #expect(keys.tag(for: Data(#"{"a":1}"#.utf8)) == "B87E9CFFB17CE710C6151215D26DA19F54457EED2F9B64F25D7B52E1B1025534")

        let encrypted = try keys.encrypt(Data(#"{"method":"x"}"#.utf8))
        #expect(encrypted.base64EncodedString() == "ATX1xv7WN8fZK25lKALUcA==")
        #expect(try keys.decrypt(encrypted) == Data(#"{"method":"x"}"#.utf8))
    }

    @Test func readsTheResultInsideAMultipleRequest() throws {
        let reply: [String: Any] = ["error_code": 0, "result": ["responses": [["method": "getLensMaskConfig", "result": ["lens_mask": ["lens_mask_info": ["enabled": "on"]]], "error_code": 0]]]]
        let result = try TapoCameraMessage.firstResult(of: reply)
        #expect(((result["lens_mask"] as? [String: Any])?["lens_mask_info"] as? [String: String])?["enabled"] == "on")
        #expect(throws: TapoCameraError.deviceError(code: -40210)) {
            try TapoCameraMessage.firstResult(of: ["error_code": 0, "result": ["responses": [["error_code": -40210]]]])
        }
    }
}

struct CameraConnectionTests {
    @Test func cameraAccountSurvivesTheKeychainEncoding() throws {
        let secret = ConnectionSecret.cameraAccount(username: "cam", password: "pass", tpLinkPassword: nil)
        let data = try JSONEncoder().encode(secret)
        #expect(try JSONDecoder().decode(ConnectionSecret.self, from: data) == secret)
    }

    @Test func cameraNeedsItsAccountBeforeItsSaved() async throws {
        let database = try AppDatabase.inMemory()
        let connections = GRDBConnectionRepository(database: database)
        let hub = DeviceHub(connections: connections, devices: GRDBDeviceRepository(database: database), factory: ScriptedFactory())
        var setup = ConnectionSetup(connections: connections, secrets: InMemorySecretStore(), hub: hub, pairing: FixturePairing())
        setup.cameraAccepts = { _, _ in }
        await #expect(throws: ConnectionError.missingCredentials) {
            try await setup.add(kind: .tapoCamera, name: "Living Room", host: "192.168.1.40", camera: .init(username: "cam", password: ""))
        }
        try await setup.add(kind: .tapoCamera, name: "Living Room", host: "192.168.1.40", camera: .init(username: " cam ", password: "pass"))
        let saved = try #require(try await connections.all().first)
        #expect(saved.kind == .tapoCamera)
        #expect(try setup.secrets.secret(for: saved.id) == .cameraAccount(username: "cam", password: "pass", tpLinkPassword: nil))
    }
}

struct TileGridTests {
    @Test func wideTilesCoverTwoColumnsAndWrapWhenOnlyOneIsLeft() {
        // 5 columns of 100 with 10 between.
        let grid = TileGridMetrics(width: 540, minimumColumnWidth: 100, spacing: 10)
        #expect(grid.columns == 5)

        let frames = grid.frames(spans: [1, 2, 1, 2, 1]) { index, _ in index == 1 ? 50 : 20 }

        #expect(frames.map(\.minX) == [0, 110, 330, 0, 220])
        #expect(frames.map(\.width) == [100, 210, 100, 210, 100])
        #expect(frames.map(\.minY) == [0, 0, 0, 60, 60])
    }

    @Test func aWideTileFitsANarrowScreenAsOneColumn() {
        let grid = TileGridMetrics(width: 150, minimumColumnWidth: 100, spacing: 10)
        #expect(grid.frames(spans: [2]) { _, _ in 20 } == [CGRect(x: 0, y: 0, width: 150, height: 20)])
    }

    @Test func camerasStartWideAndOtherTilesSmall() {
        let camera = Device(connectionID: "c", nativeID: "1", name: "Camera", kind: .camera, capabilities: [.video], state: DeviceState(isOn: true))
        let light = Device(connectionID: "h", nativeID: "2", name: "Lamp", kind: .light, capabilities: [.power], state: DeviceState(isOn: true))
        var spans = TileSpans()
        #expect(spans[camera] == .wide)
        #expect(spans[light] == .small)

        spans[camera] = .small
        #expect(TileSpans(rawValue: spans.rawValue)?[camera] == .small)
    }
}

struct SectionOrderTests {
    @Test func movingASectionPutsItWhereTheTargetWas() {
        var order = SectionOrder(kinds: [.light, .plug, .tv, .sensor, .camera])
        order.move(.camera, to: .light)
        #expect(order.kinds == [.camera, .light, .plug, .tv, .sensor])
        order.move(.light, to: .tv)
        #expect(order.kinds == [.camera, .plug, .tv, .light, .sensor])
    }

    @Test func savedOrderKeepsKindsItDoesNotKnowAtTheEnd() {
        #expect(SectionOrder(rawValue: "camera,tv,bogus")?.kinds == [.camera, .tv, .light, .plug, .sensor])
        #expect(SectionOrder(rawValue: SectionOrder(kinds: [.sensor]).rawValue)?.kinds.first == .sensor)
    }
}
