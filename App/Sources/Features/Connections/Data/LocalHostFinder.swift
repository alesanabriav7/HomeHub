import Foundation
import os

/// Sweeps the Wi-Fi subnet for Hue bridges or Tapo devices, so one that got a new address from the router is found again.
nonisolated struct LocalHostFinder: HostFinding {
    var maxConcurrentProbes = 48

    func hosts(answeringAs kind: ProviderKind) async -> [String] {
        let probe: @Sendable (String, URLSession) async -> DiscoveredDevice?
        switch kind {
        case .hue: probe = HueProbe.probe
        case .tapo: probe = TapoProbe.probe
        case .govee, .goveeBluetooth, .tapoCamera, .lgWebOS, .samsungTizen: return []
        }
        guard let hosts = LocalSubnet.current()?.hosts, !hosts.isEmpty else { return [] }
        let started = ContinuousClock.now
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: LocalBridgeTrustDelegate.privateNetwork(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let found = await withTaskGroup(of: String?.self) { group in
            var found: [String] = []
            var iterator = hosts.makeIterator()
            func enqueue() {
                guard let host = iterator.next() else { return }
                group.addTask { await probe(host, session)?.host }
            }
            for _ in 0..<maxConcurrentProbes { enqueue() }
            for await host in group {
                if let host { found.append(host) }
                enqueue()
            }
            return found
        }
        Log.discovery.info("\(kind.rawValue, privacy: .public) sweep over \(hosts.count) hosts: \(found, privacy: .public) in \(started.elapsedMilliseconds) ms")
        return found
    }
}
