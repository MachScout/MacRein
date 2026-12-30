import Foundation
import MCP
import RFBProtocol
import RFBTransport
import Testing
@testable import ScreenSharingCore

/// One session, with an agent and a person. The Mac keeps what it receives.
@MainActor @Suite(.serialized) struct RemoteSessionTests {
    private let agent = UUID()

    @MainActor private final class Moment {
        var now = ContinuousClock.now
    }

    private func with(
        _ first: LocalMac.Part = .records, _ next: LocalMac.Part? = nil, moment: Moment? = nil,
        _ body: (RemoteSession, LocalMac) async throws -> Void
    ) async throws {
        let mac = try next.map { try LocalMac(first, $0) } ?? LocalMac(first)
        defer { mac.stop() }
        let session = moment.map { moment in RemoteSession(now: { MainActor.assumeIsolated { moment.now } }) } ?? RemoteSession()
        try await connect(session, mac)
        try session.agentJoins(agent)
        try await body(session, mac)
        await session.disconnect()
    }

    private func connect(_ session: RemoteSession, _ mac: LocalMac) async throws {
        let key = mac.publicKey
        try await session.connect(.console) {
            .init(profile: Profile(name: "mac", host: "127.0.0.1", port: mac.port, user: "me"), password: "secret") {
                guard $0 == key else { throw ToolError("another key") }
            }
        }
    }

    private func error(_ work: () async throws -> Void) async -> String {
        do { try await work() } catch let error as ToolError { return error.message } catch { return "other: \(error)" }
        return "none"
    }

    /// The last bytes are still on their way when a call is over.
    private func eventually(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 50) where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    private static func key(_ keysym: UInt32, _ down: Bool) -> Data {
        ClientMessage.keyEvent(downFlag: down, key: keysym).serialize()
    }
    private static func pointer(_ buttons: UInt8, _ x: UInt16, _ y: UInt16) -> Data {
        ClientMessage.pointerEvent(buttonMask: buttons, x: x, y: y).serialize()
    }
    private static func interval(_ milliseconds: Int32) -> Data {
        ClientMessage.appleAutoFramebufferUpdate(intervalMilliseconds: milliseconds, x: 0, y: 0, width: 8, height: 8).serialize()
    }

    private let paused = "Paused by the person. Try again later."
    private let move = Command.move(PixelPoint(x: 3, y: 3))

