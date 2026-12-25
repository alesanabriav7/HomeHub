<p align="center">
  <img src="docs/images/icon.png" width="160" alt="HomeHub app icon">
</p>

<h1 align="center">HomeHub</h1>

<p align="center">
  <b>Every light, plug and TV in your home in one app, controlled directly over your own Wi-Fi and Bluetooth.</b><br>
  No accounts. No HomeHub cloud. No hub to buy. Open source.
</p>

<p align="center">
  <a href="../../releases/latest"><b>Download for Mac</b></a> ·
  <a href="#build-from-source">Build for iPhone and iPad</a> ·
  <a href="#add-a-new-brand">Add a brand in 4 steps</a>
</p>

<p align="center"><b>iPhone</b></p>

<p align="center">
  <img src="docs/images/home-layers.png" width="220" alt="Home screen, light">
  <img src="docs/images/home-layers-dark.png" width="220" alt="Home screen, dark">
  <img src="docs/images/scene-editor.png" width="220" alt="Scene editor">
</p>

<p align="center"><b>iPad</b></p>

<p align="center">
  <img src="docs/images/ipad-home.png" width="290" alt="HomeHub on iPad: Home with scenes, lights, plugs and TVs">
  <img src="docs/images/ipad-device.png" width="290" alt="HomeHub on iPad: a lamp's brightness, colors and details">
  <img src="docs/images/ipad-settings.png" width="290" alt="HomeHub on iPad: Settings with light and dark themes">
</p>

## What's new

- **Your cameras know your pets.** The Mac watches each camera and counts every visit of a dog, a cat or a person, each one separately when there are several at once, and keeps the best picture of each. All with Apple's Vision, on your Mac. [How it works](#pets-and-people).
- **When do they show up?** The camera's page charts visits by hour over the last week, with the busiest two hours. **Watch For…** adds other things Vision can recognize and turns on notifications such as *"Dog in Living Room"*.
- **Routines that wait for a pet or a person.** *When the camera sees a dog → turn on the lamp.*
- **Photos and clips from any camera,** saved to your photo library, and boxes on the live video around the pets and people it recognizes.
- **Easier on the battery.** Live video, polling and animations stop when nobody can see HomeHub, and the Mac analyzes the picture only when something in it changes.
- **Tapo cameras, live on Home.** The C211 and other plug-in Tapo cameras show live video right on Home, with a breathing **LIVE** badge; tap for pan, tilt and privacy mode. Tested with a real C211.
- **Cameras set up like everything else.** The Wi-Fi scan finds Tapo cameras, and setup asks for the camera account with the exact steps in the Tapo app. If the account isn't created yet, HomeHub says so instead of a generic error. [How to add one](#tapo-cameras).
- **Resize any card.** Touch and hold a card (right-click on Mac) and pick **Small** or **Wide** from the row on top of the menu. Cameras start wide. Every section shares one grid, so edges line up.
- **Reorder Home.** Drag a section by its title (Lights, TVs, Cameras…) and drop it on another. VoiceOver gets Move Up and Move Down.
- **Feels instant.** A card switches the moment you tap it and settles back if the device doesn't answer. Lit cards glow in the light's color, brighter as it gets brighter. Native haptics and short, Reduce Motion-aware animations.
- **Away from home through your Mac.** On iPhone and iPad away from your Wi-Fi, HomeHub reaches the Mac hub over Tailscale, set up through iCloud Keychain with nothing to pair. A banner on Home says when the home can't be reached and how to fix it.

## Why HomeHub

Most smart homes end up as a folder of brand apps, each with its own account and cloud. Apple Home and Google Home tie them together only for devices that support their standards, or by routing your commands through each brand's servers. HomeHub talks to each device directly.

