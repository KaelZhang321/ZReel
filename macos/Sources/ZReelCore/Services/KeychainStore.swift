import Foundation
import Security

/// Stores sensitive API keys & WebDAV passwords securely in macOS Keychain instead of plaintext UserDefaults.
/// Automatically migrates any legacy plaintext value from UserDefaults on first read.
public enum KeychainStore {
    public static let service = "com.kaelzhang.zreel.secrets"

    public static func get(_ account: String, legacyUserDefaultsKey: String? = nil) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) {
            return value
        }

        // One-time transparent migration from legacy UserDefaults if present
        if let legacyKey = legacyUserDefaultsKey,
           let legacyValue = UserDefaults.standard.string(forKey: legacyKey),
           !legacyValue.isEmpty {
            set(legacyValue, for: account)
            UserDefaults.standard.removeObject(forKey: legacyKey)
            return legacyValue
        }

        return ""
    }

    @discardableResult
    public static func set(_ value: String, for account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return delete(account)
        }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let updateAttrs: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            ZReelLogger.security.error("Keychain write failed for \(account, privacy: .public): status=\(addStatus)")
            return false
        }
        return true
    }

    @discardableResult
    public static func delete(_ account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
