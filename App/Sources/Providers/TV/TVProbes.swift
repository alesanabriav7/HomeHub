import Foundation

/// webOS serves SSAP on 3001 with a certificate issued to "LGE TV SSG" by LG Electronics; no pairing needed to see it.
/// The Cast endpoint on 8008 gives the TV's name and its canonical IP (TVs on Wi-Fi and Ethernet answer on both).
nonisolated enum LGProbe {
    static func probe(host: String, session: URLSession, trust: LocalBridgeTrustDelegate) async -> DiscoveredDevice? {
        guard let url = URL(string: "https://\(host):3001/"),
              (try? await session.data(from: url)) != nil,
              isLGCertificate(trust.certificateSubject(for: host))
        else { return nil }
        let cast = await castInfo(host: host, session: session)
        return DiscoveredDevice(kind: .lgWebOS, host: cast?.ip ?? host, name: cast?.name ?? "LG TV")
    }

    /// The address the TV itself reports as primary (wired when plugged in). Asked again after the sweep,
    /// when the network is quiet, because during the sweep this lookup can time out.
    static func canonicalHost(for host: String) async -> String? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        return await castInfo(host: host, session: session)?.ip
    }

    static func isLGCertificate(_ subject: String?) -> Bool {
        subject?.hasPrefix("LGE") == true
    }

    static func castInfo(from data: Data) -> (name: String?, ip: String?)? {
        guard let info = JSON.object(data) else { return nil }
        let ip = (info["ip_address"] as? String).flatMap { LocalBridgeTrustDelegate.isPrivateIPv4($0) ? $0 : nil }
        return (info["name"] as? String, ip)
    }

    private static func castInfo(host: String, session: URLSession) async -> (name: String?, ip: String?)? {
        guard let url = URL(string: "http://\(host):8008/setup/eureka_info?params=name,net"),
              let (data, _) = try? await session.data(from: url)
        else { return nil }
        return castInfo(from: data)
    }
}

nonisolated enum SamsungProbe {
    static func probe(host: String, session: URLSession) async -> DiscoveredDevice? {
        guard let url = URL(string: "http://\(host):8001/api/v2/"),
              let (data, _) = try? await session.data(from: url),
              let info = try? SamsungMessage.deviceInfo(from: data)
        else { return nil }
        return DiscoveredDevice(kind: .samsungTizen, host: host, name: info.name)
    }
}
