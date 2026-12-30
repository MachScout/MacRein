import CryptoKit
import Foundation

/// The public keys that a person or an agent has accepted, one for each server.
public actor KnownServers {
    private let folder: ConfigFolder
    public init(folder: ConfigFolder) { self.folder = folder }

    /// Prints the fingerprint without `SHA256:` in a terminal of the Mac itself.
    /// The first wait is long because a Mac that has just started answers slowly
    /// and loses what comes before its greeting: the result is then wrong.
    public static let commandOnTheMac = #"""
        { printf 'RFB 003.889\n'; sleep 5; printf '!\0\0\0\n\1\0RSA1\0\0\0\0'; sleep 1; } | nc localhost 5900 | tail -c 295 | head -c 294 | openssl dgst -sha256 -binary | base64
        """#

    public static func fingerprint(ofKey der: Data) -> String {
        "SHA256:" + Data(SHA256.hash(data: der)).base64EncodedString()
    }

    /// Throws for every key but the accepted one, and never saves anything.
    public func check(key der: Data, for profile: Profile) throws {
        let offered = Self.fingerprint(ofKey: der)
        guard let known = try load()[profile.server] else {
            throw ToolError(
                "The key of \(profile.server) is not known, so no login was sent. Its fingerprint: \(offered). "
                    + "Another machine may be answering at this address, so compare it with the one that the Mac "
                    + "itself shows. Then accept it with the tool accept_key, or in a terminal: "
                    + "macrein trust accept \(profile.name)")
        }
        guard known == offered else { throw Self.changed(profile, known: known, offered: offered) }
    }

    /// Saves the key that is offered now if it has this fingerprint, so that
    /// nobody accepts a key without having seen which one.
    public func accept(key der: Data, for profile: Profile, expecting fingerprint: String) throws -> Bool {
        let offered = Self.fingerprint(ofKey: der)
        return try accept(key: der, for: profile) { _ in
            guard offered == fingerprint else {
                throw ToolError(
                    "\(profile.server) offers another key than this one, so nothing was saved. "
                        + "Given: \(fingerprint). Offered now: \(offered).")
            }
            return true
        }
    }

    /// Saves a key after `confirm` has seen its fingerprint.
    /// The key is passed in, so what is saved is what was shown. Returns
    /// whether it is new, and throws if another key is known.
    public func accept(
        key der: Data, for profile: Profile, confirm: @Sendable (_ fingerprint: String) throws -> Bool
    ) throws -> Bool {
        let offered = Self.fingerprint(ofKey: der)
        if let known = try load()[profile.server] {
            guard known == offered else { throw Self.changed(profile, known: known, offered: offered) }
            return false
        }
        guard try confirm(offered) else { throw ToolError("The key was not accepted. Nothing was saved.") }
        // Read again: the person may have taken a while.
        var known = try load()
        if let other = known[profile.server], other != offered {
            throw Self.changed(profile, known: other, offered: offered)
        }
        known[profile.server] = offered
        try folder.write(known, to: folder.acceptedKeysFile)
        return true
    }

    private static func changed(_ profile: Profile, known: String, offered: String) -> ToolError {
        ToolError(
            "The key of \(profile.server) is not the accepted one, so no login was sent. "
                + "Accepted: \(known). Now: \(offered). Another machine may be answering at this address, "
                + "so an agent must not change this: stop here and tell the user. Only if the Mac was really "
                + "reinstalled or replaced, a person runs in a terminal: macrein trust forget "
                + "\(profile.name), and then: macrein trust accept \(profile.name)")
    }

    public func fingerprint(of server: String) throws -> String? { try load()[server] }

    public func forget(_ server: String) throws {
        var known = try load()
        known[server] = nil
        try folder.write(known, to: folder.acceptedKeysFile)
    }

    private func load() throws -> [String: String] {
        let file = folder.acceptedKeysFile
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        do {
            return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
        } catch {
            // Never start over with an empty list: that would trust any key.
            throw ToolError("Can't read \(file.path), so no server is trusted: \(error)")
        }
    }
}
