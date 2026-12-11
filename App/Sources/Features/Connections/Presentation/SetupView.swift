import SwiftUI

struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: SetupViewModel
    @State private var work: Task<Void, Never>?
    let onAddManually: () -> Void

    init(environment: AppEnvironment, onAddManually: @escaping () -> Void) {
        let setup = ConnectionSetup(connections: environment.connections, secrets: environment.secrets, hub: environment.hub, pairing: environment.pairing)
        _viewModel = State(initialValue: SetupViewModel(setup: setup, scanner: environment.scanner))
        self.onAddManually = onAddManually
    }

    var body: some View {
        NavigationStack {
            Group {
                switch viewModel.stage {
                case .searching: searching
                case .choosing: choosing
                case .pairing: pairing
                case .finished: finished
                }
            }
            .animation(.default, value: viewModel.stage)
            .hubBackground()
            .navigationTitle("Add Devices")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if viewModel.stage == .finished {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", role: .confirm) { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(viewModel.stage == .pairing)
        .onAppear { run { await viewModel.search() } }
        .onDisappear { work?.cancel() }
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        work?.cancel()
        work = Task { await operation() }
    }

    // MARK: Steps

    private var searching: some View {
        StepLayout(symbol: "wifi", title: "Looking for Devices") {
            Text("HomeHub is searching your Wi-Fi and Bluetooth for Hue bridges, Govee lights, Tapo plugs, and LG and Samsung TVs. If you're asked about devices on your local network or Bluetooth, choose Allow.")
        } status: {
            ProgressView()
        }
    }

    @ViewBuilder
    private var choosing: some View {
        if viewModel.found.isEmpty {
            ContentUnavailableView {
                Label("No New Devices Found", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Make sure your devices are on and connected to the same Wi-Fi as this iPhone. TVs must be turned on, and Govee lights need LAN Control turned on in the Govee app.")
            } actions: {
                Button("Search Again") { run { await viewModel.search() } }
                    .buttonStyle(.borderedProminent)
                Button("Add Manually", action: onAddManually)
            }
        } else {
            List {
                Section {
                    ForEach(viewModel.found) { device in
                        Button { viewModel.toggle(device) } label: {
                            HStack {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(device.name)
                                        Text(device.kind.displayName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: device.kind.systemImage)
                                }
                                Spacer()
                                Image(systemName: viewModel.selection.contains(device.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(viewModel.selection.contains(device.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                                    .imageScale(.large)
                                    .accessibilityHidden(true)
                            }
                        }
                        .tint(.primary)
                        .accessibilityAddTraits(viewModel.selection.contains(device.id) ? .isSelected : [])
                    }
                } header: {
                    Text("Found on Your Wi-Fi")
                } footer: {
                    Text("Choose what to add. HomeHub guides you through each one.")
                }
                Section {
                    Button("Search Again") { run { await viewModel.search() } }
                    Button("Add Manually", action: onAddManually)
                }
            }
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: "Continue") { run { await viewModel.startPairing() } }
                    .disabled(viewModel.selection.isEmpty)
            }
        }
    }

    @ViewBuilder
    private var pairing: some View {
        if let device = viewModel.current {
            let guide = PairingGuide(kind: device.kind)
            @Bindable var viewModel = viewModel
            StepLayout(
                symbol: device.kind.systemImage,
                step: "\(viewModel.position + 1) of \(viewModel.queue.count) · \(device.name)",
                title: guide.title
            ) {
                Text(guide.instruction)
            } status: {
                switch viewModel.status {
                case .waiting:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(guide.waiting).foregroundStyle(.secondary)
                    }
                case .needsAccount:
                    VStack(spacing: 12) {
                        TextField("TP-Link Email", text: $viewModel.email)
                            .keyboardType(.emailAddress)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Password", text: $viewModel.password)
                            .textContentType(.password)
                    }
                    .textFieldStyle(.roundedBorder)
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 4) {
                    switch viewModel.status {
                    case .waiting:
                        EmptyView()
                    case .needsAccount:
                        PrimaryButton(title: "Connect") { run { await viewModel.pairCurrent() } }
                            .disabled(viewModel.email.isEmpty || viewModel.password.isEmpty)
                    case .failed:
                        PrimaryButton(title: "Try Again") { run { await viewModel.pairCurrent() } }
                    }
                    Button("Skip This Device") { run { await viewModel.skip() } }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    private var finished: some View {
        let added = viewModel.addedCount
        return List {
            Section {
                ForEach(viewModel.queue) { device in
                    let wasAdded = viewModel.outcomes[device.id] == .added
                    Label {
                        VStack(alignment: .leading) {
                            Text(device.name)
                            Text(wasAdded ? "Added" : "Skipped")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: wasAdded ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(wasAdded ? .green : .secondary)
                    }
                }
            } header: {
                VStack(spacing: 8) {
                    Image(systemName: added > 0 ? "house.fill" : "house")
                        .font(.system(size: 48))
                        .foregroundStyle(.tint)
                    Text(added > 0 ? "Your Home Is Ready" : "No Devices Added")
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                    Text(added > 0 ? "Control them from Home. You can add more anytime with the + button." : "You can add devices anytime with the + button.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .textCase(nil)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        }
    }
}

/// What to tell people at each brand's pairing step.
private struct PairingGuide {
    let title: LocalizedStringKey
    let instruction: LocalizedStringKey
    let waiting: LocalizedStringKey

    init(kind: ProviderKind) {
        switch kind {
        case .hue:
            title = "Press the Link Button"
            instruction = "Press the round button on top of the Hue bridge. HomeHub connects as soon as you do."
            waiting = "Waiting for the button…"
        case .lgWebOS, .samsungTizen:
            title = "Allow HomeHub on the TV"
            instruction = "Make sure the TV is on. A message appears on the TV screen — choose Allow with the remote."
            waiting = "Waiting for the TV…"
        case .tapo:
            title = "Sign In to Tapo"
            instruction = "Enter the TP-Link account you use in the Tapo app. It's used only on your Wi-Fi and stored in this iPhone's Keychain."
            waiting = "Connecting…"
        case .goveeBluetooth:
            title = "Connecting over Bluetooth"
            instruction = "Keep this device within about 10 meters of the light. Nothing else is needed — no Wi-Fi setup or Govee account."
            waiting = "Connecting…"
        case .govee:
            title = "Connecting to Govee"
            instruction = "Govee lights need LAN Control turned on for this light in the Govee app."
            waiting = "Connecting…"
        }
    }
}

private struct StepLayout<Instruction: View, Status: View>: View {
    let symbol: String
    var step: String?
    let title: LocalizedStringKey
    @ViewBuilder let instruction: Instruction
    @ViewBuilder let status: Status

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                    .symbolEffect(.pulse, options: .repeating)
                    .padding(.top, 32)
                    .accessibilityHidden(true)
                if let step {
                    Text(step)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.title2.bold())
                instruction
                    .foregroundStyle(.secondary)
                status
                    .padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct PrimaryButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.extraLarge)
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }
}
