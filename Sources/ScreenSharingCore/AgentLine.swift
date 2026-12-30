import Darwin
import Foundation
import Security
import os

/// Where MacRein.app and its relays meet: a folder that only they and the
/// user's programs without a sandbox can open.
public struct AgentPlace: Sendable {
    public static let group = "8853N4U88R.com.machscout.macrein"
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    /// In the App Group of the app and its relay. A test run with
    /// `MACREIN_HOME` has a place of its own. nil in a build without the group.
    public static func shared(home: String? = ProcessInfo.processInfo.environment["MACREIN_HOME"]) -> AgentPlace? {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        guard let home, !home.isEmpty else { return AgentPlace(folder: group.appendingPathComponent("relay", isDirectory: true)) }
        let hash = Data(home.utf8).reduce(UInt32(5381)) { $0 &* 33 ^ UInt32($1) }
        return AgentPlace(folder: group.appendingPathComponent("test-\(String(hash, radix: 16))", isDirectory: true))
    }

    var socket: URL { folder.appendingPathComponent("s") }
    /// One folder in it for each call that copies files.
    var files: URL { folder.appendingPathComponent("files", isDirectory: true) }

    func address() throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socket.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ToolError("The path of the socket is too long for macOS: \(socket.path)")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return address
    }
}

/// Which program is at the other end of a socket.
public enum Peer {
    public static let app = "com.machscout.macrein.app"
    public static let relay = "com.machscout.macrein"
    /// Throws if it is not the right one. Tests put their own here.
    public typealias Check = @Sendable (_ socket: Int32) throws -> Void

    /// The program has our signature, is `identifier` and lies at `file`, if that
    /// is given. Anything that can't be found out is a no.
    public static func isOurs(_ identifier: String, at file: URL? = nil) -> Check {
        { socket in
            // The token is of the process, so another one can't take its number.
            var token = audit_token_t()
            var size = socklen_t(MemoryLayout<audit_token_t>.size)
            guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { throw refusal(identifier, errno) }
            let attributes = [kSecGuestAttributeAudit: withUnsafeBytes(of: token) { Data($0) }] as CFDictionary
            let rule = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"8853N4U88R\""
            var code: SecCode?
            var requirement: SecRequirement?
            var status = SecCodeCopyGuestWithAttributes(nil, attributes, [], &code)
            guard status == errSecSuccess, let code else { throw refusal(identifier, status) }
            status = SecRequirementCreateWithString(rule as CFString, [], &requirement)
            guard status == errSecSuccess, let requirement else { throw refusal(identifier, status) }
            status = SecCodeCheckValidity(code, [], requirement)
            guard status == errSecSuccess else { throw refusal(identifier, status) }
            guard let file else { return }
            var still: SecStaticCode?
            var path: CFURL?
            status = SecCodeCopyStaticCode(code, [], &still)
            if status == errSecSuccess, let still { status = SecCodeCopyPath(still, [], &path) }
            guard status == errSecSuccess, let path = path as URL?, path.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path else {
                throw ToolError("This \(identifier) is not the one in this application.")
            }
        }
    }

    private static func refusal(_ identifier: String, _ status: Int32) -> ToolError {
        ToolError("The program at the other end is not \(identifier) of MacRein (\(status)).")
    }
}

/// One end of the socket between the app and a relay. Each frame is a byte for
/// its kind, four for its length, and its content.
public final class AgentLine: @unchecked Sendable {
    enum Kind: UInt8 {
        /// The first in both directions.
        case hello
        /// One message of MCP, without the line break.
        case mcp
        /// About files of the client, see `FileRequest`.
        case files
    }

    struct Hello: Codable {
        /// Of the frames. A side that can't talk to the other says so in `problem`.
        static let currentVersion = 1
        var version = currentVersion
        var problem: String?
    }

    static let maxFrame = 64 << 20
    private let socket: Int32
    private let writing = DispatchQueue(label: "com.machscout.macrein.line")

