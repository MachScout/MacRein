import Foundation
import Testing
@testable import ScreenSharingCore

/// A clock that stands still until a test moves it.
final class ManualTime: @unchecked Sendable {
    private let lock = NSLock()
    private var now = ContinuousClock.now
    private var sleepers: [UUID: (until: Time.Instant, continuation: CheckedContinuation<Void, any Error>)] = [:]
    private var cancelled: Set<UUID> = []

    var time: Time { Time(now: { self.lock.withLock { self.now } }, sleep: { try await self.sleep($0) }) }

    private func sleep(_ until: Time.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.withLock { () -> Void in
                    if cancelled.remove(id) != nil {
                        continuation.resume(throwing: CancellationError())
                    } else if until <= now {
                        continuation.resume()
                    } else { sleepers[id] = (until, continuation) }
                }
            }
        } onCancel: {
            lock.withLock { () -> Void in
                if let sleeper = sleepers.removeValue(forKey: id) {
                    sleeper.continuation.resume(throwing: CancellationError())
                } else { cancelled.insert(id) }
            }
        }
    }

    /// Lets everything that can run do so, moves the clock, and does it again.
    @MainActor func advance(_ seconds: Int) async {
        await settle()
        lock.withLock {
            now += .seconds(seconds)
            for (id, sleeper) in sleepers where sleeper.until <= now {
                sleepers[id] = nil
                sleeper.continuation.resume()
            }
        }
        await settle()
    }
}

/// Tasks have no order that can be asked for, so give them time.
@MainActor func settle() async { for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(1)) } }

