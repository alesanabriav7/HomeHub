import Foundation

/// Answers the local API and MCP requests. Network-free, so it can be tested directly.
nonisolated struct LocalAPIRouter: Sendable {
    let control: HomeControl
    /// The token callers must present; read on every request so a regenerated one applies at once.
    let token: @Sendable () -> String?

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        if let origin = request.header("origin"), !Self.isLocal(origin) {
            return .error(403, "Requests from web pages aren't allowed.")
        }
        guard let expected = token(), !expected.isEmpty,
              let presented = request.header("authorization"),
              Self.constantTimeEqual(presented, "Bearer \(expected)")
        else {
            return .error(401, "Missing or wrong token. Copy it from HomeHub → Settings → Integrations.")
        }

        let segments = request.pathSegments
        switch (request.method, segments.first) {
        case ("POST", "mcp") where segments.count == 1:
            return await MCPEndpoint(control: control).handle(request.body)
        case (_, "mcp"):
            return .error(405, "Use POST for MCP.")
        default:
            break
        }
        guard segments.first == "v1" else { return .error(404, "Not found. Try GET /v1/devices.") }
        do {
            return try await handleV1(request.method, Array(segments.dropFirst()), body: request.body)
        } catch let error as HomeControlError {
            return Self.response(for: error)
        } catch let error as APIInputError {
            return .error(400, error.message)
        } catch {
            Log.hub.error("Local API request failed: \(String(describing: error), privacy: .public)")
            return .error(502, "The device didn't respond.")
        }
    }

    private func handleV1(_ method: String, _ path: [String], body: Data) async throws -> HTTPResponse {
        switch (method, path.count, path.first) {
        case ("GET", 1, "status"):
            return .json(["name": "HomeHub", "api": 1])
        case ("GET", 1, "devices"):
            return .json(try await control.currentDevices().map(DeviceJSON.object))
        case ("GET", 2, "devices"):
            _ = try await control.currentDevices()
            return .json(DeviceJSON.object(try await control.device(matching: path[1])))
        case ("POST", 2, "devices"):
            let device = try await control.device(matching: path[1])
            let commands = try DeviceJSON.commands(from: try Self.object(body), for: device)
            return .json(DeviceJSON.object(try await control.send(commands, to: device)))
        case ("GET", 1, "scenes"):
            return .json(try await control.allScenes().map(SceneJSON.object))
        case ("POST", 3, "scenes") where path[2] == "run":
            return .json(SceneJSON.object(try await control.runScene(path[1])))
        case ("POST", 1, "lights"):
            guard let on = try Self.object(body)["on"] as? Bool else { throw APIInputError("Send {\"on\": true} or {\"on\": false}.") }
            let failed = try await control.setAllLights(on: on)
            return .json(["on": on, "failed": failed])
        case (_, _, "status"), (_, _, "devices"), (_, _, "scenes"), (_, _, "lights"):
            return .error(405, "That method isn't supported here.")
        default:
            return .error(404, "Not found. Try GET /v1/devices.")
        }
    }

    private static func object(_ body: Data) throws -> [String: Any] {
        guard !body.isEmpty else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw APIInputError("The body must be a JSON object.")
        }
        return object
    }

    static func response(for error: HomeControlError) -> HTTPResponse {
        switch error {
        case .deviceNotFound(let name): .error(404, "No device called \"\(name)\". GET /v1/devices lists them.")
        case .sceneNotFound(let name): .error(404, "No scene called \"\(name)\". GET /v1/scenes lists them.")
        case .unsupported(let device, let capability): .error(422, "\(device) doesn't support \(capability.rawValue).")
        }
    }

    private static func isLocal(_ origin: String) -> Bool {
        guard let host = URLComponents(string: origin)?.host else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

nonisolated struct APIInputError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The JSON shape of a device, and how a JSON change becomes commands. Shared by REST and MCP.
nonisolated enum DeviceJSON {
    static func object(_ device: Device) -> [String: Any] {
        var object: [String: Any] = [
            "id": device.id,
            "name": device.name,
            "kind": device.kind.rawValue,
            "type": String(describing: device.productType),
            "on": device.state.isOn,
            "reachable": device.canControl,
            "capabilities": device.capabilities.map(\.rawValue).sorted(),
        ]
        if let model = device.info.model { object["model"] = model }
        if device.capabilities.contains(.brightness), let brightness = device.state.brightness {
            object["brightness"] = Int((brightness * 100).rounded())
        }
        if device.capabilities.contains(.color), let color = device.state.color { object["color"] = hex(color) }
        if let climate = device.state.climate {
            if let celsius = climate.celsius { object["temperature_c"] = (celsius * 10).rounded() / 10 }
            if let humidity = climate.humidity { object["humidity"] = humidity }
        }
        if let media = device.state.media {
            if let volume = media.volume { object["volume"] = volume }
            if let muted = media.isMuted { object["muted"] = muted }
            if let source = media.currentSourceID { object["source"] = source }
            if !media.inputs.isEmpty { object["inputs"] = media.inputs.map { ["id": $0.id, "name": $0.name] } }
            if !media.apps.isEmpty { object["apps"] = media.apps.map { ["id": $0.id, "name": $0.name] } }
        }
        return object
    }

    /// Accepts any of: on (bool), brightness (1–100), color ("#RRGGBB" or a name like "warm white"),
    /// volume (0–100), muted (bool), input and app (an ID or name from the device).
    static func commands(from object: [String: Any], for device: Device) throws -> [DeviceCommand] {
        var commands: [DeviceCommand] = []
        if let on = object["on"] {
            guard let on = on as? Bool else { throw APIInputError("\"on\" must be true or false.") }
            commands.append(.setPower(on))
        }
        if let brightness = object["brightness"] {
            guard let value = (brightness as? NSNumber)?.doubleValue, (0...100).contains(value) else {
                throw APIInputError("\"brightness\" must be a number from 0 to 100.")
            }
            commands.append(value == 0 ? .setPower(false) : .setBrightness(value / 100))
        }
        if let color = object["color"] {
            guard let text = color as? String, let rgb = rgb(from: text) else {
                throw APIInputError("\"color\" must be \"#RRGGBB\" or one of: \(LightColor.allCases.map(\.spokenName).joined(separator: ", ")).")
            }
            commands.append(.setColor(rgb))
        }
        if let volume = object["volume"] {
            guard let value = (volume as? NSNumber)?.intValue, (0...100).contains(value) else {
                throw APIInputError("\"volume\" must be a whole number from 0 to 100.")
            }
            commands.append(.setVolume(value))
        }
        if let muted = object["muted"] {
            guard let muted = muted as? Bool else { throw APIInputError("\"muted\" must be true or false.") }
            commands.append(.setMuted(muted))
        }
        if let input = object["input"] as? String {
            commands.append(.selectInput(try source(input, in: device.state.media?.inputs ?? [], kind: "input")))
        }
        if let app = object["app"] as? String {
            commands.append(.launchApp(try source(app, in: device.state.media?.apps ?? [], kind: "app")))
        }
        guard !commands.isEmpty else {
            throw APIInputError("Nothing to change. Send on, brightness, color, volume, muted, input or app.")
        }
        return commands
    }

    static func hex(_ color: RGBColor) -> String {
        let channel = { (value: Double) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(color.red), channel(color.green), channel(color.blue))
    }

    static func rgb(from text: String) -> RGBColor? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("#"), trimmed.count == 7, let value = UInt32(trimmed.dropFirst(), radix: 16) {
            return RGBColor(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
        }
        let key = trimmed.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        return LightColor.allCases.first { $0.rawValue.lowercased() == key }?.rgb
    }

    private static func source(_ wanted: String, in sources: [MediaSource], kind: String) throws -> String {
        if let match = sources.first(where: { $0.id == wanted || $0.name.localizedCaseInsensitiveCompare(wanted) == .orderedSame }) {
            return match.id
        }
        guard sources.isEmpty else {
            throw APIInputError("No \(kind) called \"\(wanted)\". Choose from: \(sources.map(\.name).joined(separator: ", ")).")
        }
        return wanted
    }
}

nonisolated enum SceneJSON {
    static func object(_ scene: SceneSummary) -> [String: Any] {
        ["id": scene.id, "name": scene.name, "builtIn": scene.isBuiltIn]
    }

    static func object(_ result: SceneRunResult) -> [String: Any] {
        ["scene": result.sceneName, "devices": result.deviceCount, "failed": result.failedDevices]
    }
}

extension LightColor {
    nonisolated var spokenName: String {
        rawValue.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
    }
}
