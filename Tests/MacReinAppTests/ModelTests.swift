import Foundation
import ScreenSharingCore
import Testing
@testable import MacReinApp

@MainActor
func model(_ connections: [Connection] = [], old: Import? = nil) throws -> AppModel {
    let vault = try Vault(own: MemoryItems(), shared: MemoryItems())
    for connection in connections { try vault.save(connection) }
    return AppModel(vault: vault, preferences: Preferences(nil), oldProfiles: old)
}

func mac(_ name: String, host: String? = nil, user: String = "tester", password: String = "hidden", key: String? = "SHA256:abc") -> Connection {
    var connection = Connection(profile: Profile(name: name, host: host ?? "\(name).local", user: user), password: Secret(password), access: .never)
    if let key { connection.acceptKey(key, isCompared: true) }
    return connection
}

@MainActor @Suite struct DraftTests {
    private func draft(_ change: @Sendable (inout Draft) -> Void = { _ in }) -> Draft {
        var draft = Draft(access: .never, session: .console)
        (draft.host, draft.user, draft.password) = ("new.local", "me", "hidden")
        change(&draft)
        return draft
    }

    @Test func aNewMac() throws {
        let app = try model()
        let id = try #require(app.save(draft()).id)
        let connection = try #require(app.connection(id))
        #expect(connection.profile == Profile(name: "new.local", host: "new.local", user: "me"))
        #expect(connection.acceptedKey == nil && connection.access == .never && !connection.isAddedByAgent)
        // Without a key the comparison comes first, and no window.
        var opened = 0
        app.openViewer = { _ in opened += 1 }
        app.connect(id)
        #expect(app.sheet == .compareKey(id) && opened == 0)
    }

    @Test(arguments: [
        ("address", { @Sendable in $0.host = " " }), ("spaces", { @Sendable in $0.host = "a b" }), ("port", { @Sendable in $0.port = "0" }), ("port", { @Sendable in $0.port = "70000" }),
        ("user", { @Sendable in $0.user = "" }), ("password", { @Sendable in $0.password = "" }), ("63", { @Sendable in $0.password = String(repeating: "x", count: 64) }),
        ("already", { @Sendable in $0.name = "there" }), ("address and user", { @Sendable in $0.host = "THERE.local"; $0.user = "tester" }),
    ] as [(String, @Sendable (inout Draft) -> Void)])
    func whatIsMissingIsSaid(_ word: String, _ change: @escaping @Sendable (inout Draft) -> Void) throws {
        let app = try model([mac("there")])
        let problem = app.save(draft(change)).problem
        #expect(problem?.contains(word) == true, "\(problem ?? "none")")
        #expect(problem?.contains("hidden") != true)
        #expect(app.vault.connections.count == 1)
    }

    @Test func editingChangesNoSharing() async throws {
        let own = MemoryItems(), shared = MemoryItems()
        let app = AppModel(vault: try Vault(own: own, shared: shared), preferences: Preferences(nil))
        let old = Credential(name: "shared before", value: Secret("x"))
        try app.vault.save(old, isShared: true)
        var draft = CredentialDraft()
        (draft.name, draft.value) = ("new", "y")
        #expect(await app.save(draft, over: nil) == nil)
        #expect(shared.load().count == 1)
        draft = CredentialDraft(old, rules: app.vault.rules(for: old.id))
        draft.note = "changed"
        #expect(await app.save(draft, over: old) == nil)
        let again = try Vault(own: own, shared: shared)
        #expect(again.credentials.count == 2 && again.credentials.filter { again.isShared($0.id) }.map(\.note) == ["changed"])
    }

    @Test func anotherAddressNeedsItsPasswordAndKey() throws {
        let old = mac("a")
        let app = try model([old])
        var draft = Draft(old)
        #expect(draft.password.isEmpty && draft.keepsPassword(of: old))
        draft.name = "b"
        #expect(app.save(draft).problem == nil)
        #expect(app.connection(old.id)?.password == old.password && app.connection(old.id)?.acceptedKey == old.acceptedKey)
        draft.host = "elsewhere.local"
        #expect(app.save(draft).problem == "Enter the password.")
        draft.password = "another"
        #expect(app.save(draft).problem == nil)
        #expect(app.connection(old.id)?.acceptedKey == nil)
    }

    @Test func anotherUserKeepsTheKey() throws {
        let old = mac("a")
        let app = try model([old])
        var draft = Draft(old)
        (draft.user, draft.password) = ("root", "x")
        #expect(app.save(draft).problem == nil)
        #expect(app.connection(old.id)?.acceptedKey == old.acceptedKey)
    }
}

