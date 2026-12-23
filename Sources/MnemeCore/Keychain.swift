import Foundation
import Security

/// API keys live in the macOS Keychain, never in the databases or in files.
public enum Keychain {
    private static let account = "mneme"
    public static let tgdbService = "com.narqulie.mneme.tgdb"
    public static let steamGridService = "com.narqulie.mneme.steamgriddb"

    /// `MNEME_TGDB_KEY` wins, so dev builds (whose ad-hoc signature changes on every build and
    /// re-triggers the Keychain prompt) can run without it.
    public static func tgdbKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["MNEME_TGDB_KEY"], !env.isEmpty { return env }
        return read(service: tgdbService)
    }

    public static func steamGridKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["MNEME_SGDB_KEY"], !env.isEmpty { return env }
        return read(service: steamGridService)
    }

    /// Stores a key for a service (`tgdbService`, `steamGridService`); an empty key removes it.
    public static func setKey(_ key: String, service: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        var status: OSStatus
        if trimmed.isEmpty {
            status = SecItemDelete(match as CFDictionary)
            if status == errSecItemNotFound { status = errSecSuccess }
        } else {
            // Update first, so a failed write leaves the old key in place.
            let value = [kSecValueData as String: Data(trimmed.utf8)]
            status = SecItemUpdate(match as CFDictionary, value as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(match.merging(value) { $1 } as CFDictionary, nil)
            }
        }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    private static func read(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

public enum KeychainError: Error, LocalizedError {
    case status(OSStatus)
    public var errorDescription: String? {
        if case .status(let code) = self { return "Keychain error \(code)" }
        return nil
    }
}
