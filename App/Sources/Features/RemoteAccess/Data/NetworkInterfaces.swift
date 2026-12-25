import Darwin
import Foundation
import Network

/// Reads this device's IPv4 addresses. Tailscale is recognized by its address range (100.64.0.0/10),
/// not by interface name, which isn't API and is shared with other VPNs.
nonisolated enum NetworkInterfaces {
    static func snapshot() -> NetworkSnapshot {
        var snapshot = NetworkSnapshot()
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return snapshot }
        defer { freeifaddrs(first) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let name = String(cString: entry.ifa_name)
            if isTailnet(ip) {
                snapshot.tailnetAddress = snapshot.tailnetAddress ?? ip
            } else if name.hasPrefix("en"), isPrivate(ip) {
                snapshot.localAddresses.append(ip)
            }
        }
        return snapshot
    }

    static func isTailnet(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".").compactMap { UInt8($0) }
        return octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1])
    }

    static func isPrivate(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 192 && octets[1] == 168)
    }
}

extension NetworkInterfaces {
    /// Yields on every network path change and every `interval` (Tailscale can get its address without a path change).
    static func changes(every interval: Duration) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { _ in continuation.yield() }
            monitor.start(queue: DispatchQueue(label: "homehub.network-changes"))
            let timer = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval, tolerance: interval / 6)
                    continuation.yield()
                }
            }
            continuation.onTermination = { _ in
                monitor.cancel()
                timer.cancel()
            }
        }
    }
}
