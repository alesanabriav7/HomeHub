import Foundation
import os

/// Runs every discovery channel (Wi-Fi, Bluetooth) at once and merges what they find.
nonisolated struct CombinedScanner: LocalDeviceScanning {
    let scanners: [any LocalDeviceScanning]

    func scan() async -> [DiscoveredDevice] {
        await withTaskGroup(of: [DiscoveredDevice].self) { group in
            for scanner in scanners {
                group.addTask {
                    let started = ContinuousClock.now
                    let name = String(describing: type(of: scanner))
                    let found = await withDeadline(.seconds(30), fallback: [DiscoveredDevice]()) { await scanner.scan() }
                    Log.discovery.info("\(name, privacy: .public) found \(found.count) in \(started.elapsedMilliseconds) ms: \(found.map { "\($0.kind.rawValue) \($0.host) \($0.name)" }.joined(separator: "; "), privacy: .public)")
                    return found
                }
            }
            var found: [DiscoveredDevice] = []
            for await devices in group { found += devices }
            return found.uniqued()
        }
    }
}
