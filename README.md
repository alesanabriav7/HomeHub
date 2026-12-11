<p align="center">
  <img src="docs/images/app-icon-appearances.png" width="560" alt="HomeHub app icon in light, dark, clear and tinted appearances">
</p>

<h1 align="center">HomeHub</h1>

<p align="center">
  One app for the lights, plugs and TVs in your home, across brands.<br>
  Everything runs on your own Wi-Fi and Bluetooth: no account, no cloud.
</p>

<p align="center">
  <img src="docs/images/home-layers.png" width="220" alt="Home screen, light">
  <img src="docs/images/home-layers-dark.png" width="220" alt="Home screen, dark">
  <img src="docs/images/scene-editor.png" width="220" alt="Scene editor">
</p>

## What it does

- **Brands:** Philips Hue, Govee (Wi-Fi and Bluetooth), TP-Link Tapo, LG webOS TVs, Samsung Tizen TVs.
- **Guided setup:** finds devices on your network and walks you through pairing each one.
- **Scenes:** built-in ones (Bright, Relax, Movie Night, Good Night) plus your own, e.g. "Office" = three lights at 90% cool white.
- **Routines:** turn devices on or off at set times and days. The Mac app acts as the hub that runs them.
- **TV remote:** power, volume, inputs, apps and a clickpad.
- **Your style:** light and dark themes, glass or solid cards, alternate app icons, and names you choose for each device.
- **Private by design:** device keys stay in the Keychain. Nothing leaves your network.

Runs on Mac (Mac Catalyst), iPhone and iPad.

## Install on Mac

1. Download **`HomeHub-<version>-mac.zip`** from the [latest release](../../releases/latest).
2. Unzip it and move **HomeHub.app** to **Applications**.
3. The first time only, **right-click HomeHub → Open → Open**. The app isn't notarized by Apple, so macOS asks you to confirm.
   - If macOS says the app "is damaged" or won't offer Open, run this once in Terminal:
     ```sh
     xattr -dr com.apple.quarantine /Applications/HomeHub.app
     ```
4. Allow **Local Network** and **Bluetooth** access when asked. HomeHub needs them to find and control your devices.
5. Optional: in **Settings → Routines**, turn on **Open HomeHub at Login** so routines keep running after a restart.

Requires macOS 26 or later on Apple silicon.

> The downloadable build leaves out the Apple Home (HomeKit) integration, which only wakes an LG TV that has gone into deep sleep. Building from source with your own Apple team includes it.

## Build from source