/// The limit is for a rule that is broken: then a call can wait for an answer without end.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentRulesTests {
    @MainActor final class World {
        let clock = ManualTime()
        let vault = try! Vault(own: MemoryItems(), shared: MemoryItems())
        var rules: AgentRules!
        var begun: [(mac: String, client: UUID, viewOnly: Bool)] = []
        var ended: [(connection: UUID, client: UUID, how: AgentRules.End)] = []
        var endSeconds = 0
        /// Seconds that a login takes, and how it ends.
        var login: (seconds: Int, error: ToolError?) = (0, nil)

        init(_ macs: [(String, AgentAccess, String?)] = []) throws {
            var settings = AgentSettings()
            settings.areAgentsOn = true
            try vault.save(settings)
            for (name, access, key) in macs {
                try vault.save(Connection(
                    profile: Profile(name: name, host: "\(name).local", user: "me"), password: Secret("hidden"),
                    access: access, acceptedKey: key ?? (access == .ask ? "SHA256:of \(name)" : nil)))
            }
            rules = AgentRules(vault: vault, time: clock.time, begin: { [unowned self] connection, client, viewOnly in
                let login = login
                begun.append((connection.profile.name, client, viewOnly))
                if login.seconds > 0 { try await clock.time.sleep(clock.time.now() + .seconds(login.seconds)) }
                if let error = login.error { throw error }
            }, finish: { [unowned self] in
                ended.append(($0, $1, $2))
                if endSeconds > 0 { try? await clock.time.sleep(clock.time.now() + .seconds(endSeconds)) }
            })
        }

        subscript(_ name: String) -> Connection { vault.connections.first { $0.profile.name == name }! }

        /// The text of the error, or "connected".
        func connect(_ name: String, _ client: AgentRules.Client) async -> String {
            do { try await rules.connect(name, for: client) } catch { return (error as? ToolError)?.message ?? "\(error)" }
            return "connected"
        }
        func begin(_ name: String, _ client: AgentRules.Client) async -> Task<String, Never> {
            let task = Task { await connect(name, client) }
            await settle()
            return task
        }
        func answer(_ answer: AgentRules.Answer) { rules.answer(rules.requests[0].id, answer) }
    }

    private let one = AgentRules.Client(name: "one")
    private let two = AgentRules.Client(name: "two")
    private func message(_ work: () throws -> Void) -> String {
        do { try work() } catch { return (error as? ToolError)?.message ?? "\(error)" }
        return "none"
    }

    // MARK: - Always, ask, never

    @Test func alwaysConnectsWithoutAQuestion() async throws {
        let world = try World([("mac", .always, nil)])
        #expect(await world.connect("mac", one) == "connected")
        #expect(world.rules.requests.isEmpty)
        #expect(world.begun.map(\.viewOnly) == [false])
    }

    @Test func neverLooksLikeAMacThatIsNotThere() async throws {
        let world = try World([("mac", .never, nil)])
        let message = await world.connect("mac", one)
        #expect(message.replacingOccurrences(of: "mac", with: "x") == (await world.connect("x", one)))
        #expect(world.begun.isEmpty)
    }

    @Test func nothingWorksWhileAgentsAreOff() async throws {
        let world = try World([("mac", .always, nil)])
        #expect(await world.connect("mac", one) == "connected")
        try await world.rules.change(AgentSettings())
        #expect(world.ended.map(\.client) == [one.id])
        #expect(await world.connect("mac", one).contains("turned agents off"))
        #expect(message { try world.rules.add(Profile(name: "b", host: "b", user: "u"), password: Secret("p"), by: "one") }.contains("turned agents off"))
    }

    @Test func nobodyIsAskedAboutAMacWithoutAnAcceptedKey() async throws {
        let world = try World([("mac", .always, nil)])
        var mac = world["mac"]
        mac.access = .ask
        try world.vault.save(mac)
        let call = await world.begin("mac", one)
        #expect(world.rules.requests.isEmpty)
        world.rules.requests.forEach { world.rules.answer($0.id, .deny) }
        #expect(await call.value.contains(#"accept the key of "mac" in MacRein first"#))
        #expect(world.begun.isEmpty)
    }

    /// A line that is dead takes its time to end, and others must not wait for it.
    @Test func stopAllEndsAllAtOnce() async throws {
        let world = try World([("a", .always, nil), ("b", .always, nil)])
        #expect(await world.connect("a", one) == "connected")
        #expect(await world.connect("b", two) == "connected")
        world.endSeconds = 1
        let stop = Task { try await world.rules.stopAll() }
        await settle()
        #expect(world.ended.count == 2)
        await world.clock.advance(1)
        try await stop.value
    }

    @Test func askingWaitsForThePerson() async throws {
        let world = try World([("mac", .ask, nil)])
        let call = await world.begin("mac", one)
        #expect(world.begun.isEmpty)
        #expect(world.rules.requests.map(\.client) == [one])
        world.answer(.allowViewOnly)
        #expect(await call.value == "connected")
        #expect(world.begun.map(\.viewOnly) == [true])

        // A yes is for one session.
        await world.rules.leave(one.id)
        let next = await world.begin("mac", one)
        #expect(world.rules.requests.count == 1)
        world.answer(.allow)
        #expect(await next.value == "connected")
        #expect(world.begun.map(\.viewOnly) == [true, false])
    }

    // MARK: - Time

    @Test func aCallEndsAfter50SecondsAndTheNextOneJoins() async throws {
        let world = try World([("mac", .ask, nil)])
        let call = await world.begin("mac", one)
        let request = world.rules.requests[0].id
        await world.clock.advance(49)
        #expect(world.rules.requests.count == 1)
        await world.clock.advance(1)
        #expect(await call.value.hasPrefix("The person has not answered yet."))
        let next = await world.begin("mac", one)
        #expect(world.rules.requests.map(\.id) == [request], "The same question, not a second one")
        world.answer(.allow)
        #expect(await next.value == "connected")
    }

    @Test func noAnswerIn60SecondsIsANo() async throws {
        let world = try World([("mac", .ask, nil)])
        let call = await world.begin("mac", one)
        await world.clock.advance(50)
        _ = await call.value
        let next = await world.begin("mac", one)
        await world.clock.advance(9)
        #expect(world.rules.requests.count == 1)
        await world.clock.advance(1)
        let message = await next.value
        #expect(message.contains("did not answer in 60 s") && message.contains("Ask your user"))
        #expect(world.begun.isEmpty)
    }

    @Test func afterANoThereIsNoQuestionFor30Seconds() async throws {
        let world = try World([("mac", .ask, nil), ("other", .ask, nil)])
        let calls = [await world.begin("mac", one), await world.begin("mac", two)]
        world.answer(.deny)
        for call in calls { #expect(await call.value.contains("said no")) }
        await world.clock.advance(29)
        #expect(await world.connect("mac", two).contains("For 1 s"), "Also not for another client")
        #expect(world.rules.requests.isEmpty)
        let other = await world.begin("other", two)
        #expect(world.rules.requests.count == 1, "Another Mac can be asked for")
        world.answer(.allow)
        #expect(await other.value == "connected")
        await world.clock.advance(1)
        _ = await world.begin("mac", one)
        #expect(world.rules.requests.count == 1)
    }

    @Test(arguments: [59, 60]) func anAnswerBetweenTwoCallsIsGoodFor60Seconds(_ seconds: Int) async throws {
        let world = try World([("mac", .ask, nil)])
        let call = await world.begin("mac", one)
        await world.clock.advance(50)
        _ = await call.value
        world.answer(.allow)
        await world.clock.advance(seconds)
        #expect(world.begun.isEmpty)
        let next = await world.begin("mac", one)
        #expect(world.rules.requests.count == (seconds < 60 ? 0 : 1))
        if seconds < 60 { #expect(await next.value == "connected") }
    }

    @Test func aYesIsOnlyForTheClientThatAsked() async throws {
        let world = try World([("mac", .ask, nil)])
        let call = await world.begin("mac", one)
        await world.clock.advance(50)
        _ = await call.value
        world.answer(.allow)
        _ = await world.begin("mac", two)
        #expect(world.rules.requests.map(\.client) == [two])
    }

    @Test func requestsWaitInALineAndTheirTimeBeginsAtTheFront() async throws {
        let world = try World([("a", .ask, nil), ("b", .ask, nil)])
        _ = await world.begin("a", one)
        await world.clock.advance(30)
        _ = await world.begin("b", two)
        #expect(world.rules.requests.map(\.client) == [one, two])
        await world.clock.advance(30)
        #expect(world.rules.requests.map(\.client) == [two])
        await world.clock.advance(59)
        #expect(world.rules.requests.map(\.client) == [two])
        await world.clock.advance(1)
        #expect(world.rules.requests.isEmpty)
    }

    @Test func aSlowLoginIsJoinedToo() async throws {
        let world = try World([("mac", .ask, nil)])
        world.login.seconds = 45
        let call = await world.begin("mac", one)
        await world.clock.advance(20)
        world.answer(.allow)
        await world.clock.advance(30)
        #expect(await call.value.hasPrefix("Still connecting"))
        let next = await world.begin("mac", one)
        await world.clock.advance(15)
        #expect(await next.value == "connected")
        #expect(world.begun.count == 1)
    }

    /// The person need not answer again because of a slip in the network.
    @Test func afterAFailedLoginTheYesStillHolds() async throws {
        let world = try World([("mac", .ask, nil)])
        world.login.error = ToolError("no route")
        let call = await world.begin("mac", one)
        world.answer(.allow)
        #expect(await call.value == "no route")
        world.login.error = nil
        #expect(await world.connect("mac", one) == "connected")
        #expect(world.rules.requests.isEmpty)
    }

    // MARK: - One for one

    @Test func oneAgentForAMacAndOneMacForAnAgent() async throws {
        let world = try World([("a", .always, nil), ("b", .always, nil)])
        #expect(await world.connect("a", one) == "connected")
        #expect(await world.connect("a", two).contains("Another agent"))
        #expect(await world.connect("b", one).contains("another Mac already"))
        #expect(await world.connect("a", one).contains("already"))
        await world.rules.leave(one.id)
        #expect(world.ended.map(\.how) == [.left])
        #expect(await world.connect("a", two) == "connected")
        world.rules.ended(world["a"].id)
        #expect(await world.connect("b", two) == "connected")
    }

    // MARK: - Stop and changes

    @Test func stopHoldsForEveryClientUntilAllowAgain() async throws {
        let world = try World([("mac", .always, nil)])
        #expect(await world.connect("mac", one) == "connected")
        try await world.rules.stop(world["mac"].id)
        #expect(world.ended.map(\.how) == [.stopped])
        #expect(await world.connect("mac", one).contains("The person stopped agents"))
        #expect(await world.connect("mac", AgentRules.Client(name: "a new name")).contains("The person stopped agents"))
        #expect(world.begun.count == 1)
        try await world.rules.allowAgain(world["mac"].id)
        #expect(await world.connect("mac", two) == "connected")
    }

    @Test func stopDuringALoginEndsWhatComesOfIt() async throws {
        let world = try World([("mac", .always, nil)])
        world.login.seconds = 10
        let call = await world.begin("mac", one)
        try await world.rules.stop(world["mac"].id)
        #expect(await call.value.contains("The person stopped agents"))
        await world.clock.advance(10)
        #expect(world.ended.map(\.how) == [.stopped, .stopped], "At once, and again when the login is through")
        #expect(await world.connect("mac", one).contains("The person stopped agents"))
    }

    @Test func neverEndsTheSessionAndTheQuestion() async throws {
        let world = try World([("a", .always, nil), ("b", .ask, nil)])
        #expect(await world.connect("a", one) == "connected")
        let question = await world.begin("b", two)
        for name in ["a", "b"] {
            var mac = world[name]
            mac.access = .never
            try await world.rules.change(mac)
        }
        #expect(world.ended.map(\.client) == [one.id])
        #expect(world.rules.requests.isEmpty)
        #expect(await question.value == #"There is no connection "b"."#)
    }

    @Test func aLaterQuestionDoesNotEndASession() async throws {
        let world = try World([("mac", .always, nil)])
        #expect(await world.connect("mac", one) == "connected")
        var mac = world["mac"]
        mac.access = .ask
        try await world.rules.change(mac)
        #expect(world.ended.isEmpty)
    }

    @Test func stopAllAndRemovingEndSessions() async throws {
        let world = try World([("a", .always, nil), ("b", .ask, nil), ("c", .always, nil)])
        #expect(await world.connect("a", one) == "connected")
        _ = await world.begin("b", two)
        try await world.rules.stopAll()
        #expect(world.ended.count == 1 && world.rules.requests.isEmpty)
        #expect(world["a"].isStopped && world["b"].isStopped && !world["c"].isStopped)
        #expect(await world.connect("c", one) == "connected")
        try await world.rules.remove(world["c"].id)
        #expect(world.ended.count == 2)
    }

    // MARK: - What an agent adds

    private let key = Data("a key".utf8)
    private var fingerprint: String { KnownServers.fingerprint(ofKey: key) }

    @Test func whatAnAgentAddsIsAlwaysAllowed() async throws {
        let world = try World()
        try world.rules.add(Profile(name: "new", host: "new.local", user: "u"), password: Secret("p"), by: "one")
        #expect(world["new"].access == .always && world["new"].isAddedByAgent)
        #expect(message { _ = try world.rules.acceptKey(key, of: "new", expecting: "SHA256:other") }.contains("offers another key"))
        #expect(world["new"].acceptedKey == nil)
        #expect(try world.rules.acceptKey(key, of: "new", expecting: fingerprint))
        #expect(try !world.rules.acceptKey(key, of: "new", expecting: fingerprint))
        #expect(message { _ = try world.rules.acceptKey(Data("b".utf8), of: "new", expecting: "x") }.contains("Only the person"))
        #expect(await world.connect("new", one) == "connected")
    }

    @Test(arguments: ["mac.local", "MAC.local", "mac.local."]) func anAddressInTheListIsRefused(_ host: String) throws {
        let world = try World([("mac", .never, nil)])
        #expect(message { try world.rules.add(Profile(name: "x", host: host, user: "u"), password: Secret("p"), by: "one") }.contains("in the list already"))
        try world.rules.add(Profile(name: "x", host: host, port: 5901, user: "u"), password: Secret("p"), by: "one")
        #expect(message { try world.rules.add(Profile(name: "x", host: "y", user: "u"), password: Secret("p"), by: "one") }.contains("is taken"))
    }

    @Test func thePersonCanForbidAdding() throws {
        let world = try World()
        var settings = world.vault.settings
        settings.mayAddMacs = false
        try world.vault.save(settings)
        #expect(message { try world.rules.add(Profile(name: "x", host: "x", user: "u"), password: Secret("p"), by: "one") }.contains("does not let agents add"))
    }

    /// Otherwise a Mac on Never, added again by another address, would be open.
    @Test(arguments: [AgentAccess.never, .ask]) func theSameMacUnderAnotherNameNeedsThePerson(_ access: AgentAccess) async throws {
        let world = try World([("mac", access, fingerprint)])
        try world.rules.add(Profile(name: "again", host: "10.0.0.7", user: "u"), password: Secret("p"), by: "one")
        #expect(message { _ = try world.rules.acceptKey(key, of: "again", expecting: fingerprint) }.contains("The person has to confirm"))
        #expect(await world.connect("again", one).contains("The person has to confirm"))
        #expect(world.begun.isEmpty)
        var again = world["again"]
        again.isConfirmed = true
        try await world.rules.change(again)
        #expect(await world.connect("again", one) == "connected")
    }

    @Test func stopReachesTheSameMacUnderAnotherName() async throws {
        let world = try World([("mac", .always, fingerprint)])
        try world.rules.add(Profile(name: "again", host: "10.0.0.7", user: "u"), password: Secret("p"), by: "one")
        _ = try world.rules.acceptKey(key, of: "again", expecting: fingerprint)
        #expect(await world.connect("again", one) == "connected")
        try await world.rules.stop(world["mac"].id)
        #expect(world.ended.map(\.connection) == [world["again"].id])
        #expect(await world.connect("again", two).contains("The person has to confirm"))
    }

    @Test func thePersonAcceptsTheFirstKeyOfAMacThatAsks() throws {
        let world = try World([("mac", .ask, nil), ("hidden", .never, nil)])
        var mac = world["mac"]
        mac.forgetKey()
        try world.vault.save(mac)
        #expect(message { _ = try world.rules.acceptKey(key, of: "mac", expecting: fingerprint) }.contains("The person accepts the first key"))
        #expect(message { _ = try world.rules.acceptKey(key, of: "hidden", expecting: fingerprint) } == #"There is no connection "hidden"."#)
    }

    @Test func aLoginCanBeCorrectedUntilThePersonLooked() async throws {
        let world = try World([("mac", .always, nil)])
        #expect(message { try world.rules.correct("mac", user: "x", password: Secret("p")) }.contains("Only the person"))
        try world.rules.add(Profile(name: "new", host: "new", user: "wrong"), password: Secret("p"), by: "one")
        try world.rules.correct("new", user: "right", password: Secret("q"))
        #expect(world["new"].profile.user == "right" && world["new"].password == Secret("q"))
        var new = world["new"]
        new.isReviewed = true
        try await world.rules.change(new)
        #expect(message { try world.rules.correct("new", user: "x", password: Secret("p")) }.contains("Only the person"))
    }

    // MARK: - Credentials

    /// A world with a session of `one` on "mac", and a credential for it.
    private func typing(_ rules: CredentialRules = CredentialRules(isOn: true)) async throws -> (World, Credential) {
        let world = try World([("mac", .always, "k"), ("other", .always, "o")])
        let credential = Credential(name: "Test admin", userName: "admin", value: Secret("MARKER"))
        try world.vault.save(credential, isShared: false)
        var rules = rules
        rules.connections = [world["mac"].id]
        try world.vault.save(rules, for: credential.id)
        #expect(await world.connect("mac", one) == "connected")
        return (world, credential)
    }

    private func use(_ world: World, _ client: AgentRules.Client, _ part: CredentialPart = .password) async -> String {
        do { return try world.rules.take(try await world.rules.credential("Test admin", part, for: client).id, part, for: client.id).value }
        catch { return (error as? ToolError)?.message ?? "\(error)" }
    }

    @Test func aCredentialIsOnlyForItsMacAndOnlyWhenOn() async throws {
        let (world, credential) = try await typing(CredentialRules(asksEachTime: false, isOn: true))
        #expect(try world.rules.credentials(for: one.id) == [credential])
        #expect(await use(world, one) == "MARKER" && world.vault.rules(for: credential.id).lastUsed != nil)
        #expect(await use(world, one, .userName) == "admin")
        #expect(await use(world, two).contains("There is no connection"))
        #expect(await world.connect("other", two) == "connected")
        #expect(try world.rules.credentials(for: two.id).isEmpty)
        #expect(await use(world, two).contains("no such credential"))
        var rules = world.vault.rules(for: credential.id)
        rules.isOn = false
        try await world.rules.change(rules, for: credential.id)
        #expect(await use(world, one).contains("no such credential"))
        #expect(message { _ = try world.rules.take(credential.id, .password, for: one.id) }.contains("turned this credential off"))
    }

    @Test func eachUseNeedsItsOwnYes() async throws {
        let (world, credential) = try await typing()
        // What agents can read is no question.
        #expect(await use(world, one, .userName) == "admin" && world.rules.requests.isEmpty)
        let first = Task { await use(world, one) }
        await settle()
        #expect(world.rules.requests.map(\.credential) == [credential.id])
        #expect(message { _ = try world.rules.take(credential.id, .password, for: one.id) }.contains("has to allow this first"))
        world.answer(.allow)
        #expect(await first.value == "MARKER")
        let second = Task { await use(world, one) }
        await settle()
        #expect(world.rules.requests.count == 1, "The yes is used up")
        world.answer(.deny)
        #expect(await second.value.contains("The person said no"))
        #expect(await use(world, one).contains("does not ask them again"))
        #expect(world.rules.connection(of: one.id) == world["mac"].id, "The session goes on")
    }

    @Test func aQuestionAboutACredentialEndsWithTheSessionAndTheRule() async throws {
        let (world, credential) = try await typing()
        let turnedOff = Task { await use(world, one) }
        await settle()
        var rules = world.vault.rules(for: credential.id)
        rules.isOn = false
        try await world.rules.change(rules, for: credential.id)
        #expect(await turnedOff.value.contains("withdrawn") && world.rules.requests.isEmpty)
        rules.isOn = true
        try await world.rules.change(rules, for: credential.id)
        let stopped = Task { await use(world, one) }
        await settle()
        try await world.rules.stop(world["mac"].id)
        #expect(await stopped.value.contains("The person stopped agents") && world.rules.requests.isEmpty)
    }

    /// A client gives up after 60 s, so the call answers before that and the question stays.
    @Test func aLongQuestionAboutACredentialCanBeJoinedAgain() async throws {
        let (world, _) = try await typing()
        let first = Task { await use(world, one) }
        await world.clock.advance(AgentRules.callSeconds)
        #expect(await first.value.contains("Call type_credential again"))
        #expect(world.rules.requests.count == 1)
        let second = Task { await use(world, one) }
        await settle()
        #expect(world.rules.requests.count == 1)
        world.answer(.allow)
        #expect(await second.value == "MARKER")
    }

    @Test func twoCredentialsWithOneNameAreNotGuessed() async throws {
        let (world, credential) = try await typing(CredentialRules(asksEachTime: false, isOn: true))
        let twin = Credential(name: "Test admin", value: Secret("OTHER"))
        try world.vault.save(twin, isShared: true)
        #expect(await use(world, one) == "MARKER", "The other one is off")
        try world.vault.save(world.vault.rules(for: credential.id), for: twin.id)
        #expect(await use(world, one).contains("more than one"))
    }

    // MARK: - What an agent adds

    @Test(arguments: [
        ("a\nb", "h", "u", "p"), ("", "h", "u", "p"), (" a", "h", "u", "p"), (String(repeating: "a", count: 61), "h", "u", "p"),
        ("a\u{202E}", "h", "u", "p"), ("a", "vnc://u:MARKER@h", "u", "p"), ("a", "u@h", "u", "p"), ("a", "", "u", "p"),
        ("a", "h", "", "p"), ("a", "h", String(repeating: "MARKER", count: 11), "p"), ("a", "h", "u", ""),
        ("a", "h", "u", String(repeating: "MARKER", count: 11)),
    ]) func whatAnAgentAddsIsCheckedWithoutRepeatingIt(_ name: String, _ host: String, _ user: String, _ password: String) throws {
        let world = try World()
        let text = message { try world.rules.add(Profile(name: name, host: host, user: user), password: Secret(password), by: "one") }
        #expect(text != "none" && !text.contains("MARKER") && world.vault.connections.isEmpty)
    }

    @Test func aCorrectionIsOnlyForTheSameMac() async throws {
        let world = try World()
        let mac = Profile(name: "new", host: "new.local", user: "u")
        let added = try world.rules.add(mac, password: Secret("p"), by: "one")
        #expect(added.addedBy == "one" && added.needsReview && added.addedAt != nil)
        #expect(world.rules.canCorrect(mac) && !world.rules.canCorrect(Profile(name: "new", host: "else.local", user: "u")))
        var settings = world.vault.settings
        settings.mayAddMacs = false
        try await world.rules.change(settings)
        #expect(message { try world.rules.correct("new", user: "x", password: Secret("q")) }.contains("does not let agents add"))
    }

    /// What the person confirmed was about one key.
    @Test func anotherKeyTakesTheConfirmationBack() throws {
        var mac = Connection(profile: Profile(name: "a", host: "a", user: "u"), password: Secret("p"), access: .always, addedBy: "one")
        mac.acceptKey("SHA256:one", isCompared: false)
        mac.isConfirmed = true
        mac.acceptKey("SHA256:one", isCompared: true)
        #expect(mac.isConfirmed)
        mac.acceptKey("SHA256:two", isCompared: true)
        #expect(!mac.isConfirmed)
    }
}
