import Foundation

/// A scene the user builds: chosen devices, each turned off or on at a brightness and color.
nonisolated struct CustomScene: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var name: String
    var symbol: String
    var tint: SceneTint
    var actions: [SceneAction]
    var createdAt: Date

    static func new(name: String = "", symbol: String = "lightbulb.2.fill", tint: SceneTint = .orange, actions: [SceneAction] = [], now: Date = .now) -> CustomScene {
        CustomScene(id: UUID().uuidString, name: name, symbol: symbol, tint: tint, actions: actions, createdAt: now)
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !actions.isEmpty
    }

    /// Commands per device, in order. Devices that were removed or can't be reached are skipped.
    func plan(for devices: [Device]) -> [DevicePlan] {
        let byID = Dictionary(devices.map { ($0.id, $0) }) { first, _ in first }
        return actions.compactMap { action in
            guard let device = byID[action.deviceID], device.canControl else { return nil }
            return DevicePlan(device: device, commands: action.commands(for: device))
        }
    }
}

nonisolated struct SceneAction: Hashable, Codable, Sendable {
    var deviceID: Device.ID
    var turnOn: Bool
    /// 0…1; nil leaves brightness as it is.
    var brightness: Double?
    /// nil leaves the color as it is.
    var color: RGBColor?

    func commands(for device: Device) -> [DeviceCommand] {
        guard turnOn else { return [.setPower(false)] }
        var commands: [DeviceCommand] = [.setPower(true)]
        if let brightness, device.capabilities.contains(.brightness) { commands.append(.setBrightness(brightness)) }
        if let color, device.capabilities.contains(.color) { commands.append(.setColor(color)) }
        return commands
    }

    /// The action a built-in scene's plan amounts to, so it can be customized.
    init(deviceID: Device.ID, turnOn: Bool, brightness: Double? = nil, color: RGBColor? = nil) {
        self.deviceID = deviceID
        self.turnOn = turnOn
        self.brightness = brightness
        self.color = color
    }

    init(plan: DevicePlan) {
        self.init(deviceID: plan.device.id, turnOn: true)
        for command in plan.commands {
            switch command {
            case .setPower(let isOn): turnOn = isOn
            case .setBrightness(let value): brightness = value
            case .setColor(let value): color = value
            default: break
            }
        }
    }
}

nonisolated enum SceneTint: String, Codable, CaseIterable, Sendable {
    case yellow, orange, red, pink, purple, indigo, blue, teal, green, gray
}

nonisolated protocol SceneRepository: Sendable {
    func observeAll() -> any AsyncSequence<[CustomScene], any Error>
    func save(_ scene: CustomScene) async throws
    func delete(id: CustomScene.ID) async throws
}
