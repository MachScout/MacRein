import Darwin
import Foundation
import MCP
import Testing
@testable import ScreenSharingCore

@Suite struct RelayTests {
    /// Holds what a listener has taken.
    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [T] = []
        var all: [T] { lock.withLock { _all } }
        func add(_ value: T) { lock.withLock { _all.append(value) } }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    /// The app's side, whose tools answer with their name and that of the client.
    private func listen(at place: AgentPlace, _ files: Box<any AgentFiles> = Box()) throws -> AgentListener {
        try AgentListener(at: place, check: { _ in }) { line in
            Task { @MainActor in
                await AgentServer.run(over: line, at: place, version: "2", files: { files.add($0) }) { tool, _, client in .text("\(tool) \(client ?? "")") }
            }
        }
    }

    @Test func callsGoThroughAndTheClientHasItsName() async throws {
        let place = AgentPlace.test()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let listener = try listen(at: place)
        defer { listener.stop() }
        let one = await TestAgent("one", at: place), two = await TestAgent("two", at: place)
        #expect(await one.call("status").text == "status one")
        #expect(await two.call("status").text == "status two")
        let tools = await one.ask("tools/list", [:]).all["tools"] as? [[String: Any]]
        #expect(tools?.contains { $0["name"] as? String == "list_connections" } == true)
        #expect(!Tools.all.contains { $0.name == "list_connections" }, "macrein alone has no list")

        let rights = try FileManager.default.attributesOfItem(atPath: place.folder.path)[.posixPermissions] as? Int
        let socket = try FileManager.default.attributesOfItem(atPath: place.socket.path)[.posixPermissions] as? Int
        #expect(rights == 0o700 && socket == 0o600)
        one.quit()
        #expect(await eventually { one.end == "" })
        #expect(await two.call("status").text == "status two")
    }

    @Test func aRelayStartsTheAppAndSaysWhenItCanNot() async throws {
        let place = AgentPlace.test()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let started = Box<AgentListener>()
        let agent = await TestAgent("one", at: place, startApp: { if let listener = try? self.listen(at: place) { started.add(listener) } })
        #expect(await agent.call("status").text == "status one")
        #expect(started.all.count == 1)
        started.all[0].stop()
    }

