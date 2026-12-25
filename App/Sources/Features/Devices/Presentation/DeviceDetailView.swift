import SwiftUI

struct DeviceDetailView: View {
    let device: Device?
    var connection: Connection?
    var account: String?
    let send: (DeviceCommand, Device) async -> Void
    var liveStream: (Device) async throws -> CameraStream = { _ in throw DeviceHubError.unsupported(.video) }
    var sightings: SightingServices?

    var body: some View {
        if let device {
            let facts = DeviceFacts(device: device, connection: connection, account: account)
            if device.kind == .camera {
                CameraControls(device: device, facts: facts, send: send, liveStream: liveStream, sightings: sightings)
            } else if device.kind == .tv {
                TVControls(device: device, facts: facts, send: send)
            } else {
                DeviceControls(device: device, facts: facts, send: send)
            }
        } else {
            ContentUnavailableView("Device Not Found", systemImage: "questionmark.circle")
        }
    }
}

private struct DeviceControls: View {
    let device: Device
    let facts: DeviceFacts
    let send: (DeviceCommand, Device) async -> Void
    @State private var brightness: Double
    @State private var color: Color

    private static let presets: [(name: LocalizedStringKey, color: RGBColor)] = [
        ("Warm White", RGBColor(red: 1, green: 0.78, blue: 0.5)),
        ("Cool White", RGBColor(red: 0.85, green: 0.92, blue: 1)),
        ("Red", RGBColor(red: 1, green: 0.23, blue: 0.19)),
        ("Green", RGBColor(red: 0.2, green: 0.78, blue: 0.35)),
        ("Blue", RGBColor(red: 0, green: 0.48, blue: 1)),
    ]
    @State private var chosenPreset: Int?
    @State private var pendingColor: Task<Void, Never>?

    init(device: Device, facts: DeviceFacts, send: @escaping (DeviceCommand, Device) async -> Void) {
        self.device = device
        self.facts = facts
        self.send = send
        _brightness = State(initialValue: device.state.brightness ?? 1)
        _color = State(initialValue: device.state.color.map(Color.init) ?? .white)
    }

    private var tint: Color { device.state.color.map(Color.init) ?? device.kind.onTint }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Text(statusText)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())

                if device.capabilities.contains(.brightness) {
                    BrightnessPill(value: $brightness, isOn: device.state.isOn, tint: tint) { level in
                        Task { await send(.setBrightness(level), device) }
                    }
                }

                if device.capabilities.contains(.power) {
                    Button {
                        Task { await send(.setPower(!device.state.isOn), device) }
                    } label: {
                        Label(device.state.isOn ? "Turn Off" : "Turn On", systemImage: "power")
                            .frame(minWidth: 160)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .sensoryFeedback(.impact(weight: .light), trigger: device.state.isOn)
                }

                if device.capabilities.contains(.color) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Colors")
                            .font(.headline)
                        HStack {
                            ForEach(Self.presets.indices, id: \.self) { index in
                                let preset = Self.presets[index]
                                Button {
                                    chosenPreset = index
                                    color = Color(preset.color)
                                } label: {
                                    Circle()
                                        .fill(Color(preset.color))
                                        .frame(width: 40, height: 40)
                                        .overlay(Circle().strokeBorder(.separator, lineWidth: 0.5))
                                        .padding(3)
                                        .overlay {
                                            if chosenPreset == index {
                                                Circle().strokeBorder(Color.primary, lineWidth: 2)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(preset.name))
                                .accessibilityAddTraits(chosenPreset == index ? .isSelected : [])
                                Spacer(minLength: 0)
                            }
                            ColorPicker("Custom Color", selection: $color, supportsOpacity: false)
                                .labelsHidden()
                                .frame(width: 46, height: 46)
                        }
                    }
                    .padding()
                    .hubCard()
                    .onChange(of: color) { _, newValue in
                        if let chosenPreset, Color(Self.presets[chosenPreset].color) != newValue { self.chosenPreset = nil }
                        guard let components = newValue.rgbColor else { return }
                        // The color wheel reports every frame while dragging; send only the latest, ~12 per second.
                        pendingColor?.cancel()
                        pendingColor = Task {
                            try? await Task.sleep(for: .milliseconds(80))
                            guard !Task.isCancelled else { return }
                            await send(.setColor(components), device)
                        }
                    }
                }

                if !device.state.isReachable {
                    Label((device.state.issue ?? .noResponse).advice, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                DeviceInfoCard(facts: facts)
            }
            .padding()
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .hubBackground()
        .disabled(!device.state.isReachable)
        .navigationTitle(device.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: device.state.brightness) { _, newValue in
            if let newValue { brightness = newValue }
        }
    }

    private var statusText: String {
        guard device.state.isReachable else { return (device.state.issue ?? .noResponse).status }
        if let climate = device.state.climate { return climate.formatted }
        guard device.state.isOn else { return String(localized: "Off") }
        guard device.capabilities.contains(.brightness) else { return String(localized: "On") }
        return brightness.formatted(.percent.precision(.fractionLength(0)))
    }
}

/// The tall brightness control from Apple Home: drag anywhere to set the level; it applies on release.
private struct BrightnessPill: View {
    @Binding var value: Double
    let isOn: Bool
    let tint: Color
    let commit: (Double) -> Void

    private let size = CGSize(width: 132, height: 330)

    var body: some View {
        let level = isOn ? value : 0
        ZStack(alignment: .bottom) {
            Rectangle().fill(.fill.tertiary)
            Rectangle()
                .fill(tint.gradient)
                .frame(height: size.height * level)
            Image(systemName: level > 0.5 ? "sun.max.fill" : "sun.min.fill")
                .font(.title)
                .foregroundStyle(level > 0.12 ? Color.white : Color.secondary)
                .padding(.bottom, 24)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 40, style: .continuous))
        .contentShape(.rect(cornerRadius: 40, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    value = min(max(1 - drag.location.y / size.height, 0.01), 1)
                }
                .onEnded { _ in commit(value) }
        )
        .sensoryFeedback(.selection, trigger: Int(value * 10))
        .accessibilityElement()
        .accessibilityLabel("Brightness")
        .accessibilityValue(Text(level, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.1, 1)
            case .decrement: value = max(value - 0.1, 0.01)
            @unknown default: return
            }
            commit(value)
        }
    }
}

extension Color {
    var rgbColor: RGBColor? {
        let resolved = resolve(in: EnvironmentValues())
        return RGBColor(
            red: Double(min(max(resolved.red, 0), 1)),
            green: Double(min(max(resolved.green, 0), 1)),
            blue: Double(min(max(resolved.blue, 0), 1))
        )
    }
}
