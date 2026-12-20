import Darwin
import Foundation
import os
import Synchronization

/// Combines Bonjour (Hue) with a unicast sweep of the Wi-Fi subnet (Hue, Tapo plugs and cameras, Govee).
/// Unicast only, so it works without Apple's multicast entitlement. Triggers the Local Network permission prompt.
nonisolated struct LocalNetworkScanner: LocalDeviceScanning {
    let hueBonjour: BonjourHueDiscovery
    let goveeTransport: GoveeLANTransport
    var maxConcurrentProbes = 48

    func scan() async -> [DiscoveredDevice] {
        let subnet = LocalSubnet.current()
        let hosts = subnet?.hosts ?? []
        Log.discovery.info("Wi-Fi scan over \(hosts.count) hosts (\(subnet.map { String(describing: $0) } ?? "no Wi-Fi subnet", privacy: .public))")
        async let bonjour = timed("Bonjour Hue", within: .seconds(8)) { await hueBonjour.discover(timeout: .seconds(3)) }
        async let govee = timed("Govee LAN sweep", within: .seconds(10)) { await sweepGovee(hosts) }
        async let http = timed("HTTP probes", within: .seconds(25)) { await probeHTTP(hosts) }
        let all = await canonicalTVs(bonjour + govee + http)

        return all
            .uniqued()
            .sorted { ($0.kind.rawValue, $0.host) < ($1.kind.rawValue, $1.host) }
    }

    /// An LG on Wi-Fi and Ethernet answers at both addresses, but only the one it reports as primary accepts
    /// the remote-control socket. Rewriting to it lets `uniqued()` keep a single, working entry.
    private func canonicalTVs(_ devices: [DiscoveredDevice]) async -> [DiscoveredDevice] {
        await withTaskGroup(of: (Int, DiscoveredDevice).self) { group in
            for (index, device) in devices.enumerated() {
                group.addTask {
                    guard device.kind == .lgWebOS,
                          let primary = await withDeadline(.seconds(4), fallback: nil, { await LGProbe.canonicalHost(for: device.host) }),
                          primary != device.host
                    else { return (index, device) }
                    Log.discovery.info("LG at \(device.host, privacy: .public) reports \(primary, privacy: .public) as its primary address; using that")
                    return (index, DiscoveredDevice(kind: device.kind, host: primary, name: device.name))
                }
            }
            var result = devices
            for await (index, device) in group { result[index] = device }
            return result
        }
    }

    /// Every channel gets a hard deadline and a log line, so one stuck channel shows up in the log instead of freezing setup.
    private func timed(_ channel: String, within deadline: Duration, _ work: @escaping @Sendable () async -> [DiscoveredDevice]) async -> [DiscoveredDevice] {
        let started = ContinuousClock.now
        let finished = Mutex(false)
        let found = await withDeadline(deadline, fallback: [DiscoveredDevice]()) {
            let result = await work()
            finished.withLock { $0 = true }
            return result
        }
        if finished.withLock({ $0 }) {
            Log.discovery.info("\(channel, privacy: .public): \(found.count) found in \(started.elapsedMilliseconds) ms")
        } else {
            Log.discovery.error("\(channel, privacy: .public) hit its \(String(describing: deadline), privacy: .public) deadline; continuing without it")
        }
        return found
    }

    private func sweepGovee(_ hosts: [String]) async -> [DiscoveredDevice] {
        guard !hosts.isEmpty, let replies = try? await goveeTransport.sweep(hosts, timeout: .seconds(3)) else { return [] }
        return replies.keys.map { DiscoveredDevice(kind: .govee, host: $0, name: "Govee \($0)") }
    }

    private func probeHTTP(_ hosts: [String]) async -> [DiscoveredDevice] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.httpShouldSetCookies = false
        let trust = LocalBridgeTrustDelegate.privateNetwork()
        let session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        return await withTaskGroup(of: [DiscoveredDevice].self) { group in
            var found: [DiscoveredDevice] = []
            var iterator = hosts.makeIterator()
            func enqueue() {
                guard let host = iterator.next() else { return }
                group.addTask {
                    async let tapo = TapoProbe.probe(host: host, session: session)
                    async let hue = HueProbe.probe(host: host, session: session)
                    async let lg = LGProbe.probe(host: host, session: session, trust: trust)
                    async let samsung = SamsungProbe.probe(host: host, session: session)
                    async let camera = TapoCameraProbe.probe(host: host, session: session)
                    return [await tapo, await hue, await lg, await samsung, await camera].compactMap { $0 }
                }
            }
            for _ in 0..<maxConcurrentProbes { enqueue() }
            for await result in group {
                found += result
                enqueue()
            }
            return found
        }
    }
}

/// The IPv4 subnet of the Wi-Fi interface, capped at /24 so a sweep stays bounded.
nonisolated struct LocalSubnet: Equatable, Sendable {
    let address: UInt32
    let mask: UInt32

    var hosts: [String] {
        let mask = max(mask, 0xFFFF_FF00)
        let network = address & mask
        let broadcast = network | ~mask
        guard broadcast > network + 1 else { return [] }
        return ((network + 1)..<broadcast).filter { $0 != address }.map(Self.string)
    }

    static func current(interface: String = "en0") -> LocalSubnet? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = entry.pointee
            guard String(cString: ifa.ifa_name) == interface,
                  let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let netmask = ifa.ifa_netmask
            else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return LocalSubnet(address: ip, mask: mask)
        }
        return nil
    }

    static func string(_ value: UInt32) -> String {
        "\(value >> 24 & 0xFF).\(value >> 16 & 0xFF).\(value >> 8 & 0xFF).\(value & 0xFF)"
    }
}