    /// The test program is not signed by us, so it is the false one on both sides.
    @Test func aFalseRelayAndAFalseAppAreRefused() async throws {
        let place = AgentPlace.test()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let lines = Box<AgentLine>()
        let strict = try AgentListener(at: place, check: Peer.isOurs(Peer.relay)) { lines.add($0) }
        let refused = await TestAgent("false", at: place)
        #expect(await eventually { refused.end != nil })
        #expect(refused.end?.contains("Agent Access") == true, "\(refused.end ?? "")")
        #expect(lines.all.isEmpty)
        strict.stop()

        // Nothing goes to a false app, also not that there is a client.
        let other = AgentPlace.test()
        defer { try? FileManager.default.removeItem(at: other.folder) }
        try FileManager.default.createDirectory(at: other.folder, withIntermediateDirectories: true)
        var address = try other.address()
        let fake = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fake) }
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fake, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        try #require(isBound && Darwin.listen(fake, 1) == 0)
        let heard = Box<Int>()
        Thread.detachNewThread {
            let client = accept(fake, nil, nil)
            var buffer = [UInt8](repeating: 0, count: 100)
            heard.add(read(client, &buffer, 100))
            close(client)
        }
        let agent = await TestAgent("one", at: other, check: Peer.isOurs(Peer.app))
        #expect(await eventually { agent.end != nil && !heard.all.isEmpty })
        #expect(agent.end?.contains("is not com.machscout.macrein.app") == true, "\(agent.end ?? "")")
        #expect(heard.all == [0])
    }

    @Test func anotherVersionIsToldToRestart() async throws {
        let place = AgentPlace.test()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let listener = try listen(at: place)
        defer { listener.stop() }
        let line = try AgentLine(connectingTo: place)
        try line.write(.hello, AgentLine.Hello(version: 99))
        #expect(try line.readHello().problem?.contains("Restart") == true)
        #expect(try line.read() == nil)
        // Somebody who begins with something else is not served.
        let odd = try AgentLine(connectingTo: place)
        try odd.write(.mcp, Data("{}".utf8))
        #expect(try odd.read() == nil)
    }

    @Test func aSecondAppDoesNotTakeTheSocket() async throws {
        let place = AgentPlace.test()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let first = try listen(at: place)
        #expect(throws: ToolError.self) { try listen(at: place) }
        #expect(await TestAgent("one", at: place).call("status").text == "status one")
        first.stop()
        var second: AgentListener?
        #expect(await eventually {
            if second == nil { second = try? listen(at: place) }
            return second != nil
        })
        second?.stop()
    }

    @Test func onlyThePlaceMakesARelay() {
        func app(_ path: String) -> String? { Relay.application(of: URL(fileURLWithPath: path))?.lastPathComponent }
        #expect(app("/Applications/MacRein.app/Contents/Helpers/macrein") == "MacRein.app")
        #expect(app("/usr/local/bin/macrein") == nil && app("/a/Helpers/macrein") == nil && app("/a/Contents/Helpers/macrein") == nil)
    }

    // MARK: - Files

    /// The files of a client: `body` gets the app's side and a folder with a
    /// file, a folder and a link.
    private func withFiles(_ body: (any AgentFiles, AgentPlace, URL) async throws -> Void) async throws {
        let place = AgentPlace.test(), files = Box<any AgentFiles>()
        let mine = FileManager.default.temporaryDirectory.appendingPathComponent("macrein-test-\(UUID())", isDirectory: true)
        defer { for folder in [place.folder, mine] { try? FileManager.default.removeItem(at: folder) } }
        try FileManager.default.createDirectory(at: mine.appendingPathComponent("folder"), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: mine.appendingPathComponent("one.txt"))
        try Data("two".utf8).write(to: mine.appendingPathComponent("folder/two.txt"))
        try FileManager.default.createSymbolicLink(at: mine.appendingPathComponent("link"), withDestinationURL: mine.appendingPathComponent("one.txt"))
        let listener = try listen(at: place, files)
        defer { listener.stop() }
        let agent = await TestAgent("one", at: place)
        try await body(try #require(files.all.first), place, mine)
        agent.quit()
        #expect(await eventually { agent.end != nil })
    }

    @Test func theRelayBringsFilesAndTakesThemAway() async throws {
        try await withFiles { files, place, mine in
            let taken = try await files.take([mine.appendingPathComponent("one.txt"), mine.appendingPathComponent("folder")])
            #expect(taken.map(\.lastPathComponent) == ["one.txt", "folder"])
            #expect(taken.allSatisfy { $0.path.hasPrefix(place.files.path) })
            #expect(try String(contentsOf: taken[1].appendingPathComponent("two.txt"), encoding: .utf8) == "two")
            await files.done()
            #expect(try FileManager.default.contentsOfDirectory(atPath: place.files.path).isEmpty)

            func received() throws -> URL {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macrein-test-\(UUID())", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("new".utf8).write(to: folder.appendingPathComponent("one.txt"))
                return folder.appendingPathComponent("one.txt")
            }
            // Nothing is replaced, as before.
            let there = try await files.put([received()], into: mine)
            #expect(there.map(\.lastPathComponent) == ["one 2.txt"])
            #expect(try String(contentsOf: mine.appendingPathComponent("one.txt"), encoding: .utf8) == "one")
            let anywhere = try await files.put([received()], into: nil)
            #expect(try String(contentsOf: anywhere[0], encoding: .utf8) == "new")
            await files.done()
            #expect(try FileManager.default.contentsOfDirectory(atPath: place.files.path).isEmpty)
            try FileManager.default.removeItem(at: anywhere[0].deletingLastPathComponent())
        }
    }

    @Test func theRelayRefusesWhatItCanNotRead() async throws {
        try await withFiles { files, _, mine in
            func problem(_ work: () async throws -> Void) async -> String {
                do { try await work() } catch { return error.localizedDescription }
                return "none"
            }
            #expect(await problem { _ = try await files.take([mine.appendingPathComponent("missing")]) }.contains("There is no file"))
            #expect(await problem { _ = try await files.take([mine.appendingPathComponent("link")]) }.contains("symbolic link"))
            #expect(await problem { try await files.checkFolder(mine.appendingPathComponent("one.txt")) }.contains("There is no folder"))
        }
    }

    @Test func aCallCanNotLeaveItsFolder() {
        let place = AgentPlace.test()
        for work in [
            FileRequest.Work.put(["../x"], call: UUID().uuidString, into: nil), .put([".."], call: UUID().uuidString, into: nil),
            .put(["x"], call: "../..", into: nil), .take(["/etc/hosts"], call: "../x"),
        ] { #expect(FileRequest(number: 1, work: work).run(at: place).problem != nil) }
    }

    @Test func filesEndWithTheClient() async throws {
        let place = AgentPlace.test(), files = Box<any AgentFiles>()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let listener = try listen(at: place, files)
        defer { listener.stop() }
        let agent = await TestAgent("one", at: place)
        let mine = try #require(files.all.first)
        agent.quit()
        #expect(await eventually { agent.end != nil })
        await #expect(throws: ToolError.self) { try await mine.checkFolder(URL(fileURLWithPath: "/")) }
    }
}

@Suite struct ShortcutNameTests {
    @Test(arguments: [
        ("cmd+space", "⌘ space"), ("ctrl+cmd+q", "⌃⌘Q"), ("shift+cmd+4", "⇧⌘4"), ("opt+cmd+esc", "⌥⌘ escape"), ("ctrl+left", "⌃ left"),
        ("a", nil), ("shift+a", nil), ("opt+a", nil), ("return", nil), ("shift+opt+5", nil),
    ])
    func onlyShortcutsAreNamed(_ keys: String, _ name: String?) throws {
        #expect(try KeyCombination(parsing: keys).shortcutName == name)
    }
}