    @Test func takingControlInTheMiddleOfADragLetsGoOfTheButton() async throws {
        try await with { session, mac in
            let drag = Task { @MainActor in
                await error {
                    _ = try await session.perform(.drag(
                        from: PixelPoint(x: 0, y: 0), to: PixelPoint(x: 7, y: 7), button: .left, milliseconds: 10_000), for: agent)
                }
            }
            #expect(await eventually { mac.received().count(of: Data([5, 1])) > 5 })
            session.personPointer(buttons: 0, x: 6, y: 1)
            let start = ContinuousClock.now
            await session.takeControl()
            #expect(session.control == .person)
            #expect(ContinuousClock.now - start < .seconds(1))
            #expect(await drag.value == paused)
            // After the last event with the button down comes one with it up,
            // before the person has moved anything.
            #expect(await eventually {
                let received = mac.received()
                guard let down = received.range(of: Data([5, 1]), options: .backwards) else { return false }
                return received[down.upperBound...].range(of: Data([5, 0])) != nil
            })
            session.personPointer(buttons: 0, x: 7, y: 2)
            #expect(await eventually { mac.received().count(of: Self.pointer(0, 7, 2)) == 1 })
            #expect(mac.received().count(of: Self.pointer(0, 6, 1)) == 0, "Input without control goes nowhere")
        }
    }

    @Test func aLongTextStopsBetweenTwoCharacters() async throws {
        try await with { session, mac in
            let text = Task { @MainActor in
                await error { _ = try await session.perform(.typeText(Array(repeating: 0x61, count: 2000)), for: agent) }
            }
            #expect(await eventually { mac.received().count(of: Self.key(0x61, true)) >= 10 })
            await session.pause()
            let message = await text.value
            let typed = try #require(message.split(separator: " ").compactMap { Int($0) }.first)
            #expect(message == "Paused by the person after \(typed) of 2000 characters were typed. Try again later.")
            #expect(typed < 2000)
            #expect(await eventually { mac.received().count(of: Self.key(0x61, false)) == typed })
            #expect(mac.received().count(of: Self.key(0x61, true)) == typed)
        }
    }

    @Test func whileThePersonHasControlTheAgentGetsNothing() async throws {
        try await with { session, mac in
            await session.personJoins()
            await session.takeControl()
            for command: Command in [
                move, .status, .clipboardGet, .clipboardSet("a"), .getFiles(paths: ["/a"], folder: nil),
                .screenshot(region: nil, scale: 1, format: .png),
            ] {
                #expect(await error { _ = try await session.perform(command, for: agent) } == paused)
            }
            // What the person holds is let go before the agent goes on.
            session.personKey(0xFFE1, down: true)
            await session.giveBackControl()
            #expect(session.control == .agent)
            #expect(await error { _ = try await session.perform(move, for: agent) } == "none")
            #expect(await eventually { mac.received().count(of: Self.pointer(0, 3, 3)) == 1 })
            let received = mac.received()
            let up = try #require(received.range(of: Self.key(0xFFE1, false)))
            #expect(try #require(received.range(of: Self.pointer(0, 3, 3))).lowerBound >= up.upperBound)
            // Closing the window with control leaves the agent paused.
            await session.takeControl()
            await session.personLeaves()
            #expect(session.control == .paused)
            #expect(await error { _ = try await session.perform(move, for: agent) } == paused)
        }
    }

    @Test func aReadThatWasRunningIsNotAnswered() async throws {
        try await with { session, mac in
            let read = Task { @MainActor in await error { _ = try await session.perform(.clipboardGet, for: agent) } }
            try await Task.sleep(for: .milliseconds(300))
            let start = ContinuousClock.now
            await session.takeControl()
            #expect(await read.value == paused)
            #expect(ContinuousClock.now - start < .seconds(1))
        }
    }

    @Test func stopSendsTheAgentAway() async throws {
        try await with { session, mac in
            await session.personJoins()
            let text = Task { @MainActor in
                await error { _ = try await session.perform(.typeText(Array(repeating: 0x61, count: 2000)), for: agent) }
            }
            #expect(await eventually { mac.received().count(of: Self.key(0x61, true)) >= 10 })
            await session.stop()
            let message = await text.value
            #expect(message.hasPrefix("Stopped by the person after "))
            #expect(session.control == .stopped)
            #expect(session.agent == nil)
            #expect(await error { _ = try await session.perform(move, for: agent) }.contains("Use connect first"))
            // The person can go on alone, and a new agent does not take over.
            await session.takeControl()
            session.personPointer(buttons: 0, x: 5, y: 5)
            #expect(await eventually { mac.received().count(of: Self.pointer(0, 5, 5)) == 1 })
            let other = UUID()
            try session.agentJoins(other)
            #expect(session.control == .person)
            #expect(await error { _ = try await session.perform(move, for: other) } == paused)
        }
    }

    @Test func stopWithoutAViewerEndsTheConnection() async throws {
        try await with { session, _ in
            await session.stop()
            #expect(session.profile == nil)
            #expect(session.control == .stopped)
        }
    }

    @Test func oneAgentAtATime() async throws {
        try await with { session, _ in
            let other = UUID()
            #expect(await error { try session.agentJoins(other) }.contains("Another agent"))
            #expect(await error { _ = try await session.perform(move, for: other) }.contains("Use connect first"))
            await session.personJoins()
            await session.agentLeaves(other)
            #expect(session.agent == agent)
            await session.agentLeaves(agent)
            #expect(session.profile != nil, "The person still watches")
            try session.agentJoins(other, viewOnly: true)
            #expect(await error { _ = try await session.perform(move, for: other) }.contains("look only"))
            #expect(await error { _ = try await session.perform(.status, for: other) } == "none")
            await session.personLeaves()
            await session.agentLeaves(other)
            #expect(session.profile == nil)
        }
    }

    @Test func anAgentIsIdleAfter30Seconds() async throws {
        let moment = Moment()
        try await with(moment: moment) { session, _ in
            _ = try await session.perform(.status, for: agent)
            moment.now += .seconds(29)
            #expect(!session.isAgentIdle)
            moment.now += .seconds(1)
            #expect(session.isAgentIdle)
            await session.pause()
            #expect(!session.isAgentIdle)
            await session.giveBackControl()
            _ = try await session.perform(.status, for: agent)
            #expect(!session.isAgentIdle)
        }
    }

    /// What the session keeps, and what the Mac is asked for.
    @Test func aReconnectKeepsTheRateOfAViewer() async throws {
        try await with(.records, .records) { session, mac in
            #expect(await eventually { mac.received().count(of: Self.interval(200)) > 0 })
            #expect(session.limitOfPictures == 10)
            await session.personJoins()
            #expect(session.limitOfPictures == 60)
            #expect(await eventually { mac.received().count(of: Self.interval(0)) > 0 })
            // Longer than the pause for an agent alone.
            try await Task.sleep(for: .seconds(4))
            #expect(mac.received().count(of: Self.interval(-1)) == 0)

            mac.hangUp()
            #expect(await eventually(20) { mac.received(2).count(of: Self.interval(0)) > 0 })
            #expect(mac.received(2).count(of: Self.interval(200)) == 0)
            #expect(session.limitOfPictures == 60)

            await session.personLeaves()
            #expect(session.limitOfPictures == 10)
            #expect(await eventually { mac.received(2).count(of: Self.interval(200)) > 0 })
            #expect(await eventually { mac.received(2).count(of: Self.interval(-1)) > 0 })
            // Somebody who comes during the pause gets the live picture too.
            let before = mac.received(2).count(of: Self.interval(0))
            await session.personJoins()
            #expect(await eventually { mac.received(2).count(of: Self.interval(0)) > before })
        }
    }

    @Test func aTransferGoesOnDuringAPauseAndEndsAtStop() async throws {
        try await with { session, _ in
            await session.personJoins()
            var isDone = false
            let copy = Task { @MainActor in
                defer { isDone = true }
                return await error { _ = try await session.perform(.getFiles(paths: ["/tmp/a"], folder: nil), for: agent) }
            }
            try await Task.sleep(for: .milliseconds(500))
            let start = ContinuousClock.now
            await session.takeControl()
            #expect(ContinuousClock.now - start < .seconds(1), "A change of control does not wait for files")
            #expect(session.control == .person)
            try await Task.sleep(for: .seconds(1))
            #expect(!isDone)
            await session.stop()
            #expect(await copy.value.contains("it was cancelled"))
        }
    }

    // MARK: - What only the person does

    @Test func aReadOnlyMacTakesNothingFromThePerson() async throws {
        let mac = try LocalMac(.records), key = mac.publicKey
        defer { mac.stop() }
        let session = RemoteSession()
        await session.personJoins()
        try await session.connect(.console) {
            .init(profile: Profile(name: "mac", host: "127.0.0.1", port: mac.port, user: "me", readOnly: true), password: "secret") {
                guard $0 == key else { throw ToolError("another key") }
            }
        }
        await session.takeControl()
        #expect(!session.personMayAct && session.isEncrypted)
        let before = mac.received().count(of: Data([5]))
        session.personKey(0x61, down: true)
        session.personPointer(buttons: 1, x: 1, y: 1)
        #expect(await error { try await session.personPress(KeyCombination(parsing: "cmd+q")) } == "This Mac is read-only.")
        #expect(await error { try await session.personType("a") } == "This Mac is read-only.")
        #expect(await error { try await session.personSetClipboard("a") } == "This Mac is read-only.")
        #expect(await error { _ = try session.personSends([URL(fileURLWithPath: "/etc/hosts")]) } == "This Mac is read-only.")
        try await Task.sleep(for: .milliseconds(300))
        #expect(mac.received().count(of: Self.key(0x61, true)) == 0 && mac.received().count(of: Data([5])) == before)
        await session.disconnect()
        #expect(session.link == .none)
    }

    @Test func aPersonTypesUntilControlIsLost() async throws {
        try await with { session, mac in
            #expect(await error { try await session.personType("a") } == "Take control first.")
            await session.personJoins()
            await session.takeControl()
            let text = Task { @MainActor in await error { try await session.personType(String(repeating: "a", count: 2000)) } }
            #expect(await eventually { mac.received().count(of: Self.key(0x61, true)) >= 5 })
            await session.giveBackControl()
            #expect(await text.value == "Take control first.")
            // The last ones are still on their way.
            #expect(await eventually {
                let received = mac.received(), typed = received.count(of: Self.key(0x61, true))
                return typed < 2000 && received.count(of: Self.key(0x61, false)) == typed
            })
        }
    }

    @Test func aShortcutEndsWhenControlIsLost() async throws {
        try await with { session, mac in
            await session.personJoins()
            await session.takeControl()
            let press = Task { @MainActor in await error { try await session.personPress(KeyCombination(parsing: "cmd+q")) } }
            #expect(await eventually { mac.received().count(of: Self.key(0xFFEB, true)) == 1 || mac.received().count(of: Self.key(0xFFE9, true)) == 1 })
            await session.giveBackControl()
            #expect(await press.value == "Take control first.")
            try await Task.sleep(for: .milliseconds(300))
            // Not one key more after the change, and each is up once.
            for key: UInt32 in [0xFFEB, 0xFFE9, 0x71] {
                #expect(mac.received().count(of: Self.key(key, true)) == mac.received().count(of: Self.key(key, false)))
            }
        }
    }

    @Test func leavingTheWindowLetsGoOfEverything() async throws {
        try await with { session, mac in
            await session.personJoins()
            await session.takeControl()
            session.personKey(0xFFE1, down: true)
            session.personPointer(buttons: 4, x: 2, y: 5)
            session.personLetsGo()
            #expect(await eventually {
                mac.received().count(of: Self.key(0xFFE1, false)) == 1 && mac.received().count(of: Self.pointer(0, 2, 5)) == 1
            })
        }
    }

    @Test func aReasonForEachFailure() {
        func reason(_ last: VNCProtocolError? = nil, refused: Bool = false, known: Bool = true, late: Bool = false) -> RemoteSession.Failure {
            .init(ToolError("text"), last, isKeyRefused: refused, isKeyKnown: known, ranOutOfTime: late)
        }
        #expect(reason(refused: true, late: true) == .key)
        #expect(reason(.authenticationFailed("x")) == .login)
        #expect(reason(.encryptionRefused("x")) == .notSafe("x"))
        #expect(reason(known: false, late: true) == .noAnswer("text"))
        #expect(reason(late: true) == .time)
        #expect(reason() == .other("text"))
    }

    // MARK: - A dead line

    /// A line that stops taking anything and does not say so. Nothing ends a
    /// write there, not even closing it.
    private actor DeadLine: RFBConnection {
        private let base: TCPConnection
        private var isDead = false
        init(_ host: String, _ port: UInt16) { base = TCPConnection(host: host, port: port) }
        func die() { isDead = true }
        func send(_ data: Data) async throws {
            if isDead { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
            try await base.send(data)
        }
        func connect() async throws { try await base.connect() }
        func read(exactly count: Int) async throws -> Data { try await base.read(exactly: count) }
        func read(upTo count: Int) async throws -> Data { try await base.read(upTo: count) }
        func close() async { await base.close() }
        func setDisconnectHandler(_ handler: (@Sendable (VNCProtocolError) -> Void)?) async { await base.setDisconnectHandler(handler) }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [DeadLine] = []
        func add(_ host: String, _ port: UInt16) -> DeadLine {
            let line = DeadLine(host, port)
            lock.withLock { all.append(line) }
            return line
        }
        func die() async { for line in lock.withLock({ all }) { await line.die() } }
    }

    /// `work` gets a session whose agent waits for a click that never goes out.
    private func withDeadLine(isWatched: Bool = false, _ work: (RemoteSession, Task<String, Never>) async throws -> Void) async throws {
        let mac = try LocalMac(.records), lines = Lines()
        defer { mac.stop() }
        let session = RemoteSession()
        session.makeConnection = { lines.add($0, $1) }
        try await connect(session, mac)
        try session.agentJoins(agent)
        if isWatched { await session.personJoins() }
        await lines.die()
        let click = Task { @MainActor in await error { _ = try await session.perform(move, for: agent) } }
        try await Task.sleep(for: .milliseconds(200))
        try await work(session, click)
    }

    private func isQuick(_ work: @escaping @MainActor () async -> Void) async -> Bool {
        var isDone = false
        Task { @MainActor in
            await work()
            isDone = true
        }
        return await eventually(1.5) { isDone }
    }

    @Test(.timeLimit(.minutes(1))) func aLoginThatWasCancelledLeavesTheNextOneAlone() async throws {
        let mac = try LocalMac(.records), session = RemoteSession(), hasBegun = AsyncStream.makeStream(of: Void.self)
        defer { mac.stop() }
        let first = Task {
            try await session.connect(.console) {
                .init(profile: Profile(name: "mac", host: "127.0.0.1", port: mac.port, user: "me"), password: "secret") { _ in
                    hasBegun.continuation.finish()
                    // Does not hear that it is cancelled, as when a Mac asks its user.
                    await Task.detached { try? await Task.sleep(for: .seconds(4)) }.value
                }
            }
        }
        for await _ in hasBegun.stream {}
        first.cancel()
        await session.disconnect()
        try await connect(session, mac)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(session.link == .connected && session.isEncrypted)
        await session.disconnect()
    }

    @Test(.timeLimit(.minutes(1))) func stopDoesNotWaitForADeadLine() async throws {
        try await withDeadLine { session, click in
            #expect(await isQuick { await session.stop() })
            #expect(session.control == .stopped && session.profile == nil && session.agent == nil)
            let answer = await click.value
            #expect(answer.contains("Stopped by the person") || answer.contains("no connection"), "\(answer)")
        }
    }

    @Test(.timeLimit(.minutes(1))) func anAgentLeavesADeadLine() async throws {
        try await withDeadLine { session, click in
            #expect(await isQuick { await session.agentLeaves(agent) })
            #expect(session.profile == nil && session.agent == nil)
            #expect(await click.value.contains("no connection"))
        }
    }

    /// Control is only told when it is so, but Stop always works.
    @Test(.timeLimit(.minutes(1))) func controlOfADeadLineIsNotToldTooEarlyAndStopEndsTheWait() async throws {
        try await withDeadLine(isWatched: true) { session, click in
            var isTaken = false
            Task { @MainActor in
                await session.takeControl()
                isTaken = true
            }
            try await Task.sleep(for: .milliseconds(1500))
            #expect(!isTaken && session.control == .agent)
            #expect(await isQuick { await session.stop() })
            #expect(await eventually(1) { isTaken })
            #expect(session.control == .stopped && session.agent == nil)
            #expect(await click.value.contains("Stopped by the person"))
            #expect(await isQuick { await session.personLeaves() })
            #expect(session.profile == nil)
        }
    }

    // MARK: - Read-only

    @Test(.timeLimit(.minutes(1))) func aReadOnlyMacTakesNoInputFromAnybody() async throws {
        let mac = try LocalMac(.records), key = mac.publicKey
        defer { mac.stop() }
        let session = RemoteSession()
        try await session.connect(.console) {
            .init(profile: Profile(name: "mac", host: "127.0.0.1", port: mac.port, user: "me", readOnly: true), password: "secret") {
                guard $0 == key else { throw ToolError("another key") }
            }
        }
        try session.agentJoins(agent)
        for command: Command in [
            move, .typeText([0x61]), .clipboardSet("a"), .sendFiles([URL(fileURLWithPath: "/etc/hosts")], folder: nil),
        ] {
            #expect(await error { _ = try await session.perform(command, for: agent) }.contains("read-only"))
        }
        #expect(await error { _ = try await session.perform(.status, for: agent) } == "none")
        await session.personJoins()
        await session.takeControl()
        #expect(session.control == .person)
        session.personKey(0x61, down: true)
        session.personPointer(buttons: 1, x: 1, y: 1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(mac.received().count(of: Self.key(0x61, true)) == 0)
        #expect(mac.received().count(of: Self.pointer(1, 1, 1)) == 0 && mac.received().count(of: Self.pointer(0, 3, 3)) == 0)
        await session.disconnect()
    }
}
