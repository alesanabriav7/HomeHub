import ProjectDescription

let deploymentTargets: DeploymentTargets = .iOS("26.0")

/// Set per machine, never committed:
///   export TUIST_DEVELOPMENT_TEAM=ABCDE12345      # your Apple team ID
///   export TUIST_BUNDLE_ID=com.yourname.homehub   # optional
let developmentTeam = Environment.developmentTeam.getString(default: "")
let bundleID = Environment.bundleId.getString(default: "com.example.homehub")

let project = Project(
    name: "HomeHub",
    settings: .settings(base: [
        "SWIFT_VERSION": "6.0",
        "DEVELOPMENT_TEAM": .string(developmentTeam),
        "CODE_SIGN_STYLE": "Automatic",
        "MARKETING_VERSION": "0.1.0",
        "CURRENT_PROJECT_VERSION": "1",
    ]),
    targets: [
        .target(
            name: "HomeHub",
            destinations: [.iPhone, .iPad, .macCatalyst],
            product: .app,
            bundleId: bundleID,
            deploymentTargets: deploymentTargets,
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "HomeHub",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "UILaunchScreen": .dictionary([:]),
                "NSLocalNetworkUsageDescription": "HomeHub finds and controls lights and plugs on your home network.",
                "NSBonjourServices": .array(["_hue._tcp"]),
                "NSBluetoothAlwaysUsageDescription": "HomeHub controls Govee lights nearby over Bluetooth.",
                "NSHomeKitUsageDescription": "HomeHub uses Apple Home to turn on your TV when it's asleep.",
                "NSPhotoLibraryAddUsageDescription": "HomeHub saves the photos and videos you take from your cameras to your library.",
                "NSAppTransportSecurity": .dictionary(["NSAllowsLocalNetworking": true]),
                // iCloud sync: an empty value turns it off for a build signed without iCloud.
                "HomeHubCloudContainer": "$(HOMEHUB_CLOUD_CONTAINER)",
                "HomeHubKeychainGroup": "$(HOMEHUB_KEYCHAIN_GROUP)",
                "UIBackgroundModes": .array(["remote-notification"]),
            ]),
            sources: ["App/Sources/**"],
            resources: ["App/Resources/Assets.xcassets", "App/Resources/AppIcon.icon", "App/Resources/AppIcon-Bright.icon", "App/Resources/AppIcon-Twilight.icon"],
            entitlements: .dictionary([
                "com.apple.developer.homekit": true,
                // iPhone and iPad join a new Tapo device's setup Wi-Fi for the person. Not on Mac (see HomeHub-Mac.entitlements).
                "com.apple.developer.networking.HotspotConfiguration": true,
                // Mac: sandboxed, talks to devices on the LAN (Govee replies arrive on a listening UDP port) and over Bluetooth.
                "com.apple.security.app-sandbox": true,
                "com.apple.security.network.client": true,
                "com.apple.security.network.server": true,
                "com.apple.security.device.bluetooth": true,
                // iCloud sync of the home's setup (CloudKit) and of device keys (iCloud Keychain), shared by the iOS and Mac apps.
                "com.apple.developer.icloud-container-identifiers": .array(["$(HOMEHUB_CLOUD_CONTAINER)"]),
                "com.apple.developer.icloud-services": .array(["CloudKit"]),
                "aps-environment": "development",
                "keychain-access-groups": .array(["$(HOMEHUB_KEYCHAIN_GROUP)"]),
            ]),
            dependencies: [
                .external(name: "GRDB"),
            ],
            // HomeKit, Bluetooth and the sandbox need a real development certificate on Mac, not ad-hoc signing.
            settings: .settings(base: ["HOMEHUB_CLOUD_CONTAINER": .string("iCloud.\(bundleID)"), "HOMEHUB_KEYCHAIN_GROUP": .string("$(AppIdentifierPrefix)\(bundleID)"), "CODE_SIGN_IDENTITY[sdk=macosx*]": "Apple Development", "CODE_SIGN_ENTITLEMENTS[sdk=macosx*]": "App/Resources/HomeHub-Mac.entitlements", "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon", "ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES": "AppIcon-Bright AppIcon-Twilight", "ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS": "YES"])
        ),
        .target(
            name: "HomeHubTests",
            destinations: [.iPhone, .iPad, .macCatalyst],
            product: .unitTests,
            bundleId: "\(bundleID).tests",
            deploymentTargets: deploymentTargets,
            sources: ["App/Tests/**"],
            dependencies: [
                .target(name: "HomeHub"),
                .external(name: "GRDB"),
            ]
        ),
    ]
)
