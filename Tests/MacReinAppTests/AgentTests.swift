import AppKit
import Carbon.HIToolbox
import RFBProtocol
@testable import ScreenSharingCore
import Testing
@testable import MacReinApp

/// Agents with a real relay and socket, against pretended Macs.
@MainActor @Suite(.serialized) struct AgentTests {
    @MainActor private final class World {
        let place = AgentPlace.test()
        let app: AppModel
        private(set) var macs: [LocalMac] = []

        /// One Mac for each access, named like it.
        init(
            _ all: [AgentAccess], secondsToAnswer: Int = 60, own: any ItemStore = MemoryItems(), shared: any ItemStore = MemoryItems(),
            log: Activity = Activity(folder: nil), comesBack: Bool = true
        ) throws {
            let vault = try Vault(own: own, shared: shared)
            var settings = AgentSettings()
            (settings.areAgentsOn, settings.secondsToAnswer) = (true, secondsToAnswer)
            try vault.save(settings)
            for (number, access) in all.enumerated() {
                let mac = comesBack ? try LocalMac(.records) : try LocalMac(.records, .stripped)
                macs.append(mac)
                var connection = Connection(
                    profile: Profile(name: number == 0 ? "\(access)" : "\(access)\(number)", host: "127.0.0.1", port: mac.port, user: "me"),
                    password: Secret("secret"), access: access)
                connection.acceptKey(KnownServers.fingerprint(ofKey: mac.publicKey), isCompared: true)
                try vault.save(connection)
            }
            app = AppModel(vault: vault, preferences: Preferences(nil), log: log, place: place)
            app.agents.listen(check: { _ in })
        }

        func agent(_ name: String) async -> TestAgent { await TestAgent(name, at: place) }
        func id(_ name: String) throws -> UUID { try #require(app.vault.connections.first { $0.profile.name == name }).id }

        func end() async {
            await app.agents.endAll()
            await app.closeAll()
            macs.forEach { $0.stop() }
            try? FileManager.default.removeItem(at: place.folder)
        }
    }

    private func with(
        _ all: [AgentAccess], secondsToAnswer: Int = 60, own: any ItemStore = MemoryItems(), shared: any ItemStore = MemoryItems(),
        log: Activity = Activity(folder: nil), comesBack: Bool = true, _ body: (World) async throws -> Void
    ) async throws {
        let world = try World(all, secondsToAnswer: secondsToAnswer, own: own, shared: shared, log: log, comesBack: comesBack)
        do { try await body(world) } catch {
            await world.end()
            throw error
        }
        await world.end()
    }

    private func eventually(_ seconds: Double = 20, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 50) where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    private func key(_ character: Character, _ down: Bool) -> Data {
        ClientMessage.keyEvent(downFlag: down, key: Keysym.forCharacter(character)!).serialize()
    }

    // MARK: -

    @Test func anAgentConnectsAndNeverIsLikeMissing() async throws {
        try await with([.always, .never, .ask]) { world in
            let agent = await world.agent("claude-code"), app = world.app, id = try world.id("always")
            let list = await agent.call("list_connections").text
            #expect(list.contains("\"always\"") && list.contains("\"ask2\"") && !list.contains("never"))
            #expect(!list.contains("127.0.0.1") && !list.contains("secret"))

            let never = await agent.call("connect", ["profile": "never1"]), missing = await agent.call("connect", ["profile": "nothing"])
            #expect(never.isError && never.text.replacing("never1", with: "nothing") == missing.text)
            let refused = app.agents.log.visits.filter { $0.outcome == .never }
            #expect(refused.map(\.mac) == ["never1"])

            #expect(await agent.call("click", ["x": 1, "y": 1]).text.contains("Use connect first"))
            let connected = await agent.call("connect", ["profile": "always"])
            #expect(!connected.isError && connected.text.contains("\"connected\"") && !connected.text.contains("secret"), "\(connected.text)")
            #expect(app.agents.working.map(\.profile.name) == ["always"])
            #expect(app.agents.client(on: id)?.name == "Claude Code")
            #expect(await agent.call("click", ["x": 3, "y": 4]).text == "Sent.")
            #expect(app.viewing(id).agentPlace == PixelPoint(x: 3, y: 4))
            #expect(await agent.call("list_connections").text.contains("connected to you"))

            // Its program ends, and with it the session.
            agent.quit()
            #expect(await eventually { app.agents.clients.isEmpty && app.agents.working.isEmpty })
            #expect(app.viewing(id).session.link == .none)
            #expect(app.agents.log.visits.last?.outcome == .finished && app.agents.log.visits.last?.actions == 1)
        }
    }

