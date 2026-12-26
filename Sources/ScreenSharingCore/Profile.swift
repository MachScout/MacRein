import Foundation

/// A Mac to connect to. The password is never part of it.
public struct Profile: Codable, Equatable, Sendable {
    public var name: String
    public var host: String
    public var port: UInt16
    public var user: String
    public var readOnly: Bool

    public init(name: String, host: String, port: UInt16 = 5900, user: String, readOnly: Bool = false) {
        self.name = name
        self.host = host
        self.port = port
        self.user = user
        self.readOnly = readOnly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? 5900
        user = try c.decode(String.self, forKey: .user)
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
    }

    /// The Mac as known servers are listed.
    public var server: String { "\(host.lowercased()):\(port)" }

    /// The Keychain account. It holds the address, so that a profile whose
    /// host was edited does not send the old password to another machine.
    public var keychainAccount: String { "\(user)@\(server)" }

    public func validate() throws {
        guard !name.isEmpty else { throw ToolError("A profile needs a name.") }
        guard !host.isEmpty, !host.contains(where: \.isWhitespace) else {
            throw ToolError("Profile \"\(name)\" needs a host.")
        }
        guard port > 0 else { throw ToolError("Profile \"\(name)\" needs a port from 1 to 65535.") }
        // The login record of security type 33 holds 63 bytes of the name.
        guard !user.isEmpty, user.utf8.count <= 63 else {
            throw ToolError("Profile \"\(name)\" needs a user of 1 to 63 bytes.")
        }
    }
}

/// The folder with `profiles.json` and `accepted-keys.json`.
public struct ConfigFolder: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let path = environment["MACREIN_HOME"], !path.isEmpty {
            url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            url = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/macrein", isDirectory: true)
        }
    }

    /// Moves the folder from before MacRein here, with its profiles and accepted
    /// keys, unless there is a folder here already.
    public func takeOver(
        _ old: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/screen-sharing-mcp", isDirectory: true)
    ) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: url.path) else { return }
        do {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: old, to: url)
        } catch {
            // Another process may have moved it just now.
            if files.fileExists(atPath: url.path) { return }
            throw ToolError("Can't move \(old.path) to \(url.path): \(error.localizedDescription)")
        }
    }

    public var profilesFile: URL { url.appendingPathComponent("profiles.json") }
    /// Not `known-servers.json`: an early build saved the first key it met there,
    /// without asking anybody.
    public var acceptedKeysFile: URL { url.appendingPathComponent("accepted-keys.json") }

    /// Writes JSON that only the owner can read.
    func write(_ value: some Encodable, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// Reads and writes `profiles.json`.
public struct ProfileStore: Sendable {
    struct File: Codable { var profiles: [Profile] }

    public let folder: ConfigFolder
    public init(folder: ConfigFolder) { self.folder = folder }

    public func load() throws -> [Profile] {
        guard FileManager.default.fileExists(atPath: folder.profilesFile.path) else { return [] }
        let profiles: [Profile]
        do {
            profiles = try JSONDecoder().decode(File.self, from: Data(contentsOf: folder.profilesFile)).profiles
        } catch {
            throw ToolError("Can't read \(folder.profilesFile.path): \(error)")
        }
        try profiles.forEach { try $0.validate() }
        guard Set(profiles.map(\.name)).count == profiles.count else {
            throw ToolError("Two profiles in \(folder.profilesFile.path) have the same name.")
        }
        return profiles
    }

    public func profile(named name: String) throws -> Profile {
        let profiles = try load()
        if let profile = profiles.first(where: { $0.name == name }) { return profile }
        let known = profiles.map(\.name).joined(separator: ", ")
        throw ToolError(
            "There is no profile \"\(name)\". " + (known.isEmpty
                ? "Add one with: macrein profile add" : "Known profiles: \(known)."))
    }

    public func save(_ profile: Profile) throws {
        try profile.validate()
        var profiles = try load()
        profiles.removeAll { $0.name == profile.name }
        profiles.append(profile)
        try folder.write(File(profiles: profiles.sorted { $0.name < $1.name }), to: folder.profilesFile)
    }

    public func remove(named name: String) throws {
        _ = try profile(named: name)
        try folder.write(File(profiles: load().filter { $0.name != name }), to: folder.profilesFile)
    }
}
