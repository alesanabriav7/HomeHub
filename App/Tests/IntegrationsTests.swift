import Foundation
import Synchronization
import Testing
@testable import HomeHub

/// Records what reaches each device, so tests see exactly what Siri, the API or MCP sent.
private final class RecordingFactory: DeviceProviderFactory, Sendable {
    let sent = Mutex<[String]>([])

    func makeProvider(for connection: Connection) throws -> any DeviceProvider {
        RecordingProvider(devices: Fixtures.devices.filter { $0.connectionID == connection.id }, factory: self)
    }

    func log(_ command: DeviceCommand, _ device: Device) {
        sent.withLock { $0.append("\(device.name): \(command)") }
    }
}

private struct RecordingProvider: DeviceProvider {
    let devices: [Device]
    let factory: RecordingFactory
    func fetchDevices() async throws -> [Device] { devices }
    func send(_ command: DeviceCommand, to device: Device) async throws { factory.log(command, device) }
}

private struct Home {
    let control: HomeControl
    let factory: RecordingFactory
    let scenes: any SceneRepository

    init() throws {
        let database = try AppDatabase.inMemory()
        try database.writer.write { db in
            for connection in Fixtures.connections { try ConnectionRecord(connection).insert(db) }
            for device in Fixtures.devices { try DeviceRecord(device).insert(db) }
        }
        let connections = GRDBConnectionRepository(database: database)
        let devices = GRDBDeviceRepository(database: database)
        factory = RecordingFactory()
        scenes = GRDBSceneRepository(database: database)
        control = HomeControl(devices: devices, scenes: scenes, hub: DeviceHub(connections: connections, devices: devices, factory: factory))
    }

    func router(token: String = "secret") -> LocalAPIRouter {
        LocalAPIRouter(control: control) { token }
    }

    var sent: [String] { factory.sent.withLock { $0 } }
}

private func request(_ method: String, _ path: String, body: String = "", token: String? = "secret", origin: String? = nil) -> HTTPRequest {
    var headers: [String: String] = [:]
    if let token { headers["authorization"] = "Bearer \(token)" }
    if let origin { headers["origin"] = origin }
    return HTTPRequest(method: method, path: path, headers: headers, body: Data(body.utf8))
}

private func json(_ response: HTTPResponse) -> Any? {
    try? JSONSerialization.jsonObject(with: response.body)
}

struct HomeControlTests {
    @Test func findsDevicesByIDOrByNameIgnoringCaseAndAccents() async throws {
        let home = try Home()
        let sofa = Fixtures.devices[0]
        #expect(try await home.control.device(matching: sofa.id).name == "Sofa Lamp")
        #expect(try await home.control.device(matching: "  sofa LÁMP ").id == sofa.id)
        await #expect(throws: HomeControlError.deviceNotFound("Garage")) { try await home.control.device(matching: "Garage") }
    }

    @Test func runsACustomSceneByName() async throws {
        let home = try Home()
        let sofa = Fixtures.devices[0], ceiling = Fixtures.devices[1]
        try await home.scenes.save(CustomScene.new(name: "Office", actions: [
            SceneAction(deviceID: sofa.id, turnOn: true, brightness: 0.9),
            SceneAction(deviceID: ceiling.id, turnOn: false),
        ]))

        let result = try await home.control.runScene("office")

        #expect(result == SceneRunResult(sceneName: "Office", deviceCount: 2, failedDevices: []))
        #expect(Set(home.sent) == ["Sofa Lamp: setPower(true)", "Sofa Lamp: setBrightness(0.9)", "Ceiling: setPower(false)"])
    }

    @Test func runsABuiltInScene() async throws {
        let home = try Home()
        let result = try await home.control.runScene("builtin.goodNight")
        #expect(result.sceneName == "Good Night")
        #expect(home.sent.contains("Sofa Lamp: setPower(false)"))
        #expect(!home.sent.contains { $0.hasPrefix("Coffee Maker") }, "Plugs are left alone")
    }

    @Test func allLightsSkipsPlugsTVsAndUnreachableDevices() async throws {
        let home = try Home()
        let failed = try await home.control.setAllLights(on: false)
        #expect(failed.isEmpty)
        #expect(Set(home.sent) == ["Sofa Lamp: setPower(false)", "Ceiling: setPower(false)", "Desk Strip: setPower(false)"])
    }

    @Test func refusesCommandsADeviceCantDo() async throws {
        let home = try Home()
        let plug = try await home.control.device(matching: "Coffee Maker")
        await #expect(throws: HomeControlError.unsupported(device: "Coffee Maker", capability: .brightness)) {
            try await home.control.send([.setBrightness(0.5)], to: plug)
        }
        #expect(home.sent.isEmpty)
    }
}

struct LocalAPITests {
    @Test func rejectsMissingOrWrongTokensAndWebPages() async throws {
        let router = try Home().router()
        #expect(await router.handle(request("GET", "/v1/devices", token: nil)).status == 401)
        #expect(await router.handle(request("GET", "/v1/devices", token: "secreT")).status == 401)
        #expect(await router.handle(request("GET", "/v1/devices", origin: "https://evil.example")).status == 403)
        #expect(await router.handle(request("GET", "/v1/devices", origin: "http://localhost:3000")).status == 200)
    }

    @Test func refusesEverythingWhileNoTokenExists() async throws {
        let router = try Home().router(token: "")
        #expect(await router.handle(request("GET", "/v1/devices", token: "")).status == 401)
    }

