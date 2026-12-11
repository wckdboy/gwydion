import Foundation
import GwydionCore
import Security

/// Keychain-backed `CredentialStore` (ADR-0002). Generic-password items under one service,
/// `AfterFirstUnlockThisDeviceOnly` (usable by background refresh, excluded from backups and
/// device migration), never synchronizable. Secret values are never logged.
public struct KeychainCredentialStore: CredentialStore {
    public let service: String

    public init(service: String = "app.gwydion.credentials") {
        self.service = service
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func save(_ secret: Data, for key: String) throws {
        let query = baseQuery(key)
        let attributes: [String: Any] = [
            kSecValueData as String: secret,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw GwydionError.storage("Keychain write failed (\(status)).") }
    }

    public func load(_ key: String) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw GwydionError.storage("Keychain read failed (\(status)).") }
        return result as? Data
    }

    public func delete(_ key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GwydionError.storage("Keychain delete failed (\(status)).")
        }
    }
}
