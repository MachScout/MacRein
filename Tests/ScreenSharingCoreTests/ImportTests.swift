import Foundation
import Testing
@testable import ScreenSharingCore

/// Everything is invented and in a temporary folder.
@MainActor @Suite struct ImportTests {
    private final class Old {
        var passwords = ["me@one.local:5900": "hidden-1", "me@two.local:5900": "hidden-2"]
        var asked = 0
        var store: Import.Passwords {
            .init(read: { [self] profile in
                asked += 1
                guard let password = passwords[profile.keychainAccount] else { throw ToolError("The person said no.") }
                return password
            }, delete: { [self] in passwords[$0.keychainAccount] = nil })
        }
    }

    private func with(_ body: (ConfigFolder, Old, Vault) async throws -> Void) async throws {
        let folder = ConfigFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent("macrein-import-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let profiles = ProfileStore(folder: folder)
        for name in ["one", "two", "three"] { try profiles.save(Profile(name: name, host: "\(name).local", user: "me", readOnly: name == "two")) }
        try folder.write(["one.local:5900": "SHA256:1", "three.local:5900": "SHA256:3"], to: folder.acceptedKeysFile)
        try await body(folder, Old(), Vault(own: MemoryItems(), shared: MemoryItems()))
    }

    @Test func takesProfilesKeysAndPasswordsAndLeavesThemThere() async throws {
        try await with { folder, old, vault in
            let work = try Import(folder: folder, passwords: old.store)
            #expect(work.profiles.count == 3 && old.asked == 0)
            let before = try [folder.profilesFile, folder.acceptedKeysFile].map { try Data(contentsOf: $0) }
            let report = try await work.run(into: vault)
            #expect(report.imported.count == 3 && report.withoutPassword.map(\.name) == ["three"])
            #expect(vault.connections.map(\.access) == [.never, .never, .never])
            let one = try #require(vault.connections.first { $0.profile.name == "one" })
            #expect(one.password == Secret("hidden-1") && one.acceptedKey == "SHA256:1" && !one.isKeyCompared)
            let two = try #require(vault.connections.first { $0.profile.name == "two" })
            #expect(two.profile.readOnly && two.acceptedKey == nil)
            #expect(try [folder.profilesFile, folder.acceptedKeysFile].map { try Data(contentsOf: $0) } == before)
            #expect(old.passwords.count == 2)
            // A second time finds all of them.
            let again = try await work.run(into: vault)
            #expect(again.known.count == 3 && again.imported.isEmpty && vault.connections.count == 3)
        }
    }

    @Test func deletesOnlyWhatIsInTheAppWithItsPassword() async throws {
        try await with { folder, old, vault in
            // Another profile with the same account and Mac still needs both.
            try ProfileStore(folder: folder).save(Profile(name: "one again", host: "one.local", user: "me"))
            let work = try Import(folder: folder, passwords: old.store)
            let report = try await work.run(into: vault)
            #expect(report.known.count == 1)
            try await work.deleteOld(report)
            let left = try ProfileStore(folder: folder).load()
            #expect(Set(left.map(\.name)) == Set(["three"] + report.known.map(\.name)))
            #expect(old.passwords == ["me@one.local:5900": "hidden-1"])
            let keys = KnownServers(folder: folder)
            #expect(try await keys.fingerprint(of: "one.local:5900") == "SHA256:1")
            #expect(try await keys.fingerprint(of: "three.local:5900") == "SHA256:3")
        }
    }

    @Test func aTakenNameGetsANumber() async throws {
        try await with { folder, old, vault in
            try vault.save(Connection(profile: Profile(name: "one", host: "other", user: "u"), password: Secret(""), access: .ask))
            _ = try await Import(folder: folder, passwords: old.store).run(into: vault)
            #expect(vault.connections.map(\.profile.name) == ["one", "one 2", "three", "two"])
        }
    }

    @Test func aDamagedListOfKeysStopsIt() async throws {
        try await with { folder, old, vault in
            try Data("x".utf8).write(to: folder.acceptedKeysFile)
            let work = try Import(folder: folder, passwords: old.store)
            await #expect(throws: ToolError.self) { try await work.run(into: vault) }
            #expect(vault.connections.isEmpty && old.asked == 0)
        }
    }
}
