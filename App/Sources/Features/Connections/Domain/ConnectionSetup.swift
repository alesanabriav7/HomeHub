import Foundation

/// The one path every "add" flow uses: pair, keep the secret in the Keychain, save, then load devices.
nonisolated struct ConnectionSetup: Sendable {
    let connections: any ConnectionRepository
    let secrets: any SecretStore
    let hub: DeviceHub
    let pairing: any ConnectionPairing
    var now: @Sendable () -> Date = { .now }
    /// Whether a Tapo device at a host accepts an account; injectable so tests stay off the network.
    var tapoAccepts: @Sendable (TapoAccount, String) async -> Bool = { await TapoOnboarding.accepts($0, host: $1) }
    /// Signs in to a camera with its account before it's saved, so a typo shows up now rather than as "Sign-In Needed".
    var cameraAccepts: @Sendable (Connection, ConnectionSecret) async throws -> Void = { connection, secret in
        guard case .cameraAccount(let username, let password, let tpLinkPassword) = secret else { return }
        let provider = TapoCameraProvider(connection: connection, username: username, password: password, tpLinkPassword: tpLinkPassword)
        defer { provider.close() }
        _ = try await provider.fetchDevices()
    }

    @discardableResult
    func add(kind: ProviderKind, name: String, host: String, tapoEmail: String = "", tapoPassword: String = "", camera: CameraLogin? = nil) async throws -> Connection {
        let connection = try Connection.new(kind: kind, name: name, host: host, now: now())
        let secret: ConnectionSecret?
        if kind == .tapo {
            let account = try await tapoAccount(host: connection.host, email: tapoEmail, password: tapoPassword)
            secret = .tapoAccount(email: account.email, password: account.password)
        } else if kind == .tapoCamera {
            let username = camera?.username.trimmingCharacters(in: .whitespaces) ?? ""
            guard !username.isEmpty, let password = camera?.password, !password.isEmpty else { throw ConnectionError.missingCredentials }
            let tpLinkPassword = camera?.tpLinkPassword.isEmpty == false ? camera?.tpLinkPassword : nil
            let account = ConnectionSecret.cameraAccount(username: username, password: password, tpLinkPassword: tpLinkPassword)
            try await cameraAccepts(connection, account)
            secret = account
        } else {
            secret = try await pairing.pair(kind, host: connection.host)
        }
        try secrets.setSecret(secret, for: connection.id)
        try await connections.save(connection)
        await hub.refresh(connection)
        return connection
    }

    /// What the person types for a camera: the camera account from the Tapo app, and the TP-Link password for privacy mode.
    struct CameraLogin: Sendable {
        var username: String
        var password: String
        var tpLinkPassword: String = ""
    }

    /// HomeHub's own local account first, so devices it set up never ask for credentials; then the one typed in.
    private func tapoAccount(host: String, email: String, password: String) async throws -> TapoAccount {
        if let local = try? TapoAccount.local(in: secrets), await tapoAccepts(local, host) {
            return local
        }
        let email = email.trimmingCharacters(in: .whitespaces)
        guard !email.isEmpty, !password.isEmpty else { throw ConnectionError.missingCredentials }
        return TapoAccount(email: email, password: password)
    }

    /// Devices already in the home (by address, or by TV name), so a scan only offers what's new.
    func newDevices(in found: [DiscoveredDevice]) async -> [DiscoveredDevice] {
        let existing = ((try? await connections.all()) ?? []).map { DiscoveredDevice(kind: $0.kind, host: $0.host, name: $0.name) }
        let known = Set(existing.map(\.id) + existing.compactMap(\.sameTVKey))
        return found.uniqued().filter { device in
            !known.contains(device.id) && !(device.sameTVKey.map(known.contains) ?? false)
        }
    }
}
