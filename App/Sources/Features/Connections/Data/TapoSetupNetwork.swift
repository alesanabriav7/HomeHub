import Foundation
#if !targetEnvironment(macCatalyst)
import NetworkExtension
#endif

/// Moves this device onto a Tapo device's own setup Wi-Fi and back.
/// iPhone and iPad join it for the person (with a system prompt); a Mac can't, so the person picks it in the Wi-Fi menu.
nonisolated enum TapoSetupNetwork {
    static var joinsAutomatically: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        true
        #endif
    }

    static func join() async throws {
        #if !targetEnvironment(macCatalyst)
        let configuration = NEHotspotConfiguration(ssidPrefix: TapoOnboarding.setupNetworkPrefix)
        configuration.joinOnce = true
        do {
            try await NEHotspotConfigurationManager.shared.apply(configuration)
        } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain
            && error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
            return
        }
        #endif
    }

    /// Forgets the setup network so the phone goes straight back to the home Wi-Fi.
    static func leave() async {
        #if !targetEnvironment(macCatalyst)
        guard let ssid = await NEHotspotNetwork.fetchCurrent()?.ssid, ssid.hasPrefix(TapoOnboarding.setupNetworkPrefix) else { return }
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        #endif
    }
}
