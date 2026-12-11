import Darwin
import Foundation

/// Magic packet on UDP 9: broadcast reaches a sleeping TV; unicast covers networks where broadcast isn't allowed.
/// On iOS devices, broadcast needs Apple's multicast entitlement; without it only the unicast copy goes out.
nonisolated enum WakeOnLAN {
    static func packet(mac: String) -> Data? {
        let bytes = mac.split(whereSeparator: { $0 == ":" || $0 == "-" }).compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return nil }
        return Data(repeating: 0xFF, count: 6) + Data((0..<16).flatMap { _ in bytes })
    }

    static func targets(host: String) -> [String] {
        var targets = ["255.255.255.255", host]
        let octets = host.split(separator: ".")
        if octets.count == 4 { targets.insert(octets.prefix(3).joined(separator: ".") + ".255", at: 1) }
        return targets
    }

    /// Returns true if at least one copy was sent.
    @discardableResult
    static func wake(mac: String, host: String) -> Bool {
        guard let packet = packet(mac: mac) else { return false }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var enable: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &enable, socklen_t(MemoryLayout<Int32>.size))

        var sent = false
        for target in targets(host: host) {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(9).bigEndian
            guard inet_pton(AF_INET, target, &address.sin_addr) == 1 else { continue }
            let result = packet.withUnsafeBytes { buffer in
                withUnsafePointer(to: &address) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, buffer.baseAddress, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if result == packet.count { sent = true }
        }
        return sent
    }
}
