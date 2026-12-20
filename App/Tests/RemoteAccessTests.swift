import Foundation
import Synchronization
import Testing
@testable import HomeHub

struct RemoteAccessStatusTests {
    private let access = RemoteHubAccess(macName: "Studio", tailnetAddress: "100.101.1.2", homeAddress: "192.168.1.20", token: "t", updatedAt: .distantPast)

    @Test func notSetUpWithoutAccess() {
        #expect(RemoteAccessStatus.evaluate(access: nil, network: NetworkSnapshot(localAddresses: ["192.168.1.5"]), macAnswered: nil) == .notSetUp)
    }

    @Test func atHomeOnTheMacsSubnetEvenWithTailscaleOn() {
        let network = NetworkSnapshot(localAddresses: ["192.168.1.5"], tailnetAddress: "100.90.0.1")
        #expect(RemoteAccessStatus.evaluate(access: access, network: network, macAnswered: nil) == .atHome)
    }

    @Test func awayWithoutTailscale() {
        let status = RemoteAccessStatus.evaluate(access: access, network: NetworkSnapshot(localAddresses: ["10.0.0.4"]), macAnswered: nil)
        #expect(status == .tailscaleOff)
        #expect(status.problem != nil)
    }

    @Test func awayWithTailscaleDependsOnTheMac() {
        let network = NetworkSnapshot(tailnetAddress: "100.90.0.1")
        #expect(RemoteAccessStatus.evaluate(access: access, network: network, macAnswered: true) == .connected(macName: "Studio"))
        #expect(RemoteAccessStatus.evaluate(access: access, network: network, macAnswered: false) == .macUnreachable(macName: "Studio"))
        var offline = access
        offline.tailnetAddress = nil
        #expect(RemoteAccessStatus.evaluate(access: offline, network: network, macAnswered: nil) == .macTailscaleOff(macName: "Studio"))
    }

    @Test func recognizesTailnetAndPrivateAddresses() {
        #expect(NetworkInterfaces.isTailnet("100.64.0.1"))
        #expect(NetworkInterfaces.isTailnet("100.127.255.254"))
        #expect(!NetworkInterfaces.isTailnet("100.128.0.1"))
        #expect(!NetworkInterfaces.isTailnet("192.168.1.2"))
        #expect(NetworkInterfaces.isPrivate("172.20.1.1"))
        #expect(!NetworkInterfaces.isPrivate("100.64.0.1"))
    }

    @Test func commandsAndDevicesSurviveTheTrip() throws {
        let commands: [DeviceCommand] = [.setPower(true), .setColor(RGBColor(red: 1, green: 0.5, blue: 0)), .press(.select), .move(.left), .stepVolume(up: false)]
        for command in commands {
            #expect(try JSONDecoder().decode(DeviceCommand.self, from: JSONEncoder().encode(command)) == command)
        }
        let device = Fixtures.devices[4]
        #expect(try JSONDecoder().decode(Device.self, from: JSONEncoder().encode(device)) == device)
    }
}

private final class RecordingFactory: DeviceProviderFactory, Sendable {
    let sent = Mutex<[String]>([])

    func makeProvider(for connection: Connection) throws -> any DeviceProvider {
        Provider(devices: Fixtures.devices.filter { $0.connectionID == connection.id }, factory: self)
    }

    struct Provider: DeviceProvider {
        let devices: [Device]
        let factory: RecordingFactory
        func fetchDevices() async throws -> [Device] { devices }
        func send(_ command: DeviceCommand, to device: Device) async throws {
            factory.sent.withLock { $0.append("\(device.nativeID): \(command)") }
        }
    }
}

struct RemoteHubRouterTests {
    private let factory = RecordingFactory()
    private let router: RemoteHubRouter

    init() throws {
        let database = try AppDatabase.inMemory()
        try database.writer.write { db in
            for connection in Fixtures.connections { try ConnectionRecord(connection).insert(db) }
            for device in Fixtures.devices { try DeviceRecord(device).insert(db) }
        }
        let connections = GRDBConnectionRepository(database: database)
        let devices = GRDBDeviceRepository(database: database)
        try database.writer.write { db in
            try db.execute(sql: "UPDATE device SET customName = 'Couch' WHERE id = ?", arguments: ["hue/1"])
        }
        router = RemoteHubRouter(devices: devices, hub: DeviceHub(connections: connections, devices: devices, factory: factory)) { "secret" }
    }

    private func request(_ method: String, _ path: String, body: Data = Data(), token: String? = "secret") -> HTTPRequest {
        HTTPRequest(method: method, path: path, headers: token.map { ["authorization": "Bearer \($0)"] } ?? [:], body: body)
    }

    @Test func refusesAWrongOrMissingToken() async {
        #expect(await router.handle(request("GET", "/v1/status", token: "nope")).status == 401)
        #expect(await router.handle(request("GET", "/v1/status", token: nil)).status == 401)
        #expect(await router.handle(request("GET", "/v1/status")).status == 200)
    }

    @Test func refreshReturnsTheConnectionsDevicesWithTheirBrandNames() async throws {
        let response = await router.handle(request("POST", "/v1/remote/connections/hue/refresh"))
        #expect(response.status == 200)
        let decoded = try JSONDecoder().decode(RemoteHubRouter.DevicesResponse.self, from: response.body)
        #expect(decoded.refreshed)
        #expect(Set(decoded.devices.map(\.name)) == ["Sofa Lamp", "Ceiling"])
        #expect(decoded.devices.allSatisfy { $0.connectionID == "hue" && $0.reportedName == nil })
    }

    @Test func sendsACommandToTheDeviceInTheEncodedPath() async throws {
        let body = try JSONEncoder().encode(DeviceCommand.setBrightness(0.3))
        let response = await router.handle(request("POST", "/v1/remote/devices/hue%2F1/commands", body: body))
        #expect(response.status == 204)
        #expect(factory.sent.withLock { $0 } == ["1: setBrightness(0.3)"])
        #expect(await router.handle(request("POST", "/v1/remote/devices/nope/commands", body: body)).status == 404)
        #expect(await router.handle(request("POST", "/v1/remote/devices/hue%2F1/commands", body: Data("{}".utf8))).status == 400)
    }
}