    init(_ socket: Int32) {
        self.socket = socket
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Fails at once if nobody listens.
    convenience init(connectingTo place: AgentPlace) throws {
        var address = try place.address()
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        self.init(socket)
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
        let isConnected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        guard isConnected else { throw ToolError("MacRein.app does not answer (\(errno)).") }
    }

    deinit { close(socket) }

    func check(_ check: Peer.Check) throws { try check(socket) }

    /// Wakes whoever reads or writes, on both sides.
    func end() { shutdown(socket, SHUT_RDWR) }
    /// The other side sees the end, and can still answer.
    func endSending() { writing.async { [self] in shutdown(socket, SHUT_WR) } }

    /// Can wait long for a side that does not read, so not for the main thread.
    func write(_ kind: Kind, _ content: Data) throws { try writing.sync { try writeNow(kind, content) } }

    func send(_ kind: Kind, _ content: Data) async throws {
        try await withCheckedThrowingContinuation { done in
            writing.async { [self] in done.resume(with: Result { try writeNow(kind, content) }) }
        }
    }

    private func writeNow(_ kind: Kind, _ content: Data) throws {
        guard content.count <= Self.maxFrame else { throw ToolError("A message is larger than \(Self.maxFrame >> 20) MB.") }
        let length = UInt32(content.count).bigEndian
        try writeAll([kind.rawValue] + withUnsafeBytes(of: length, Array.init) + content, to: socket)
    }

    /// nil at the end. Only one thread may read.
    func read() throws -> (kind: UInt8, content: Data)? {
        guard let head = try readAll(5) else { return nil }
        let length = head.dropFirst().reduce(0) { $0 << 8 | Int($1) }
        guard length <= Self.maxFrame else { throw ToolError("The other end sends no frames of MacRein.") }
        guard let content = try readAll(length) else { throw ToolError("The connection to MacRein broke.") }
        return (head[0], content)
    }

    private func readAll(_ count: Int) throws -> Data? {
        var data = Data(count: count)
        var done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { Darwin.read(socket, $0.baseAddress! + done, count - done) }
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { throw ToolError("The connection to MacRein broke (\(errno)).") }
            if got == 0 {
                guard done == 0 else { throw ToolError("The connection to MacRein broke.") }
                return nil
            }
            done += got
        }
        return data
    }

    func write(_ kind: Kind, _ value: some Encodable) throws { try write(kind, JSONEncoder().encode(value)) }

    /// Somebody who says nothing must not hold a thread for ever.
    func readHello() throws -> Hello {
        limitReading(to: 10)
        defer { limitReading(to: 0) }
        guard let first = try read() else { throw ToolError("The other end closed the connection.") }
        guard first.kind == Kind.hello.rawValue else { throw ToolError("The other end sends no frames of MacRein.") }
        return try JSONDecoder().decode(Hello.self, from: first.content)
    }

    private func limitReading(to seconds: Int) {
        var limit = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }
}

func writeAll(_ bytes: some DataProtocol, to file: Int32) throws {
    let bytes = Array(bytes)
    var done = 0
    while done < bytes.count {
        let sent = bytes.withUnsafeBytes { write(file, $0.baseAddress! + done, bytes.count - done) }
        if sent < 0, errno == EINTR { continue }
        guard sent > 0 else { throw ToolError("The other end does not take more (\(errno)).") }
        done += sent
    }
}

/// The app's side of the socket. It takes a relay only after `check`.
public final class AgentListener: Sendable {
    private let place: AgentPlace
    private let isOver = OSAllocatedUnfairLock(initialState: false)

    /// `accept` is called on a thread that may wait, one for each relay.
    public init(at place: AgentPlace, check: @escaping Peer.Check, accept: @escaping @Sendable (AgentLine) -> Void) throws {
        func fail(_ what: String) -> ToolError { ToolError("MacRein can’t wait for agents: \(what) (\(errno)).") }
        self.place = place
        try FileManager.default.createDirectory(at: place.folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.folder.path)
        var address = try place.address()

        // Another copy of the app must not lose its socket to this one.
        let lock = open(place.folder.appendingPathComponent("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw fail("no lock") }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock)
            throw ToolError("Another copy of MacRein is running and has the agents. Quit it, then open this one again.")
        }
        // Left over from calls that a crash has ended.
        try? FileManager.default.removeItem(at: place.files)
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
        unlink(place.socket.path)
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        guard isBound, chmod(place.socket.path, 0o600) == 0, listen(socket, 16) == 0 else {
            let error = fail("no socket")
            close(socket)
            close(lock)
            throw error
        }

        Thread.detachNewThread { [isOver] in
            defer {
                close(socket)
                close(lock)
            }
            while true {
                let peer = Darwin.accept(socket, nil, nil)
                guard peer >= 0 else {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    if errno == EMFILE || errno == ENFILE { sleep(1); continue }
                    return
                }
                _ = fcntl(peer, F_SETFD, FD_CLOEXEC)
                let line = AgentLine(peer)
                if isOver.withLock({ $0 }) { return }
                Thread.detachNewThread {
                    guard (try? line.check(check)) != nil, let hello = try? line.readHello() else { return line.end() }
                    guard hello.version == AgentLine.Hello.currentVersion else {
                        try? line.write(.hello, AgentLine.Hello(problem: """
                            MacRein.app was updated while this connection was open. Restart the program that uses it.
                            """))
                        return line.end()
                    }
                    guard (try? line.write(.hello, AgentLine.Hello())) != nil else { return line.end() }
                    accept(line)
                }
            }
        }
    }

    public func stop() {
        isOver.withLock { $0 = true }
        // Nothing else wakes the thread that accepts.
        _ = try? AgentLine(connectingTo: place)
        unlink(place.socket.path)
    }
}
