import Foundation
import Observation
import Security

/// Whether agents may connect to a Mac.
public enum AgentAccess: String, Codable, Sendable { case always, ask, never }

/// A password or another value that must not get into a log or an answer.
public struct Secret: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let value: String
    public init(_ value: String) { self.value = value }
    public init(from decoder: Decoder) throws { value = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
    public var description: String { "(secret)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// A Mac in the list of the app, with its login and its rules.
public struct Connection: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var profile: Profile
    public var password: Secret
    public var access: AgentAccess
    public var session = SessionChoice.console
    /// Fingerprint of the one key that this Mac may show.
    public private(set) var acceptedKey: String?
    public private(set) var keyAcceptedAt: Date?
    /// A person has compared it with what the Mac itself shows.
    public private(set) var isKeyCompared = false
    public var lastUsed: Date?
    public let isAddedByAgent: Bool
    /// The name that the agent gave itself, and when it was.
    public private(set) var addedBy: String?
    public private(set) var addedAt: Date?
    /// The person has decided to keep what an agent added.
    public var keptAt: Date?
    /// The person has opened the review of what an agent added.
    public var isReviewed = false
    /// The person let it keep its access although its key is that of a Mac with
    /// a stricter rule.
    public var isConfirmed = false
    /// Stop holds until the person allows agents again, also after a restart.
    public var isStopped = false

    public init(profile: Profile, password: Secret, access: AgentAccess, acceptedKey: String? = nil, addedBy agent: String? = nil, at date: Date = Date()) {
        id = UUID()
        self.profile = profile
        self.password = password
        self.access = access
        self.acceptedKey = acceptedKey
        (isAddedByAgent, addedBy, addedAt) = (agent != nil, agent, agent == nil ? nil : date)
    }

    /// An agent added it, and the person has not decided about it yet.
    public var needsReview: Bool { isAddedByAgent && keptAt == nil }

    public mutating func acceptKey(_ fingerprint: String, isCompared: Bool, at date: Date = Date()) {
        // What the person confirmed was about the old one.
        if fingerprint != acceptedKey { isConfirmed = false }
        (acceptedKey, keyAcceptedAt, isKeyCompared) = (fingerprint, date, isCompared)
    }

    public mutating func forgetKey() { (acceptedKey, keyAcceptedAt, isKeyCompared, isConfirmed) = (nil, nil, false, false) }
}

/// What an agent may have typed inside of a Mac without seeing it. It can be
/// shared with other applications of the team, so nothing here allows anything.
public struct Credential: Codable, Equatable, Identifiable, Sendable {
    static let currentFormat = 1
    let format: Int
    public let id: UUID
    public var name: String
    public var note: String
    public var userName: String
    public var value: Secret

    public init(name: String, note: String = "", userName: String = "", value: Secret) {
        (format, id) = (Self.currentFormat, UUID())
        (self.name, self.note, self.userName, self.value) = (name, note, userName, value)
    }

    /// With keys, and without one that does something, such as Return or Tab.
    public static func canBeTyped(_ text: String) -> Bool {
        !text.unicodeScalars.contains { $0.properties.generalCategory == .control } && (try? Keysym.forText(text)) != nil
    }
}

/// What MacRein allows with a credential. Never shared. A credential without
/// rules, such as one from another application, is off.
public struct CredentialRules: Codable, Equatable, Sendable {
    public var connections: Set<UUID>
    public var asksEachTime: Bool
    public var isOn: Bool
    public var lastUsed: Date?
    public init(connections: Set<UUID> = [], asksEachTime: Bool = true, isOn: Bool = false) {
        (self.connections, self.asksEachTime, self.isOn) = (connections, asksEachTime, isOn)
    }
}

public struct AgentSettings: Codable, Equatable, Sendable {
    public var areAgentsOn = false
    public var mayAddMacs = true
    public var secondsToAnswer = 60
    /// What a Mac gets that the person adds.
    public var accessOfNewMacs = AgentAccess.never
    public init() {}
}

/// Where the items are. Each has a name and is saved on its own.
public protocol ItemStore: Sendable {
    func load() throws -> [String: Data]
    func save(_ data: Data, as name: String) throws
    func remove(_ name: String) throws
}

/// Forgets everything at the end of the program: for tests and with `MACREIN_HOME`.
public final class MemoryItems: ItemStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    public init() {}
    public func load() -> [String: Data] { lock.withLock { items } }
    public func save(_ data: Data, as name: String) { lock.withLock { items[name] = data } }
    public func remove(_ name: String) { lock.withLock { items[name] = nil } }
}

/// The data protection keychain, where only programs with the access group get.
///
/// It needs a bundle with the entitlement and its provisioning profile. Without
/// them each call fails with -34018. `LoginKeychainItems` is for such a build.
public struct KeychainItems: ItemStore {
    private static let service = "MacRein.app"
    private let accessGroup: String
    private init(_ accessGroup: String) { self.accessGroup = accessGroup }
    public static let own = KeychainItems("8853N4U88R.com.machscout.macrein.app")
    /// Other applications of the team can read and change all of it.
    public static let shared = KeychainItems("8853N4U88R.com.machscout.shared")

