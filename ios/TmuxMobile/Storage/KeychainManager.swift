import Foundation
import Security

/// Simple wrapper around the iOS Keychain (Security framework).
///
/// Stores generic passwords under the service "com.tmuxmobile.password",
/// keyed by an account string (e.g. `"user@host:22"`).
final class KeychainManager: @unchecked Sendable {
    static let shared = KeychainManager()

    private let service = "com.tmuxmobile.password"

    private init() {}

    enum KeychainError: LocalizedError {
        case unexpectedStatus(OSStatus)
        case decodingFailure

        var errorDescription: String? {
            switch self {
            case .unexpectedStatus(let status):
                let msg = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
                return "Keychain error: \(msg)"
            case .decodingFailure:
                return "Keychain error: could not decode stored value"
            }
        }
    }

    /// Save a password for the given account. Overwrites if one exists.
    func savePassword(_ password: String, for account: String) throws {
        guard let data = password.data(using: .utf8) else {
            throw KeychainError.decodingFailure
        }
        // Try to update first; if no entry exists, add.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(newItem as CFDictionary, nil)
        }
        if status != errSecSuccess {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    /// Read the stored password for an account. Returns nil if none is stored.
    func readPassword(for account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        if status != errSecSuccess {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = result as? Data,
              let s = String(data: data, encoding: .utf8) else {
            throw KeychainError.decodingFailure
        }
        return s
    }

    /// Delete a stored password.
    func deletePassword(for account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
