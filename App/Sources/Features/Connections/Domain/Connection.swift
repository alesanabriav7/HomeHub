import Foundation

nonisolated enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case hue
    case govee
    case goveeBluetooth
    case tapo
    case tapoCamera
    case lgWebOS
    case samsungTizen

    var id: Self { self }

    var displayName: String {
        switch self {
        case .hue: "Philips Hue"
        case .govee: "Govee"
        case .goveeBluetooth: "Govee Bluetooth"
        case .tapo: "Tapo"
        case .tapoCamera: "Tapo Camera"
        case .lgWebOS: "LG TV"
        case .samsungTizen: "Samsung TV"
        }
    }
}

extension ProviderKind {
    /// Bluetooth devices are found by scanning, never typed in by address.
    nonisolated var canAddManually: Bool { self != .goveeBluetooth }
}

/// One local endpoint the app talks to: a Hue bridge (many devices) or a single Govee/Tapo device.
nonisolated struct Connection: Identifiable, Hashable, Sendable {
    let id: String
    var kind: ProviderKind
    var name: String
    var host: String
    let createdAt: Date

    static func new(kind: ProviderKind, name: String, host: String, now: Date) throws(ConnectionError) -> Connection {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw .missingHost }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Connection(
            id: UUID().uuidString,
            kind: kind,
            name: name.isEmpty ? kind.displayName : name,
            host: host,
            createdAt: now
        )
    }
}

/// Credentials never touch the database; they live in the Keychain keyed by connection ID.
nonisolated enum ConnectionSecret: Codable, Hashable, Sendable {
    case hueApplicationKey(String)
    case tapoAccount(email: String, password: String)
    /// The camera account from the Tapo app (video, pan and tilt, motion), and optionally the TP-Link password, which the
    /// camera asks for before it turns privacy mode on or off.
    case cameraAccount(username: String, password: String, tpLinkPassword: String?)
    /// LG SSAP client key or Samsung remote token, issued after the user accepts the prompt on the TV.
    case tvClientKey(String)
    /// HomeHub's own local API token, which tools on this Mac present to control the home.
    case accessToken(String)
    /// How the iPhone reaches the Mac hub over Tailscale; published by the Mac.
    case remoteHub(RemoteHubAccess)
}

extension ConnectionSecret {
    /// Which account a Tapo device is linked to: HomeHub's local one, or a TP-Link account from the Tapo app.
    nonisolated var tapoAccountDescription: String? {
        guard case .tapoAccount(let email, _) = self else { return nil }
        return email == TapoAccount.localEmail ? String(localized: "HomeHub (local)") : String(localized: "TP-Link · \(email)")
    }
}

nonisolated enum ConnectionError: Error, Equatable {
    case missingHost
    case missingCredentials
}

extension ConnectionError: DeviceIssueDescribing {
    nonisolated var deviceIssue: DeviceIssue { self == .missingCredentials ? .missingCredentials : .noResponse }
}
