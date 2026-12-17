import Foundation
import Security

enum WebhookSecrets {
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Verbemo.Webhook",
         kSecAttrAccount as String: id.uuidString]
    }

    static func read(_ id: UUID?) throws -> String {
        guard let id else { throw URLError(.userAuthenticationRequired) }
        var attributes = query(id)
        attributes[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty
        else { throw URLError(.userAuthenticationRequired) }
        return value
    }

    static func store(_ value: String) throws -> UUID {
        let id = UUID()
        var attributes = query(id)
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw URLError(.userAuthenticationRequired) }
        return id
    }

    static func remove(_ id: UUID?) {
        if let id { SecItemDelete(query(id) as CFDictionary) }
    }
}
