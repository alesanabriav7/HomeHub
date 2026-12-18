import SwiftUI

struct TVControls: View {
    let device: Device
    let facts: DeviceFacts
    let send: (DeviceCommand, Device) async -> Void
    @State private var volume: Double

    init(device: Device, facts: DeviceFacts, send: @escaping (DeviceCommand, Device) async -> Void) {
        self.device = device
        self.facts = facts
        self.send = send
        _volume = State(initialValue: Double(device.state.media?.volume ?? 0))
    }

    private var media: MediaState { device.state.media ?? MediaState() }
    private var isAvailable: Bool { device.isOnForDisplay }

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { device.isOnForDisplay },
                    set: { isOn in run(.setPower(isOn)) }
                )) {
                    Label {
                        VStack(alignment: .leading) {
                            Text("Power")
                            if let status = device.status {
                                Text(status)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "power")
                    }
                }
            } footer: {
                if !device.state.isReachable {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Couldn't reach \(device.name). Check that it's on and on the same Wi-Fi.", systemImage: "exclamationmark.triangle.fill")
                        Text("If it's off, turning it on wakes it through Apple Home or Wake-on-LAN, which needs “Turn on via Wi-Fi” (LG) or “Power On with Mobile” (Samsung).")
                    }
                } else if !isAvailable {
                    Text("The TV is asleep. LG TVs in Apple Home turn on through HomeKit; otherwise HomeHub uses Wake-on-LAN, which needs “Turn on via Wi-Fi” (LG) or “Power On with Mobile” (Samsung).")
                }
            }

            Group {
                if device.capabilities.contains(.remote) {
                    Section {
                        RemotePad(
                            press: { run(.press($0)) },
                            volume: device.capabilities.contains(.volume) ? { run(.stepVolume(up: $0)) } : nil,
                            isMuted: device.capabilities.contains(.mute) ? media.isMuted ?? false : nil,
                            toggleMute: { run(.setMuted(!(media.isMuted ?? false))) }
                        )
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                if device.capabilities.contains(.volume), media.volume != nil {
                    Section("Volume") {
                        Slider(value: $volume, in: 0...100, step: 1) {
                            Text("Volume")
                        } minimumValueLabel: {
                            Image(systemName: "speaker.fill")
                        } maximumValueLabel: {
                            Image(systemName: "speaker.wave.3.fill")
                        } onEditingChanged: { isEditing in
                            if !isEditing { run(.setVolume(Int(volume))) }
                        }
                        .accessibilityValue(Text(volume / 100, format: .percent.precision(.fractionLength(0))))
                    }
                }

                if (device.capabilities.contains(.inputs) && !media.inputs.isEmpty) || (device.capabilities.contains(.apps) && !media.apps.isEmpty) {
                    Section {
                        if device.capabilities.contains(.inputs), !media.inputs.isEmpty {
                            Picker(selection: Binding(
                                get: { media.inputs.contains { $0.id == media.currentSourceID } ? media.currentSourceID : nil },
                                set: { id in if let id { run(.selectInput(id)) } }
                            )) {
                                if !media.inputs.contains(where: { $0.id == media.currentSourceID }) {
                                    Text("None").tag(String?.none)
                                }
                                ForEach(media.inputs) { input in
                                    Text(input.name).tag(Optional(input.id))
                                }
                            } label: {
                                Label("Input", systemImage: "rectangle.on.rectangle")
                            }
                        }
                        if device.capabilities.contains(.apps), !media.apps.isEmpty {
                            NavigationLink {
                                TVAppsView(apps: media.apps, currentID: media.currentSourceID) { run(.launchApp($0)) }
                            } label: {
                                LabeledContent {
                                    Text(media.apps.first { $0.id == media.currentSourceID }?.name ?? "")
                                } label: {
                                    Label("Apps", systemImage: "square.grid.2x2")
                                }
                            }
                        }
                    }
                }
            }
            .disabled(!isAvailable)

            Section("Info") {
                ForEach(facts.facts) { DeviceFactRow(fact: $0) }
            }
        }
        .hubBackground()
        .navigationTitle(device.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: media.volume) { _, newValue in
            if let newValue { volume = Double(newValue) }
        }
    }

    private func run(_ command: DeviceCommand) {
        Task { await send(command, device) }
    }
}

/// Laid out like the Apple TV Remote: a round clickpad, then back/home/play and volume.
private struct RemotePad: View {
    let press: (RemoteKey) -> Void
    let volume: ((Bool) -> Void)?
    let isMuted: Bool?
    let toggleMute: () -> Void
    @State private var presses = 0

    var body: some View {
        VStack(spacing: 24) {
            clickpad
            HStack(alignment: .top, spacing: 20) {
                Grid(horizontalSpacing: 20, verticalSpacing: 16) {
                    GridRow {
                        key(.back, "arrow.uturn.backward", "Back")
                        key(.home, "house", "Home")
                    }
                    GridRow {
                        key(.play, "play.fill", "Play")
                        key(.pause, "pause.fill", "Pause")
                    }
                }
                if let volume {
                    VStack(spacing: 0) {
                        roundButton("Volume Up", "plus") { volume(true) }
                        roundButton("Volume Down", "minus") { volume(false) }
                    }
                    .background(.fill.tertiary, in: .capsule)
                }
                if let isMuted {
                    roundButton(isMuted ? "Unmute" : "Mute", isMuted ? "speaker.slash.fill" : "speaker.fill", action: toggleMute)
                        .background(.fill.tertiary, in: .circle)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .sensoryFeedback(.impact(weight: .light), trigger: presses)
    }

    private var clickpad: some View {
        let diameter: CGFloat = 236
        return ZStack {
            Circle().fill(.fill.tertiary)
            VStack {
                arrow(.up, "chevron.up", "Up")
                Spacer()
                arrow(.down, "chevron.down", "Down")
            }
            .padding(.vertical, 10)
            HStack {
                arrow(.left, "chevron.left", "Left")
                Spacer()
                arrow(.right, "chevron.right", "Right")
            }
            .padding(.horizontal, 10)
            Button {
                presses += 1
                press(.select)
            } label: {
                Text("OK")
                    .font(.headline)
                    .frame(width: 92, height: 92)
                    .background(.fill.secondary, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select")
        }
        .frame(width: diameter, height: diameter)
    }

    private func arrow(_ key: RemoteKey, _ symbol: String, _ title: LocalizedStringKey) -> some View {
        Button {
            presses += 1
            press(key)
        } label: {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 60, height: 60)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }

    private func key(_ key: RemoteKey, _ symbol: String, _ title: LocalizedStringKey) -> some View {
        roundButton(title, symbol) { press(key) }
            .background(.fill.tertiary, in: .circle)
    }

    private func roundButton(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            presses += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 56, height: 56)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }
}

private struct TVAppsView: View {
    let apps: [MediaSource]
    let currentID: String?
    let launch: (String) -> Void
    @State private var query = ""

    private var filtered: [MediaSource] {
        query.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List(filtered) { app in
            Button {
                launch(app.id)
            } label: {
                HStack {
                    Text(app.name)
                    Spacer()
                    if app.id == currentID {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityLabel("Open")
                    }
                }
            }
            .tint(.primary)
        }
        .overlay {
            if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query)
        .hubBackground()
        .navigationTitle("Apps")
    }
}
