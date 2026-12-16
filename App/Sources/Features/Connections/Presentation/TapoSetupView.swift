import SwiftUI

/// Guided setup for a factory-reset Tapo plug, bulb or hub, entirely on the local network.
struct TapoSetupView: View {
    @State private var viewModel: TapoSetupViewModel
    @State private var work: Task<Void, Never>?
    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
        let setup = ConnectionSetup(connections: environment.connections, secrets: environment.secrets, hub: environment.hub, pairing: environment.pairing)
        _viewModel = State(initialValue: TapoSetupViewModel(setup: setup, secrets: environment.secrets))
    }

    var body: some View {
        Group {
            switch viewModel.stage {
            case .prepare: prepare
            case .connecting: connecting
            case .chooseNetwork: chooseNetwork
            case .joining: joining
            case .finished: finished
            case .failed(let message): failed(message)
            }
        }
        .animation(.default, value: viewModel.stage)
        .hubBackground()
        .navigationTitle("New Tapo Device")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(viewModel.stage == .joining)
        .onDisappear { work?.cancel() }
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        work?.cancel()
        work = Task { await operation() }
    }

    private var prepare: some View {
        StepLayout(symbol: "powerplug", title: "Get the Device Ready") {
            Text("Plug in the Tapo device. When its light blinks orange and green, it's ready. If it doesn't blink, hold its reset button for 5 seconds.")
        } status: {
            EmptyView()
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: TapoSetupNetwork.joinsAutomatically ? "Connect to Device" : "Continue") { run { await viewModel.connect() } }
        }
    }

    private var connecting: some View {
        StepLayout(symbol: "wifi", title: TapoSetupNetwork.joinsAutomatically ? "Connecting to the Device" : "Join the Device's Wi-Fi") {
            if TapoSetupNetwork.joinsAutomatically {
                Text("If you're asked to join a Tapo_ network, choose Join.")
            } else {
                Text("Open the Wi-Fi menu in the menu bar and choose the network that starts with Tapo_. HomeHub continues as soon as the Mac joins it.")
            }
        } status: {
            HStack(spacing: 8) {
                ProgressView()
                Text("Looking for the device…").foregroundStyle(.secondary)
            }
        }
    }

    private var chooseNetwork: some View {
        @Bindable var viewModel = viewModel
        return Form {
            Section {
                ForEach(viewModel.networks) { network in
                    Button { viewModel.selectedSSID = network.ssid } label: {
                        HStack {
                            Text(network.ssid)
                            Spacer()
                            if network.keyType != "none" {
                                Image(systemName: "lock.fill")
                                    .foregroundStyle(.secondary)
                                    .imageScale(.small)
                                    .accessibilityLabel("Secured")
                            }
                            Image(systemName: "wifi", variableValue: Double(network.signalLevel) / 3)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Signal \(network.signalLevel) of 3")
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                                .opacity(viewModel.selectedSSID == network.ssid ? 1 : 0)
                                .accessibilityHidden(true)
                        }
                    }
                    .tint(.primary)
                    .accessibilityAddTraits(viewModel.selectedSSID == network.ssid ? .isSelected : [])
                }
            } header: {
                Text("Choose Your Wi-Fi")
            } footer: {
                Text("These are the networks the \(viewModel.device?.model ?? "device") can reach. Tapo devices use 2.4 GHz Wi-Fi.")
            }
            if viewModel.selectedNetwork?.keyType != "none" {
                Section {
                    SecureField("Wi-Fi Password", text: $viewModel.wifiPassword)
                        .textContentType(.password)
                        .submitLabel(.join)
                        .onSubmit { if viewModel.canJoin { run { await viewModel.join() } } }
                } footer: {
                    Text("The device keeps this password. HomeHub doesn't store it.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Join") { run { await viewModel.join() } }
                .disabled(!viewModel.canJoin)
        }
    }

    private var joining: some View {
        StepLayout(symbol: "arrow.triangle.2.circlepath", title: "Connecting to Your Wi-Fi") {
            if TapoSetupNetwork.joinsAutomatically {
                Text("The device is joining \(viewModel.selectedSSID ?? "your Wi-Fi"). This takes up to a minute.")
            } else {
                Text("The device is joining \(viewModel.selectedSSID ?? "your Wi-Fi"). If your Mac doesn't reconnect to it by itself, choose it in the Wi-Fi menu.")
            }
        } status: {
            HStack(spacing: 8) {
                ProgressView()
                Text("Finding the device on your Wi-Fi…").foregroundStyle(.secondary)
            }
        }
    }

    private var finished: some View {
        StepLayout(symbol: "checkmark.circle.fill", title: "\(viewModel.device?.model ?? "Device") Is Ready") {
            if viewModel.device?.isHub == true {
                Text("The hub is on your Wi-Fi. Add its sensors now, or anytime from Add Devices.")
            } else {
                Text("It's on your Wi-Fi and in your home. HomeHub controls it directly, without a Tapo account.")
            }
        } status: {
            EmptyView()
        }
        .safeAreaInset(edge: .bottom) {
            if viewModel.device?.isHub == true, let connection = viewModel.connection {
                NavigationLink {
                    TapoSensorPairingView(connection: connection, environment: environment)
                } label: {
                    Text("Add a Sensor").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .padding(.horizontal, 24)
                .padding(.top, 8)
            }
        }
    }

    private func failed(_ message: String) -> some View {
        StepLayout(symbol: "exclamationmark.triangle", title: "Setup Didn't Finish") {
            Text(message)
        } status: {
            EmptyView()
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Start Over") { viewModel.startOver() }
        }
    }
}

/// Puts a Tapo hub in pairing mode and tells the person which button to hold.
struct TapoSensorPairingView: View {
    @State private var viewModel: TapoSensorPairingViewModel
    @State private var work: Task<Void, Never>?

    init(connection: Connection, environment: AppEnvironment) {
        _viewModel = State(initialValue: TapoSensorPairingViewModel(connection: connection, secrets: environment.secrets, hub: environment.hub))
    }

    var body: some View {
        StepLayout(symbol: symbol, title: title) {
            Text(instruction)
        } status: {
            switch viewModel.stage {
            case .listening:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Listening for sensors…").foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            default:
                EmptyView()
            }
        }
        .safeAreaInset(edge: .bottom) {
            switch viewModel.stage {
            case .ready:
                PrimaryButton(title: "Start Pairing") { listen() }
            case .noneFound, .failed:
                PrimaryButton(title: "Try Again") { listen() }
            case .added:
                PrimaryButton(title: "Add Another Sensor") { listen() }
            case .listening:
                EmptyView()
            }
        }
        .animation(.default, value: viewModel.stage)
        .hubBackground()
        .navigationTitle(viewModel.connection.name)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { work?.cancel() }
    }

    private func listen() {
        work?.cancel()
        work = Task { await viewModel.listen() }
    }

    private var symbol: String {
        switch viewModel.stage {
        case .added: "checkmark.circle.fill"
        default: "thermometer.medium"
        }
    }

    private var title: LocalizedStringKey {
        switch viewModel.stage {
        case .ready, .failed: "Add a Sensor"
        case .listening: "Hold the Sensor's Button"
        case .added(let count): count == 1 ? "Sensor Added" : "\(count) Sensors Added"
        case .noneFound: "No Sensor Found"
        }
    }

    private var instruction: LocalizedStringKey {
        switch viewModel.stage {
        case .ready, .failed: "Keep the sensor near the hub. When you start, hold the sensor's button for about 5 seconds, until its light blinks."
        case .listening: "Hold the button on the sensor for about 5 seconds, until its light blinks. The hub listens for a minute."
        case .added: "It's in your home now, with its temperature and humidity."
        case .noneFound: "The hub didn't hear a sensor. Bring it closer to the hub and hold its button until the light blinks."
        }
    }
}
