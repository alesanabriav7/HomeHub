import Foundation
import Network
import Synchronization

/// Hue bridges serve a certificate issued by Signify for the bridge ID, not the IP, so default validation fails.
/// Trust is limited to the exact host the user paired with, or to private IPv4 hosts while scanning.
nonisolated final class LocalBridgeTrustDelegate: NSObject, URLSessionDelegate, Sendable {
    let allows: @Sendable (String) -> Bool
    private let subjects = Mutex<[String: String]>([:])

    init(host: String) {
        self.allows = { $0 == host }
    }

    private init(allows: @escaping @Sendable (String) -> Bool) {
        self.allows = allows
    }

    /// For scanning: trusts private IPv4 hosts and records each host's certificate subject (used to recognize LG TVs).
    static func privateNetwork() -> LocalBridgeTrustDelegate {
        LocalBridgeTrustDelegate(allows: isPrivateIPv4)
    }

    func certificateSubject(for host: String) -> String? {
        subjects.withLock { $0[host] }
    }

    static func isPrivateIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        return octets[0] == 10
            || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              allows(challenge.protectionSpace.host),
              let trust = challenge.protectionSpace.serverTrust
        else { return (.performDefaultHandling, nil) }
        if let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
           let subject = SecCertificateCopySubjectSummary(leaf) as String? {
            subjects.withLock { $0[challenge.protectionSpace.host] = subject }
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}

nonisolated protocol HuePairing: Sendable {
    /// Requires the bridge's link button to have been pressed in the last 30 seconds.
    func pair(host: String) async throws -> String
}

nonisolated enum HuePairingError: Error, Equatable {
    case linkButtonNotPressed
    case unexpectedResponse
}

/// Bonjour `_hue._tcp` browse. The first call triggers the system Local Network permission prompt.
nonisolated struct BonjourHueDiscovery: Sendable {
    func discover(timeout: Duration) async -> [DiscoveredDevice] {
        let browser = NWBrowser(for: .bonjour(type: "_hue._tcp", domain: nil), using: .tcp)
        browser.start(queue: DispatchQueue(label: "hue.discovery"))
        try? await Task.sleep(for: timeout)
        let results = browser.browseResults
        browser.cancel()
        Log.hue.info("Bonjour saw \(results.count) _hue._tcp services")

        var bridges: [DiscoveredDevice] = []
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint,
                  let host = await Self.resolveIPv4(result.endpoint)
            else { continue }
            Log.hue.info("Bonjour '\(name, privacy: .public)' resolved to \(host, privacy: .public)")
            bridges.append(DiscoveredDevice(kind: .hue, host: host, name: name))
        }
        return bridges
    }

    private static func resolveIPv4(_ endpoint: NWEndpoint) async -> String? {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let finished = Mutex(false)
        return await withCheckedContinuation { continuation in
            @Sendable func finish(_ host: String?) {
                guard finished.withLock({ done in defer { done = true }; return !done }) else { return }
                connection.cancel()
                continuation.resume(returning: host)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint {
                        finish("\(host)".split(separator: "%").first.map(String.init))
                    } else {
                        finish(nil)
                    }
                case .failed, .waiting, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            let queue = DispatchQueue(label: "hue.resolve")
            connection.start(queue: queue)
            // A connection can sit in .preparing indefinitely (seen in the Mac sandbox); never wait on it forever.
            queue.asyncAfter(deadline: .now() + 2) {
                Log.hue.error("Bonjour resolve timed out for \(String(describing: endpoint), privacy: .public)")
                finish(nil)
            }
        }
    }
}

/// Creates an application key with the v1 pairing endpoint, which CLIP v2 still uses.
nonisolated struct HueLinkButtonPairing: HuePairing {
    func pair(host: String) async throws -> String {
        guard let url = URL(string: "https://\(host)/api") else { throw HueAPIError.invalidHost }
        let session = URLSession(configuration: .ephemeral, delegate: LocalBridgeTrustDelegate(host: host), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["devicetype": "homehub#ios", "generateclientkey": true])
        let (data, response) = try await session.data(for: request)
        try HueAPIError.check(response)
        return try Self.applicationKey(from: data)
    }

    static func applicationKey(from data: Data) throws(HuePairingError) -> String {
        struct Entry: Decodable {
            struct Success: Decodable { let username: String }
            struct Failure: Decodable { let type: Int }
            let success: Success?
            let error: Failure?
        }
        guard let entry = (try? JSONDecoder().decode([Entry].self, from: data))?.first else { throw .unexpectedResponse }
        if let key = entry.success?.username { return key }
        if entry.error?.type == 101 { throw .linkButtonNotPressed }
        throw .unexpectedResponse
    }
}

/// Unauthenticated `/api/0/config` answers with the bridge ID; other HTTPS hosts don't.
nonisolated enum HueProbe {
    static func probe(host: String, session: URLSession) async -> DiscoveredDevice? {
        guard let url = URL(string: "https://\(host)/api/0/config"),
              let (data, _) = try? await session.data(from: url)
        else { return nil }
        return config(from: data).map { DiscoveredDevice(kind: .hue, host: host, name: $0) }
    }

    static func config(from data: Data) -> String? {
        struct Config: Decodable { let name: String?; let bridgeid: String }
        guard let config = try? JSONDecoder().decode(Config.self, from: data) else { return nil }
        return config.name ?? "Hue Bridge \(config.bridgeid.suffix(6))"
    }
}
