import Foundation
import Security

/// Where passwords and API keys live. They are never written to the settings or the database.
public protocol SecretStoring: Sendable {
    func secret(for account: String) -> String?
    /// An empty or missing value removes the entry. Returns whether it worked.
    @discardableResult func setSecret(_ value: String?, for account: String) -> Bool
}

public struct Keychain: SecretStoring {
    private let service: String
    public init(service: String = Links.bundleID) { self.service = service }

    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    public func secret(for account: String) -> String? {
        var query = query(account)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    public func setSecret(_ value: String?, for account: String) -> Bool {
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(query(account) as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = [kSecValueData: Data(value.utf8)] as CFDictionary
        let status = SecItemUpdate(query(account) as CFDictionary, data)
        if status != errSecItemNotFound { return status == errSecSuccess }
        var item = query(account)
        item[kSecValueData] = Data(value.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecAttrLabel] = "Haulen"
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

/// For tests and screenshots.
public final class MemorySecrets: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init() {}
    public func secret(for account: String) -> String? { lock.withLock { values[account] } }
    @discardableResult public func setSecret(_ value: String?, for account: String) -> Bool {
        lock.withLock { values[account] = value.flatMap { $0.isEmpty ? nil : $0 } }
        return true
    }
}