    @Test func aPersonWatchesTakesOverAndGivesBack() async throws {
        try await with([.always]) { world in
            let agent = await world.agent("codex-mcp-client"), app = world.app, id = try world.id("always")
            #expect(await agent.call("connect", ["profile": "always"]).isError == false)
            let viewing = app.viewing(id)
            app.connect(id)
            #expect(await eventually { viewing.phase != .closed && viewing.isForAgent })
            #expect(await eventually { if case .connected = viewing.phase { true } else { false } })
            #expect(world.macs[0].connections == 1, "One connection for both")
            #expect(!viewing.mayChange)

            // In the middle of a drag: the button comes up, and nothing more is sent.
            async let drag = agent.call("drag", ["from_x": 0, "from_y": 0, "to_x": 7, "to_y": 7, "duration_ms": 6000])
            func pointer(_ buttons: UInt8, _ x: UInt16, _ y: UInt16) -> Data { ClientMessage.pointerEvent(buttonMask: buttons, x: x, y: y).serialize() }
            #expect(await eventually { world.macs[0].received().count(of: pointer(1, 1, 1)) > 0 })
            await app.agents.takeControl(id)
            #expect(viewing.mayChange && viewing.session.control == .person)
            let stopped = await drag
            #expect(stopped.isError && stopped.text.contains("Paused by the person"), "\(stopped.text)")
            let sent = world.macs[0].received()
            #expect((0...7).contains { sent.count(of: pointer(0, $0, $0)) > 0 } && sent.count(of: pointer(1, 7, 7)) == 0)
            #expect(await agent.call("screenshot").text.contains("Paused by the person"))

            // In the middle of a long text.
            await app.agents.giveBack(id)
            async let typing = agent.call("type_text", ["text": String(repeating: "a", count: 2000)])
            #expect(await eventually { world.macs[0].received().count(of: self.key("a", true)) > 20 })
            await app.agents.takeControl(id)
            let typed = await typing
            #expect(typed.isError && typed.text.contains("Paused by the person") && typed.text.contains("characters"), "\(typed.text)")
            try await Task.sleep(for: .milliseconds(300))
            let keys = world.macs[0].received()
            #expect(keys.count(of: key("a", true)) == keys.count(of: key("a", false)) && keys.count(of: key("a", true)) < 2000)

            // The window closes: the agent stays, paused.
            await viewing.close()
            #expect(viewing.session.control == .paused && app.agents.working.count == 1)
            #expect(await agent.call("click", ["x": 1, "y": 1]).text.contains("Paused by the person"))
            await app.agents.giveBack(id)
            #expect(await agent.call("click", ["x": 1, "y": 1]).text == "Sent.")
        }
    }

    @Test func stopHoldsForAnotherName() async throws {
        try await with([.always]) { world in
            let agent = await world.agent("claude-code"), app = world.app, id = try world.id("always")
            #expect(await agent.call("connect", ["profile": "always"]).isError == false)
            async let typing = agent.call("type_text", ["text": String(repeating: "a", count: 2000)])
            #expect(await eventually { world.macs[0].received().count(of: self.key("a", true)) > 20 })
            await app.agents.stop(id)
            #expect(await typing.isError)
            // What was cut off belongs to the visit that has ended.
            #expect(app.agents.log.visits.count == 1 && app.agents.log.visits[0].outcome == .stopped)
            #expect(app.agents.log.visits[0].entries.contains { $0.text == "Typed text" && $0.result == "Not done" })
            #expect(app.agents.working.isEmpty && app.viewing(id).session.link == .none)
            #expect(await agent.call("click", ["x": 1, "y": 1]).text.contains("The person ended this connection"))
            #expect(await agent.call("connect", ["profile": "always"]).text.contains("The person stopped agents"))
            let other = await world.agent("something else")
            #expect(await other.call("connect", ["profile": "always"]).text.contains("The person stopped agents"))
            #expect(world.macs[0].connections == 1)
            #expect(app.connection(id)?.access == .always)
            await app.agents.allowAgain(id)
            #expect(await other.call("connect", ["profile": "always"]).isError == false)
            #expect(app.agents.log.visits.first?.outcome == .stopped)
        }
    }

