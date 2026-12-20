import Foundation

/// How the iPhone reaches the Mac hub away from home: the Mac's address on the user's tailnet (Tailscale) and the token
/// it expects. The Mac publishes it through iCloud Keychain, so there's nothing to pair by hand.
nonisolated struct RemoteHubAccess: Codable, Hashable, Sendable {
    /// The Keychain account it's stored under; it syncs to the user's other devices.
    static let account = "homehub.remote-hub"
    static let port: UInt16 = 8724

    var macName: String
    /// The Mac's Tailscale IPv4 (100.64.0.0/10); nil while Tailscale is off on the Mac.
    var tailnetAddress: String?
    /// The Mac's IPv4 on the home network, so the iPhone can tell it's at home.
    var homeAddress: String?
    var token: String
    var updatedAt: Date

    var isTailscaleConnected: Bool { tailnetAddress != nil }
}

/// What this device's network looks like right now.
nonisolated struct NetworkSnapshot: Equatable, Sendable {
    /// IPv4 addresses on Wi-Fi or Ethernet.
    var localAddresses: [String] = []
    /// This device's Tailscale IPv4, if Tailscale is connected.
    var tailnetAddress: String?
}

nonisolated enum RemoteAccessStatus: Equatable, Sendable {
    /// No Mac has turned on remote access.
    case notSetUp
    /// On the same network as the Mac: devices are controlled directly.
    case atHome
    /// Away, controlling the home through the Mac over Tailscale.
    case connected(macName: String)
    /// Away, and Tailscale isn't connected on this device.
    case tailscaleOff
    /// Away, and the Mac said it lost Tailscale.
    case macTailscaleOff(macName: String)
    /// Away, Tailscale is on, but the Mac doesn't answer.
    case macUnreachable(macName: String)

    /// Decides the status from what's known, with no network access. `macAnswered` is nil until the Mac was asked.
    static func evaluate(access: RemoteHubAccess?, network: NetworkSnapshot, macAnswered: Bool?) -> RemoteAccessStatus {
        guard let access else { return .notSetUp }
        if let home = access.homeAddress, network.localAddresses.contains(where: { Self.sameSubnet($0, home) }) {
            return .atHome
        }
        guard network.tailnetAddress != nil else { return .tailscaleOff }
        if macAnswered == true { return .connected(macName: access.macName) }
        return access.isTailscaleConnected ? .macUnreachable(macName: access.macName) : .macTailscaleOff(macName: access.macName)
    }

    /// Whether to ask the Mac before deciding: only when away with Tailscale on and the Mac reachable on paper.
    static func needsMacCheck(access: RemoteHubAccess?, network: NetworkSnapshot) -> Bool {
        evaluate(access: access, network: network, macAnswered: nil).isAwayWithTunnel
    }

    var isAwayWithTunnel: Bool {
        switch self {
        case .macUnreachable, .macTailscaleOff: true
        default: false
        }
    }

    /// Something the user has to fix before the home works from here.
    var problem: String? {
        switch self {
        case .notSetUp, .atHome, .connected: nil
        case .tailscaleOff:
            String(localized: "You're away from home. Open Tailscale and turn it on to control your home.")
        case .macTailscaleOff(let mac):
            String(localized: "Tailscale is off on \(mac). Turn it on there to control your home from here.")
        case .macUnreachable(let mac):
            String(localized: "\(mac) isn't answering. Check that it's on and awake, with HomeHub open and Tailscale connected.")
        }
    }

    /// /24, which is what home routers hand out.
    static func sameSubnet(_ a: String, _ b: String) -> Bool {
        let left = a.split(separator: "."), right = b.split(separator: ".")
        guard left.count == 4, right.count == 4 else { return false }
        return left.prefix(3) == right.prefix(3)
    }
}

/// Where commands go: straight to the devices, or through the Mac hub.
nonisolated enum RemoteRoute: Equatable, Sendable {
    case local
    case viaMac(RemoteHubAccess)
}
