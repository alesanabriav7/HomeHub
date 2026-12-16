import AppIntents
import SwiftUI

struct RunSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Scene"
    static let description = IntentDescription("Sets your lights and devices the way a HomeHub scene says.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Scene") var scene: SceneEntity
    @Dependency var control: HomeControl

    init() {}
    init(scene: SceneEntity) { self.scene = scene }

    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$scene)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = try await control.runScene(scene.id)
        guard result.failedDevices.isEmpty else {
            let names = result.failedDevices.formatted(.list(type: .and))
            return .result(dialog: "\(result.sceneName) is set, but \(names) didn't respond.")
        }
        return .result(dialog: "\(result.sceneName) is set.")
    }
}

struct TurnOnDeviceIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn On Device"
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Device") var device: DeviceEntity
    @Dependency var control: HomeControl

    init() {}
    init(device: DeviceEntity) { self.device = device }

    static var parameterSummary: some ParameterSummary { Summary("Turn on \(\.$device)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        try await control.apply([.setPower(true)], toDeviceID: device.id, describedAs: "\(device.name) is on.")
    }
}

struct TurnOffDeviceIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off Device"
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Device") var device: DeviceEntity
    @Dependency var control: HomeControl

    init() {}
    init(device: DeviceEntity) { self.device = device }

    static var parameterSummary: some ParameterSummary { Summary("Turn off \(\.$device)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        try await control.apply([.setPower(false)], toDeviceID: device.id, describedAs: "\(device.name) is off.")
    }
}

struct ToggleDeviceIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Device"
    static let description = IntentDescription("Turns a device on if it's off, or off if it's on.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Device") var device: DeviceEntity
    @Dependency var control: HomeControl

    init() {}
    init(device: DeviceEntity) { self.device = device }

    static var parameterSummary: some ParameterSummary { Summary("Toggle \(\.$device)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        let turnOn = try await !control.device(matching: device.id).state.isOn
        return try await control.apply([.setPower(turnOn)], toDeviceID: device.id, describedAs: turnOn ? "\(device.name) is on." : "\(device.name) is off.")
    }
}

struct GetDeviceStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Device Status"
    static let description = IntentDescription("Reads a device now: whether it's on and its brightness. Use the result in later actions, such as If Is On is false.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Device") var device: DeviceEntity
    @Dependency var control: HomeControl

    init() {}
    init(device: DeviceEntity) { self.device = device }

    static var parameterSummary: some ParameterSummary { Summary("Get the status of \(\.$device)") }

    func perform() async throws -> some IntentResult & ReturnsValue<DeviceEntity> & ProvidesDialog & ShowsSnippetIntent {
        let current = try await DeviceEntity(control.refreshed(matching: device.id))
        return .result(value: current, dialog: "\(current.name): \(current.status)", snippetIntent: DeviceSnippetIntent(device: current))
    }
}

struct GetSensorReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Sensor Reading"
    static let description = IntentDescription("Reads a sensor's temperature and humidity now. Use the result in later actions, such as If Temperature is greater than 27.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Sensor") var sensor: SensorEntity
    @Dependency var control: HomeControl

    init() {}
    init(sensor: SensorEntity) { self.sensor = sensor }

    static var parameterSummary: some ParameterSummary { Summary("Get the reading of \(\.$sensor)") }

    func perform() async throws -> some IntentResult & ReturnsValue<SensorEntity> & ProvidesDialog {
        let current = try await SensorEntity(control.refreshed(matching: sensor.id))
        return .result(value: current, dialog: "\(current.name): \(current.reading)")
    }
}

struct SetBrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Brightness"
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Light") var device: DeviceEntity
    @Parameter(title: "Brightness", inclusiveRange: (1, 100)) var percent: Int

    @Dependency var control: HomeControl

    init() {}

    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$device) to \(\.$percent)%") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        try await control.apply([.setBrightness(Double(percent) / 100)], toDeviceID: device.id, describedAs: "\(device.name) is at \(percent)%.")
    }
}

struct SetLightColorIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Light Color"
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Light") var device: DeviceEntity
    @Parameter(title: "Color") var color: LightColor

    @Dependency var control: HomeControl

    init() {}

    static var parameterSummary: some ParameterSummary { Summary("Make \(\.$device) \(\.$color)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        try await control.apply([.setColor(color.rgb)], toDeviceID: device.id, describedAs: "Done.")
    }
}

struct SetAllLightsIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn All Lights On or Off"
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Power") var state: PowerState
    @Dependency var control: HomeControl

    init() {}
    init(state: PowerState) { self.state = state }

    static var parameterSummary: some ParameterSummary { Summary("Turn all lights \(\.$state)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let failed = try await control.setAllLights(on: state == .on)
        guard failed.isEmpty else {
            return .result(dialog: "Done, but \(failed.formatted(.list(type: .and))) didn't respond.")
        }
        return .result(dialog: state == .on ? "All lights are on." : "All lights are off.")
    }
}

// MARK: - Interactive snippet

/// What a snippet button does. Not shown in Shortcuts: it only exists for the snippet's controls.
nonisolated enum DeviceAdjustment: String, AppEnum {
    case toggle, brighter, dimmer

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Adjustment" }
    static var caseDisplayRepresentations: [DeviceAdjustment: DisplayRepresentation] {
        [.toggle: "Toggle", .brighter: "Brighter", .dimmer: "Dimmer"]
    }
}

