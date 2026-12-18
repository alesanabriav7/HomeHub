import Foundation
import os

/// One subsystem, one category per area. Stream everything while the app runs:
///   log stream --level debug --predicate 'subsystem == "<your bundle ID>"'
/// or one area: add `AND category == "GoveeBluetooth"`. Secrets (keys, tokens, passwords) are never logged.
nonisolated enum Log {
    static let subsystem = AppIdentity.bundleID

    static let hub = Logger(subsystem: subsystem, category: "Hub")
    static let home = Logger(subsystem: subsystem, category: "Home")
    static let setup = Logger(subsystem: subsystem, category: "Setup")
    static let routines = Logger(subsystem: subsystem, category: "Routines")
    static let discovery = Logger(subsystem: subsystem, category: "Discovery")
    static let hue = Logger(subsystem: subsystem, category: "Hue")
    static let goveeLAN = Logger(subsystem: subsystem, category: "GoveeLAN")
    static let goveeBluetooth = Logger(subsystem: subsystem, category: "GoveeBluetooth")
    static let tapo = Logger(subsystem: subsystem, category: "Tapo")
    static let camera = Logger(subsystem: subsystem, category: "Camera")
    static let lg = Logger(subsystem: subsystem, category: "LG")
    static let samsung = Logger(subsystem: subsystem, category: "Samsung")
    static let homeKit = Logger(subsystem: subsystem, category: "HomeKit")
    static let sync = Logger(subsystem: subsystem, category: "Sync")
}

extension ContinuousClock.Instant {
    /// Milliseconds since this instant, for "took N ms" log lines.
    nonisolated var elapsedMilliseconds: Int {
        let elapsed = ContinuousClock.now - self
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}

nonisolated enum AppIdentity {
    /// The app's bundle ID without the "maccatalyst." prefix Xcode adds to Mac builds, so the Mac and iOS apps
    /// share one log subsystem and one Keychain service name.
    static let bundleID: String = {
        let id = Bundle.main.bundleIdentifier ?? "homehub"
        return id.hasPrefix("maccatalyst.") ? String(id.dropFirst("maccatalyst.".count)) : id
    }()
}
