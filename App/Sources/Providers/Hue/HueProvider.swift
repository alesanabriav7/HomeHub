import Foundation

/// Philips Hue bridge, local CLIP v2 API: `https://<bridge>/clip/v2/resource/light`.
nonisolated struct HueProvider: DeviceProvider {
    let connection: Connection
    let applicationKey: String
    let session: URLSession

    init(connection: Connection, applicationKey: String) {
        self.connection = connection
        self.applicationKey = applicationKey
        self.session = URLSession(
            configuration: .ephemeral,
            delegate: LocalBridgeTrustDelegate(host: connection.host),
            delegateQueue: nil
        )
    }

    func fetchDevices() async throws -> [Device] {
        var request = URLRequest(url: try url("/clip/v2/resource/light"))
        request.setValue(applicationKey, forHTTPHeaderField: "hue-application-key")
        let (data, response) = try await session.data(for: request)
        try HueAPIError.check(response)
        return try HueLightMapper.devices(from: data, connectionID: connection.id)
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        var request = URLRequest(url: try url("/clip/v2/resource/light/\(device.nativeID)"))
        request.httpMethod = "PUT"
        request.setValue(applicationKey, forHTTPHeaderField: "hue-application-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try HueLightMapper.body(for: command)
        let (_, response) = try await session.data(for: request)
        try HueAPIError.check(response)
    }

    private func url(_ path: String) throws -> URL {
        guard let url = URL(string: "https://\(connection.host)\(path)") else { throw HueAPIError.invalidHost }
        return url
    }
}

nonisolated enum HueAPIError: Error, Equatable {
    case invalidHost
    case unauthorized
    case status(Int)

    static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200..<300: return
        case 401, 403: throw HueAPIError.unauthorized
        default: throw HueAPIError.status(http.statusCode)
        }
    }
}

/// Pure translation between CLIP v2 JSON and the domain model, kept separate so it is testable without a bridge.
nonisolated enum HueLightMapper {
    struct Response: Decodable {
        let data: [Light]
    }

    struct Light: Decodable {
        struct Metadata: Decodable { let name: String; let archetype: String? }
        struct On: Decodable { let on: Bool }
        struct Dimming: Decodable { let brightness: Double }
        struct Color: Decodable {
            struct XY: Decodable { let x: Double; let y: Double }
            let xy: XY
        }

        let id: String
        let metadata: Metadata
        let on: On
        let dimming: Dimming?
        let color: Color?
    }

    static func devices(from data: Data, connectionID: Connection.ID) throws -> [Device] {
        try JSONDecoder().decode(Response.self, from: data).data.map { light in
            var capabilities: Set<Capability> = [.power]
            if light.dimming != nil { capabilities.insert(.brightness) }
            if light.color != nil { capabilities.insert(.color) }
            return Device(
                connectionID: connectionID,
                nativeID: light.id,
                name: light.metadata.name,
                kind: .light,
                capabilities: capabilities,
                state: DeviceState(
                    isOn: light.on.on,
                    brightness: light.dimming.map { $0.brightness / 100 },
                    color: light.color.map { HueColor.rgb(x: $0.xy.x, y: $0.xy.y) }
                ),
                info: DeviceInfo(archetype: light.metadata.archetype)
            )
        }
    }

    static func body(for command: DeviceCommand) throws -> Data {
        let body: [String: Any] = switch command {
        case .setPower(let isOn):
            ["on": ["on": isOn]]
        case .setBrightness(let value):
            ["on": ["on": true], "dimming": ["brightness": (min(max(value, 0), 1) * 100).rounded()]]
        case .setColor(let color):
            ["on": ["on": true], "color": ["xy": HueColor.xy(color)]]
        default:
            throw DeviceHubError.unsupported(command.requiredCapability)
        }
        return try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
    }
}

/// sRGB <-> CIE xy (Wide gamut D65), brightness handled separately by `dimming`.
nonisolated enum HueColor {
    static func xy(_ color: RGBColor) -> [String: Double] {
        func linear(_ c: Double) -> Double { c > 0.04045 ? pow((c + 0.055) / 1.055, 2.4) : c / 12.92 }
        let r = linear(color.red), g = linear(color.green), b = linear(color.blue)
        let x = r * 0.664511 + g * 0.154324 + b * 0.162028
        let y = r * 0.283881 + g * 0.668433 + b * 0.047685
        let z = r * 0.000088 + g * 0.072310 + b * 0.986039
        let sum = x + y + z
        guard sum > 0 else { return ["x": 0.3127, "y": 0.3290] }
        return ["x": (x / sum * 10_000).rounded() / 10_000, "y": (y / sum * 10_000).rounded() / 10_000]
    }

    static func rgb(x: Double, y: Double) -> RGBColor {
        guard y > 0 else { return RGBColor(red: 1, green: 1, blue: 1) }
        let z = 1 - x - y
        let bigY = 1.0, bigX = bigY / y * x, bigZ = bigY / y * z
        var r = bigX * 1.656492 - bigY * 0.354851 - bigZ * 0.255038
        var g = -bigX * 0.707196 + bigY * 1.655397 + bigZ * 0.036152
        var b = bigX * 0.051713 - bigY * 0.121364 + bigZ * 1.011530
        let maxComponent = max(r, g, b, 1)
        r /= maxComponent; g /= maxComponent; b /= maxComponent
        func gamma(_ c: Double) -> Double { max(0, c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055) }
        return RGBColor(red: gamma(r), green: gamma(g), blue: gamma(b))
    }
}