struct AdjustDeviceIntent: AppIntent {
    static let title: LocalizedStringResource = "Adjust Device"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Device") var device: DeviceEntity
    @Parameter(title: "Adjustment") var adjustment: DeviceAdjustment
    @Dependency var control: HomeControl

    init() {}
    init(device: DeviceEntity, adjustment: DeviceAdjustment) {
        self.device = device
        self.adjustment = adjustment
    }

    func perform() async throws -> some IntentResult {
        let current = try await control.device(matching: device.id)
        let level = current.state.brightness ?? 1
        let command: DeviceCommand = switch adjustment {
        case .toggle: .setPower(!current.state.isOn)
        case .brighter: .setBrightness(min(level + 0.2, 1))
        case .dimmer: .setBrightness(max(level - 0.2, 0.05))
        }
        try await control.send([command], to: current)
        return .result()
    }
}

/// The live card Siri and Shortcuts show after controlling a device: its state, plus buttons to change it.
struct DeviceSnippetIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Device Status"
    static let isDiscoverable = false

    @Parameter(title: "Device") var device: DeviceEntity
    @Dependency var control: HomeControl

    init() {}
    init(device: DeviceEntity) { self.device = device }

    func perform() async throws -> some IntentResult & ShowsSnippetView {
        let current = (try? await control.device(matching: device.id)).map(DeviceEntity.init) ?? device
        return .result(view: DeviceSnippetView(device: current))
    }
}

struct DeviceSnippetView: View {
    let device: DeviceEntity

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: device.symbol)
                .font(.title2)
                .foregroundStyle(device.isOn ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
                .frame(width: 44, height: 44)
                .background(.fill.tertiary, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).font(.headline)
                Text(device.status).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if device.brightness != nil, device.isOn {
                Button(intent: AdjustDeviceIntent(device: device, adjustment: .dimmer)) {
                    Image(systemName: "sun.min")
                }
                .accessibilityLabel("Dimmer")
                Button(intent: AdjustDeviceIntent(device: device, adjustment: .brighter)) {
                    Image(systemName: "sun.max")
                }
                .accessibilityLabel("Brighter")
            }
            Button(intent: AdjustDeviceIntent(device: device, adjustment: .toggle)) {
                Image(systemName: "power")
            }
            .tint(device.isOn ? .orange : .gray)
            .accessibilityLabel(device.isOn ? "Turn Off" : "Turn On")
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .padding()
    }
}

extension HomeControl {
    /// Sends commands to a device and answers with a spoken line plus its live snippet.
    nonisolated func apply(
        _ commands: [DeviceCommand], toDeviceID id: String, describedAs success: LocalizedStringResource
    ) async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        let device = try await device(matching: id)
        let updated = try await send(commands, to: device)
        return .result(dialog: IntentDialog(success), snippetIntent: DeviceSnippetIntent(device: DeviceEntity(updated)))
    }
}

nonisolated struct HomeHubShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunSceneIntent(),
            phrases: [
                "Run \(\.$scene) in \(.applicationName)",
                "Set \(\.$scene) in \(.applicationName)",
                "\(.applicationName) \(\.$scene)",
            ],
            shortTitle: "Run Scene",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: TurnOnDeviceIntent(),
            phrases: ["Turn on \(\.$device) in \(.applicationName)", "Switch on \(\.$device) in \(.applicationName)"],
            shortTitle: "Turn On",
            systemImageName: "power"
        )
        AppShortcut(
            intent: TurnOffDeviceIntent(),
            phrases: ["Turn off \(\.$device) in \(.applicationName)", "Switch off \(\.$device) in \(.applicationName)"],
            shortTitle: "Turn Off",
            systemImageName: "power.dotted"
        )
        AppShortcut(
            intent: ToggleDeviceIntent(),
            phrases: ["Toggle \(\.$device) in \(.applicationName)", "Switch \(\.$device) in \(.applicationName)"],
            shortTitle: "Toggle",
            systemImageName: "power.circle"
        )
        AppShortcut(
            intent: GetDeviceStatusIntent(),
            phrases: ["How is \(\.$device) in \(.applicationName)", "Get the status of \(\.$device) in \(.applicationName)"],
            shortTitle: "Status",
            systemImageName: "gauge.with.dots.needle.50percent"
        )
        AppShortcut(
            intent: GetSensorReadingIntent(),
            phrases: [
                "What's the temperature of \(\.$sensor) in \(.applicationName)",
                "Check \(\.$sensor) in \(.applicationName)",
                "\(.applicationName) temperature of \(\.$sensor)",
            ],
            shortTitle: "Temperature",
            systemImageName: "thermometer.medium"
        )
        AppShortcut(
            intent: SetAllLightsIntent(),
            phrases: ["Turn \(\.$state) all lights in \(.applicationName)", "All lights \(\.$state) in \(.applicationName)"],
            shortTitle: "All Lights",
            systemImageName: "lightbulb.2.fill"
        )
        AppShortcut(
            intent: SetBrightnessIntent(),
            phrases: ["Dim \(\.$device) in \(.applicationName)", "Set brightness of \(\.$device) in \(.applicationName)"],
            shortTitle: "Brightness",
            systemImageName: "sun.max.fill"
        )
        AppShortcut(
            intent: SetLightColorIntent(),
            phrases: ["Change the color of \(\.$device) in \(.applicationName)"],
            shortTitle: "Light Color",
            systemImageName: "paintpalette.fill"
        )
    }
}
