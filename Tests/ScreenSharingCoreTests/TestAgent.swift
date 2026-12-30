import Foundation
@testable import ScreenSharingCore

/// An MCP client with a real relay, over pipes, as an AI app starts one.
final class TestAgent: @unchecked Sendable {
    struct Answer { let text: String, isError: Bool, all: [String: Any] }

    private let toRelay = Pipe(), fromRelay = Pipe()
    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Answer, Never>] = [:]
    private var last = 0
    private var _end: String?
    /// How the relay ended: "" for the usual way, else its error.
    var end: String? { lock.withLock { _end } }

    init(_ name: String, at place: AgentPlace, check: @escaping Peer.Check = { _ in }, startApp: @escaping @Sendable () -> Void = {}) async {
        let relay = Relay(
            at: place, check: check, input: toRelay.fileHandleForReading.fileDescriptor, output: fromRelay.fileHandleForWriting.fileDescriptor,
            startApp: startApp)
        Thread.detachNewThread { [self] in
            var end = ""
            do { try relay.run() } catch { end = error.localizedDescription }
            lock.withLock { _end = end }
            try? fromRelay.fileHandleForWriting.close()
        }
        Thread.detachNewThread { [self] in
            var rest = Data()
            while case let data = fromRelay.fileHandleForReading.availableData, !data.isEmpty {
                rest += data
                while let line = rest.firstIndex(of: 10) {
                    take(Data(rest[..<line]))
                    rest = Data(rest[(line + 1)...])
                }
            }
            let all = lock.withLock { defer { waiting = [:] }; return waiting.values.map { $0 } }
            all.forEach { $0.resume(returning: Answer(text: "gone", isError: true, all: [:])) }
        }
        _ = await ask("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any], "clientInfo": ["name": name, "version": "1"]])
        send(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    private func take(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = message["id"] as? Int else { return }
        let result = message["result"] as? [String: Any], error = message["error"] as? [String: Any]
        let content = (result?["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? error?["message"] as? String ?? ""
        let answer = Answer(text: content, isError: error != nil || result?["isError"] as? Bool == true, all: result ?? [:])
        lock.withLock { waiting.removeValue(forKey: id) }?.resume(returning: answer)
    }

    private func send(_ message: [String: Any]) {
        try? toRelay.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: message) + Data([10]))
    }

    @discardableResult
    func ask(_ method: String, _ parameters: [String: Any]) async -> Answer {
        await withCheckedContinuation { waiter in
            let id = lock.withLock {
                last += 1
                waiting[last] = waiter
                return last
            }
            send(["jsonrpc": "2.0", "id": id, "method": method, "params": parameters])
        }
    }

    @discardableResult
    func call(_ tool: String, _ arguments: [String: Any] = [:]) async -> Answer { await ask("tools/call", ["name": tool, "arguments": arguments]) }

    /// The AI app ends.
    func quit() { try? toRelay.fileHandleForWriting.close() }
}

extension AgentPlace {
    /// macOS takes only short paths for a socket.
    static func test() -> AgentPlace { AgentPlace(folder: URL(fileURLWithPath: "/private/tmp/mr-\(UUID().uuidString.prefix(8))", isDirectory: true)) }
}
