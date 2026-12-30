import Foundation
import Security

/// The login Keychain, for a build of the app without a provisioning profile.
/// Other programs can ask macOS for these items, so it has a name of its own.
public struct LoginKeychainItems: ItemStore {
    private let service: String
    public init(service: String) { self.service = service }

    private func query(_ name: String? = nil) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        if let name { query[kSecAttrAccount] = name }
        return query
    }

    /// This Keychain does not give the content of several items at once.
    public func load() throws -> [String: Data] {
        var all = query()
        all[kSecMatchLimit] = kSecMatchLimitAll
        all[kSecReturnAttributes] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(all as CFDictionary, &found)
        if status == errSecItemNotFound { return [:] }
        try KeychainItems.check(status, "read")
        let names = (found as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrAccount] as? String }
        return try names.reduce(into: [:]) { items, name in
            var one = query(name)
            one[kSecReturnData] = true
            var data: CFTypeRef?
            try KeychainItems.check(SecItemCopyMatching(one as CFDictionary, &data), "read")
            items[name] = data as? Data
        }
    }

    public func save(_ data: Data, as name: String) throws {
        var status = SecItemUpdate(query(name) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var new = query(name)
            new[kSecValueData] = data
            status = SecItemAdd(new as CFDictionary, nil)
        }
        try KeychainItems.check(status, "save")
    }

    public func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        if status != errSecItemNotFound { try KeychainItems.check(status, "delete") }
    }
}
