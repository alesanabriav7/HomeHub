import Foundation
import Security

nonisolated struct KeychainError: Error, Equatable {
    let status: OSStatus
}

/// Generic-password storage. Secrets never go in the database, UserDefaults, files, or logs.
///
/// With a `syncGroup`, items live in an access group the iPhone, iPad and Mac apps share and sync through
/// iCloud Keychain, end-to-end encrypted, so a device set up on one works on the others.
nonisolated struct KeychainSecretStore: SecretStore {
    let service: String
    var syncGroup: String?
    /// Accounts that never leave this device, such as the Mac's local API token.
    var localOnly: Set<String> = []

    func secret(for connectionID: Connection.ID) throws -> ConnectionSecret? {
        var query = itemQuery(connectionID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound, syncs(connectionID) {
            // Saved before sync and not moved yet: still usable from where it was.
            var legacy = baseQuery(connectionID)
            legacy[kSecReturnData as String] = true
            legacy[kSecMatchLimit as String] = kSecMatchLimitOne
            status = SecItemCopyMatching(legacy as CFDictionary, &result)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(ConnectionSecret.self, from: data)
    }

    /// Passing nil deletes the item.
    func setSecret(_ secret: ConnectionSecret?, for connectionID: Connection.ID) throws {
        let query = itemQuery(connectionID)
        guard let secret else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            if syncs(connectionID) { deleteLocalCopy(connectionID) }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(secret),
            kSecAttrAccessible as String: syncs(connectionID) ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        // A copy from before sync would otherwise come back as the fallback in `secret(for:)`.
        if syncs(connectionID) { deleteLocalCopy(connectionID) }
    }

    /// Moves items saved before iCloud Keychain sync into the shared, synced group. Safe to run every launch.
    func moveItemsToSync() {
        guard syncGroup != nil else { return }
        var query = baseQuery()
        query[kSecAttrSynchronizable as String] = false
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return }
        var moved = 0
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String, syncs(account),
                  let data = item[kSecValueData as String] as? Data else { continue }
            var synced = itemQuery(account)
            synced[kSecValueData as String] = data
            synced[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let added = SecItemAdd(synced as CFDictionary, nil)
            guard added == errSecSuccess || added == errSecDuplicateItem else {
                Log.sync.error("Couldn't move a Keychain item to iCloud Keychain: \(added, privacy: .public)")
                continue
            }
            // Delete this device's copy only once the synced one reads back the same: a key is never lost
            // to a failed write, and a different key already in iCloud Keychain doesn't erase this one.
            guard syncedData(account) == data else {
                Log.sync.error("iCloud Keychain holds a different key for a connection; keeping this device's copy as a fallback")
                continue
            }
            deleteLocalCopy(account, group: item[kSecAttrAccessGroup as String])
            moved += 1
        }
        if moved > 0 { Log.sync.info("Moved \(moved) Keychain items to iCloud Keychain") }
    }

    /// The group, if this build may use it; a build signed without it keeps secrets on the device.
    static func usableGroup(_ group: String?, service: String) -> String? {
        guard let group, !group.isEmpty, !group.hasPrefix("$(") else { return nil }
        var probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "homehub.keychain-probe",
            kSecAttrAccessGroup as String: group,
            kSecUseDataProtectionKeychain as String: true,
        ]
        let deleted = SecItemDelete(probe as CFDictionary)
        guard deleted != errSecMissingEntitlement else { return nil }
        probe[kSecValueData as String] = Data()
        // Like the secrets themselves: HomeHub can open while the Mac's screen is locked.
        probe[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let added = SecItemAdd(probe as CFDictionary, nil)
        probe.removeValue(forKey: kSecValueData as String)
        SecItemDelete(probe as CFDictionary)
        return added == errSecSuccess || added == errSecDuplicateItem ? group : nil
    }

    private func syncedData(_ account: String) -> Data? {
        var query = itemQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private func deleteLocalCopy(_ account: String, group: Any? = nil) {
        var query = baseQuery(account)
        query[kSecAttrSynchronizable as String] = false
        if let group { query[kSecAttrAccessGroup as String] = group }
        SecItemDelete(query as CFDictionary)
    }

    private func syncs(_ account: String) -> Bool { syncGroup != nil && !localOnly.contains(account) }

    private func itemQuery(_ account: String) -> [String: Any] {
        var query = baseQuery(account)
        if syncs(account), let syncGroup {
            query[kSecAttrAccessGroup as String] = syncGroup
            query[kSecAttrSynchronizable as String] = true
        }
        return query
    }

    private func baseQuery(_ account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        #if !PORTABLE
        // The iOS-style keychain on Mac too (Mac Catalyst), so items behave the same everywhere.
        // It needs a team-signed app; the portable (ad-hoc signed) download uses the login keychain instead.
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }
}