    private func query(_ name: String? = nil) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecUseDataProtectionKeychain: true,
            kSecAttrAccessGroup: accessGroup, kSecAttrService: Self.service,
        ]
        if let name { query[kSecAttrAccount] = name }
        return query
    }

    public func load() throws -> [String: Data] {
        var query = query()
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        query[kSecReturnData] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return [:] }
        try Self.check(status, "read")
        guard let items = found as? [[CFString: Any]] else { throw ToolError("The Keychain gave no list of items.") }
        return try items.reduce(into: [:]) { all, item in
            guard let name = item[kSecAttrAccount] as? String, let data = item[kSecValueData] as? Data else {
                throw ToolError("An item in the Keychain has no name or no content.")
            }
            all[name] = data
        }
    }

    public func save(_ data: Data, as name: String) throws {
        // On this Mac only, and also while its screen is locked.
        let content: [CFString: Any] = [
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query(name) as CFDictionary, content as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(name).merging(content) { $1 } as CFDictionary, nil)
        }
        try Self.check(status, "save")
    }

    public func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        if status != errSecItemNotFound { try Self.check(status, "delete") }
    }

    static func check(_ status: OSStatus, _ action: String) throws {
        guard status != errSecSuccess else { return }
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? ""
        throw ToolError("The Keychain did not \(action) an item: \(reason) (\(status))")
    }
}

/// Connections, credentials and the settings that decide about agents.
@MainActor @Observable
public final class Vault {
    public private(set) var connections: [Connection] = []
    public private(set) var credentials: [Credential] = []
    private var credentialRules: [UUID: CredentialRules] = [:]
    private var sharedCredentials: Set<UUID> = []
    public private(set) var settings = AgentSettings()
    @ObservationIgnored private let own: any ItemStore
    @ObservationIgnored private let shared: any ItemStore

    /// Throws for an own item that it can't read: a rule must not go missing.
    /// What others have shared in a way that is not known is left out.
    public init(own: any ItemStore, shared: any ItemStore) throws {
        (self.own, self.shared) = (own, shared)
        func read<T: Decodable>(_ data: Data) throws -> T { try JSONDecoder().decode(T.self, from: data) }
        for (name, data) in try own.load() {
            let parts = name.split(separator: ".").map(String.init)
            do {
                switch parts[0] {
                case "connection": connections.append(try read(data))
                case "credential": credentials.append(try read(data))
                case "rules":
                    guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { throw ToolError("no id") }
                    credentialRules[id] = try read(data)
                case "settings": settings = try read(data)
                default: throw ToolError("not known")
                }
            } catch {
                // Without the error, which can quote the content.
                throw ToolError("The saved item \(name) can't be read. A newer version may have written it.")
            }
        }
        try reloadShared()
        sort()
    }

    /// Another application can change what is shared at any time. Its rules stay
    /// here, so what is new is off.
    public func reloadShared() throws {
        let items = try shared.load()
        var all = credentials.filter { !sharedCredentials.contains($0.id) }
        let own = Set(all.map(\.id))
        for (name, data) in items {
            guard let credential = try? JSONDecoder().decode(Credential.self, from: data), credential.format == Credential.currentFormat,
                  name == Self.name(credential), !own.contains(credential.id) else { continue }
            all.append(credential)
        }
        let found = Set(all.map(\.id)).subtracting(own)
        all.sort { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
        guard found != sharedCredentials || all != credentials.sorted(by: { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }) else { return }
        (credentials, sharedCredentials) = (all, found)
        sort()
    }

    private static func name(_ credential: Credential) -> String { "credential.\(credential.id)" }

    private func sort() {
        connections.sort { $0.profile.name.localizedStandardCompare($1.profile.name) == .orderedAscending }
        credentials.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func save(_ connection: Connection) throws {
        try connection.profile.validate()
        try own.save(JSONEncoder().encode(connection), as: "connection.\(connection.id)")
        connections.removeAll { $0.id == connection.id }
        connections.append(connection)
        sort()
    }

    /// The name, or with a number behind it if there is such a Mac already.
    public func freeName(_ name: String) -> String {
        let taken = Set(connections.map(\.profile.name))
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains($0) }!
    }

    public func save(_ settings: AgentSettings) throws {
        try own.save(JSONEncoder().encode(settings), as: "settings")
        self.settings = settings
    }

    public func removeConnection(_ id: UUID) throws {
        try own.remove("connection.\(id)")
        connections.removeAll { $0.id == id }
        for (credential, var rules) in credentialRules where rules.connections.remove(id) != nil {
            try save(rules, for: credential)
        }
    }

    public func isShared(_ credential: UUID) -> Bool { sharedCredentials.contains(credential) }
    public func rules(for credential: UUID) -> CredentialRules { credentialRules[credential] ?? CredentialRules() }

    public func save(_ credential: Credential, isShared: Bool) throws {
        let name = Self.name(credential)
        try (isShared ? shared : own).save(JSONEncoder().encode(credential), as: name)
        // Only now, so that it is never in neither of the two.
        try (isShared ? own : shared).remove(name)
        if isShared { sharedCredentials.insert(credential.id) } else { sharedCredentials.remove(credential.id) }
        credentials.removeAll { $0.id == credential.id }
        credentials.append(credential)
        sort()
    }

    public func save(_ rules: CredentialRules, for credential: UUID) throws {
        try own.save(JSONEncoder().encode(rules), as: "rules.\(credential)")
        credentialRules[credential] = rules
    }

    public func removeCredential(_ credential: Credential) throws {
        let (id, name) = (credential.id, Self.name(credential))
        try (isShared(id) ? shared : own).remove(name)
        try own.remove("rules.\(id)")
        credentials.removeAll { $0.id == id }
        credentialRules[id] = nil
        sharedCredentials.remove(id)
    }
}