@MainActor @Suite struct AppModelTests {
    @Test func aChangedKeyIsReviewedBeforeAnything() throws {
        let old = mac("a")
        let app = try model([old])
        app.keyChanged(old.id, offered: "SHA256:other")
        app.connect(old.id)
        #expect(app.sheet == .keyChanged(old.id))
        app.forgetKey(old.id)
        app.connect(old.id)
        #expect(app.sheet == .compareKey(old.id))
        app.accept("SHA256:other", for: old.id)
        #expect(app.connection(old.id)?.isKeyCompared == true)
        #expect(app.changedKeys.isEmpty)
    }

    @Test func withoutAPasswordNothingIsSent() async throws {
        let old = mac("a", password: "")
        let app = try model([old])
        app.connect(old.id)
        #expect(app.viewings[old.id]?.phase == .needsPassword)
        #expect(app.setPassword("", of: old.id) != nil)
        #expect(app.setPassword("p", of: old.id) == nil)
        await app.closeAll()
        #expect(!app.isInUse(old.id))
    }

    /// Nothing listens there.
    @Test func aClosedPortIsNoAnswer() async throws {
        var old = mac("a", host: "127.0.0.1")
        old.profile.port = 1
        let app = try model([old])
        app.connect(old.id)
        let viewing = app.viewing(old.id)
        for _ in 0..<1500 { if case .connecting = viewing.phase { try await Task.sleep(for: .milliseconds(20)) } }
        guard case .failed(.noAnswer) = viewing.phase else {
            Issue.record("\(viewing.phase)")
            return
        }
        #expect(app.connection(old.id)?.lastUsed == nil)
    }

    @Test func settingsStay() throws {
        let name = "macrein-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = Preferences(defaults)
        #expect(first.newMacsConnectTo == .console && first.startsWithControl && first.saveFolderName == "Downloads")
        (first.newMacsConnectTo, first.pictureSize, first.startsWithControl) = (.own, .actual, false)
        let second = Preferences(defaults)
        #expect(second.newMacsConnectTo == .own && second.pictureSize == .actual && !second.startsWithControl)
    }

    @Test func copiesSayWhereTheyGo() {
        let get = FileCopy(.get(["/a/one.txt", "/a/two.txt"]), from: "mac", to: "Downloads")
        #expect(get.title == "one.txt and 1 more" && get.place == "From mac to Downloads" && get.amount == "Preparing")
        get.gotNumber = true
        #expect(get.place.contains("number"))
        let send = FileCopy(.send([URL(fileURLWithPath: "/b/three")]), from: "", to: "mac")
        send.folder = "/private/tmp/x"
        #expect(send.title == "three" && send.place == "To /private/tmp/x on mac")
    }
}

@Suite struct FingerprintTests {
    private let key = "SHA256:q7VdaLxNbmTecRk4dpZ0ceYw9HfbJ3sgUa6FhoE5giMi2XjtCQ="

    @Test func comparing() {
        let bare = String(key.dropFirst(7))
        for same in [key, bare, String(bare.dropLast()), "  \(bare)\n", Fingerprint.grouped(key)] {
            #expect(Fingerprint.isSame(same, as: key) == true, "\(same)")
        }
        #expect(Fingerprint.isSame(" \n", as: key) == nil)
        for other in [String(bare.dropLast(2)), String(bare.dropFirst()), bare.lowercased(), "x"] {
            #expect(Fingerprint.isSame(other, as: key) == false, "\(other)")
        }
    }

    @Test func groups() { #expect(Fingerprint.grouped("SHA256:abcdefghij") == "SHA256:abcd efgh ij") }

    @MainActor @Test func times() {
        #expect(StateView.clock(31) == "0:31" && StateView.clock(75) == "1:15")
        let now = Date()
        #expect(StatusCell.time(since: now, now: now) == "less than a minute")
        #expect(StatusCell.time(since: now - 24 * 60, now: now) == "24 min")
        #expect(StatusCell.time(since: now - 125 * 60, now: now) == "2 h 5 min")
        for reason in ["No route to host (errno: 65)", "The operation couldn’t be completed. (NIOCore.ChannelError error 0.)"] {
            #expect(StateView.noAnswer(reason, port: 5900).contains("Local Network"))
        }
        #expect(!StateView.noAnswer("Connection refused", port: 5901).contains("Local Network"))
    }
}
