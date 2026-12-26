import Foundation
import Synchronization

/// Composition root: the only place that chooses concrete implementations.
nonisolated struct AppEnvironment: Sendable {
    let connections: any ConnectionRepository
    let devices: any DeviceRepository
    let secrets: any SecretStore
    let hub: DeviceHub
    let scanner: any LocalDeviceScanning
    let pairing: any ConnectionPairing
    let routines: any RoutineRepository
    let routineRunner: RoutineRunner
    let scenes: any SceneRepository
    let sightings: SightingServices
    let sightingNotifier: SightingNotifier
    /// Nil where iCloud isn't available (previews, the portable Mac download, builds signed without iCloud).
    var cloudSync: CloudSync? = nil
    /// iPhone and iPad only: reaches the home through the Mac hub over Tailscale when away.
    var remoteAccess: RemoteAccessMonitor? = nil

    var control: HomeControl { HomeControl(devices: devices, scenes: scenes, hub: hub) }

    static func live() throws -> AppEnvironment {
        let database = try AppDatabase.onDisk()
        let connections = GRDBConnectionRepository(database: database)
        let devices = GRDBDeviceRepository(database: database)
        let service = "\(AppIdentity.bundleID).connections"
        #if PORTABLE
        let syncGroup: String? = nil
        let containerIdentifier: String? = nil
        #else
        let info = Bundle.main.infoDictionary ?? [:]
        let syncGroup = KeychainSecretStore.usableGroup(info["HomeHubKeychainGroup"] as? String, service: service)
        let containerIdentifier = (info["HomeHubCloudContainer"] as? String).flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
        #endif
        let secrets = KeychainSecretStore(service: service, syncGroup: syncGroup, localOnly: [IntegrationsController.tokenAccount])
        secrets.moveItemsToSync()
        let goveeTransport = GoveeLANTransport()
        let goveeBluetooth = GoveeBLECentral()
        #if PORTABLE
        // HomeKit needs a provisioning profile, which an ad-hoc signed download can't have.
        let tvPower: (any TVPowerControlling)? = nil
        #else
        let tvPower: (any TVPowerControlling)? = HomeKitTVPower()
        #endif
        let localFactory = LiveProviderFactory(secrets: secrets, goveeTransport: goveeTransport, tvPower: tvPower, goveeBluetooth: goveeBluetooth)
        #if targetEnvironment(macCatalyst)
        // The Mac is the hub: it always talks to the devices itself.
        let remoteAccess: RemoteAccessMonitor? = nil
        let factory: any DeviceProviderFactory = localFactory
        let hostFinder: any HostFinding = LocalHostFinder()
        #else
        let remoteClient = RemoteHubClient()
        #if DEBUG
        let forcesAway = ProcessInfo.processInfo.environment["APP_REMOTE_FORCE_AWAY"] == "1"
        #else
        let forcesAway = false
        #endif
        let monitor = RemoteAccessMonitor(secrets: secrets, client: remoteClient, forcesAway: forcesAway)
        let remoteAccess: RemoteAccessMonitor? = monitor
        let factory: any DeviceProviderFactory = RoutingProviderFactory(local: localFactory, monitor: monitor, client: remoteClient)
        let hostFinder: any HostFinding = RoutingHostFinder(local: LocalHostFinder(), monitor: monitor)
        #endif
        let hub = DeviceHub(connections: connections, devices: devices, factory: factory, hostFinder: hostFinder)
        let routines = GRDBRoutineRepository(database: database)
        let sightingRepository = GRDBSightingRepository(database: database)
        let notifier = SightingNotifier(sightings: sightingRepository, devices: devices)
        let intelligence = CameraIntelligence(detector: VisionSightingDetector(hub: hub), sightings: sightingRepository)
        let cloudSync = containerIdentifier.map { identifier in
            CloudSync(store: SyncStore(database: database), containerIdentifier: identifier) { id in
                if let connection = try? await connections.connection(id: id) { await hub.refresh(connection) }
            }
        }
        return AppEnvironment(
            connections: connections,
            devices: devices,
            secrets: secrets,
            hub: hub,
            scanner: CombinedScanner(scanners: [
                LocalNetworkScanner(hueBonjour: BonjourHueDiscovery(), goveeTransport: goveeTransport),
                GoveeBLEScanner(central: goveeBluetooth),
            ]),
            pairing: LivePairing(),
            routines: routines,
            routineRunner: RoutineRunner(routines: routines, devices: devices, connections: connections, hub: hub, calendar: .autoupdatingCurrent, intelligence: intelligence),
            scenes: GRDBSceneRepository(database: database),
            sightings: SightingServices(repository: sightingRepository, catalog: { VisionFrameAnalyzer.catalog() }, requestNotifications: { await notifier.requestAuthorization() }),
            sightingNotifier: notifier,
            cloudSync: cloudSync,
            remoteAccess: remoteAccess
        )
    }

    /// Deterministic, network-free data for previews, screenshots, and UI tests.
    static func preview() throws -> AppEnvironment {
        let database = try AppDatabase.inMemory()
        let connections = GRDBConnectionRepository(database: database)
        let devices = GRDBDeviceRepository(database: database)
        try database.writer.write { db in
            for connection in Fixtures.connections + [Fixtures.camera] { try ConnectionRecord(connection).insert(db) }
            for device in Fixtures.devices + [Fixtures.cameraDevice] { try DeviceRecord(device).insert(db) }
            for day in Fixtures.activity(now: .now, calendar: .current) { try ActivityDayRecord(day).insert(db) }
        }
        let hub = DeviceHub(connections: connections, devices: devices, factory: FixtureProviderFactory())
        let routines = GRDBRoutineRepository(database: database)
        let sightingRepository = GRDBSightingRepository(database: database)
        return AppEnvironment(
            connections: connections,
            devices: devices,
            secrets: InMemorySecretStore(),
            hub: hub,
            scanner: FixtureScanner(),
            pairing: FixturePairing(),
            routines: routines,
            routineRunner: RoutineRunner(routines: routines, devices: devices, connections: connections, hub: hub),
            scenes: GRDBSceneRepository(database: database),
            sightings: SightingServices(repository: sightingRepository, catalog: { SightingLabel.standard + ["bicycle", "bird", "car"] }, requestNotifications: {}),
            sightingNotifier: SightingNotifier(sightings: sightingRepository, devices: devices)
        )
    }
}

