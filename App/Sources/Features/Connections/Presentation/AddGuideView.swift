import SwiftUI

/// Where and how to add each kind of device, in a few concrete steps.
enum AddGuide: String, CaseIterable, Identifiable {
    case hue, goveeWiFi, goveeBluetooth, tapo, camera, tv, sensor

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .hue: "Philips Hue"
        case .goveeWiFi: "Govee Wi-Fi Lights"
        case .goveeBluetooth: "Govee Bluetooth Lights"
        case .tapo: "Tapo Plugs, Bulbs and Hubs"
        case .camera: "Tapo Cameras"
        case .tv: "LG and Samsung TVs"
        case .sensor: "Temperature Sensors"
        }
    }

    var summary: LocalizedStringKey {
        switch self {
        case .hue: "Through the Hue Bridge"
        case .goveeWiFi: "Turn on LAN Control first"
        case .goveeBluetooth: "Nearby, no Wi-Fi needed"
        case .tapo: "New, reset, or already in the Tapo app"
        case .camera: "Set up in the Tapo app first"
        case .tv: "Turn the TV on first"
        case .sensor: "Paired with a Tapo hub"
        }
    }

    var symbol: String {
        switch self {
        case .hue: "light.beacon.max"
        case .goveeWiFi, .goveeBluetooth: "light.strip.2"
        case .tapo: "powerplug"
        case .camera: "video"
        case .tv: "tv"
        case .sensor: "thermometer.medium"
        }
    }

    var steps: [LocalizedStringKey] {
        switch self {
        case .hue:
            ["Plug in the Hue Bridge and connect it to your router.", "Tap Search Again. When asked, press the round button on top of the bridge."]
        case .goveeWiFi:
            ["In the Govee app, open the light, tap Settings, and turn on LAN Control.", "Tap Search Again."]
        case .goveeBluetooth:
            ["Turn the light on and stay within about 10 meters of it.", "Tap Search Again. No Govee account or Wi-Fi setup is needed."]
        case .tapo:
            ["New or reset device (its light blinks orange and green): tap Set Up a New Tapo Device.", "Already working in the Tapo app: tap Search Again, then sign in with your TP-Link account."]
        case .camera:
            [
                "Set up the camera in the Tapo app and connect it to your Wi-Fi.",
                "In the Tapo app, open the camera, then Settings → Advanced Settings → Camera Account, and create a username and password.",
                "Tap Enter IP Address, choose Tapo Camera, and enter the camera's IP address (Settings → Device Info in the Tapo app) and that account.",
                "Optional: also enter your TP-Link password, so HomeHub can turn privacy mode on and off.",
            ]
        case .tv:
            ["Turn the TV on and connect it to the same Wi-Fi.", "Tap Search Again. When a message appears on the TV, choose Allow with the remote."]
        case .sensor:
            ["Add the Tapo hub first (see Tapo).", "Choose the hub below, then hold the sensor's button for about 5 seconds, until its light blinks."]
        }
    }
}

struct AddGuideView: View {
    @Environment(\.dismiss) private var dismiss
    let guide: AddGuide
    let environment: AppEnvironment
    let hubs: [Connection]
    let searchAgain: () -> Void
    let addManually: () -> Void

    var body: some View {
        StepLayout(symbol: guide.symbol, title: guide.title) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(guide.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.tint)
                        Text(step)
                    }
                }
            }
            .multilineTextAlignment(.leading)
        } status: {
            EmptyView()
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                actions
            }
        }
        .hubBackground()
        .navigationTitle(guide.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var actions: some View {
        switch guide {
        case .tapo:
            NavigationLink {
                TapoSetupView(environment: environment)
            } label: {
                Text("Set Up a New Tapo Device").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            secondary("Search Again", action: search)
        case .sensor:
            if hubs.isEmpty {
                Text("No Tapo hub yet. Add one from Tapo first.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
            }
            ForEach(hubs) { hub in
                NavigationLink {
                    TapoSensorPairingView(connection: hub, environment: environment)
                } label: {
                    Text("Add a Sensor to \(hub.name)").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .padding(.horizontal, 24)
                .padding(.top, 8)
            }
        case .goveeBluetooth:
            PrimaryButton(title: "Search Again", action: search)
        case .camera:
            PrimaryButton(title: "Enter IP Address", action: addManually)
        case .hue, .goveeWiFi, .tv:
            PrimaryButton(title: "Search Again", action: search)
            secondary("Enter IP Address", action: addManually)
        }
    }

    private func secondary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.glass)
            .controlSize(.large)
            .padding(.vertical, 8)
    }

    private func search() {
        dismiss()
        searchAgain()
    }
}
