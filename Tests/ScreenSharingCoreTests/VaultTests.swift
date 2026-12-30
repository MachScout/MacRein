import Foundation
import Testing
@testable import ScreenSharingCore

@MainActor @Suite struct VaultTests {
    private let own = MemoryItems()
    private let shared = MemoryItems()
    private func vault() throws -> Vault { try Vault(own: own, shared: shared) }
    private func connection(_ name: String) -> Connection {
        Connection(profile: Profile(name: name, host: "\(name).local", user: "me"), password: Secret("hidden-1"), access: .ask)
    }

    @Test func everythingIsThereAfterARestart() throws {
        let first = try vault()
        var mac = connection("b")
        mac.isStopped = true
        mac.acceptKey("SHA256:x", isCompared: true)
        try first.save(mac)
        try first.save(connection("a"))
        let credential = Credential(name: "admin", userName: "root", value: Secret("hidden-2"))
        try first.save(credential, isShared: false)
        try first.save(CredentialRules(connections: [mac.id], asksEachTime: false, isOn: true), for: credential.id)
        var settings = AgentSettings()
        settings.areAgentsOn = true
        try first.save(settings)

        let second = try vault()
        #expect(second.connections.map(\.profile.name) == ["a", "b"])
        #expect(second.connections.last == mac)
        #expect(second.credentials == [credential])
        #expect(second.rules(for: credential.id).isOn)
        #expect(second.settings.areAgentsOn)

        try second.removeConnection(mac.id)
        #expect(second.rules(for: credential.id).connections.isEmpty)
        try second.removeCredential(credential)
        #expect(own.load().keys.sorted().map { $0.prefix(4) } == ["conn", "sett"])
    }

    @Test func agentsAreOffAtFirst() throws { #expect(try !vault().settings.areAgentsOn) }

    /// The rules never leave the own store, and what comes from others is off.
    @Test func aSharedCredentialBringsNoRules() throws {
        let vault = try vault()
        let credential = Credential(name: "mine", value: Secret("hidden"))
        try vault.save(credential, isShared: false)
        try vault.save(CredentialRules(connections: [UUID()], isOn: true), for: credential.id)
        try vault.save(credential, isShared: true)
        #expect(vault.isShared(credential.id))
        #expect(shared.load().keys.elementsEqual(["credential.\(credential.id)"]))
        #expect(own.load().keys.elementsEqual(["rules.\(credential.id)"]))

        let foreign = Credential(name: "from another application", value: Secret("hidden"))
        shared.save(try JSONEncoder().encode(foreign), as: "credential.\(foreign.id)")
        shared.save(Data("{}".utf8), as: "credential.\(UUID())")
        shared.save(Data("x".utf8), as: "something else")
        let again = try self.vault()
        #expect(again.credentials.count == 2)
        #expect(!again.rules(for: foreign.id).isOn)
        #expect(again.rules(for: credential.id).isOn)

        try again.save(credential, isShared: false)
        #expect(shared.load()["credential.\(credential.id)"] == nil)
        #expect(try self.vault().credentials.count == 2)
    }

    @Test func anOwnItemThatCantBeReadStopsEverything() throws {
        own.save(Data(#"{"password": "hidden"}"#.utf8), as: "connection.\(UUID())")
        #expect { try vault() } throws: { !"\($0)".contains("hidden") && "\($0)".contains("be read") }
    }

    @Test func aSecretIsNotPrinted() {
        let mac = connection("a")
        let credential = Credential(name: "c", value: Secret("hidden-3"))
        var dumped = ""
        dump(mac, to: &dumped)
        dump(credential, to: &dumped)
        for text in ["\(mac)", String(reflecting: mac), "\(credential)", String(reflecting: credential), dumped] {
            #expect(!text.contains("hidden"))
        }
    }

    /// Another application can change, add and remove them while this one runs.
    @Test func whatIsSharedCanBeReadAgain() throws {
        let vault = try vault()
        let mine = Credential(name: "mine", value: Secret("a")), own = Credential(name: "own", value: Secret("b"))
        try vault.save(mine, isShared: true)
        try vault.save(CredentialRules(connections: [UUID()], isOn: true), for: mine.id)
        try vault.save(own, isShared: false)
        var changed = mine
        changed.value = Secret("new")
        let foreign = Credential(name: "foreign", value: Secret("c"))
        // Under the id of one that is not shared: it must not take its place.
        var fake = own
        fake.value = Secret("fake")
        for credential in [changed, foreign, fake] { shared.save(try JSONEncoder().encode(credential), as: "credential.\(credential.id)") }
        try vault.reloadShared()
        #expect(vault.credentials.map(\.name) == ["foreign", "mine", "own"])
        #expect(vault.credentials.map(\.value.value) == ["c", "new", "b"])
        #expect(vault.isShared(foreign.id) && !vault.isShared(own.id))
        #expect(vault.rules(for: mine.id).isOn && !vault.rules(for: foreign.id).isOn)
        shared.remove("credential.\(mine.id)")
        try vault.reloadShared()
        #expect(vault.credentials.map(\.name) == ["foreign", "own"])
    }

    @Test func onlyWhatKeysCanDoIsTyped() {
        #expect(Credential.canBeTyped("pä$$ wörd \u{407}") && Credential.canBeTyped(""))
        for text in ["a\n", "a\tb", "\u{1B}", "😀"] { #expect(!Credential.canBeTyped(text)) }
    }
}
