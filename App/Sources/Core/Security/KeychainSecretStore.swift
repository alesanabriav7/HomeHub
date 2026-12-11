import Foundation
import Security

nonisolated struct KeychainError: Error, Equatable {
    let status: OSStatus
}

/// Generic-password storage. Secrets never go in the database, UserDefaults, files, or logs.
nonisolated struct KeychainSecretStore: SecretStore {
    let service: String

    func secret(for connectionID: Connection.ID) throws -> ConnectionSecret? {
        var query = baseQuery(connectionID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(ConnectionSecret.self, from: data)
    }

    /// Passing nil deletes the item.
    func setSecret(_ secret: ConnectionSecret?, for connectionID: Connection.ID) throws {
        let query = baseQuery(connectionID)
        guard let secret else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(secret),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if !PORTABLE
        // The iOS-style keychain on Mac too (Mac Catalyst), so items behave the same everywhere.
        // It needs a team-signed app; the portable (ad-hoc signed) download uses the login keychain instead.
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }
}