| | **HomeHub** | Apple Home | Google Home | Brand apps |
|---|:-:|:-:|:-:|:-:|
| Hue, Govee, Tapo, LG and Samsung in one place | ✅ | HomeKit or Matter models only | Through each brand's cloud | One brand each |
| Works with no account at all | ✅ | Needs an Apple Account | Needs a Google Account | Usually need one |
| Commands stay on your network | ✅ | ✅ for HomeKit devices | Mostly through the cloud | Often through the cloud |
| Govee **Bluetooth** lights | ✅ | ❌ | ❌ | Govee app only |
| Automations without buying a hub | ✅ your Mac runs them | Needs an Apple TV or HomePod | Cloud or Nest hub | Per brand |
| Local API and MCP for scripts and AI agents | ✅ | ❌ | ❌ | ❌ |
| Add any brand yourself | ✅ open source | ❌ | ❌ | ❌ |

## What makes it different

### 🔒 Local first, private by design
HomeHub speaks each brand's own local protocol: Hue's bridge API, Govee's LAN and Bluetooth protocols, Tapo's encrypted local protocol, LG webOS and Samsung Tizen remote control. Commands never leave your home, and keep working when the internet is down or a brand shuts its servers. Device keys live in the Keychain, and logs never contain them.

### ☁️ The same home on every device, through your own iCloud
Add a device once, on the Mac or the iPhone, and it's on all of them. Connections, device names, scenes and routines sync through your private iCloud database, and device keys through iCloud Keychain, both end-to-end encrypted. There's no HomeHub server. Each device still talks to your lights, plugs and TVs directly on your Wi-Fi. [How it works](#icloud-sync).

### 🖥️ Your Mac is the hub
No Apple TV, HomePod or bridge to buy. The Mac app runs your **routines** on time ("lights on at 7:00 on weekdays") or by temperature ("fan plug on above 27 °C") and retries devices that don't answer. It stays awake while a routine is on, and can open at login.

### 🤖 Control your home from AI agents and scripts
A built-in **MCP server** lets Claude and other AI agents see and control your home: *"dim the office to 30% and make it warm."* The same local **REST API** works with Raycast, Stream Deck, shell scripts and `scripts/homehub`. It's token-protected, reachable only from your Mac unless you allow your network, and closed to web pages.

### 🗣️ Siri, Shortcuts and Spotlight built in
*"Run Office in HomeHub."* *"Toggle Desk Lamp in HomeHub."* *"What's the temperature of Office in HomeHub?"* Every scene, device and sensor becomes a Siri phrase and a Shortcuts action you can use in automations such as "when I arrive home" or "when Focus turns on". Sensors are read-only: you ask them, you don't switch them. After a command, Siri shows a **live card** with power and brightness buttons. Scenes, devices and sensors also appear in Spotlight. [See every action](#siri-and-shortcuts).

### 🎬 Scenes across brands
One tap sets Hue bulbs, Govee strips and Tapo plugs together: each device on or off, at the brightness and color you pick. Start from the built-ins (Bright, Relax, Movie Night, Good Night), customize them, or build your own: *Office* = three lights at 90% cool white.

### 📺 A real TV remote
For LG and Samsung TVs: power, volume, mute, inputs, apps and a clickpad, plus the TV's real model. It can wake an LG TV from deep sleep through Apple Home when you build from source.

### ⚡ Setup that finds everything
One scan over Bonjour, Wi-Fi and Bluetooth finds your bridges, lights, plugs, hubs and TVs. Then it walks you through each pairing: press the Hue button, accept the prompt on your TV, done. Something missing? **Add Devices → How to Add** shows, for each kind of device, where and how to get it ready. Devices keep the names you give them, and their details show the real model, type (strip, bulb, floor lamp…) and address.

### 🎨 Made to feel at home on Apple platforms
Translucent glass cards, 12 light and dark themes, alternate app icons and full dark mode. Native SwiftUI on **Mac, iPhone and iPad**.

### 🧩 Add a brand in about 30 lines
Every brand is one small adapter behind a two-method protocol. Write it, register it, and it works everywhere: Home screen, scenes, routines, Siri and the API. [See the guide](#add-a-new-brand).

### Coming next
- **Apple Home bridge:** bring Govee, Tapo and Samsung devices into Apple Home, Siri and Control Center, with HomeHub acting as a HomeKit bridge. It's in development.

## Supported devices

| Brand | Devices | How HomeHub talks to it |
|---|---|---|
| Philips Hue | Bulbs, strips and lamps through the Hue Bridge | Local bridge API (press the link button once) |
| Govee | Wi-Fi lights and strips | LAN API (turn on *LAN Control* in the Govee app) |
| Govee | Bluetooth lights | Bluetooth LE, no Wi-Fi needed |
| TP-Link Tapo | Smart plugs, bulbs and hubs (H100) | Encrypted local protocol (KLAP). Devices HomeHub set up use its own local account; others use your TP-Link email and password. Both stay in the Keychain |
| TP-Link Tapo | Temperature and humidity sensors (T310, T315) | Read through a Tapo hub; pair new ones from HomeHub |
| TP-Link Tapo | Cameras that plug in (C211 and similar) | Live video over RTSP; pan, tilt and motion over ONVIF, with the camera account. Privacy mode through the camera's own encrypted API with your TP-Link password (optional) |
| LG | webOS TVs | Local webOS protocol (accept the prompt on the TV) |
| Samsung | Tizen TVs and smart monitors | Local remote protocol (accept the prompt on the TV) |

### Tapo without the Tapo app

HomeHub can set up a new or factory-reset Tapo device by itself, with no TP-Link account or cloud:

1. Plug the device in. Its light blinks orange and green when it's ready; if not, hold its reset button for 5 seconds.
2. In HomeHub, open **Add Devices → How to Add → Tapo → Set Up a New Tapo Device**.
3. Join the device's own `Tapo_…` Wi-Fi. iPhone and iPad join it for you; on a Mac, choose it in the Wi-Fi menu and HomeHub continues as soon as it's connected.
4. Pick your home Wi-Fi from the networks the device can hear (Tapo uses 2.4 GHz) and enter its password.

HomeHub sends the device your Wi-Fi and a local account it creates once and keeps in the Keychain, then finds the device on your network and adds it. When you add a Tapo device, HomeHub tries this local account first and only asks for an email and password when the device uses another account. Each Tapo device's details show which account it uses: **HomeHub (local)** or **TP-Link**.

**Sensors.** With a Tapo hub added, tap **Add Sensor** on the hub (or in the Sensors section), then hold the sensor's button for about 5 seconds until its light blinks. Sensors show temperature and humidity on Home, in Siri and in the local API.

> A device set up this way isn't linked to a TP-Link account, so the Tapo app can't see it. To move it to the Tapo app, reset it and set it up there. If the local account is lost, a reset is the only way back.
>
> On iPhone and iPad, joining the setup Wi-Fi automatically needs the Hotspot Configuration capability, which requires a paid Apple Developer team. Without it, join the `Tapo_…` network in Settings → Wi-Fi.

### Tapo cameras

Live video is tested on a real C211. Battery cameras (C4xx) don't offer local video and aren't supported.

1. Set the camera up in the Tapo app.
2. In the Tapo app, open the camera → **Settings → Advanced Settings → Camera Account** and create a username and password.
3. In the Tapo app, go to **Me → Tapo Lab** and turn on **Third-Party Compatibility**.
4. In HomeHub: **Add Devices**. The camera shows up in **Found on Your Wi-Fi**; choose it and enter that username and password. Add your TP-Link password too if you want to switch privacy mode from HomeHub.

Until the camera account exists, the camera keeps its video and control ports shut; HomeHub still finds it and tells you which step is missing. If it isn't found, **Add Manually** with **Tapo Camera** and its address (Tapo app → camera → **Settings → Device Info**) works too.

What you get:
- **Live video** on Home and on the camera's page, played by HomeHub itself (RTSP, H.264), straight from the camera. Home plays the camera's light stream and the camera's page the full one; both pause while HomeHub isn't visible.
- **Photos and clips.** **Take Photo** and **Record** on the camera's page save to your photo library, in the stream's full quality. Clips have no sound.
- **Pan and tilt** with the arrows.
- **Privacy mode.** For HomeHub the camera is "on" while it watches and "off" in privacy mode, so scenes, routines and Siri switch it like a plug: *"Turn off Living Room Camera in HomeHub."*
- **Motion routines.** **Routines → When → Motion** runs actions when the camera starts seeing motion, or only when it sees a dog, a cat, a person or anything else it watches for, at most once every 5 minutes. The Mac listens to the camera, like it reads sensors.

### Pets and people

While HomeHub is open on the Mac, it watches every camera that has live video:

- **One visit each.** A visit lasts until the pet or person has been out of sight for two minutes. A cat, a dog and two people at once are four visits, each with its best picture. Tap a picture to see why it was counted; **Not a Dog** takes a mistake back.
- **Private.** Recognition runs on the Mac and pictures never leave it. They're deleted after 14 days.
- **Notifications** are off until you turn them on for each pet, person or thing in **Watch For…**. Your iPhone gets them too, through iCloud.
- **Only dogs, or only cats?** Remove the other one in **Watch For…** and every pet counts as yours.
- **Keep the Mac on.** Plugged in, HomeHub keeps it awake to watch; on battery it may sleep, and then nothing is counted. Hide the window (⌘H) instead of closing it: closing it quits HomeHub.
- **What it misses.** Pets that are far away, mostly hidden or in the night picture are often missed. One that was already asleep when HomeHub opened counts once it moves.

### Away from home

HomeHub has no server and never sends video through a cloud. To see the camera (and control everything else) while traveling, reach your home network through a VPN. HomeHub then works exactly as it does at home:

- **Tailscale** (free for personal use): install it on a Mac that stays at home and turn it into a [subnet router](https://tailscale.com/kb/1019/subnets) for your home network (e.g. `192.168.1.0/24`), then install Tailscale on your iPhone. Or run Tailscale or WireGuard on the router, if it supports it.
- Keep the VPN on while away. The camera's page uses its main stream (2K), about 2–3 Mbps; Home uses the light one.
- Don't open the camera's ports on your router: RTSP and ONVIF aren't meant for the open internet.

## iCloud sync

On by default, in **Settings → iCloud**. Sign in to the same iCloud account on each device.

| Syncs | Stays on each device |
|---|---|
| Connections (Hue, Tapo, Govee Wi-Fi, LG, Samsung) | Govee Bluetooth lights: their identifier differs on every device, so each pairs its own |
| Names you give devices | Device state (on, brightness, °C): each reads it from your network |
| Scenes and routines | When a routine last ran. Only the Mac runs routines |
| Device keys, including the Tapo local account, via iCloud Keychain | The Mac's local API token |
| Visits per hour and what each camera watches for | Camera pictures: they stay on the Mac that saw them |

- A device added on the Mac shows up on the iPhone within seconds, ready to use, with no passwords to enter again.
- If two devices change the same thing, the latest change wins. If the same bridge was added on two devices before they synced, the older one is kept everywhere.
- Turning sync off, signing out or deleting HomeHub's iCloud data never removes your home from the device; it uploads again when sync comes back.
- Built on Apple's `CKSyncEngine` with a custom zone in the private database (`Core/Sync/`). Payloads are stored as encrypted CloudKit values.

**Building it yourself:** your team needs the iCloud (CloudKit), Push Notifications and Keychain Sharing capabilities, which Xcode adds when it signs with `-allowProvisioningUpdates`. The container is `iCloud.<your bundle ID>`. The portable Mac download doesn't sync.

## Siri and Shortcuts

Every action works by voice, in the Shortcuts app and in Spotlight. For actions that take a device, scene or sensor, iOS also adds a ready-made shortcut for each one you have, such as **Toggle Desk Lamp** or **Temperature of Office**. Siri only knows the devices added on that iPhone, iPad or Mac.

| Action | What it does | Say to Siri |
|---|---|---|
| **Run Scene** | Sets a scene | "Run Office in HomeHub" |
| **Turn On Device** / **Turn Off Device** | Lights, plugs and TVs | "Turn on Desk Lamp in HomeHub" |
| **Toggle Device** | On if it's off, off if it's on | "Toggle Desk Lamp in HomeHub" |
| **Set Brightness** | 1–100 % | "Set brightness of Desk Lamp in HomeHub" |
| **Set Light Color** | Warm white, blue, pink… | "Change the color of Desk Lamp in HomeHub" |
| **Turn All Lights On or Off** | Every light at once | "Turn off all lights in HomeHub" |
| **Get Device Status** | Reads a device now: **Is On**, **Brightness**, **Is Reachable** | "How is Desk Lamp in HomeHub" |
| **Get Sensor Reading** | Reads a sensor now: **Temperature**, **Humidity**, **Is Reachable**. Read-only | "What's the temperature of Office in HomeHub" |

Sensors only appear in **Get Sensor Reading**. They aren't offered in the on, off, toggle, brightness or color actions.

**Use the readings in automations.** The two Get actions return values that later Shortcuts steps can compare. For example, as a personal automation every hour:

1. **Get Sensor Reading** of *Office*
2. **If** *Temperature* is greater than *27*
3. **Turn On Device** *Fan Plug*

To have the Mac do this on its own, without Shortcuts, use a [temperature routine](#️-your-mac-is-the-hub) instead: **Routines → + → When: Temperature**.

## Use the local API and AI agents (Mac)

The Mac app can serve your home to scripts, Raycast, Stream Deck and AI agents. Turn it on in **Settings → Integrations → Local API & AI Agents**.

- Only apps on this Mac can connect, unless you also allow other devices on your network.
- Every request needs the token shown there (`Authorization: Bearer <token>`). **New Token** cuts off anything using the old one.

**Claude Code and other MCP clients.** In Settings, use **Copy Claude Setup**, paste it in Terminal, then ask Claude things like “dim the office to 30% and make it warm”:

```sh
claude mcp add --transport http homehub http://127.0.0.1:8723/mcp --header "Authorization: Bearer <token>"
```

Tools: `list_devices`, `control_device`, `list_scenes`, `run_scene`, `set_all_lights`.

**REST**

| Request | Does |
|---|---|
| `GET /v1/devices` | Devices with their state (on, brightness 0–100, color, volume, input…; `temperature_c` and `humidity` for sensors) |
| `GET /v1/devices/{name or id}` | One device |
| `POST /v1/devices/{name or id}` | Change it: `{"on": true, "brightness": 40, "color": "warm white" or "#FF8800", "volume": 12, "input": "PS5", "app": "Netflix"}` |
| `GET /v1/scenes` | Your scenes and the built-in ones |
| `POST /v1/scenes/{name or id}/run` | Run a scene |
| `POST /v1/lights` | `{"on": false}` turns every light off |

```sh
curl -H "Authorization: Bearer $HOMEHUB_TOKEN" http://127.0.0.1:8723/v1/devices
```

**Command line.** `scripts/homehub` wraps the API:

```sh
export HOMEHUB_TOKEN=hh_...
scripts/homehub scene Office
scripts/homehub dim "Sofa Lamp" 30
scripts/homehub color "Desk Strip" "#FF8800"
scripts/homehub lights off
```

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

**Install on your own Mac, keeping your data across updates**

macOS ties an app's data and Keychain items to its bundle ID and signing team. Put both in `.homehub.env` (not committed) and install every update with the script, so HomeHub never starts from an empty home:

```sh
printf 'TUIST_BUNDLE_ID=com.yourname.homehub\nTUIST_DEVELOPMENT_TEAM=ABCDE12345\n' > .homehub.env
scripts/install-mac.sh 1.0.0
# builds Release with that identity, refuses to install if it differs, replaces /Applications/HomeHub.app and opens it
```

The downloadable build below is a different app to macOS (ad-hoc signed, its own data); don't mix the two on one Mac.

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

Every area logs under your bundle ID, with one category per area (Hub, Setup, Discovery, Hue, GoveeLAN, GoveeBluetooth, Tapo, LG, Samsung, HomeKit, Routines, Camera). Keys and passwords are never logged.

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
  Core/           database (GRDB), Keychain, iCloud sync, logging, design system
  Features/       Devices, Connections (setup), Scenes, Routines, Sightings (pets and people on cameras), Settings
  Providers/      one folder per brand: Hue, Govee, Tapo (plugs, bulbs, hubs, sensors, setup), TapoCamera (RTSP, ONVIF), TV (LG, Samsung)
App/Tests/        Swift Testing suites
scripts/          release build
```

Architecture: Clean Architecture with feature slices (Domain → Data → Presentation), SwiftUI with `@Observable` view models, GRDB for storage, and Swift 6 strict concurrency.
