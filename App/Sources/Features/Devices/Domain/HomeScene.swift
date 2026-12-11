import Foundation

nonisolated struct DevicePlan: Sendable {
    let device: Device
    let commands: [DeviceCommand]
}

/// A one-tap setup across every brand at once. Plugs are left alone: they may power things that must stay on.
nonisolated enum HomeScene: String, CaseIterable, Identifiable, Sendable {
    case bright, relax, movieNight, goodNight

    var id: Self { self }

    /// Starting icon and color when this scene is customized into the user's own.
    var symbolName: String {
        switch self {
        case .bright: "sun.max.fill"
        case .relax: "sofa.fill"
        case .movieNight: "tv.fill"
        case .goodNight: "moon.stars.fill"
        }
    }

    var sceneTint: SceneTint {
        switch self {
        case .bright: .yellow
        case .relax: .orange
        case .movieNight: .purple
        case .goodNight: .indigo
        }
    }

    var titleResource: LocalizedStringResource {
        switch self {
        case .bright: "Bright"
        case .relax: "Relax"
        case .movieNight: "Movie Night"
        case .goodNight: "Good Night"
        }
    }

    static let warmWhite = RGBColor(red: 1, green: 0.72, blue: 0.42)
    static let coolWhite = RGBColor(red: 0.86, green: 0.93, blue: 1)

    /// Commands per device, in the order each device must receive them. Devices run in parallel.
    func plan(for devices: [Device]) -> [DevicePlan] {
        devices.filter(\.canControl).compactMap { device in
            let commands = commands(for: device)
            return commands.isEmpty ? nil : DevicePlan(device: device, commands: commands)
        }
    }

    private func commands(for device: Device) -> [DeviceCommand] {
        switch (self, device.kind) {
        case (.bright, .light): light(device, brightness: 1, color: Self.coolWhite)
        case (.relax, .light): light(device, brightness: 0.4, color: Self.warmWhite)
        case (.movieNight, .light): light(device, brightness: 0.1, color: Self.warmWhite)
        case (.movieNight, .tv): device.isOnForScene ? [] : [.setPower(true)]
        case (.goodNight, .light), (.goodNight, .tv): device.isOnForScene ? [.setPower(false)] : []
        default: []
        }
    }

    private func light(_ device: Device, brightness: Double, color: RGBColor) -> [DeviceCommand] {
        var commands: [DeviceCommand] = [.setPower(true)]
        if device.capabilities.contains(.brightness) { commands.append(.setBrightness(brightness)) }
        if device.capabilities.contains(.color) { commands.append(.setColor(color)) }
        return commands
    }
}

private extension Device {
    /// A TV that doesn't answer counts as off.
    nonisolated var isOnForScene: Bool { state.isOn && (state.isReachable || kind != .tv) }
}
