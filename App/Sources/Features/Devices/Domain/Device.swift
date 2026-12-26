import Foundation

nonisolated enum DeviceKind: String, Codable, Sendable, CaseIterable {
    case light
    case plug
    case tv
    case sensor
    case camera
}

nonisolated enum Capability: String, Codable, Hashable, Sendable {
    case power
    case brightness
    case color
    /// Tunable white, from warm to cool.
    case colorTemperature
    case volume
    case mute
    case inputs
    case apps
    case remote
    case temperature
    case humidity
    /// Live video.
    case video
    case panTilt
    /// Reports when it sees motion, so routines can start from it.
    case motion
}

nonisolated struct MediaSource: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
}

/// TV-only state. Lists are cached so the UI works offline and stays fast.
nonisolated struct MediaState: Codable, Hashable, Sendable {
    /// 0...100
    var volume: Int?
    var isMuted: Bool?
    var currentSourceID: String?
    var inputs: [MediaSource] = []
    var apps: [MediaSource] = []
    /// Last MAC seen while the TV was awake; Wake-on-LAN target when nothing better is available.
    var wakeMAC: String?
}

nonisolated enum RemoteKey: String, Codable, CaseIterable, Sendable {
    case up, down, left, right, select, back, home, play, pause
}

/// What a climate sensor last reported.
nonisolated struct ClimateReading: Codable, Hashable, Sendable {
    var celsius: Double?
    /// 0...100
    var humidity: Int?
}

extension ClimateReading {
    /// "29.0 °C · 60%", in the user's temperature unit.
    nonisolated var formatted: String {
        var parts: [String] = []
        if let celsius {
            parts.append(Measurement(value: celsius, unit: UnitTemperature.celsius)
                .formatted(.measurement(width: .abbreviated, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(1)))))
        }
        if let humidity { parts.append((Double(humidity) / 100).formatted(.percent.precision(.fractionLength(0)))) }
        return parts.joined(separator: " · ")
    }
}

/// Components in 0...1.
nonisolated struct RGBColor: Codable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
}

extension RGBColor {
    /// How a white of this temperature looks on screen (Tanner Helland's fit of the black-body curve).
    nonisolated init(kelvin: Int) {
        let t = Double(kelvin) / 100
        func unit(_ value: Double) -> Double { min(max(value / 255, 0), 1) }
        self.init(
            red: t <= 66 ? 1 : unit(329.698727446 * pow(t - 60, -0.1332047592)),
            green: unit(t <= 66 ? 99.4708025861 * log(t) - 161.1195681661 : 288.1221695283 * pow(t - 60, -0.0755148492)),
            blue: t >= 66 ? 1 : t <= 19 ? 0 : unit(138.5177312231 * log(t - 10) - 305.0447927307)
        )
    }
}

nonisolated struct DeviceState: Codable, Hashable, Sendable {
    var isOn: Bool
    /// 0...1, nil when the device can't dim.
    var brightness: Double?
    var color: RGBColor?
    /// Kelvin; nil while the light shows a color instead of a white.
    var colorTemperature: Int?
    var isReachable: Bool = true
    var media: MediaState?
    var climate: ClimateReading?
    /// Why the device isn't responding; nil while it answers.
    var issue: DeviceIssue?
}

/// What stops HomeHub from reaching a device, so the fix shown is the right one.
nonisolated enum DeviceIssue: String, Codable, Hashable, Sendable {
    /// Off, out of range, or not on this Wi-Fi.
    case noResponse
    /// The key or login isn't on this device (yet): iCloud Keychain may still be syncing it.
    case missingCredentials
    /// The device refused the key or login it was given.
    case credentialsRejected
}

/// Errors that know which `DeviceIssue` they mean. Any other error reads as no response.
nonisolated protocol DeviceIssueDescribing: Error {
    var deviceIssue: DeviceIssue { get }
}

extension DeviceIssue {
    nonisolated init(_ error: any Error) {
        self = (error as? any DeviceIssueDescribing)?.deviceIssue ?? .noResponse
    }
}

