import Foundation

nonisolated struct DiscoveredDevice: Identifiable, Hashable, Sendable {
    let kind: ProviderKind
    let host: String
    let name: String
    var id: String { "\(kind.rawValue)/\(host)" }

    /// TVs on both Wi-Fi and Ethernet answer at two addresses with the same name; this key merges them.
    var sameTVKey: String? {
        guard kind == .lgWebOS || kind == .samsungTizen, name != "LG TV" else { return nil }
        return "\(kind.rawValue)#\(name)"
    }
}

extension [DiscoveredDevice] {
    /// One entry per device: drops repeated addresses and a TV's second network interface.
    func uniqued() -> [DiscoveredDevice] {
        var seen = Set<String>()
        return filter { device in
            let fresh = seen.insert(device.id).inserted
            guard let key = device.sameTVKey else { return fresh }
            return seen.insert(key).inserted && fresh
        }
    }
}

/// Finds supported devices on the local network without credentials.
nonisolated protocol LocalDeviceScanning: Sendable {
    func scan() async -> [DiscoveredDevice]
}
