import SwiftUI

/// Create or edit a scene: name and icon, then what each device should do.
struct SceneEditorView: View {
    @State private var scene: CustomScene
    let devices: [Device]
    let isNew: Bool
    let save: (CustomScene) -> Void
    let delete: (CustomScene) -> Void
    let tryOut: (CustomScene) -> Void
    @Environment(\.dismiss) private var dismiss

    static let symbols = [
        "lightbulb.2.fill", "sun.max.fill", "moon.stars.fill", "sofa.fill", "desktopcomputer", "briefcase.fill",
        "book.fill", "bed.double.fill", "fork.knife", "tv.fill", "gamecontroller.fill", "sparkles",
    ]

    init(scene: CustomScene, devices: [Device], isNew: Bool, save: @escaping (CustomScene) -> Void, delete: @escaping (CustomScene) -> Void, tryOut: @escaping (CustomScene) -> Void) {
        _scene = State(initialValue: scene)
        self.devices = devices
        self.isNew = isNew
        self.save = save
        self.delete = delete
        self.tryOut = tryOut
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: scene.symbol)
                            .font(.title2)
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(scene.tint.color.gradient, in: .circle)
                            .accessibilityHidden(true)
                        TextField("Name", text: $scene.name, prompt: Text("Office"))
                            .font(.title3.weight(.semibold))
                    }
                    .padding(.vertical, 4)
                    SymbolGrid(selection: $scene.symbol, tint: scene.tint.color)
                    TintRow(selection: $scene.tint)
                }
                .hubRow()

                ForEach(DeviceKind.allCases, id: \.self) { kind in
                    let group = devices.filter { $0.kind == kind && $0.capabilities.contains(.power) }
                    if !group.isEmpty {
                        Section {
                            ForEach(group) { device in
                                DeviceActionRow(device: device, action: binding(for: device))
                            }
                        } header: {
                            Text(kind.sectionTitle)
                        }
                        .hubRow()
                    }
                }

                if devices.isEmpty {
                    Section { Text("Add devices first.").foregroundStyle(.secondary) }.hubRow()
                }

                Section {
                    Button("Try Scene", systemImage: "play.fill") { tryOut(scene) }
                        .disabled(scene.actions.isEmpty)
                    if !isNew {
                        Button("Delete Scene", systemImage: "trash", role: .destructive) {
                            delete(scene)
                            dismiss()
                        }
                    }
                } footer: {
                    if scene.actions.isEmpty { Text("Choose at least one device.") }
                }
                .hubRow()
            }
            .hubBackground()
            .navigationTitle(isNew ? "New Scene" : "Edit Scene")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") {
                        scene.name = scene.name.trimmingCharacters(in: .whitespaces)
                        save(scene)
                        dismiss()
                    }
                    .disabled(!scene.isValid)
                }
            }
        }
    }

    private func binding(for device: Device) -> Binding<SceneAction?> {
        Binding(
            get: { scene.actions.first { $0.deviceID == device.id } },
            set: { action in
                if let index = scene.actions.firstIndex(where: { $0.deviceID == device.id }) {
                    if let action { scene.actions[index] = action } else { scene.actions.remove(at: index) }
                } else if let action {
                    scene.actions.append(action)
                }
            }
        )
    }
}

private struct DeviceActionRow: View {
    let device: Device
    @Binding var action: SceneAction?

    private enum Choice: Hashable { case unchanged, on, off }

