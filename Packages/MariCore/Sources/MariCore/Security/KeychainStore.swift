import Foundation
import Security

/// Keychain-backed secret storage. Never logs values.
public struct KeychainStore: Sendable {
    public let service: String

    public init(service: String = "com.mari.native") {
        self.service = service
    }

    public func set(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.osStatus(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError.osStatus(status)
        }
    }

    public func get(account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.osStatus(status) }
        guard let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    public enum KeychainError: Error, Sendable {
        case osStatus(OSStatus)
    }
}

/// Redacts known secret shapes from logs and event text.
public enum Redactor: Sendable {
    private static let patterns: [String] = [
        #"sk-[A-Za-z0-9_\-]{8,}"#,
        #"Bearer\s+[A-Za-z0-9_\-\.]{8,}"#,
        #"(?i)(api[_-]?key|token|password|secret)["'\s:=]+[A-Za-z0-9_\-\.]{8,}"#,
    ]

    public static func redact(_ text: String, additionalSecrets: [String] = []) -> String {
        var result = text
        for secret in additionalSecrets where secret.count >= 6 {
            result = result.replacingOccurrences(of: secret, with: "«redacted»")
        }
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "«redacted»")
        }
        return result
    }
}