    /// The last input still goes out when the person opens the window.
    @Test func aWindowThatOpensWhileTheAgentLeaves() async throws {
        try await with([.always]) { world in
            let agent = await world.agent("one"), app = world.app, id = try world.id("always"), viewing = app.viewing(id)
            for round in 1...2 {
                #expect(await agent.call("connect", ["profile": "always"]).isError == false)
                async let leaving = agent.call("disconnect")
                // Each turn of the main actor counts here.
                while viewing.session.agent != nil { await Task.yield() }
                app.connect(id)
                #expect(await leaving.isError == false)
                #expect(await eventually { if case .connected = viewing.phase { true } else { false } })
                try await Task.sleep(for: .milliseconds(1200))
                #expect(viewing.session.link == .connected && viewing.isOpen, "round \(round): \(viewing.phase)")
                await viewing.close()
                #expect(viewing.session.link == .none)
            }
        }
    }

    /// A Mac makes a missing folder for each item at the same time and refuses all but one.
    @Test func theFirstFileGoesAlone() async throws {
        try await with([.always]) { world in
            let agent = await world.agent("one"), id = try world.id("always")
            #expect(await agent.call("connect", ["profile": "always"]).isError == false)
            async let sending = agent.call("send_files", ["paths": ["/etc/hosts", "/etc/shells"], "folder": "/Users/me/new"])
            @MainActor func count() -> Int { world.macs[0].received().count(of: Data("/Users/me/new".utf8)) }
            #expect(await eventually { count() > 0 })
            try await Task.sleep(for: .milliseconds(500))
            #expect(count() == 1)
            await world.app.agents.stop(id)
            #expect(await sending.isError)
        }
    }

    @Test func stopWhileItConnects() async throws {
        try await with([.always]) { world in
            let agent = await world.agent("one"), app = world.app, id = try world.id("always")
            async let connecting = agent.call("connect", ["profile": "always"])
            #expect(await eventually { app.agents.rules.client(on: id) != nil })
            await app.agents.stop(id)
            #expect(await connecting.isError)
            #expect(await eventually { app.viewing(id).session.link == .none })
            #expect(app.agents.working.isEmpty)
        }
    }

    /// A closed window must not take the login from an agent that waits for it.
    @Test func aPersonLeavesWhileAnAgentConnects() async throws {
        try await with([.always]) { world in
            let agent = await world.agent("one"), app = world.app, id = try world.id("always")
            async let connecting = agent.call("connect", ["profile": "always"])
            #expect(await eventually { app.agents.rules.client(on: id) != nil })
            app.connect(id)
            try await Task.sleep(for: .milliseconds(100))
            await app.viewing(id).close()
            #expect(await connecting.isError == false)
            #expect(app.agents.working.count == 1 && world.macs[0].connections == 1)
        }
    }

    @Test func anAgentJoinsAPersonWhoHasControl() async throws {
        try await with([.always]) { world in
            let app = world.app, id = try world.id("always"), viewing = app.viewing(id)
            app.connect(id)
            #expect(await eventually { viewing.mayChange })
            let agent = await world.agent("one")
            #expect(await agent.call("connect", ["profile": "always"]).text.contains("Paused by the person"))
            #expect(viewing.mayChange && app.agents.working.count == 1 && world.macs[0].connections == 1)
            #expect(await agent.call("clipboard_get").text.contains("Paused by the person"))
            await app.agents.giveBack(id)
            #expect(await agent.call("click", ["x": 1, "y": 1]).text == "Sent.")
            // The agent leaves; the window of the person stays.
            _ = await agent.call("disconnect")
            #expect(viewing.session.link == .connected && viewing.isOpen)
        }
    }

    @Test func aLostConnectionIsToldToTheAgent() async throws {
        try await with([.always], comesBack: false) { world in
            let agent = await world.agent("one"), app = world.app
            #expect(await agent.call("connect", ["profile": "always"]).isError == false)
            // The next connection is not safe, so it is not restored.
            world.macs[0].hangUp()
            #expect(await eventually(60) { app.agents.working.isEmpty })
            #expect(await agent.call("click", ["x": 1, "y": 1]).text.contains("was lost"))
            #expect(app.agents.log.visits.last?.outcome == .lost)
        }
    }

    // MARK: - The question