    private var choice: Binding<Choice> {
        Binding(
            get: { action.map { $0.turnOn ? .on : .off } ?? .unchanged },
            set: { newValue in
                switch newValue {
                case .unchanged: action = nil
                case .off: action = SceneAction(deviceID: device.id, turnOn: false)
                case .on:
                    action = SceneAction(
                        deviceID: device.id,
                        turnOn: true,
                        brightness: device.capabilities.contains(.brightness) ? (action?.brightness ?? 0.8) : nil,
                        color: action?.color
                    )
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(selection: choice) {
                Text("No Change").tag(Choice.unchanged)
                Text("On").tag(Choice.on)
                Text("Off").tag(Choice.off)
            } label: {
                Label(device.name, systemImage: device.kind.systemImage)
            }

            if let current = action, current.turnOn {
                if device.capabilities.contains(.brightness) {
                    HStack(spacing: 10) {
                        Image(systemName: "sun.min").foregroundStyle(.secondary).accessibilityHidden(true)
                        Slider(
                            value: Binding(get: { current.brightness ?? 0.8 }, set: { action?.brightness = $0 }),
                            in: 0.01...1
                        )
                        .accessibilityLabel(Text("Brightness for \(device.name)"))
                        Text((current.brightness ?? 0.8).formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                }
                if device.capabilities.contains(.color) {
                    ColorChoice(color: Binding(get: { current.color }, set: { action?.color = $0 }))
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Keep the light's color, or pick a white or color preset, or anything from the wheel.
private struct ColorChoice: View {
    @Binding var color: RGBColor?

    private static let presets: [(LocalizedStringKey, RGBColor)] = [
        ("Warm White", HomeScene.warmWhite),
        ("Cool White", HomeScene.coolWhite),
        ("Red", RGBColor(red: 1, green: 0.2, blue: 0.15)),
        ("Green", RGBColor(red: 0.2, green: 0.85, blue: 0.35)),
        ("Blue", RGBColor(red: 0.2, green: 0.45, blue: 1)),
        ("Purple", RGBColor(red: 0.65, green: 0.3, blue: 1)),
    ]

    var body: some View {
        HStack(spacing: 10) {
            Button {
                color = nil
            } label: {
                Image(systemName: "circle.slash")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .overlay(Circle().strokeBorder(color == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 2.5).padding(-3))
            }
            .accessibilityLabel(Text("Keep Current Color"))
            ForEach(Self.presets.indices, id: \.self) { index in
                let preset = Self.presets[index]
                Button {
                    color = preset.1
                } label: {
                    Circle()
                        .fill(Color(preset.1))
                        .frame(width: 30, height: 30)
                        .overlay(Circle().strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
                        .overlay(Circle().strokeBorder(color == preset.1 ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 2.5).padding(-3))
                }
                .accessibilityLabel(Text(preset.0))
                .accessibilityAddTraits(color == preset.1 ? .isSelected : [])
            }
            ColorPicker(
                "Custom Color",
                selection: Binding(get: { color.map(Color.init) ?? .white }, set: { color = $0.rgbColor }),
                supportsOpacity: false
            )
            .labelsHidden()
        }
        .buttonStyle(.plain)
    }
}

private struct SymbolGrid: View {
    @Binding var selection: String
    let tint: Color

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
            ForEach(SceneEditorView.symbols, id: \.self) { symbol in
                let isSelected = symbol == selection
                Button {
                    selection = symbol
                } label: {
                    Image(systemName: symbol)
                        .font(.body)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(isSelected ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(.fill.tertiary), in: .rect(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(symbol))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

private struct TintRow: View {
    @Binding var selection: SceneTint

    var body: some View {
        HStack(spacing: 0) {
            ForEach(SceneTint.allCases, id: \.self) { tint in
                Button {
                    selection = tint
                } label: {
                    Circle()
                        .fill(tint.color.gradient)
                        .frame(width: 26, height: 26)
                        .overlay(Circle().strokeBorder(selection == tint ? Color.primary : Color.clear, lineWidth: 2).padding(-3))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(tint.rawValue.capitalized))
                .accessibilityAddTraits(selection == tint ? .isSelected : [])
            }
        }
    }
}

extension SceneTint {
    var color: Color {
        switch self {
        case .yellow: .yellow
        case .orange: .orange
        case .red: .red
        case .pink: .pink
        case .purple: .purple
        case .indigo: .indigo
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        case .gray: .gray
        }
    }
}
