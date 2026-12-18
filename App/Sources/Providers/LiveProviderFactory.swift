import Foundation
import os

/// The one place that maps a provider kind to its adapter. New ecosystems are registered here.
nonisolated struct LiveProviderFactory: DeviceProviderFactory {
    let secrets: any SecretStore
    let goveeTransport: GoveeLANTransport
    var tvPower: (any TVPowerControlling)?
    let goveeBluetooth: GoveeBLECentral

    func makeProvider(for connection: Connection) throws -> any DeviceProvider {
        switch connection.kind {
        case .hue:
            guard case .hueApplicationKey(let key) = try secrets.secret(for: connection.id) else {
                throw ConnectionError.missingCredentials
            }
            return HueProvider(connection: connection, applicationKey: key)
        case .govee:
            return GoveeLANProvider(connection: connection, transport: goveeTransport)
        case .goveeBluetooth:
            return GoveeBLEProvider(connection: connection, central: goveeBluetooth)
        case .tapo:
            guard case .tapoAccount(let email, let password) = try secrets.secret(for: connection.id) else {
                throw ConnectionError.missingCredentials
            }
            return TapoProvider(connection: connection, session: KLAPSession(host: connection.host, email: email, password: password))
        case .tapoCamera:
            guard case .cameraAccount(let username, let password, let tpLinkPassword) = try secrets.secret(for: connection.id) else {
                throw ConnectionError.missingCredentials
            }
            return TapoCameraProvider(connection: connection, username: username, password: password, tpLinkPassword: tpLinkPassword)
        case .lgWebOS:
            guard case .tvClientKey(let key) = try secrets.secret(for: connection.id) else {
                throw ConnectionError.missingCredentials
            }
            return LGWebOSProvider(connection: connection, session: SSAPSession(host: connection.host, clientKey: key), homeKit: tvPower)
        case .samsungTizen:
            guard case .tvClientKey(let token) = try secrets.secret(for: connection.id) else {
                throw ConnectionError.missingCredentials
            }
            return SamsungTizenProvider(connection: connection, remote: SamsungRemoteSession(host: connection.host, token: token))
        }
    }
}

/// First contact per brand. Hue needs the link button; TVs show an "Allow" prompt on screen.
nonisolated struct LivePairing: ConnectionPairing {
    func pair(_ kind: ProviderKind, host: String) async throws -> ConnectionSecret? {
        let started = ContinuousClock.now
        Log.setup.info("Pairing \(kind.rawValue, privacy: .public) at \(host, privacy: .public)")
        do {
            let secret = try await pairWithoutLogging(kind, host: host)
            Log.setup.info("Paired \(kind.rawValue, privacy: .public) at \(host, privacy: .public) in \(started.elapsedMilliseconds) ms (secret stored in Keychain: \(secret != nil))")
            return secret
        } catch {
            Log.setup.error("Pairing \(kind.rawValue, privacy: .public) at \(host, privacy: .public) failed after \(started.elapsedMilliseconds) ms: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    private func pairWithoutLogging(_ kind: ProviderKind, host: String) async throws -> ConnectionSecret? {
        switch kind {
        case .hue:
            .hueApplicationKey(try await HueLinkButtonPairing().pair(host: host))
        case .lgWebOS:
            .tvClientKey(try await SSAPSession(host: host, clientKey: nil).register(timeout: .seconds(60)))
        case .samsungTizen:
            .tvClientKey(try await SamsungRemoteSession(host: host, token: nil).pair(timeout: .seconds(45)))
        case .govee, .goveeBluetooth, .tapo, .tapoCamera:
            nil
        }
    }
}
