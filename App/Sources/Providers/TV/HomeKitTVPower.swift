import Foundation
import HomeKit
import os

nonisolated enum HomeKitTVError: Error, Equatable {
    case notFound
    case notReachable
}

/// Uses the LG Television accessory from Apple Home. The home manager is created on first use,
/// so the HomeKit permission prompt only appears for people who have an LG TV in HomeHub.
@MainActor
final class HomeKitTVPower: NSObject, TVPowerControlling, HMHomeManagerDelegate {
    private var manager: HMHomeManager?
    private var isLoaded = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    nonisolated override init() {
        super.init()
    }

    func isOn(tvNamed name: String) async throws -> Bool {
        let active = try await activeCharacteristic(tvNamed: name)
        try await active.readValue()
        return (active.value as? Int) == HMCharacteristicValueActivationState.active.rawValue
    }

    func setPower(_ on: Bool, tvNamed name: String) async throws {
        let active = try await activeCharacteristic(tvNamed: name)
        let state: HMCharacteristicValueActivationState = on ? .active : .inactive
        try await active.writeValue(state.rawValue)
    }

    /// Prefers an LG television whose Home name matches the connection's name; falls back to the only/first LG TV.
    private func activeCharacteristic(tvNamed name: String) async throws -> HMCharacteristic {
        let televisions = await loadedHomes()
            .flatMap(\.accessories)
            .filter { accessory in
                accessory.manufacturer?.localizedCaseInsensitiveContains("LG") == true
                    && accessory.services.contains { $0.serviceType == HMServiceTypeTelevision }
            }
        let match = televisions.first {
            $0.name.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains($0.name)
        } ?? televisions.first
        Log.homeKit.info("HomeKit: \(televisions.count) LG televisions; matched '\(match?.name ?? "none", privacy: .public)' for '\(name, privacy: .public)'")
        guard let accessory = match,
              let active = accessory.services
                  .first(where: { $0.serviceType == HMServiceTypeTelevision })?
                  .characteristics.first(where: { $0.characteristicType == HMCharacteristicTypeActive })
        else { throw HomeKitTVError.notFound }
        guard accessory.isReachable else {
            Log.homeKit.error("HomeKit says '\(accessory.name, privacy: .public)' isn't reachable")
            throw HomeKitTVError.notReachable
        }
        return active
    }

    private func loadedHomes() async -> [HMHome] {
        if manager == nil {
            let manager = HMHomeManager()
            manager.delegate = self
            self.manager = manager
        }
        if !isLoaded {
            await withCheckedContinuation { waiters.append($0) }
        }
        return manager?.homes ?? []
    }

    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        MainActor.assumeIsolated {
            isLoaded = true
            let waiting = waiters
            waiters.removeAll()
            for waiter in waiting { waiter.resume() }
        }
    }
}
