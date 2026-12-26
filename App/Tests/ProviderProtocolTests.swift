import Foundation
import Testing
@testable import HomeHub

struct HueTests {
    @Test func mapsCLIPv2LightsToDevices() throws {
        let json = """
        {"errors":[],"data":[
          {"id":"a1","type":"light","metadata":{"name":"Sofa"},"on":{"on":true},"dimming":{"brightness":50.0},"color":{"xy":{"x":0.3127,"y":0.329}}},
          {"id":"b2","type":"light","metadata":{"name":"Hue Plug"},"on":{"on":false}}
        ]}
        """
        let devices = try HueLightMapper.devices(from: Data(json.utf8), connectionID: "c")

        #expect(devices.map(\.id) == ["c/a1", "c/b2"])
        #expect(devices[0].capabilities == [.power, .brightness, .color])
        #expect(devices[0].state.brightness == 0.5)
        let white = try #require(devices[0].state.color)
        #expect(abs(white.red - white.blue) < 0.05)
        #expect(devices[1].capabilities == [.power])
        #expect(devices[1].state.isOn == false)
    }

    @Test func encodesCommandBodies() throws {
        #expect(String(decoding: try HueLightMapper.body(for: .setPower(false)), as: UTF8.self) == #"{"on":{"on":false}}"#)
        #expect(String(decoding: try HueLightMapper.body(for: .setBrightness(0.42)), as: UTF8.self) == #"{"dimming":{"brightness":42},"on":{"on":true}}"#)
    }

    @Test func readsAndSetsColorTemperature() throws {
        let json = """
        {"errors":[],"data":[
          {"id":"w","metadata":{"name":"White"},"on":{"on":true},"color_temperature":{"mirek":370,"mirek_valid":true,"mirek_schema":{"mirek_minimum":153,"mirek_maximum":454}}},
          {"id":"c","metadata":{"name":"Color"},"on":{"on":true},"color":{"xy":{"x":0.6,"y":0.3}},"color_temperature":{"mirek":null,"mirek_valid":false,"mirek_schema":{"mirek_minimum":153,"mirek_maximum":500}}}
        ]}
        """
        let devices = try HueLightMapper.devices(from: Data(json.utf8), connectionID: "c")

        #expect(devices[0].capabilities == [.power, .colorTemperature])
        #expect(devices[0].state.colorTemperature == 2_703)
        #expect(devices[0].info.colorTemperatureRange == 2_203...6_536)
        #expect(devices[1].capabilities == [.power, .color, .colorTemperature])
        #expect(devices[1].state.colorTemperature == nil)

        let command = DeviceCommand.setColorTemperature(2_703)
        #expect(String(decoding: try HueLightMapper.body(for: command), as: UTF8.self) == #"{"color_temperature":{"mirek":370},"on":{"on":true}}"#)
        #expect(String(decoding: try HueLightMapper.body(for: .setColorTemperature(9_000)), as: UTF8.self) == #"{"color_temperature":{"mirek":153},"on":{"on":true}}"#)
        let white = command.applied(to: devices[1].state)
        #expect(white.colorTemperature == 2_703)
        #expect(DeviceCommand.setColor(RGBColor(red: 1, green: 0, blue: 0)).applied(to: white).colorTemperature == nil)
    }

    @Test func pairingResponses() throws {
        #expect(try HueLinkButtonPairing.applicationKey(from: Data(#"[{"success":{"username":"KEY","clientkey":"X"}}]"#.utf8)) == "KEY")
        #expect(throws: HuePairingError.linkButtonNotPressed) {
            try HueLinkButtonPairing.applicationKey(from: Data(#"[{"error":{"type":101,"address":"","description":"link button not pressed"}}]"#.utf8))
        }
    }
}

struct GoveeTests {
    @Test func encodesLANCommands() throws {
        #expect(String(decoding: try GoveeMessage.encode(.setPower(true)), as: UTF8.self) == #"{"msg":{"cmd":"turn","data":{"value":1}}}"#)
        #expect(String(decoding: try GoveeMessage.encode(.setColor(RGBColor(red: 1, green: 0, blue: 0.5))), as: UTF8.self)
            == #"{"msg":{"cmd":"colorwc","data":{"color":{"b":128,"g":0,"r":255},"colorTemInKelvin":0}}}"#)
    }

