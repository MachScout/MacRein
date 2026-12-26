import Foundation
import Security

/// Passwords in the login Keychain, one item for each `user@host:port`.
public struct PasswordStore: Sendable {
    public static let service = "macrein"
    /// The name before MacRein. Items saved under it are taken over.
    static let oldService = "screen-sharing-mcp"
    /// For tests, which must not touch the Keychain.
    private let fixed: String?
    public init() { fixed = nil }
    init(fixed: String) { self.fixed = fixed }

    private static func label(_ account: String) -> String { "MacRein: \(account)" }

    private func query(_ account: String, service: String = Self.service) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: service,
         kSecAttrAccount: account]
    }

    /// Renames an item from before MacRein. Does nothing if there is none.
    private func takeOver(_ account: String) throws {
        let status = SecItemUpdate(
            query(account, service: Self.oldService) as CFDictionary,
            [kSecAttrService: Self.service, kSecAttrLabel: Self.label(account)] as CFDictionary)
        // A duplicate: a newer password is saved under the new name already.
        guard [errSecSuccess, errSecItemNotFound, errSecDuplicateItem].contains(status) else {
            throw Self.error("rename", status)
        }
    }

    public func password(for profile: Profile) throws -> String {
        if let fixed { return fixed }
        try takeOver(profile.keychainAccount)
        var query = query(profile.keychainAccount)
        query[kSecReturnData] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            throw ToolError(
                "No password is saved for \(profile.keychainAccount). A person can save it in a terminal: "
                    + "macrein password set \(profile.name)")
        }
        guard status == errSecSuccess, let data = item as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw Self.error("read", status)
        }
        return password
    }

    public func set(_ password: String, for profile: Profile) throws {
        // Longer ones would be cut off silently in the login record.
        guard !password.isEmpty, password.utf8.count <= 63 else {
            throw ToolError("The password has to be 1 to 63 bytes long.")
        }
        try takeOver(profile.keychainAccount)
        let query = query(profile.keychainAccount)
        let data = Data(password.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var new = query
            new[kSecValueData] = data
            new[kSecAttrLabel] = Self.label(profile.keychainAccount)
            status = SecItemAdd(new as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.error("save", status) }
    }

    public func delete(for profile: Profile) throws {
        for service in [Self.service, Self.oldService] {
            var query = query(profile.keychainAccount, service: service)
            var status = SecItemDelete(query as CFDictionary)
            // SecItemDelete refuses an item made by a program of another name, so
            // one from before MacRein is deleted like in Keychain Access.
            if status == errSecInvalidOwnerEdit {
                query[kSecReturnRef] = true
                var item: CFTypeRef?
                status = SecItemCopyMatching(query as CFDictionary, &item)
                if status == errSecSuccess { status = SecKeychainItemDelete(item as! SecKeychainItem) }
            }
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw Self.error("delete", status)
            }
        }
    }

    private static func error(_ action: String, _ status: OSStatus) -> ToolError {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return ToolError("The Keychain could not \(action) the password: \(text) (\(status)).")
    }
}