    @Test func listsDevicesWithTheirState() async throws {
        let response = await (try Home().router()).handle(request("GET", "/v1/devices"))
        let devices = try #require(json(response) as? [[String: Any]])
        let sofa = try #require(devices.first { $0["name"] as? String == "Sofa Lamp" })
        #expect(sofa["on"] as? Bool == true)
        #expect(sofa["brightness"] as? Int == 80)
        #expect(sofa["color"] as? String == "#FFBF73")
        #expect(sofa["type"] as? String != nil)
    }

    @Test func controlsADeviceByEncodedIDOrName() async throws {
        let home = try Home()
        let router = home.router()
        let sofa = Fixtures.devices[0]
        let encodedID = try #require(sofa.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics))

        let byID = await router.handle(request("POST", "/v1/devices/\(encodedID)", body: #"{"brightness": 40, "color": "warm white"}"#))
        #expect(byID.status == 200)
        let byName = await router.handle(request("POST", "/v1/devices/Desk%20Strip", body: #"{"on": false}"#))
        #expect((json(byName) as? [String: Any])?["on"] as? Bool == false)

        #expect(home.sent == [
            "Sofa Lamp: setBrightness(0.4)",
            "Sofa Lamp: setColor(HomeHub.RGBColor(red: 1.0, green: 0.72, blue: 0.42))",
            "Desk Strip: setPower(false)",
        ])
    }

    @Test func explainsBadInput() async throws {
        let router = try Home().router()
        let badColor = await router.handle(request("POST", "/v1/devices/Sofa%20Lamp", body: #"{"color": "plaid"}"#))
        #expect(badColor.status == 400)
        let unsupported = await router.handle(request("POST", "/v1/devices/Coffee%20Maker", body: #"{"brightness": 50}"#))
        #expect(unsupported.status == 422)
        let missing = await router.handle(request("GET", "/v1/devices/Garage"))
        #expect(missing.status == 404)
        let empty = await router.handle(request("POST", "/v1/devices/Sofa%20Lamp", body: "{}"))
        #expect(empty.status == 400)
    }

    @Test func picksATVInputByName() async throws {
        let home = try Home()
        let response = await home.router().handle(request("POST", "/v1/devices/Living%20Room%20TV", body: #"{"input": "ps5"}"#))
        #expect(response.status == 200)
        #expect(home.sent == ["Living Room TV: selectInput(\"HDMI_2\")"])
    }

    @Test func runsScenesAndAllLights() async throws {
        let home = try Home()
        let router = home.router()
        let scenes = try #require(json(await router.handle(request("GET", "/v1/scenes"))) as? [[String: Any]])
        #expect(scenes.contains { $0["id"] as? String == "builtin.relax" })

        let run = await router.handle(request("POST", "/v1/scenes/Relax/run"))
        #expect((json(run) as? [String: Any])?["scene"] as? String == "Relax")

        let lights = await router.handle(request("POST", "/v1/lights", body: #"{"on": true}"#))
        #expect(lights.status == 200)
    }
}

struct MCPTests {
    private func call(_ router: LocalAPIRouter, _ body: String) async -> [String: Any]? {
        json(await router.handle(request("POST", "/mcp", body: body))) as? [String: Any]
    }

    @Test func initializesAndListsTools() async throws {
        let router = try Home().router()
        let initialize = try #require(await call(router, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#))
        let result = try #require(initialize["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "homehub")

        let notification = await router.handle(request("POST", "/mcp", body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        #expect(notification.status == 202)

        let list = try #require(await call(router, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == ["list_devices", "control_device", "list_scenes", "run_scene", "set_all_lights"])
    }

    @Test func controlsADeviceThroughATool() async throws {
        let home = try Home()
        let reply = try #require(await call(home.router(), ##"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"control_device","arguments":{"device":"desk strip","color":"#0000FF"}}}"##))
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == false)
        #expect(home.sent == ["Desk Strip: setColor(HomeHub.RGBColor(red: 0.0, green: 0.0, blue: 1.0))"])
    }

    @Test func reportsToolErrorsInTheResult() async throws {
        let reply = try #require(await call(try Home().router(), #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"run_scene","arguments":{"scene":"Party"}}}"#))
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(text.contains("No scene called"))
    }

    @Test func unknownMethodsAreJSONRPCErrors() async throws {
        let reply = try #require(await call(try Home().router(), #"{"jsonrpc":"2.0","id":5,"method":"resources/list"}"#))
        #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32601)
    }
}

struct HTTPMessageTests {
    @Test func waitsForTheWholeBody() {
        let head = "POST /v1/lights HTTP/1.1\r\nHost: localhost\r\nContent-Length: 12\r\n\r\n"
        #expect(HTTPRequest.parse(Data((head + #"{"on":"#).utf8)) == .incomplete)
        guard case .complete(let request, let consumed) = HTTPRequest.parse(Data((head + #"{"on": true}"#).utf8)) else {
            Issue.record("Expected a complete request")
            return
        }
        #expect(request.method == "POST")
        #expect(request.pathSegments == ["v1", "lights"])
        #expect(request.header("Content-Length") == "12")
        #expect(consumed == head.utf8.count + 12)
    }

    @Test func keepsEncodedSlashesInsideOneSegment() {
        let request = HTTPRequest(method: "GET", path: "/v1/devices/hue%2F1?x=1", headers: [:], body: Data())
        #expect(request.pathSegments == ["v1", "devices", "hue/1"])
    }

    @Test func rejectsGarbageAndHugeBodies() {
        #expect(HTTPRequest.parse(Data("hello\r\n\r\n".utf8)) == .invalid)
        #expect(HTTPRequest.parse(Data("POST / HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n".utf8)) == .invalid)
    }
}
