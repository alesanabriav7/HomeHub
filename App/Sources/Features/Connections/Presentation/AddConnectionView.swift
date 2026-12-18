import SwiftUI

struct AddConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: AddConnectionViewModel

    init(environment: AppEnvironment) {
        _viewModel = State(initialValue: AddConnectionViewModel(
            connections: environment.connections,
            secrets: environment.secrets,
            hub: environment.hub,
            scanner: environment.scanner,
            pairing: environment.pairing
        ))
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        NavigationStack {
            Form {
                Section {
                    Button {
                        Task { await viewModel.scan() }
                    } label: {
                        HStack {
                            Label("Scan Wi-Fi Network", systemImage: "wifi")
                            if viewModel.isSearching {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(viewModel.isSearching)
                    ForEach(viewModel.discovered) { device in
                        Button {
                            viewModel.select(device)
                        } label: {
                            HStack {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(device.name)
                                        Text("\(device.kind.displayName) · \(device.host)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: device.kind.systemImage)
                                }
                                Spacer()
                                if viewModel.host == device.host && viewModel.kind == device.kind {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .tint(.primary)
                    }
                    if viewModel.hasScanned && viewModel.discovered.isEmpty && !viewModel.isSearching {
                        Text("No supported devices found. Govee lights need LAN Control turned on in the Govee app, and TVs must be on.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Picker("Brand", selection: $viewModel.kind) {
                        ForEach(ProviderKind.allCases.filter(\.canAddManually)) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                } footer: {
                    switch viewModel.kind {
                    case .hue:
                        Text("Before pairing, press the round link button on top of the bridge.")
                    case .lgWebOS, .samsungTizen:
                        Text("Turn the TV on. When you tap Add, the TV asks whether to allow HomeHub.")
                    case .tapoCamera:
                        Text("Mains-powered Tapo cameras such as the C211. Battery cameras don't offer local video.")
                    case .govee, .goveeBluetooth, .tapo:
                        EmptyView()
                    }
                }

                if let hint = viewModel.pairingHint {
                    Section {
                        Label(hint, systemImage: "hand.tap")
                    }
                }

                Section {
                    TextField("Name (Optional)", text: $viewModel.name)
                    TextField("IP Address", text: $viewModel.host)
                        .keyboardType(.decimalPad)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    if viewModel.kind == .govee {
                        Text("Turn on LAN Control for this light in the Govee app.")
                    }
                }

                if viewModel.kind == .tapoCamera {
                    Section {
                        TextField("Camera Account Username", text: $viewModel.cameraUsername)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Camera Account Password", text: $viewModel.cameraPassword)
                            .textContentType(.password)
                    } header: {
                        Text("Camera Account")
                    } footer: {
                        Text("Create it in the Tapo app: camera → Settings → Advanced Settings → Camera Account. HomeHub uses it for video, pan and tilt, and motion, only on your network. It stays in the Keychain.")
                    }
                    Section {
                        SecureField("TP-Link Password (Optional)", text: $viewModel.tpLinkPassword)
                            .textContentType(.password)
                    } footer: {
                        Text("The camera asks for your TP-Link account password before it turns privacy mode on or off. It's sent only to the camera, never to TP-Link or any cloud.")
                    }
                }

                if viewModel.kind == .tapo {
                    Section {
                        TextField("TP-Link Email", text: $viewModel.email)
                            .keyboardType(.emailAddress)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Password", text: $viewModel.password)
                            .textContentType(.password)
                    } footer: {
                        Text("Your TP-Link account from the Tapo app, so HomeHub can read and control the device on your Wi-Fi. It's never sent to TP-Link or any cloud; it stays in the Keychain. Leave blank for devices set up with HomeHub.")
                    }
                }
            }
            .hubBackground()
            .navigationTitle("Add Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if viewModel.isSaving {
                        ProgressView()
                    } else {
                        Button(viewModel.kind == .hue ? "Pair" : "Add", role: .confirm) {
                            Task { if await viewModel.save() { dismiss() } }
                        }
                        .disabled(!viewModel.canSave)
                    }
                }
            }
            .alert(
                "Couldn't Add Device",
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }
}