nonisolated enum Fixtures {
    static let hueBridge = Connection(id: "hue", kind: .hue, name: "Living Room Bridge", host: "192.168.1.10", createdAt: .distantPast)
    static let goveeStrip = Connection(id: "govee", kind: .govee, name: "Desk Strip", host: "192.168.1.20", createdAt: .distantPast)
    static let tapoPlug = Connection(id: "tapo", kind: .tapo, name: "Coffee Maker", host: "192.168.1.30", createdAt: .distantPast)
    static let livingRoomTV = Connection(id: "lg", kind: .lgWebOS, name: "Living Room TV", host: "192.168.1.40", createdAt: .distantPast)
    static let connections = [hueBridge, goveeStrip, tapoPlug, livingRoomTV]
    /// Preview only, kept out of `connections` so tests that count devices don't change.
    static let camera = Connection(id: "camera", kind: .tapoCamera, name: "Living Room Camera", host: "192.168.1.60", createdAt: .distantPast)
    static let cameraDevice = Device(
        connectionID: camera.id, nativeID: "C211", name: camera.name, kind: .camera,
        capabilities: [.video, .panTilt, .motion], state: DeviceState(isOn: true)
    )

    /// A week of a dog busy in the morning and evening, and a cat at night.
    static func activity(now: Date, calendar: Calendar) -> [ActivityDay] {
        let habits: [(label: String, hours: [Int: Int])] = [
            (SightingLabel.dog, [7: 3, 8: 4, 9: 1, 13: 1, 18: 2, 19: 3]),
            (SightingLabel.cat, [0: 1, 2: 2, 3: 1, 22: 1, 23: 2]),
            (SightingLabel.person, [8: 1, 19: 2, 20: 1]),
        ]
        return (0..<7).flatMap { offset -> [ActivityDay] in
            let date = calendar.date(byAdding: .day, value: -offset, to: now) ?? now
            return habits.map { habit in
                var counts = Array(repeating: 0, count: 24)
                for (hour, count) in habit.hours { counts[hour] = max(0, count - (offset + hour) % 2) }
                let lastSeen = offset == 0 ? now.addingTimeInterval(-Double(habit.hours.count) * 600) : calendar.date(bySettingHour: habit.hours.keys.max() ?? 0, minute: 0, second: 0, of: date) ?? date
                return ActivityDay(cameraID: cameraDevice.id, label: habit.label, day: ActivityDay.dayKey(for: date, calendar: calendar), hourCounts: counts, lastSeenAt: lastSeen)
            }
        }
    }

    static let devices: [Device] = [
        Device(
            connectionID: hueBridge.id, nativeID: "1", name: "Sofa Lamp", kind: .light,
            capabilities: [.power, .brightness, .color, .colorTemperature],
            state: DeviceState(isOn: true, brightness: 0.8, color: RGBColor(red: 1, green: 0.75, blue: 0.45), colorTemperature: 2_700),
            info: DeviceInfo(colorTemperatureRange: 2_000...6_536)
        ),
        Device(
            connectionID: hueBridge.id, nativeID: "2", name: "Ceiling", kind: .light,
            capabilities: [.power, .brightness],
            state: DeviceState(isOn: false, brightness: 0.4)
        ),
        Device(
            connectionID: goveeStrip.id, nativeID: goveeStrip.host, name: goveeStrip.name, kind: .light,
            capabilities: [.power, .brightness, .color],
            state: DeviceState(isOn: true, brightness: 0.5, color: RGBColor(red: 0.3, green: 0.4, blue: 1))
        ),
        Device(
            connectionID: tapoPlug.id, nativeID: "plug-1", name: tapoPlug.name, kind: .plug,
            capabilities: [.power],
            state: DeviceState(isOn: false, isReachable: false)
        ),
        Device(
            connectionID: livingRoomTV.id, nativeID: "aa:bb:cc:dd:ee:ff", name: livingRoomTV.name, kind: .tv,
            capabilities: [.power, .volume, .mute, .inputs, .apps, .remote],
            state: DeviceState(isOn: true, media: MediaState(
                volume: 18,
                isMuted: false,
                currentSourceID: "HDMI_2",
                inputs: [MediaSource(id: "HDMI_1", name: "HDMI 1"), MediaSource(id: "HDMI_2", name: "PS5"), MediaSource(id: "HDMI_3", name: "Sonos Beam")],
                apps: [MediaSource(id: "netflix", name: "Netflix"), MediaSource(id: "youtube.leanback.v4", name: "YouTube"), MediaSource(id: "spotify-beehive", name: "Spotify")]
            ))
        ),
    ]
}

