import Foundation

/// A Model Context Protocol server over Streamable HTTP (plain JSON replies, no streaming),
/// so AI agents such as Claude can see and control the home.
nonisolated struct MCPEndpoint: Sendable {
    let control: HomeControl

    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]

    func handle(_ body: Data) async -> HTTPResponse {
        guard let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let method = message["method"] as? String
        else {
            return .json(Self.error(id: NSNull(), code: -32700, message: "Expected a JSON-RPC request."))
        }
        // Notifications (no id) only need an acknowledgment.
        guard let id = message["id"] else { return HTTPResponse(status: 202) }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            let version = requested.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
            return .json(Self.result(id: id, [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "homehub", "title": "HomeHub", "version": "1.0"],
                "instructions": "Controls the lights, plugs and TVs in the user's home. List devices or scenes first, then act on them by name or ID.",
            ]))
        case "ping":
            return .json(Self.result(id: id, [:]))
        case "tools/list":
            return .json(Self.result(id: id, ["tools": Self.tools]))
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            return .json(Self.result(id: id, await call(name, arguments)))
        default:
            return .json(Self.error(id: id, code: -32601, message: "Unknown method \(method)."))
        }
    }

    private func call(_ tool: String, _ arguments: [String: Any]) async -> [String: Any] {
        do {
            let value: Any
            switch tool {
            case "list_devices":
                value = try await control.currentDevices().map(DeviceJSON.object)
            case "control_device":
                guard let name = arguments["device"] as? String else { throw APIInputError("Give \"device\": a device name or ID.") }
                let device = try await control.device(matching: name)
                var changes = arguments
                changes["device"] = nil
                value = DeviceJSON.object(try await control.send(try DeviceJSON.commands(from: changes, for: device), to: device))
            case "list_scenes":
                value = try await control.allScenes().map(SceneJSON.object)
            case "run_scene":
                guard let name = arguments["scene"] as? String else { throw APIInputError("Give \"scene\": a scene name or ID.") }
                value = SceneJSON.object(try await control.runScene(name))
            case "set_all_lights":
                guard let on = arguments["on"] as? Bool else { throw APIInputError("Give \"on\": true or false.") }
                value = ["on": on, "failed": try await control.setAllLights(on: on)]
            default:
                throw APIInputError("Unknown tool \(tool).")
            }
            return Self.toolResult(value, isError: false)
        } catch let error as APIInputError {
            return Self.toolResult(["error": error.message], isError: true)
        } catch let error as HomeControlError {
            let message = (try? JSONSerialization.jsonObject(with: LocalAPIRouter.response(for: error).body)) ?? [:]
            return Self.toolResult(message, isError: true)
        } catch {
            return Self.toolResult(["error": "The device didn't respond."], isError: true)
        }
    }

    private static func toolResult(_ value: Any, isError: Bool) -> [String: Any] {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": isError]
    }

    private static func result(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func error(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    static var tools: [[String: Any]] { [
        [
            "name": "list_devices",
            "title": "List devices",
            "description": "Lists every light, plug and TV with its current state (on, brightness 0–100, color, volume, input).",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "control_device",
            "title": "Control a device",
            "description": "Changes one device. Pass only what should change.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "device": ["type": "string", "description": "Device name or ID from list_devices."],
                    "on": ["type": "boolean"],
                    "brightness": ["type": "integer", "minimum": 0, "maximum": 100],
                    "color": ["type": "string", "description": "\"#RRGGBB\" or a name: \(LightColor.allCases.map(\.spokenName).joined(separator: ", "))."],
                    "volume": ["type": "integer", "minimum": 0, "maximum": 100],
                    "muted": ["type": "boolean"],
                    "input": ["type": "string", "description": "TV input name or ID."],
                    "app": ["type": "string", "description": "TV app name or ID."],
                ],
                "required": ["device"],
            ],
        ],
        [
            "name": "list_scenes",
            "title": "List scenes",
            "description": "Lists the user's scenes and the built-in ones.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "run_scene",
            "title": "Run a scene",
            "description": "Sets several devices at once the way a scene says.",
            "inputSchema": [
                "type": "object",
                "properties": ["scene": ["type": "string", "description": "Scene name or ID from list_scenes."]],
                "required": ["scene"],
            ],
        ],
        [
            "name": "set_all_lights",
            "title": "All lights on or off",
            "description": "Turns every light on or off. Plugs and TVs are left alone.",
            "inputSchema": [
                "type": "object",
                "properties": ["on": ["type": "boolean"]],
                "required": ["on"],
            ],
        ],
    ] }
}
