import Foundation
import Security
import TempoCore

/// Keeps the saved sign-ins in the Keychain, so provider passwords are not sitting in a
/// plain settings file or in an unencrypted backup. If the Keychain refuses a write, the
/// value goes to `fallback` instead: being signed out on every launch would be worse.
final class KeychainStore: KeyValueStore {
    private let service: String
    private let fallback: KeyValueStore

    init(service: String, fallback: KeyValueStore) {
        self.service = service
        self.fallback = fallback
    }

    private func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    func string(_ key: String) -> String? {
        var find = query(key)
        find[kSecReturnData as String] = true
        find[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        if SecItemCopyMatching(find as CFDictionary, &found) == errSecSuccess, let data = found as? Data {
            return String(data: data, encoding: .utf8)
        }
        return fallback.string(key)
    }

    func setString(_ value: String?, _ key: String) {
        SecItemDelete(query(key) as CFDictionary)
        guard let value else {
            fallback.setString(nil, key)
            return
        }
        var add = query(key)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(add as CFDictionary, nil) == errSecSuccess {
            fallback.setString(nil, key)
        } else {
            fallback.setString(value, key)
        }
    }
}
