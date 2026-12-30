import Foundation
import MCP
import os

/// `macrein` inside MacRein.app: it passes the messages of its MCP client on to
/// the app, and works with files for it. It has no password and connects to no
/// Mac. The client can read and write what the relay can, so it adds no rights.
public struct Relay: Sendable {
    /// Codex gives a server 10 s to start.
    static let secondsToStart = 9.0
    private let place: AgentPlace
    private let check: Peer.Check
    private let startApp: @Sendable () -> Void
    private let input: Int32
    private let output: Int32

    public init(at place: AgentPlace, check: @escaping Peer.Check, input: Int32 = 0, output: Int32 = 1, startApp: @escaping @Sendable () -> Void) {
        (self.place, self.check, self.startApp, self.input, self.output) = (place, check, startApp, input, output)
    }

    /// The application around this program, if it lies inside of one.
    public static func application(of program: URL) -> URL? {
        let app = program.resolvingSymlinksInPath().deletingLastPathComponent() // Helpers
        let contents = app.deletingLastPathComponent(), bundle = contents.deletingLastPathComponent()
        guard app.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents", bundle.pathExtension == "app" else { return nil }
        return bundle
    }

    /// Returns when one of the two is gone. Before that it holds its thread.
    public func run() throws {
        let line: AgentLine
        do { line = try open() } catch {
            answer(with: error)
            throw error
        }
        let isOver = OSAllocatedUnfairLock(initialState: false)
        defer { isOver.withLock { $0 = true } }
        Thread.detachNewThread { [input] in
            var lines = Lines(input)
            while let message = lines.next() {
                guard !message.isEmpty else { continue }
                do { try line.write(.mcp, message) } catch { return line.end() }
            }
            // The app ends its session and then this line. It must not take for ever.
            line.endSending()
            sleep(3)
            if !isOver.withLock({ $0 }) { line.end() }
        }
        while let (kind, content) = try line.read() {
            switch AgentLine.Kind(rawValue: kind) {
            case .mcp: try writeAll(content + [10], to: output)
            case .files:
                guard let request = try? JSONDecoder().decode(FileRequest.self, from: content) else { continue }
                // A long copy must not hold up the messages.
                Thread.detachNewThread { [place] in try? line.write(.files, request.run(at: place)) }
            // From a newer app.
            case .hello, nil: continue
            }
        }
    }

    private func open() throws -> AgentLine {
        let line = try connect()
        try line.check(check)
        do {
            try line.write(.hello, AgentLine.Hello())
            let hello = try line.readHello()
            if let problem = hello.problem { throw ToolError(problem) }
            guard hello.version == AgentLine.Hello.currentVersion else {
                throw ToolError("MacRein.app has another version than this macrein. Restart the program that uses it.")
            }
        } catch let error as ToolError where !error.message.hasPrefix("The other end") && !error.message.hasPrefix("The connection") {
            throw error
        } catch {
            throw ToolError("""
                MacRein.app did not take this macrein. It takes only the one inside of itself: use the path that \
                MacRein shows under Agent Access.
                """)
        }
        return line
    }

    private func connect() throws -> AgentLine {
        if let line = try? AgentLine(connectingTo: place) { return line }
        startApp()
        let end = ContinuousClock.now + .seconds(Self.secondsToStart)
        while true {
            do { return try AgentLine(connectingTo: place) } catch {
                guard ContinuousClock.now < end else {
                    throw ToolError("MacRein.app did not start or does not wait for agents. Open it and look at Agent Access.")
                }
                usleep(20_000)
            }
        }
    }

    /// So that the client can show the reason and not only that the server ended.
    private func answer(with error: any Error) {
        struct Request: Decodable { let id: ID? }
        struct Failure: Encodable {
            struct Reason: Encodable { let code = -32000; let message: String }
            let jsonrpc = "2.0"
            let id: ID
            let error: Reason
        }
        var lines = Lines(input)
        while let message = lines.next() {
            guard let id = (try? JSONDecoder().decode(Request.self, from: message))?.id else { continue }
            guard let answer = try? JSONEncoder().encode(Failure(id: id, error: .init(message: error.localizedDescription))) else { return }
            return (try? writeAll(answer + [10], to: output)) ?? ()
        }
    }

    /// The lines of a file, without their ends.
    private struct Lines {
        private let file: Int32
        private var rest = Data()
        init(_ file: Int32) { self.file = file }

        mutating func next() -> Data? {
            var searched = 0
            while true {
                if let end = rest.dropFirst(searched).firstIndex(of: 10) {
                    let line = rest[..<end]
                    rest = Data(rest[(end + 1)...])
                    return Data(line)
                }
                searched = rest.count
                guard rest.count <= AgentLine.maxFrame else { return nil }
                var buffer = [UInt8](repeating: 0, count: 65_536)
                let got = read(file, &buffer, buffer.count)
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { return nil }
                rest += buffer[..<got]
            }
        }
    }
}

/// The app's side of one client: an MCP server over the line of its relay.
@MainActor
public enum AgentServer {
    /// Returns when the client is gone. `call` gets the name that the client
    /// gives itself.
    public static func run(
        over line: AgentLine, at place: AgentPlace, version: String,
        files made: (any AgentFiles) -> Void,
        call: @escaping @MainActor (_ tool: String, _ arguments: [String: Value], _ client: String?) async -> CallTool.Result
    ) async {
        let files = RelayFiles(at: place, over: line)
        made(files)
        let (ours, its) = InMemoryTransport.makePair()
        let server = Server(name: "macrein", version: version)
        for tool in Tools.ofApp {
            await server.addTool(tool) { arguments, context in await call(tool.name, arguments, context.clientInfo?.name) }
        }
        let (messages, sink) = AsyncStream.makeStream(of: Data.self)
        Thread.detachNewThread {
            while let (kind, content) = try? line.read() {
                switch AgentLine.Kind(rawValue: kind) {
                case .mcp: sink.yield(content)
                case .files: files.answered(content)
                case .hello, nil: continue
                }
            }
            files.end()
            sink.finish()
        }
        do {
            try await ours.connect()
            try await server.start(transport: its)
            let answers = Task {
                for try await message in await ours.receive() { try await line.send(.mcp, message) }
            }
            for await message in messages { try await ours.send(message) }
            answers.cancel()
        } catch {}
        line.end()
        await ours.disconnect()
        await server.stop()
    }
}
