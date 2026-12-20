import SwiftUI

struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: SetupViewModel
    @State private var work: Task<Void, Never>?
    @State private var tapoHubs: [Connection] = []
    private let environment: AppEnvironment
    let onAddManually: () -> Void

    init(environment: AppEnvironment, onAddManually: @escaping () -> Void) {
        self.environment = environment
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
        .task { tapoHubs = await TapoSensorPairingViewModel.hubs(connections: environment.connections, secrets: environment.secrets) }
        .onDisappear { work?.cancel() }
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        work?.cancel()
        work = Task { await operation() }
    }

    // MARK: Steps

    private var searching: some View {
        StepLayout(symbol: "wifi", title: "Looking for Devices") {
            Text("HomeHub is searching your Wi-Fi and Bluetooth for Hue bridges, Govee lights, Tapo plugs, hubs and cameras, and LG and Samsung TVs. If you're asked about devices on your local network or Bluetooth, choose Allow.")
        } status: {
            ProgressView()
        }
    }

    @ViewBuilder
    private var choosing: some View {
        List {
            if viewModel.found.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No New Devices Found", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("Pick a type below to see how to get it ready, then search again.")
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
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
            }
            Section {
                ForEach(AddGuide.allCases) { guide in
                    NavigationLink {
                        AddGuideView(
                            guide: guide,
                            environment: environment,
                            hubs: tapoHubs,
                            searchAgain: { run { await viewModel.search() } },
                            addManually: onAddManually
                        )
                    } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text(guide.title)
                                Text(guide.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: guide.symbol)
                        }
                    }
                }
            } header: {
                Text("How to Add")
            } footer: {
                Text("Missing something? Choose its type to see where and how to add it.")
            }
            Section {
                Button("Search Again") { run { await viewModel.search() } }
                Button("Add Manually", action: onAddManually)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !viewModel.found.isEmpty {
                PrimaryButton(title: "Continue") { run { await viewModel.startPairing() } }
                    .disabled(viewModel.selection.isEmpty)
            }
        }
    }

    @ViewBuilder
    private var pairing: some View {
        if let device = viewModel.current, viewModel.status == .needsAccount {
            accountForm(device)
        } else if let device = viewModel.current {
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
                    EmptyView()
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
                        EmptyView()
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

    /// A short native form, so the fields and buttons never overlap in a small Mac sheet.
    private func accountForm(_ device: DiscoveredDevice) -> some View {
        @Bindable var viewModel = viewModel
        let isCamera = device.kind == .tapoCamera
        let canConnect = isCamera
            ? !viewModel.cameraUsername.trimmingCharacters(in: .whitespaces).isEmpty && !viewModel.cameraPassword.isEmpty
            : !viewModel.email.isEmpty && !viewModel.password.isEmpty
        return Form {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: device.kind.systemImage)
                        .font(.largeTitle)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(isCamera ? "Enter the Camera Account" : "Sign In with TP-Link")
                        .font(.title3.bold())
                    Text(device.name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\(viewModel.position + 1) of \(viewModel.queue.count)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            if isCamera {
                cameraAccountFields(canConnect: canConnect)
            } else {
                tpLinkAccountFields(canConnect: canConnect)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                PrimaryButton(title: "Connect") { run { await viewModel.pairCurrent() } }
                    .disabled(!canConnect)
                Button("Skip This Device") { run { await viewModel.skip() } }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .padding(.vertical, 8)
            }
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func tpLinkAccountFields(canConnect: Bool) -> some View {
        @Bindable var viewModel = viewModel
        Section {
            TextField("Email", text: $viewModel.email)
                .keyboardType(.emailAddress)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $viewModel.password)
                .textContentType(.password)
                .submitLabel(.go)
                .onSubmit { if canConnect { run { await viewModel.pairCurrent() } } }
        } footer: {
            Text("Use the TP-Link account from the Tapo app. Tapo devices only let their owner connect, so HomeHub needs it to read and control this device and its sensors on your Wi-Fi. It's never sent to TP-Link or any cloud: it stays in this device's Keychain and is used only to talk to the device on your network.")
        }
    }

    /// The camera's own account from the Tapo app, with where to create it, and the optional TP-Link password for privacy mode.
    @ViewBuilder
    private func cameraAccountFields(canConnect: Bool) -> some View {
        @Bindable var viewModel = viewModel
        Section("In the Tapo App") {
            Label("Open the camera, then Settings → Advanced Settings → Camera Account.", systemImage: "1.circle")
            Label("Create a username and password, and enter them here.", systemImage: "2.circle")
        }
        Section {
            TextField("Username", text: $viewModel.cameraUsername)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $viewModel.cameraPassword)
                .textContentType(.password)
                .submitLabel(.go)
                .onSubmit { if canConnect { run { await viewModel.pairCurrent() } } }
        } header: {
            Text("Camera Account")
        } footer: {
            if let error = viewModel.accountError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else {
                Text("HomeHub uses it for video, pan and tilt, and motion, only on your network. It stays in the Keychain.")
            }
        }
        Section {
            SecureField("TP-Link Password (Optional)", text: $viewModel.tpLinkPassword)
                .textContentType(.password)
        } footer: {
            Text("Lets HomeHub turn privacy mode on and off. It's sent only to the camera, never to TP-Link or any cloud.")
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
            title = "Sign In to This Device"
            instruction = "It was set up with another account, so HomeHub can't use its own. Enter the email and password it was set up with: your TP-Link account if you used the Tapo app. They stay in this device's Keychain."
            waiting = "Connecting…"
        case .tapoCamera:
            title = "Connecting to the Camera"
            instruction = "HomeHub signs in with the camera account you created in the Tapo app."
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

struct StepLayout<Instruction: View, Status: View>: View {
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

struct PrimaryButton: View {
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
