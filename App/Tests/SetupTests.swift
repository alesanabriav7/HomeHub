import Foundation
import Synchronization
import Testing
@testable import HomeHub

struct ListScanner: LocalDeviceScanning {
    let devices: [DiscoveredDevice]
    func scan() async -> [DiscoveredDevice] { devices }
}

/// Hue answers "press the button" a few times; TVs can be set to refuse.
final class ScriptedPairing: ConnectionPairing {
    let buttonPressesNeeded: Int
    let tvRejects: Bool
    let hueAttempts = Mutex(0)

    init(buttonPressesNeeded: Int = 0, tvRejects: Bool = false) {
        self.buttonPressesNeeded = buttonPressesNeeded
        self.tvRejects = tvRejects
    }

    func pair(_ kind: ProviderKind, host: String) async throws -> ConnectionSecret? {
        switch kind {
        case .hue:
            let attempt = hueAttempts.withLock { $0 += 1; return $0 }
            guard attempt > buttonPressesNeeded else { throw HuePairingError.linkButtonNotPressed }
            return .hueApplicationKey("key")
        case .lgWebOS, .samsungTizen:
            if tvRejects { throw TVError.rejected("no") }
            return .tvClientKey("key")
        case .govee, .goveeBluetooth, .tapo, .tapoCamera:
            return nil
        }
    }
}

@MainActor
struct SetupTests {
    static let hue = DiscoveredDevice(kind: .hue, host: "192.168.1.10", name: "Hue Bridge")
    static let lg = DiscoveredDevice(kind: .lgWebOS, host: "192.168.1.40", name: "LG TV")
    static let tapo = DiscoveredDevice(kind: .tapo, host: "192.168.1.31", name: "Tapo Plug")
    static let govee = DiscoveredDevice(kind: .govee, host: "192.168.1.21", name: "Govee Strip")
    static let camera = DiscoveredDevice(kind: .tapoCamera, host: "192.168.1.60", name: "Tapo Camera 192.168.1.60")

    let connections: GRDBConnectionRepository
    let secrets = InMemorySecretStore()
    let hub: DeviceHub

    init() throws {
        let database = try AppDatabase.inMemory()
        connections = GRDBConnectionRepository(database: database)
        hub = DeviceHub(connections: connections, devices: GRDBDeviceRepository(database: database), factory: ScriptedFactory())
    }

    func model(
        found: [DiscoveredDevice],
        pairing: ScriptedPairing = ScriptedPairing(),
        buttonWindow: Duration = .seconds(60),
        tapoHasLocalAccount: Bool = false,
        cameraAccepts: @escaping @Sendable (Connection, ConnectionSecret) async throws -> Void = { _, _ in }
    ) -> SetupViewModel {
        var setup = ConnectionSetup(connections: connections, secrets: secrets, hub: hub, pairing: pairing)
        setup.tapoAccepts = { account, _ in account.email == "homehub@local" && tapoHasLocalAccount }
        setup.cameraAccepts = cameraAccepts
        return SetupViewModel(setup: setup, scanner: ListScanner(devices: found), buttonWindow: buttonWindow, pollInterval: .zero)
    }

    @Test func searchOffersOnlyNewDevicesAllSelected() async throws {
        try await connections.save(Connection(id: "hue", kind: .hue, name: "Hue", host: Self.hue.host, createdAt: .now))
        let setup = model(found: [Self.hue, Self.govee])

        await setup.search()

        #expect(setup.stage == .choosing)
        #expect(setup.found == [Self.govee])
        #expect(setup.selection == [Self.govee.id])
    }

    @Test func aTVOnWiFiAndEthernetIsOfferedOnceAndNotAgainOnceAdded() async throws {
        let wifi = DiscoveredDevice(kind: .lgWebOS, host: "192.168.1.41", name: "LG webOS TV OLED55")
        let wired = DiscoveredDevice(kind: .lgWebOS, host: "192.168.1.40", name: "LG webOS TV OLED55")
        let setup = model(found: [wired, wifi, Self.govee])

        await setup.search()
        #expect(setup.found == [wired, Self.govee])

        try await connections.save(Connection(id: "lg", kind: .lgWebOS, name: wired.name, host: wired.host, createdAt: .now))
        let again = model(found: [wifi, Self.govee])
        await again.search()
        #expect(again.found == [Self.govee])
    }

    @Test func hueWaitsForTheButtonThenMovesOn() async throws {
        let pairing = ScriptedPairing(buttonPressesNeeded: 3)
        let setup = model(found: [Self.hue, Self.govee], pairing: pairing)
        await setup.search()

        await setup.startPairing()

        #expect(pairing.hueAttempts.withLock { $0 } == 4)
        #expect(setup.stage == .finished)
        #expect(setup.addedCount == 2)
        #expect(try await connections.all().map(\.kind).sorted { $0.rawValue < $1.rawValue } == [.govee, .hue])
        let hueConnection = try #require(try await connections.all().first { $0.kind == .hue })
        #expect(try secrets.secret(for: hueConnection.id) == .hueApplicationKey("key"))
    }

    @Test func hueGivesUpWhenTheButtonIsNeverPressed() async {
        let setup = model(found: [Self.hue], pairing: ScriptedPairing(buttonPressesNeeded: .max), buttonWindow: .zero)
        await setup.search()

        await setup.startPairing()

        #expect(setup.stage == .pairing)
        #expect(setup.status == .failed(SetupViewModel.message(for: HuePairingError.linkButtonNotPressed, device: Self.hue)))
    }