    @Test func decodesStatusReply() throws {
        let reply = #"{"msg":{"cmd":"devStatus","data":{"onOff":1,"brightness":40,"color":{"r":255,"g":0,"b":0},"colorTemInKelvin":0}}}"#
        let state = try GoveeMessage.state(from: Data(reply.utf8))
        #expect(state == DeviceState(isOn: true, brightness: 0.4, color: RGBColor(red: 1, green: 0, blue: 0)))
    }

    @Test func normalizesListenerAddresses() {
        #expect(GoveeLANTransport.normalizedHost("::ffff:192.168.1.20") == "192.168.1.20")
        #expect(GoveeLANTransport.normalizedHost("192.168.1.20%en0") == "192.168.1.20")
    }
}

struct TapoTests {
    @Test func klapRoundTripsAndAdvancesSequence() throws {
        let auth = KLAPCipher.authHash(email: "me@example.com", password: "secret")
        var cipher = KLAPCipher(localSeed: Data(repeating: 1, count: 16), remoteSeed: Data(repeating: 2, count: 16), authHash: auth)
        let start = cipher.sequence
        let payload = Data(#"{"method":"get_device_info"}"#.utf8)

        let (body, sequence) = try cipher.encrypt(payload)

        #expect(sequence == start &+ 1)
        #expect(body.count == 32 + 32)
        #expect(try cipher.decrypt(body, sequence: sequence) == payload)
    }

    @Test func decodesDeviceInfo() throws {
        let nickname = Data("Coffee".utf8).base64EncodedString()
        let reply = #"{"error_code":0,"result":{"device_id":"D1","nickname":"\#(nickname)","type":"SMART.TAPOPLUG","device_on":true}}"#
        let device = try TapoMessage.deviceInfo(from: Data(reply.utf8)).device(connectionID: "c", fallbackName: "Plug")
        #expect(device.name == "Coffee")
        #expect(device.kind == .plug)
        #expect(device.capabilities == [.power])
        #expect(device.state.isOn)
    }

    @Test func hubChildrenBecomeClimateSensors() throws {
        let hub = #"{"error_code":0,"result":{"device_id":"H1","type":"SMART.TAPOHUB","model":"H100"}}"#
        #expect(try TapoMessage.deviceInfo(from: Data(hub.utf8)).isHub)

        let office = Data("Office".utf8).base64EncodedString()
        let reply = #"""
        {"error_code":0,"result":{"start_index":0,"sum":3,"child_device_list":[
          {"device_id":"S1","nickname":"\#(office)","model":"T310","status":"online","current_temp":29.0,"current_humidity":61,"temp_unit":"celsius"},
          {"device_id":"S2","model":"T315","status":"offline","current_temp":77.0,"temp_unit":"fahrenheit"},
          {"device_id":"B1","model":"S200B","status":"online"}
        ]}}
        """#
        let page = try TapoMessage.childPage(from: Data(reply.utf8))
        let sensors = page.child_device_list.compactMap { $0.sensor(connectionID: "c") }

        #expect(page.sum == 3)
        #expect(sensors.count == 2)
        #expect(sensors[0].name == "Office")
        #expect(sensors[0].kind == .sensor)
        #expect(sensors[0].capabilities == [.temperature, .humidity])
        #expect(sensors[0].state.climate == ClimateReading(celsius: 29.0, humidity: 61))
        #expect(sensors[1].state.climate?.celsius == 25.0)
        #expect(!sensors[1].state.isReachable)
    }

    @Test func setupJoinCarriesWiFiAndLocalAccount() throws {
        let account = TapoAccount(email: "homehub@local", password: "pw")
        let network = TapoWiFiNetwork(ssid: "Casa_2.4", keyType: "wpa2_psk", signalLevel: 3)
        let params = TapoOnboarding.joinParams(network: network, password: "secret123", account: account, time: ["timestamp": 1])
        let wireless = try #require(params["wireless"] as? [String: String])
        let owner = try #require(params["account"] as? [String: String])

        #expect(wireless["ssid"] == Data("Casa_2.4".utf8).base64EncodedString())
        #expect(wireless["password"] == Data("secret123".utf8).base64EncodedString())
        #expect(wireless["key_type"] == "wpa2_psk")
        #expect(owner["username"] == Data("homehub@local".utf8).base64EncodedString())
        #expect((params["time"] as? [String: Int])?["timestamp"] == 1)
    }

    @Test func localAccountIsCreatedOnceAndReused() throws {
        let secrets = InMemorySecretStore()
        let first = try TapoAccount.local(in: secrets)
        #expect(first.email == "homehub@local")
        #expect(first.password.count == 24)
        #expect(try TapoAccount.local(in: secrets) == first)
    }

    @Test func colorConversionRoundTrips() {
        let red = HSB(RGBColor(red: 1, green: 0, blue: 0))
        #expect(red.hue == 0 && red.saturation == 1)
        #expect(HSB.rgb(hue: 1.0 / 3, saturation: 1) == RGBColor(red: 0, green: 1, blue: 0))
    }
}

/// Frames verified against a real H6076 floor lamp and H617A strip (read-only probe replies).
struct GoveeBLEPacketTests {
    @Test func framesArePaddedTo20BytesWithXORChecksum() {
        let frame = GoveeBLEPacket.query(GoveeBLEPacket.power)
        #expect(frame.count == 20)
        #expect(frame.last == 0xAB)
    }

    @Test func rgbicModelsUse0To100BrightnessAndSegmentColor() throws {
        #expect(Array(try GoveeBLEPacket.encode(.setBrightness(0.3), model: "H6076").prefix(3)) == [0x33, 0x04, 30])
        #expect(Array(try GoveeBLEPacket.encode(.setPower(false), model: "H617A").prefix(3)) == [0x33, 0x01, 0x00])
        let color = try GoveeBLEPacket.encode(.setColor(RGBColor(red: 1, green: 0, blue: 0)), model: "H617A")
        #expect(Array(color.prefix(7)) == [0x33, 0x05, 0x15, 0x01, 0xFF, 0x00, 0x00])
        #expect(Array(color[12...13]) == [0xFF, 0xFF])
    }

    @Test func legacyModelsUse0To255AndSimpleColor() throws {
        #expect(Array(try GoveeBLEPacket.encode(.setBrightness(1), model: "H6001").prefix(3)) == [0x33, 0x04, 255])
        #expect(Array(try GoveeBLEPacket.encode(.setColor(RGBColor(red: 0, green: 0, blue: 1)), model: "H6001").prefix(6)) == [0x33, 0x05, 0x02, 0, 0, 255])
    }

    @Test func parsesRealReplies() {
        let on = GoveeBLEPacket.frame([0xAA, 0x01, 0x01])
        let off = GoveeBLEPacket.frame([0xAA, 0x01, 0x00])
        let full = GoveeBLEPacket.frame([0xAA, 0x04, 0x64])
        #expect(on.last == 0xAA && off.last == 0xAB && full.last == 0xCA)
        #expect(GoveeBLEPacket.isOn(on) == true)
        #expect(GoveeBLEPacket.isOn(off) == false)
        #expect(GoveeBLEPacket.brightness(full, model: "H6076") == 1)
        #expect(GoveeBLEPacket.isOn(full) == nil)
    }

    @Test func modelAndNameComeFromTheAdvertisedName() {
        #expect(GoveeBLEPacket.model(fromName: "Govee_H6076_1A2B") == "H6076")
        #expect(GoveeBLEScanner.displayName(for: "Govee_H617A_3C4D") == "Govee H617A 3C4D")
    }
}