nonisolated struct FixtureProviderFactory: DeviceProviderFactory {
    func makeProvider(for connection: Connection) throws -> any DeviceProvider {
        FixtureProvider(devices: (Fixtures.devices + [Fixtures.cameraDevice]).filter { $0.connectionID == connection.id })
    }
}

nonisolated struct FixtureProvider: DeviceProvider {
    let devices: [Device]
    func fetchDevices() async throws -> [Device] { devices }
    func send(_ command: DeviceCommand, to device: Device) async throws {}
}

nonisolated struct FixtureScanner: LocalDeviceScanning {
    func scan() async -> [DiscoveredDevice] {
        [
            DiscoveredDevice(kind: .hue, host: "192.168.1.10", name: "Hue Bridge"),
            DiscoveredDevice(kind: .govee, host: "192.168.1.21", name: "Govee 192.168.1.21"),
            DiscoveredDevice(kind: .tapo, host: "192.168.1.31", name: "Tapo 192.168.1.31"),
        ]
    }
}

nonisolated struct FixturePairing: ConnectionPairing {
    func pair(_ kind: ProviderKind, host: String) async throws -> ConnectionSecret? {
        .tvClientKey("preview-key")
    }
}

nonisolated final class InMemorySecretStore: SecretStore {
    private let storage = Mutex<[Connection.ID: ConnectionSecret]>([:])

    func secret(for connectionID: Connection.ID) throws -> ConnectionSecret? {
        storage.withLock { $0[connectionID] }
    }

    func setSecret(_ secret: ConnectionSecret?, for connectionID: Connection.ID) throws {
        storage.withLock { $0[connectionID] = secret }
    }
}