You need Xcode 26 or later and [Tuist](https://tuist.dev) 4.

```sh
git clone <this repo> && cd HomeHub
export TUIST_DEVELOPMENT_TEAM=ABCDE12345     # your Apple team ID (Xcode → Settings → Accounts)
export TUIST_BUNDLE_ID=com.yourname.homehub  # optional, defaults to com.example.homehub
tuist install
tuist generate
```

Then pick the **HomeHub** scheme in Xcode and choose **My Mac (Mac Catalyst)**, an iPhone or an iPad.

Signing settings come from your environment, never from the repo, so each person builds with their own team on their own machine.

**Tests**

```sh
xcodebuild test -workspace HomeHub.xcworkspace -scheme HomeHub \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Tests that talk to real devices are off by default. Turn them on with `TEST_RUNNER_HOMEHUB_LAN_SCAN=1` and the host variables in `App/Tests/TVTests.swift`, for example `TEST_RUNNER_HOMEHUB_LG_HOST=192.168.1.50`.

**Make a downloadable Mac build**

```sh
scripts/build-mac-release.sh 1.0.0
# → dist/HomeHub-1.0.0-mac.zip (+ .sha256)
```

The script builds an ad-hoc signed app (no Apple account needed) without HomeKit. Attach the zip to a GitHub release:

```sh
gh release create v1.0.0 dist/HomeHub-1.0.0-mac.zip --title "HomeHub 1.0.0" --generate-notes
```

**Debug logs**

Every area logs under your bundle ID, with one category per area (Hub, Setup, Discovery, Hue, GoveeLAN, GoveeBluetooth, Tapo, LG, Samsung, HomeKit, Routines). Keys and passwords are never logged.

```sh
log stream --level debug --predicate 'subsystem == "com.example.homehub"'
```

## Add a new brand

A brand is an **adapter** behind one small protocol. The rest of the app (Home screen, scenes, routines, renaming, details) works with any brand automatically.

```swift
protocol DeviceProvider: Sendable {
    func fetchDevices() async throws -> [Device]
    func send(_ command: DeviceCommand, to device: Device) async throws
}
```

Here is a complete example: a **Shelly** smart plug through its local HTTP API (`/relay/0`).

**1. Name the brand.** In `App/Sources/Features/Connections/Domain/Connection.swift`:

```swift
enum ProviderKind: String, Codable, CaseIterable {
    case hue, govee, goveeBluetooth, tapo, lgWebOS, samsungTizen
    case shelly                                   // ← new

    var displayName: String {
        switch self {
        // …
        case .shelly: "Shelly"
        }
    }
}
```

**2. Write the adapter.** Add `App/Sources/Providers/Shelly/ShellyProvider.swift`:

```swift
import Foundation

struct ShellyProvider: DeviceProvider {
    let connection: Connection

    private struct Relay: Decodable { let ison: Bool }

    func fetchDevices() async throws -> [Device] {
        let url = URL(string: "http://\(connection.host)/relay/0")!
        let (data, _) = try await URLSession.shared.data(from: url)
        let relay = try JSONDecoder().decode(Relay.self, from: data)
        return [Device(
            connectionID: connection.id,
            nativeID: "relay-0",
            name: connection.name,
            kind: .plug,
            capabilities: [.power],
            state: DeviceState(isOn: relay.ison),
            info: DeviceInfo(model: "Shelly Plug")
        )]
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        guard case .setPower(let on) = command else { return }
        let url = URL(string: "http://\(connection.host)/relay/0?turn=\(on ? "on" : "off")")!
        _ = try await URLSession.shared.data(from: url)
    }
}
```

**3. Register it.** In `App/Sources/Providers/LiveProviderFactory.swift`:

```swift
case .shelly:
    return ShellyProvider(connection: connection)
```

**4. Let the compiler guide you.** Every place that handles brands uses an exhaustive `switch`, so building now lists each spot that needs a line for `.shelly`: its icon, its pairing (`nil` when there's nothing to pair, like Shelly), and its setup hint. Fix the errors and you're done.

Shelly now appears in **Add Device**. Once added, it shows up on Home, in scenes and routines, and can be renamed.

**Optional extras**

| Want | Do |
|---|---|
| Found automatically in setup | Return a `DiscoveredDevice` from a `LocalDeviceScanning` scanner and add it to `CombinedScanner` in `AppEnvironment.swift`. |
| A pairing step (button, PIN, on-screen prompt) | Return a `ConnectionSecret` from `LivePairing.pair`. It's stored in the Keychain and handed back to your factory case. |
| Brightness, color, volume, inputs… | Add the capability to the device and handle the matching `DeviceCommand`. The UI shows the controls by itself. |
| Tests | Fake the network like `App/Tests/ProviderProtocolTests.swift` does and assert the requests your adapter sends. |

## Project layout

```
App/Sources/
  App/            composition root (AppEnvironment) and app entry
  Core/           database (GRDB), Keychain, logging, design system
  Features/       Devices, Connections (setup), Scenes, Routines, Settings
  Providers/      one folder per brand: Hue, Govee, Tapo, TV (LG, Samsung)
App/Tests/        Swift Testing suites
scripts/          release build
```

Architecture: Clean Architecture with feature slices (Domain → Data → Presentation), SwiftUI with `@Observable` view models, GRDB for storage, and Swift 6 strict concurrency.
