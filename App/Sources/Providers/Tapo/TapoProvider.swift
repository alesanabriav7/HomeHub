import Foundation

/// One Tapo plug or bulb, controlled locally with the TP-Link account credentials.
nonisolated struct TapoProvider: DeviceProvider {
    let connection: Connection
    let session: KLAPSession

    func fetchDevices() async throws -> [Device] {
        let info = try await TapoMessage.deviceInfo(from: session.call(TapoMessage.request("get_device_info")))
        return [info.device(connectionID: connection.id, fallbackName: connection.name)]
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        let reply = try await session.call(TapoMessage.request("set_device_info", params: try TapoMessage.params(for: command)))
        try TapoMessage.checkResult(reply)
    }
}

nonisolated enum TapoError: Error, Equatable {
    case deviceError(code: Int)
}

nonisolated enum TapoMessage {
    struct DeviceInfo: Decodable {
        let device_id: String
        let nickname: String?
        let type: String?
        let model: String?
        let device_on: Bool
        let brightness: Int?
        let hue: Int?
        let saturation: Int?

        func device(connectionID: Connection.ID, fallbackName: String) -> Device {
            let isBulb = type?.contains("BULB") == true
            var capabilities: Set<Capability> = [.power]
            if brightness != nil { capabilities.insert(.brightness) }
            if hue != nil && saturation != nil { capabilities.insert(.color) }
            let decodedName = nickname.flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) }
            return Device(
                connectionID: connectionID,
                nativeID: device_id,
                name: decodedName.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName,
                kind: isBulb ? .light : .plug,
                capabilities: capabilities,
                state: DeviceState(
                    isOn: device_on,
                    brightness: brightness.map { Double($0) / 100 },
                    color: hue.flatMap { hue in
                        saturation.map { HSB.rgb(hue: Double(hue) / 360, saturation: Double($0) / 100) }
                    }
                ),
                info: HomeHub.DeviceInfo(model: model)
            )
        }
    }

    static func request(_ method: String, params: [String: Any]? = nil) -> Data {
        var body: [String: Any] = ["method": method, "request_time_milis": Int(Date().timeIntervalSince1970 * 1000)]
        if let params { body["params"] = params }
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    static func params(for command: DeviceCommand) throws -> [String: Any] {
        switch command {
        case .setPower(let isOn):
            return ["device_on": isOn]
        case .setBrightness(let value):
            return ["device_on": true, "brightness": max(1, Int((min(max(value, 0), 1) * 100).rounded()))]
        case .setColor(let color):
            let hsb = HSB(color)
            return ["device_on": true, "hue": Int((hsb.hue * 360).rounded()), "saturation": Int((hsb.saturation * 100).rounded()), "color_temp": 0]
        default:
            throw DeviceHubError.unsupported(command.requiredCapability)
        }
    }

    static func deviceInfo(from data: Data) throws -> DeviceInfo {
        struct Reply: Decodable { let error_code: Int; let result: DeviceInfo? }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.error_code == 0, let result = reply.result else { throw TapoError.deviceError(code: reply.error_code) }
        return result
    }

    static func checkResult(_ data: Data) throws {
        struct Reply: Decodable { let error_code: Int }
        let code = try JSONDecoder().decode(Reply.self, from: data).error_code
        guard code == 0 else { throw TapoError.deviceError(code: code) }
    }
}

nonisolated struct HSB {
    var hue: Double
    var saturation: Double

    init(_ color: RGBColor) {
        let maxC = max(color.red, color.green, color.blue)
        let minC = min(color.red, color.green, color.blue)
        let delta = maxC - minC
        saturation = maxC == 0 ? 0 : delta / maxC
        guard delta > 0 else { hue = 0; return }
        var h: Double = switch maxC {
        case color.red: (color.green - color.blue) / delta
        case color.green: (color.blue - color.red) / delta + 2
        default: (color.red - color.green) / delta + 4
        }
        h /= 6
        hue = h < 0 ? h + 1 : h
    }

    static func rgb(hue: Double, saturation: Double) -> RGBColor {
        let h = (hue.truncatingRemainder(dividingBy: 1)) * 6
        let c = saturation
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = 1 - c
        let (r, g, b): (Double, Double, Double) = switch Int(h) {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        return RGBColor(red: r + m, green: g + m, blue: b + m)
    }
}