    @Test func rejectedTVCanBeSkippedAndIsNotSaved() async throws {
        let setup = model(found: [Self.lg, Self.govee], pairing: ScriptedPairing(tvRejects: true))
        await setup.search()

        await setup.startPairing()
        guard case .failed = setup.status else {
            Issue.record("expected a failure, got \(setup.status)")
            return
        }
        await setup.skip()

        #expect(setup.stage == .finished)
        #expect(setup.outcomes == [Self.lg.id: .skipped, Self.govee.id: .added])
        #expect(try await connections.all().map(\.kind) == [.govee])
    }

    @Test func tapoAsksForTheAccountBeforeConnecting() async throws {
        let setup = model(found: [Self.tapo])
        await setup.search()

        await setup.startPairing()
        #expect(setup.status == .needsAccount)
        #expect(try await connections.all().isEmpty)

        setup.email = "me@example.com"
        setup.password = "secret"
        await setup.pairCurrent()

        #expect(setup.stage == .finished)
        let tapo = try #require(try await connections.all().first)
        #expect(try secrets.secret(for: tapo.id) == .tapoAccount(email: "me@example.com", password: "secret"))
    }

    @Test func tapoSetUpByHomeHubConnectsWithoutAskingForAnAccount() async throws {
        let setup = model(found: [Self.tapo], tapoHasLocalAccount: true)
        await setup.search()

        await setup.startPairing()

        #expect(setup.stage == .finished)
        let tapo = try #require(try await connections.all().first)
        #expect(try secrets.secret(for: tapo.id) == .tapoAccount(email: "homehub@local", password: try TapoAccount.local(in: secrets).password))
    }

    @Test func cameraAsksForItsCameraAccountThenSavesIt() async throws {
        let setup = model(found: [Self.camera])
        await setup.search()

        await setup.startPairing()
        #expect(setup.status == .needsAccount)
        #expect(setup.accountError == nil)

        setup.cameraUsername = "homehub"
        setup.cameraPassword = "secret"
        setup.tpLinkPassword = "tplink"
        await setup.pairCurrent()

        #expect(setup.stage == .finished)
        let camera = try #require(try await connections.all().first)
        #expect(try secrets.secret(for: camera.id) == .cameraAccount(username: "homehub", password: "secret", tpLinkPassword: "tplink"))
    }

    @Test func cameraWithoutACameraAccountKeepsTheFormAndSaysWhereToCreateIt() async throws {
        let setup = model(found: [Self.camera], cameraAccepts: { _, _ in throw URLError(.cannotConnectToHost) })
        await setup.search()
        await setup.startPairing()
        setup.cameraUsername = "homehub"
        setup.cameraPassword = "secret"

        await setup.pairCurrent()

        #expect(setup.status == .needsAccount)
        #expect(setup.accountError == CameraSetupMessage.message(for: URLError(.cannotConnectToHost), host: Self.camera.host))
        #expect(setup.accountError?.contains("Third-Party Compatibility") == true)
        #expect(try await connections.all().isEmpty)
    }

    @Test func unselectedDevicesAreLeftOut() async throws {
        let setup = model(found: [Self.hue, Self.govee])
        await setup.search()
        setup.toggle(Self.hue)

        await setup.startPairing()

        #expect(setup.queue == [Self.govee])
        #expect(try await connections.all().map(\.kind) == [.govee])
    }
}

struct HomeSceneTests {
    static let color = Device(connectionID: "hue", nativeID: "1", name: "Lamp", kind: .light, capabilities: [.power, .brightness, .color], state: DeviceState(isOn: false, brightness: 1))
    static let dimmable = Device(connectionID: "hue", nativeID: "2", name: "Ceiling", kind: .light, capabilities: [.power, .brightness], state: DeviceState(isOn: true, brightness: 1))
    static let silent = Device(connectionID: "govee", nativeID: "3", name: "Strip", kind: .light, capabilities: [.power], state: DeviceState(isOn: true, isReachable: false))
    static let plug = Device(connectionID: "tapo", nativeID: "4", name: "Fridge", kind: .plug, capabilities: [.power], state: DeviceState(isOn: true))
    static let tvOff = Device(connectionID: "lg", nativeID: "tv", name: "TV", kind: .tv, capabilities: [.power], state: DeviceState(isOn: false, isReachable: false))
    static let all = [color, dimmable, silent, plug, tvOff]

    @Test func movieNightDimsLightsWithWhatEachSupportsAndWakesTheTV() {
        let plan = Dictionary(uniqueKeysWithValues: HomeScene.movieNight.plan(for: Self.all).map { ($0.device.name, $0.commands) })
        #expect(plan["Lamp"] == [.setPower(true), .setBrightness(0.1), .setColor(HomeScene.warmWhite)])
        #expect(plan["Ceiling"] == [.setPower(true), .setBrightness(0.1)])
        #expect(plan["TV"] == [.setPower(true)])
        #expect(plan["Strip"] == nil)
        #expect(plan["Fridge"] == nil)
    }

    @Test func goodNightOnlyTouchesWhatIsOnAndNeverPlugs() {
        let names = HomeScene.goodNight.plan(for: Self.all).map(\.device.name)
        #expect(names == ["Ceiling"])
    }
}
