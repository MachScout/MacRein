import Foundation

/// Takes the profiles, accepted keys and passwords of `macrein` 1.x into the app.
@MainActor
public struct Import {
    /// Where 1.x keeps its passwords. A test gives others.
    public struct Passwords {
        let read: (Profile) throws -> String
        let delete: (Profile) throws -> Void
        public init(read: @escaping (Profile) throws -> String, delete: @escaping (Profile) throws -> Void) {
            (self.read, self.delete) = (read, delete)
        }
        public static var keychain: Passwords {
            let store = PasswordStore()
            return Passwords(read: store.password, delete: store.delete)
        }
        /// For runs with `MACREIN_HOME`, which leave the Keychain alone.
        public static var none: Passwords { Passwords(read: { _ in throw ToolError("There are no passwords here.") }, delete: { _ in }) }
    }

    public struct Report: Equatable, Sendable {
        public internal(set) var imported: [Profile] = []
        /// In the list already, with this address and user.
        public internal(set) var known: [Profile] = []
        /// Imported, but the person has to type the password once.
        public internal(set) var withoutPassword: [Profile] = []
    }

    private let folder: ConfigFolder
    private let passwords: Passwords
    public let profiles: [Profile]

    /// Reads only the names, so nothing asks for a password yet.
    public init(folder: ConfigFolder, passwords: Passwords) throws {
        (self.folder, self.passwords) = (folder, passwords)
        profiles = try ProfileStore(folder: folder).load()
    }

    /// Nothing of 1.x is changed. Agents may use none of these Macs until the
    /// person says so.
    public func run(into vault: Vault) async throws -> Report {
        let keys = KnownServers(folder: folder)
        var report = Report()
        for var profile in profiles {
            if vault.connections.contains(where: { $0.profile.keychainAccount == profile.keychainAccount }) {
                report.known.append(profile)
                continue
            }
            // Before the first change, so that a damaged file stops it.
            let key = try await keys.fingerprint(of: profile.server)
            let password = try? passwords.read(profile)
            let old = profile
            profile.name = vault.freeName(profile.name)
            var connection = Connection(profile: profile, password: Secret(password ?? ""), access: .never)
            // 1.x doesn't know who compared it: an agent can accept one too.
            if let key { connection.acceptKey(key, isCompared: false) }
            try vault.save(connection)
            report.imported.append(old)
            if password == nil { report.withoutPassword.append(old) }
        }
        return report
    }

    /// Deletes in 1.x what `report` says is in the app with its password. The
    /// rest stays, so that no password is lost.
    public func deleteOld(_ report: Report) async throws {
        let done = report.imported.filter { !report.withoutPassword.contains($0) }
        let store = ProfileStore(folder: folder)
        for profile in done {
            try store.remove(named: profile.name)
            let left = try store.load()
            if !left.contains(where: { $0.keychainAccount == profile.keychainAccount }) { try passwords.delete(profile) }
            if !left.contains(where: { $0.server == profile.server }) {
                try await KnownServers(folder: folder).forget(profile.server)
            }
        }
    }
}