    private func press(_ code: Int, _ modifiers: NSEvent.ModifierFlags = [], in panel: NSPanel) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(code)))
        panel.sendEvent(event)
    }

    /// Two at once. The first is answered with the keyboard only.
    @Test func twoRequestsAndTheKeyboard() async throws {
        try await with([.ask, .ask]) { world in
            let app = world.app, rules = app.agents.rules
            let one = await world.agent("claude-code"), two = await world.agent("codex-mcp-client")
            async let first = one.call("connect", ["profile": "ask"])
            #expect(await eventually { rules.requests.count == 1 })
            async let second = two.call("connect", ["profile": "ask1"])
            #expect(await eventually { rules.requests.count == 2 })
            #expect(rules.requests.map(\.client.name) == ["Claude Code", "Codex"])
            #expect(world.macs.allSatisfy { $0.connections == 0 }, "Nothing goes out before the answer")

            // Never shown here. It must not take the keyboard when it is.
            let panel = RequestPanel(app: app, request: rules.requests[0])
            #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.becomesKeyOnlyIfNeeded && panel.canBecomeKey && !panel.canBecomeMain)
            #expect(panel.frame.width > 300 && panel.frame.height > 150, "\(panel.frame)")
            // Too early, and Return alone never.
            try press(kVK_Return, .command, in: panel)
            #expect(rules.requests.count == 2)
            try await Task.sleep(for: .seconds(RequestPanel.secondsUntilReady + 0.3))
            try press(kVK_Return, in: panel)
            #expect(rules.requests.count == 2)
            try press(kVK_Return, .command, in: panel)
            #expect(rules.requests.map(\.client.name) == ["Codex"], "Only the one that was asked about")
            #expect(await first.isError == false)

            let other = RequestPanel(app: app, request: rules.requests[0])
            try press(kVK_Escape, in: other)
            #expect(await second.text.contains("The person said no"))
            #expect(world.macs[1].connections == 0)
            #expect(app.agents.log.visits.last?.outcome == .denied)
            #expect(await two.call("connect", ["profile": "ask1"]).text.contains("does not ask them again"))
        }
    }

    @Test func noAnswerAndViewOnly() async throws {
        try await with([.ask], secondsToAnswer: 1) { world in
            let app = world.app, agent = await world.agent("one"), id = try world.id("ask")
            #expect(await agent.call("connect", ["profile": "ask"]).text.contains("did not answer"))
            #expect(app.agents.log.visits.last?.outcome == .notAnswered && world.macs[0].connections == 0)
            await app.agents.change { $0.secondsToAnswer = 60 }
            // Another Mac of the same kind would do; here only the pause has to pass.
            async let again = agent.call("connect", ["profile": "ask"])
            #expect(await again.text.contains("does not ask them again"))
            #expect(app.connection(id)?.access == .ask)
        }
        try await with([.ask]) { world in
            let app = world.app, agent = await world.agent("one")
            async let connecting = agent.call("connect", ["profile": "ask"])
            #expect(await eventually { !app.agents.rules.requests.isEmpty })
            app.agents.answer(app.agents.rules.requests[0], .allowViewOnly)
            #expect(await connecting.isError == false)
            #expect(await agent.call("click", ["x": 1, "y": 1]).text.contains("look only"))
            #expect(await agent.call("status").isError == false)
        }
    }

    @Test func alwaysAndNeverFromTheQuestion() async throws {
        try await with([.ask, .ask]) { world in
            let app = world.app, one = await world.agent("one"), two = await world.agent("two")
            async let first = one.call("connect", ["profile": "ask"])
            #expect(await eventually { !app.agents.rules.requests.isEmpty })
            await app.agents.alwaysAllow(app.agents.rules.requests[0])
            #expect(await first.isError == false)
            let asked = try world.id("ask")
            #expect(app.connection(asked)?.access == .always)
            async let second = two.call("connect", ["profile": "ask1"])
            #expect(await eventually { !app.agents.rules.requests.isEmpty })
            try await app.agents.setAccess(.never, of: world.id("ask1"))
            #expect(await second.text == "There is no connection \"ask1\".")
            // The switch ends all at once.
            await app.agents.change { $0.areAgentsOn = false }
            #expect(app.agents.working.isEmpty)
            #expect(await one.call("connect", ["profile": "ask"]).text.contains("turned agents off"))
            #expect(await one.call("list_connections").text == "{\"connections\":[]}")
        }
    }

    // MARK: - Activity

    @Test func activityKeepsNoSecrets() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macrein-test-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await with([.always], log: Activity(folder: folder)) { world in
            let agent = await world.agent("one")
            #expect(await agent.call("connect", ["profile": "always"]).isError == false)
            _ = await agent.call("type_text", ["text": "hunter2"])
            _ = await agent.call("clipboard_set", ["text": "clip-secret"])
            for keys in ["z", "shift+z", "opt+z", "cmd+space"] { _ = await agent.call("key", ["keys": keys]) }
            _ = await agent.call("send_files", ["paths": ["/etc/hosts"]])
            _ = await agent.call("disconnect")
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let text = try String(contentsOf: files[0], encoding: .utf8)
        for secret in ["hunter2", "clip-secret", "secret", "⇧Z", "⌥Z", "127.0.0.1"] { #expect(!text.contains(secret), "\(secret)") }
        #expect(text.contains("Pressed ⌘ space") && text.contains("Typed text") && text.contains("Sent hosts"))
        #expect(try FileManager.default.attributesOfItem(atPath: files[0].path)[.posixPermissions] as? Int == 0o600)

        // It is there after a restart, without what is too old.
        try Data("{}\n".utf8).write(to: folder.appendingPathComponent("2020-01-01.jsonl"))
        let again = Activity(folder: folder)
        #expect(again.visits.count == 1 && again.visits[0].outcome == .finished && again.visits[0].actions == 7)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("2020-01-01.jsonl").path))
        again.clear()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: - Credentials and Macs from agents

    /// The Keychain says no.
    private final class Failing: ItemStore, @unchecked Sendable {
        let items = MemoryItems()
        var fails = false
        func load() throws -> [String: Data] { if fails { throw ToolError("no") } else { items.load() } }
        func save(_ data: Data, as name: String) throws { if fails { throw ToolError("no") } else { items.save(data, as: name) } }
        func remove(_ name: String) throws { if fails { throw ToolError("no") } else { items.remove(name) } }
    }

    @MainActor private final class Output { var all: [String] = [] }

    /// The marked values go through each path, and then all that came out is searched.
    @Test func noSecretComesOut() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macrein-test-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = Failing(), shared = Failing()
        let out = Output()
        // Long, so that there is time to stop it.
        let value = "MARKER" + String(repeating: "q", count: 400)
        try await with([.always], own: own, shared: shared, log: Activity(folder: folder)) { world in
            let app = world.app, agent = await world.agent("one"), id = try world.id("always")
            @MainActor func call(_ tool: String, _ arguments: [String: any Sendable] = [:]) async -> (text: String, isError: Bool) {
                let answer = await agent.call(tool, arguments)
                out.all.append("\(answer.text) \(answer.all)")
                return (answer.text, answer.isError)
            }
            let credential = Credential(name: "Test admin", note: "for tests", userName: "admin", value: Secret(value))
            try app.vault.save(credential, isShared: true)
            let typing: [String: any Sendable] = ["name": "Test admin", "part": "password"]
            #expect(await call("list_credentials").text.contains("Use connect first"))
            #expect(await call("type_credential", typing).text.contains("Use connect first"))
            #expect(await call("connect", ["profile": "always"]).isError == false)
            #expect(await call("list_credentials").text == "{\"credentials\":[]}", "Off until the person turns it on")
            #expect(await call("type_credential", typing).text.contains("no such credential"))
            try app.vault.save(CredentialRules(connections: [id], asksEachTime: false, isOn: true), for: credential.id)
            let list = await call("list_credentials").text
            #expect(list.contains("Test admin") && list.contains("for tests") && list.contains("admin"))

            // The user name, whole, and nothing behind it.
            #expect(await call("type_credential", ["name": "Test admin", "part": "user_name"]).text == "Typed. Return was not pressed.")
            #expect(await eventually { world.macs[0].received().count(of: self.key("n", false)) == 1 })
            #expect(world.macs[0].received().count(of: ClientMessage.keyEvent(downFlag: true, key: 0xFF0D).serialize()) == 0)

            // The person takes over in the middle.
            async let interrupted = call("type_credential", typing)
            #expect(await eventually { world.macs[0].received().count(of: self.key("q", true)) > 10 })
            await app.agents.takeControl(id)
            let stopped = await interrupted
            #expect(stopped.isError && stopped.text.contains("Paused by the person") && stopped.text.contains("A part of it"), "\(stopped.text)")
            #expect(!stopped.text.contains("characters") && stopped.text.rangeOfCharacter(from: .decimalDigits) == nil, "Not its length either")
            try await Task.sleep(for: .milliseconds(200))
            let keys = world.macs[0].received()
            #expect(keys.count(of: key("q", true)) < 400 && keys.count(of: key("q", true)) == keys.count(of: key("q", false)))
            #expect(await call("type_credential", typing).text.contains("Paused by the person"))
            await app.agents.giveBack(id)

            // Arguments that are wrong, also a password in the wrong place.
            _ = await call("type_credential", ["name": value, "part": "password"])
            _ = await call("type_credential", ["name": "Test admin", "part": value])
            _ = await call("type_credential", ["name": "Test admin", "part": "password", "extra": value])
            var mac: [String: any Sendable] = ["name": "new", "host": "127.0.0.1", "port": 1, "user": "u", "password": value]
            #expect(await call("add_connection", mac).isError, "Too long")
            mac["password"] = "MARKER-2"
            for (name, wrong) in [("port", value), ("read_only", value), ("session", value), ("host", "vnc://u:\(value)@h")] {
                #expect(await call("add_connection", mac.merging([name: wrong]) { $1 }).isError)
            }

            // The Keychain fails.
            (own.fails, shared.fails) = (true, true)
            #expect(await call("add_connection", mac).isError)
            #expect(app.vault.connections.count == 1)
            _ = await call("type_credential", ["name": "Test admin", "part": "user_name"])
            _ = await call("list_credentials")
            (own.fails, shared.fails) = (false, false)

            // Keys can't type it. The usual error would name the character.
            var odd = credential
            odd.value = Secret("MARKER😀")
            try app.vault.save(odd, isShared: true)
            #expect(await call("type_credential", typing).text.contains("can't type this credential"))

            #expect(await call("add_connection", mac).isError == false)
            mac["password"] = "MARKER-3"
            #expect(await call("add_connection", mac).text.contains("corrected"))
            #expect(app.vault.connections.first { $0.profile.name == "new" }?.password == Secret("MARKER-3"))
            _ = await call("connect", ["profile": "new"])
            _ = await call("accept_key", ["profile": "new", "fingerprint": "MARKER"])
            _ = await call("list_connections")
            var dumped = ""
            dump(app.agents.log.visits, to: &dumped)
            dump(app.vault.connections, to: &dumped)
            dump(app.vault.credentials, to: &dumped)
            dump(app.agents.rules.requests, to: &dumped)
            out.all += [dumped, "\(app.vault.connections)", app.problem ?? ""]
            #expect(dumped.contains("Added this Mac") && dumped.contains("Typed the user name of Test admin") && dumped.contains("Not finished"))
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(!files.isEmpty)
        for file in files { out.all.append(try String(contentsOf: file, encoding: .utf8)) }
        for text in out.all { #expect(!text.contains("MARKER") && !text.contains("qqq"), "\(text.prefix(300))") }
    }

    @Test func aPasswordIsTypedAfterAYes() async throws {
        try await with([.ask]) { world in
            let app = world.app, agent = await world.agent("one"), id = try world.id("ask")
            let credential = Credential(name: "Test admin", value: Secret("zyx"))
            try app.vault.save(credential, isShared: false)
            try app.vault.save(CredentialRules(connections: [id], isOn: true), for: credential.id)
            @MainActor func say(_ answer: AgentRules.Answer) async {
                #expect(await eventually { !app.agents.rules.requests.isEmpty })
                app.agents.answer(app.agents.rules.requests[0], answer)
            }
            async let connected = agent.call("connect", ["profile": "ask"])
            await say(.allow)
            #expect(await connected.isError == false)
            async let typed = agent.call("type_credential", ["name": "Test admin", "part": "password"])
            #expect(await eventually { !app.agents.rules.requests.isEmpty })
            #expect(world.macs[0].received().count(of: key("z", true)) == 0)
            await say(.allow)
            #expect(await typed.text == "Typed. Return was not pressed.")
            #expect(await eventually { world.macs[0].received().count(of: self.key("x", false)) == 1 })
            // A no is not the end of the visit.
            async let again = agent.call("type_credential", ["name": "Test admin", "part": "password"])
            await say(.deny)
            #expect(await again.text.contains("The person said no"))
            #expect(world.macs[0].received().count(of: key("z", true)) == 1)
            #expect(await agent.call("click", ["x": 1, "y": 1]).text == "Sent.")
            #expect(app.agents.log.visits.last?.outcome == nil)
            let texts = app.agents.log.visits.last?.entries.map(\.text) ?? []
            #expect(texts.count { $0 == "Typed Test admin" } == 1 && texts.contains("Did not type Test admin"), "\(texts)")
        }
        // Nobody is asked for what can't be done.
        try await with([.ask]) { world in
            let app = world.app, agent = await world.agent("one"), id = try world.id("ask")
            let credential = Credential(name: "c", value: Secret("zyx"))
            try app.vault.save(credential, isShared: false)
            try app.vault.save(CredentialRules(connections: [id], isOn: true), for: credential.id)
            async let connected = agent.call("connect", ["profile": "ask"])
            #expect(await eventually { !app.agents.rules.requests.isEmpty })
            app.agents.answer(app.agents.rules.requests[0], .allowViewOnly)
            #expect(await connected.isError == false)
            #expect(await agent.call("type_credential", ["name": "c", "part": "password"]).text.contains("look only"))
            #expect(app.agents.rules.requests.isEmpty)
        }
        try await with([.always]) { world in
            let app = world.app, agent = await world.agent("one"), id = try world.id("always")
            var mac = try #require(app.connection(id))
            mac.profile.readOnly = true
            try app.vault.save(mac)
            let credential = Credential(name: "c", value: Secret("zyx"))
            try app.vault.save(credential, isShared: false)
            try app.vault.save(CredentialRules(connections: [id], isOn: true), for: credential.id)
            #expect(await agent.call("connect", ["profile": "always"]).isError == false)
            #expect(await agent.call("type_credential", ["name": "c", "part": "password"]).isError)
            #expect(app.agents.rules.requests.isEmpty)
            #expect(world.macs[0].received().count(of: key("z", true)) == 0)
        }
    }

    /// Never, added again under another name and address.
    @Test func neverCanNotBeAddedAgain() async throws {
        try await with([.never]) { world in
            let app = world.app, agent = await world.agent("claude-code"), port = Int(world.macs[0].port)
            var added: [(String, String)] = []
            app.agents.hasAdded = { added.append(($0.profile.name, $1)) }
            var mac: [String: Any] = ["name": "again", "host": "127.0.0.1", "port": port, "user": "u", "password": "p"]
            #expect(await agent.call("add_connection", mac).text.contains("in the list already"))
            mac["host"] = "localhost"
            #expect(await agent.call("add_connection", mac).isError == false)
            #expect(added.map(\.0) == ["again"] && added.map(\.1) == ["Claude Code"])
            let id = try world.id("again"), fingerprint = KnownServers.fingerprint(ofKey: world.macs[0].publicKey)
            #expect(await agent.call("connect", ["profile": "again"]).isError, "Its key is not accepted")
            #expect(await agent.call("accept_key", ["profile": "again", "fingerprint": fingerprint]).text.contains("The person has to confirm"))
            #expect(await agent.call("connect", ["profile": "again"]).text.contains("The person has to confirm"))
            #expect(app.agents.working.isEmpty)
            // To look at it allows nothing yet.
            app.agents.review(id)
            #expect(app.connection(id)?.needsReview == true)
            #expect(await agent.call("add_connection", mac).text.contains("in the list already"), "No correction after the look")
            #expect(await agent.call("connect", ["profile": "again"]).text.contains("The person has to confirm"))
            await app.agents.keep(id, access: .never)
            #expect(app.connection(id)?.needsReview == false && app.connection(id)?.access == .never)
            #expect(await agent.call("connect", ["profile": "again"]).text.contains("There is no connection"))
        }
    }

    @Test func aNameCanNotLookLikeTheQuestion() async throws {
        try await with([.always]) { world in
            _ = await world.agent("x")
            let client = AgentClient(world.app.agents)
            client.setName("ok\u{202E}\n\n  Allowed   by you" + String(repeating: "!", count: 100))
            #expect(client.name.hasPrefix("ok Allowed by you!") && client.name.count == 40 && !client.name.contains("\n"))
            client.setName(" \n")
            #expect(client.name.hasPrefix("ok"), "An empty name changes nothing")
        }
    }
}

@Suite struct ClientSettingsTests {
    private static let relay = "/Applications/MacRein.app/Contents/Helpers/macrein"

    private func json(_ text: String) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) }

    @Test func onlyOurEntryChangesInJSON() throws {
        let text = """
            {
              "numStartups": 12, "ratio": 1.50, "url": "https:\\/\\/a.b/\\"c\\"",
              "projects": {"/a": {"mcpServers": {"macrein": {"command": "other"}}, "list": [1, {"x": "}"}]}},
              "mcpServers": {
                "other": {"command": "other", "args": ["mcp"]}
              },
              "last": null
            }

            """
        let change = try ClientApp.claudeCode.change(text, relay: Self.relay)
        #expect(change.old == nil && change.isNeeded)
        let line = "\n    \"macrein\": {\"command\": \"\(Self.relay)\"},"
        #expect(change.text == text.replacing("\"mcpServers\": {\n    \"other\"", with: "\"mcpServers\": {\(line)\n    \"other\""))
        // Again: nothing to do.
        #expect(try !ClientApp.claudeCode.change(change.text, relay: Self.relay).isNeeded)
    }

    @Test(arguments: ["", "{}", " { } ", "{\"a\":1}", "{\"mcpServers\":{}}", "{\"mcpServers\": {}, \"a\": \"}\"}", "{\n\t\"a\": [\"]\"]\n}"])
    func anyShapeOfJSON(_ text: String) throws {
        let change = try ClientApp.claudeCode.change(text, relay: Self.relay)
        let servers = try json(change.text)["mcpServers"] as? [String: [String: String]]
        #expect(servers == ["macrein": ["command": Self.relay]], "\(change.text)")
        if text.contains("\"a\"") { #expect(try json(change.text)["a"] != nil) }
    }

    @Test func anOldEntryIsShownAndReplaced() throws {
        let old = "{\"type\": \"stdio\", \"command\": \"/usr/local/bin/macrein\", \"args\": [], \"env\": {}}"
        let change = try ClientApp.claudeCode.change("{\"mcpServers\": {\"macrein\": \(old), \"b\": {}}}", relay: Self.relay)
        #expect(change.old == old && change.isNeeded)
        #expect(change.text == "{\"mcpServers\": {\"macrein\": {\"command\": \"\(Self.relay)\"}, \"b\": {}}}")
        let right = "{\"mcpServers\": {\"macrein\": {\"type\": \"stdio\", \"command\": \"\(Self.relay)\", \"args\": []}}}"
        #expect(try !ClientApp.claudeCode.change(right, relay: Self.relay).isNeeded)
    }

    @Test(arguments: ["{", "[]", "{\"mcpServers\": []}", "{\"mcpServers\": {}, \"mcpServers\": {}}", "{\"a\": 1} x", "// note\n{}"])
    func oddJSONIsNotTouched(_ text: String) { #expect(throws: ToolError.self) { try ClientApp.claudeCode.change(text, relay: Self.relay) } }

    @Test func onlyOurTableChangesInTOML() throws {
        let text = "model = \"x\"\n\n[mcp_servers.other]\ncommand = \"other\"\n"
        let change = try ClientApp.codex.change(text, relay: Self.relay)
        #expect(change.text == text + "\n[mcp_servers.macrein]\ncommand = \"\(Self.relay)\"\n")
        #expect(try !ClientApp.codex.change(change.text, relay: Self.relay).isNeeded)
        let old = "[mcp_servers.macrein]\ncommand = \"macrein\"\nargs = [\"a\"]\ntool_timeout_sec = 90\n\n[tools]\nx = 1\n"
        let replaced = try ClientApp.codex.change(old, relay: Self.relay)
        #expect(replaced.old?.contains("args") == true)
        #expect(replaced.text == "[mcp_servers.macrein]\ncommand = \"\(Self.relay)\"\ntool_timeout_sec = 90\n\n[tools]\nx = 1\n")
        #expect(try ClientApp.codex.change("", relay: Self.relay).text == "[mcp_servers.macrein]\ncommand = \"\(Self.relay)\"\n")
    }

    @Test(arguments: [
        "mcp_servers = { macrein = { command = \"x\" } }", "mcp_servers.macrein.command = \"x\"", "[ mcp_servers . macrein ]\n",
        "[mcp_servers.macrein]\nargs = [\n\"a\",\n]\n", "[mcp_servers.\"macrein\"]\n", "a = \"\"\"\n[mcp_servers.macrein]\n\"\"\"\n",
    ])
    func oddTOMLIsNotTouched(_ text: String) { #expect(throws: ToolError.self) { try ClientApp.codex.change(text, relay: Self.relay) } }

    /// On a copy in a temporary folder, never on the real one.
    @Test func theFileKeepsItsRightsAndItsLink() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macrein-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("real"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appendingPathComponent("real/.claude.json"), link = folder.appendingPathComponent(".claude.json")
        try Data("{\"a\": 1}".utf8).write(to: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        let file = try ClientFile(link, for: .claudeCode), shown = try ClientApp.claudeCode.change(file.read(), relay: Self.relay)
        // Claude Code writes something else meanwhile.
        try Data("{\"a\": 2}".utf8).write(to: real)
        try file.apply(shown, for: .claudeCode, relay: Self.relay)
        let after = try json(String(contentsOf: real, encoding: .utf8))
        #expect(after["a"] as? Int == 2 && after["mcpServers"] != nil)
        #expect(try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        // Somebody else has added macrein in another way: it is shown again first.
        try Data("{\"mcpServers\": {\"macrein\": {\"command\": \"other\"}}}".utf8).write(to: real)
        #expect(throws: ToolError.self) { try file.apply(shown, for: .claudeCode, relay: Self.relay) }
        #expect(throws: ToolError.self) { try ClientFile(folder.appendingPathComponent("other.json"), for: .claudeCode) }
    }
}
