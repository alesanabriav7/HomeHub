import AppIntents
import CoreSpotlight

/// A device as Siri, Shortcuts and Spotlight see it.
nonisolated struct DeviceEntity: IndexedEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Device", numericFormat: "\(placeholder: .int) devices")
    }
    static var defaultQuery: DeviceEntityQuery { DeviceEntityQuery() }

    let id: String
    let name: String
    let kind: DeviceKind
    let isOn: Bool
    let isReachable: Bool
    let hasPower: Bool
    let brightness: Double?
    let climate: ClimateReading?

    init(_ device: Device) {
        id = device.id
        name = device.name
        kind = device.kind
        isOn = device.state.isOn
        isReachable = device.canControl
        hasPower = device.capabilities.contains(.power)
        brightness = device.capabilities.contains(.brightness) ? device.state.brightness : nil
        climate = device.state.climate
    }

    // What Shortcuts can read, compare and pass on, e.g. "If Temperature is greater than 27".
    @ComputedProperty(title: "Name") var deviceName: String { name }
    @ComputedProperty(title: "Is On") var poweredOn: Bool { isOn }
    @ComputedProperty(title: "Is Reachable") var reachable: Bool { isReachable }
    @ComputedProperty(title: "Brightness") var brightnessPercent: Int? { brightness.map { Int(($0 * 100).rounded()) } }
    @ComputedProperty(title: "Temperature") var temperature: Measurement<UnitTemperature>? {
        climate?.celsius.map { Measurement(value: $0, unit: .celsius) }
    }
    @ComputedProperty(title: "Humidity") var humidityPercent: Int? { climate?.humidity }

    var symbol: String {
        switch kind {
        case .light: isOn ? "lightbulb.fill" : "lightbulb"
        case .plug: "powerplug.fill"
        case .tv: "tv.fill"
        case .sensor: "thermometer.medium"
        }
    }

    var status: LocalizedStringResource {
        guard isReachable else { return "Not responding" }
        if let climate, !hasPower { return "\(climate.formatted)" }
        guard isOn else { return "Off" }
        if let brightness { return "On, \(Int((brightness * 100).rounded()))%" }
        return "On"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: status, image: .init(systemName: symbol))
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = name
        attributes.keywords = ["HomeHub", kind.rawValue]
        return attributes
    }
}

struct DeviceEntityQuery: EntityStringQuery {
    @Dependency var control: HomeControl

    func entities(for identifiers: [DeviceEntity.ID]) async throws -> [DeviceEntity] {
        let wanted = Set(identifiers)
        return try await control.allDevices().filter { wanted.contains($0.id) }.map(DeviceEntity.init)
    }

    func entities(matching string: String) async throws -> [DeviceEntity] {
        try await control.allDevices()
            .filter { $0.name.localizedStandardContains(string) }
            .map(DeviceEntity.init)
    }

    func suggestedEntities() async throws -> [DeviceEntity] {
        try await control.allDevices().map(DeviceEntity.init)
    }
}

/// A scene (the user's own or a built-in one) as Siri, Shortcuts and Spotlight see it.
nonisolated struct SceneEntity: IndexedEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Scene", numericFormat: "\(placeholder: .int) scenes")
    }
    static var defaultQuery: SceneEntityQuery { SceneEntityQuery() }

    let id: String
    let name: String
    let symbol: String

    init(_ scene: SceneSummary) {
        id = scene.id
        name = scene.name
        symbol = scene.symbol
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "Scene", image: .init(systemName: symbol))
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = name
        attributes.keywords = ["HomeHub", "scene"]
        return attributes
    }
}

struct SceneEntityQuery: EntityStringQuery {
    @Dependency var control: HomeControl

    func entities(for identifiers: [SceneEntity.ID]) async throws -> [SceneEntity] {
        let wanted = Set(identifiers)
        return try await control.allScenes().filter { wanted.contains($0.id) }.map(SceneEntity.init)
    }

    func entities(matching string: String) async throws -> [SceneEntity] {
        try await control.allScenes()
            .filter { $0.name.localizedStandardContains(string) }
            .map(SceneEntity.init)
    }

    func suggestedEntities() async throws -> [SceneEntity] {
        try await control.allScenes().map(SceneEntity.init)
    }
}

nonisolated enum PowerState: String, AppEnum {
    case on, off

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Power" }
    static var caseDisplayRepresentations: [PowerState: DisplayRepresentation] {
        [.on: "On", .off: "Off"]
    }
}

nonisolated enum LightColor: String, AppEnum {
    case warmWhite, coolWhite, red, orange, yellow, green, teal, blue, purple, pink

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Color" }
    static var caseDisplayRepresentations: [LightColor: DisplayRepresentation] {
        [
            .warmWhite: "Warm White",
            .coolWhite: "Cool White",
            .red: "Red",
            .orange: "Orange",
            .yellow: "Yellow",
            .green: "Green",
            .teal: "Teal",
            .blue: "Blue",
            .purple: "Purple",
            .pink: "Pink",
        ]
    }

    var rgb: RGBColor {
        switch self {
        case .warmWhite: HomeScene.warmWhite
        case .coolWhite: HomeScene.coolWhite
        case .red: RGBColor(red: 1, green: 0.1, blue: 0.1)
        case .orange: RGBColor(red: 1, green: 0.5, blue: 0.05)
        case .yellow: RGBColor(red: 1, green: 0.85, blue: 0.2)
        case .green: RGBColor(red: 0.2, green: 0.9, blue: 0.3)
        case .teal: RGBColor(red: 0.1, green: 0.8, blue: 0.8)
        case .blue: RGBColor(red: 0.15, green: 0.35, blue: 1)
        case .purple: RGBColor(red: 0.6, green: 0.25, blue: 1)
        case .pink: RGBColor(red: 1, green: 0.35, blue: 0.7)
        }
    }
}