/// Provider-neutral device. The UI only ever sees this model; adapters translate to and from it.
nonisolated struct Device: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let connectionID: Connection.ID
    let nativeID: String
    var name: String
    var kind: DeviceKind
    var capabilities: Set<Capability>
    var state: DeviceState

    /// TVs can be woken while they don't answer, so their power control stays available.
    var canControl: Bool { state.isReachable || kind == .tv }

    /// What the device reports about itself: model, product hints.
    var info = DeviceInfo()
    /// The device's own name, set only when the user renamed it.
    var reportedName: String?

    init(
        connectionID: Connection.ID,
        nativeID: String,
        name: String,
        kind: DeviceKind,
        capabilities: Set<Capability>,
        state: DeviceState,
        info: DeviceInfo = DeviceInfo()
    ) {
        self.info = info
        self.id = "\(connectionID)/\(nativeID)"
        self.connectionID = connectionID
        self.nativeID = nativeID
        self.name = name
        self.kind = kind
        self.capabilities = capabilities
        self.state = state
    }
}

nonisolated enum DeviceCommand: Codable, Hashable, Sendable {
    case setPower(Bool)
    case setBrightness(Double)
    case setColor(RGBColor)
    /// Kelvin.
    case setColorTemperature(Int)
    case setVolume(Int)
    case stepVolume(up: Bool)
    case setMuted(Bool)
    case selectInput(String)
    case launchApp(String)
    case press(RemoteKey)
    case move(PanTiltDirection)

    var requiredCapability: Capability {
        switch self {
        case .setPower: .power
        case .setBrightness: .brightness
        case .setColor: .color
        case .setColorTemperature: .colorTemperature
        case .setVolume, .stepVolume: .volume
        case .setMuted: .mute
        case .selectInput: .inputs
        case .launchApp: .apps
        case .press: .remote
        case .move: .panTilt
        }
    }

    func applied(to state: DeviceState) -> DeviceState {
        var state = state
        switch self {
        case .setPower(let isOn):
            state.isOn = isOn
        case .setBrightness(let value):
            state.brightness = min(max(value, 0), 1)
            state.isOn = true
        case .setColor(let color):
            state.color = color
            state.colorTemperature = nil
            state.isOn = true
        case .setColorTemperature(let kelvin):
            state.color = RGBColor(kelvin: kelvin)
            state.colorTemperature = kelvin
            state.isOn = true
        case .setVolume(let volume):
            state.media?.volume = min(max(volume, 0), 100)
        case .stepVolume(let up):
            let current = state.media?.volume
            state.media?.volume = current.map { min(max($0 + (up ? 1 : -1), 0), 100) }
        case .setMuted(let isMuted):
            state.media?.isMuted = isMuted
        case .selectInput(let id), .launchApp(let id):
            state.media?.currentSourceID = id
        case .press, .move:
            break
        }
        return state
    }
}

nonisolated struct DeviceInfo: Codable, Hashable, Sendable {
    /// Maker's model code, e.g. "H617A", "L530", "P110".
    var model: String?
    /// A product hint from the maker, e.g. Hue's archetype "hue_lightstrip".
    var archetype: String?
    /// The whites a tunable light can show, in kelvin.
    var colorTemperatureRange: ClosedRange<Int>?
}

/// What kind of thing a device physically is, for display.
nonisolated enum ProductType: Sendable {
    case strip, bulb, floorLamp, lamp, ceiling, spot, light, plug, tv, sensor, camera
}

extension Device {
    nonisolated var productType: ProductType {
        switch kind {
        case .plug: return .plug
        case .tv: return .tv
        case .sensor: return .sensor
        case .camera: return .camera
        case .light: break
        }
        if let archetype = info.archetype?.lowercased() {
            if archetype.contains("strip") { return .strip }
            if archetype.contains("floor") { return .floorLamp }
            if archetype.contains("pendant") || archetype.contains("ceiling") || archetype.contains("recessed") { return .ceiling }
            if archetype.contains("spot") { return .spot }
            if archetype.contains("bulb") || archetype.contains("candle") || archetype.contains("filament") { return .bulb }
            if archetype.contains("lamp") || archetype.contains("table") || archetype.contains("desk") || archetype.contains("go") { return .lamp }
        }
        if let model = info.model?.uppercased() {
            // Govee: H60xx bulbs, H607x floor lamps, H61xx strips. Tapo: L5xx bulbs, L9xx strips.
            if model.hasPrefix("H607") { return .floorLamp }
            if model.hasPrefix("H61") || model.hasPrefix("L9") { return .strip }
            if model.hasPrefix("H600") || model.hasPrefix("L5") { return .bulb }
        }
        return .light
    }
}

nonisolated enum GoveeModel {
    /// Finds a Govee model code like "H6076" or "H617A" in a name such as "Govee_H6076_1A2B".
    static func find(in name: String) -> String? {
        name.firstMatch(of: /H[0-9]{3}[0-9A-Z]/).map { String($0.output) }
    }
}
