import Foundation
import Security

/// API keys live in the login Keychain, never in a file.
struct KeyVault: Sendable {
    var service = "com.x13.claude-manager.api-keys"

    private func query(_ id: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id]
    }

    func save(_ key: String, for id: String) throws {
        SecItemDelete(query(id) as CFDictionary)
        var item = query(id)
        item[kSecValueData] = Data(key.utf8)
        item[kSecAttrLabel] = "Claude Manager API anahtarı"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw AccountError(message: "Anahtar Zinciri'ne kaydedilemedi (\(status))") }
    }

    func key(for id: String) throws -> String {
        var item = query(id), found: CFTypeRef?
        item[kSecReturnData] = true
        let status = SecItemCopyMatching(item as CFDictionary, &found)
        guard status == errSecSuccess, let data = found as? Data else {
            throw AccountError(message: "API anahtarı okunamadı", needsLogin: status == errSecItemNotFound)
        }
        return String(decoding: data, as: UTF8.self)
    }

    func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}
