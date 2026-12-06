import Foundation
import Security

/// VNC passwords live in the Keychain, not in `library.json`.
///
/// A remote desktop password is a credential for another computer, and the
/// library file is user-visible in the Files app. Keying each password by the
/// machine's UUID keeps it out of every dump, backup listing and bug report
/// that reads the Documents folder.
enum RemoteCredentialStore {
    private static let service = "com.compuxter.ivm.remote"

    static func setPassword(_ password: String, for id: UUID) {
        guard !password.isEmpty else {
            removePassword(for: id)
            return
        }
        guard let data = password.data(using: .utf8) else { return }
        removePassword(for: id)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func password(for id: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8) else {
            return nil
        }
        return password
    }

    static func removePassword(for id: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
