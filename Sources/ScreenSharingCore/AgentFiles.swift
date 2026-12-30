import Foundation

/// The files of this Mac that an agent copies. They are read and written with
/// the rights of its client, also where the app has others.
public protocol AgentFiles: Sendable {
    func checkFolder(_ folder: URL) async throws
    /// Where this program can read them, until `done`.
    func take(_ files: [URL]) async throws -> [URL]
    /// Moves what came to its place. Without a folder the client has none in mind.
    func put(_ received: [URL], into folder: URL?) async throws -> [URL]
    func done() async
}

/// `macrein` alone: it runs with the rights of its client already.
public struct OwnFiles: AgentFiles {
    public init() {}
    public func checkFolder(_ folder: URL) throws { try LocalFiles.checkFolder(folder) }
    public func take(_ files: [URL]) throws -> [URL] {
        try files.forEach(LocalFiles.checkSource)
        return files
    }
    public func put(_ received: [URL], into folder: URL?) async throws -> [URL] {
        guard let folder else { return received }
        return try await Task.detached { try received.map { try LocalFiles.move($0, into: folder) } }.value
    }
    public func done() {}
}

/// What the app asks its relay to do, and the answer with the same number.
struct FileRequest: Codable {
    enum Work: Codable {
        case checkFolder(String)
        /// Clones them into the folder of this call.
        case take([String], call: String)
        /// Moves these names out of the folder of this call.
        case put([String], call: String, into: String?)
    }
    let number: Int
    let work: Work

    struct Answer: Codable {
        let number: Int
        var paths: [String] = []
        var problem: String?
    }

    /// In the relay, with its rights.
    func run(at place: AgentPlace) -> Answer {
        do { return Answer(number: number, paths: try paths(at: place)) } catch {
            return Answer(number: number, problem: error.localizedDescription)
        }
    }

    private func paths(at place: AgentPlace) throws -> [String] {
        let files = FileManager.default
        func folder(_ call: String) throws -> URL {
            guard let id = UUID(uuidString: call) else { throw ToolError("This is no folder of a call.") }
            return place.files.appendingPathComponent(id.uuidString, isDirectory: true)
        }
        switch work {
        case .checkFolder(let path):
            try LocalFiles.checkFolder(URL(fileURLWithPath: path))
            return []
        case .take(let paths, let call):
            let sources = paths.map { URL(fileURLWithPath: $0) }
            try sources.forEach(LocalFiles.checkSource)
            // On the same volume this takes no time and no space.
            let folder = try folder(call)
            for source in sources { try files.copyItem(at: source, to: folder.appendingPathComponent(source.lastPathComponent)) }
            return []
        case .put(let names, let call, let path):
            let from = try folder(call)
            let to: URL
            if let path { to = URL(fileURLWithPath: path) } else {
                to = files.temporaryDirectory.appendingPathComponent("macrein-\(UUID().uuidString)", isDirectory: true)
                try files.createDirectory(at: to, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            return try names.map { name in
                guard !name.contains("/"), name != "..", name != "." else { throw ToolError("\"\(name)\" is no name of a file.") }
                return try LocalFiles.move(from.appendingPathComponent(name), into: to).path
            }
        }
    }
}

/// The app's side: the relay does the work, and both reach the folder of a call.
final class RelayFiles: AgentFiles, @unchecked Sendable {
    private let place: AgentPlace
    private let line: AgentLine
    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<FileRequest.Answer, any Error>] = [:]
    private var number = 0
    private var isOver = false
    private var calls: [URL] = []

    init(at place: AgentPlace, over line: AgentLine) { (self.place, self.line) = (place, line) }

    private func ask(_ work: FileRequest.Work) async throws -> [String] {
        let number = lock.withLock {
            self.number += 1
            return self.number
        }
        let request = try JSONEncoder().encode(FileRequest(number: number, work: work))
        let answer = try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<FileRequest.Answer, any Error>) in
            guard lock.withLock({
                if !isOver { waiting[number] = waiter }
                return !isOver
            }) else { return waiter.resume(throwing: Self.gone) }
            Task { do { try await line.send(.files, request) } catch { end() } }
        }
        if let problem = answer.problem { throw ToolError(problem) }
        return answer.paths
    }

    private static let gone = ToolError("The client is gone.")

    func answered(_ content: Data) {
        guard let answer = try? JSONDecoder().decode(FileRequest.Answer.self, from: content) else { return }
        lock.withLock { waiting.removeValue(forKey: answer.number) }?.resume(returning: answer)
    }

    /// The relay is gone.
    func end() {
        let all = lock.withLock {
            isOver = true
            defer { waiting = [:] }
            return waiting.values.map { $0 }
        }
        all.forEach { $0.resume(throwing: Self.gone) }
        removeCalls()
    }

    private func newCall() throws -> URL {
        let folder = place.files.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lock.withLock { calls.append(folder) }
        return folder
    }

    private func removeCalls() {
        for folder in lock.withLock({ defer { calls = [] }; return calls }) { try? FileManager.default.removeItem(at: folder) }
    }

    func checkFolder(_ folder: URL) async throws { _ = try await ask(.checkFolder(folder.path)) }

    func take(_ files: [URL]) async throws -> [URL] {
        let call = try newCall()
        _ = try await ask(.take(files.map(\.path), call: call.lastPathComponent))
        return files.map { call.appendingPathComponent($0.lastPathComponent) }
    }

    func put(_ received: [URL], into folder: URL?) async throws -> [URL] {
        guard !received.isEmpty else { return [] }
        let call = try newCall()
        let names = try await Task.detached { try received.map { try LocalFiles.move($0, into: call).lastPathComponent } }.value
        return try await ask(.put(names, call: call.lastPathComponent, into: folder?.path)).map { URL(fileURLWithPath: $0) }
    }

    func done() { removeCalls() }
}
