import Foundation
import RFBProtocol
import RFBTransport
import Testing
@testable import ScreenSharingCore

func temporaryFolder() -> ConfigFolder {
    ConfigFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent("macrein-\(UUID().uuidString)"))
}

private let mac = Profile(name: "vm", host: "mac", user: "agent")

@Suite struct TakeOverTests {
    @Test func movesTheOldFolderOnce() throws {
        let old = temporaryFolder(), new = temporaryFolder()
        defer { for folder in [old, new] { try? FileManager.default.removeItem(at: folder.url) } }
        try new.takeOver(old.url)
        #expect(!FileManager.default.fileExists(atPath: new.url.path))

        try ProfileStore(folder: old).save(mac)
        try old.write(["mac:5900": "key"], to: old.acceptedKeysFile)
        try new.takeOver(old.url)
        #expect(try ProfileStore(folder: new).load() == [mac])
        #expect(FileManager.default.fileExists(atPath: new.acceptedKeysFile.path))
        #expect(!FileManager.default.fileExists(atPath: old.url.path))
    }

    @Test func leavesAFolderThatIsThere() throws {
        let old = temporaryFolder(), new = temporaryFolder()
        defer { for folder in [old, new] { try? FileManager.default.removeItem(at: folder.url) } }
        try ProfileStore(folder: old).save(Profile(name: "old", host: "old", user: "agent"))
        try ProfileStore(folder: new).save(mac)
        try new.takeOver(old.url)
        #expect(try ProfileStore(folder: new).load() == [mac])
        #expect(try ProfileStore(folder: old).load().map(\.name) == ["old"])
    }
}

@Suite struct KnownServersTests {
    @Test func refusesAnUnknownKeyAndSavesNothing() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let known = KnownServers(folder: folder)
        for _ in 1...2 {
            let error = await #expect(throws: ToolError.self) { try await known.check(key: Data([1]), for: mac) }
            let text = try #require(error).message
            #expect(text.contains(KnownServers.fingerprint(ofKey: Data([1]))))
            #expect(text.contains("macrein trust accept vm"))
        }
        #expect(!FileManager.default.fileExists(atPath: folder.acceptedKeysFile.path))
    }

    @Test func acceptsWhatWasShownAndOnlyThat() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let known = KnownServers(folder: folder)
        let first = KnownServers.fingerprint(ofKey: Data([1]))

        await #expect(throws: ToolError.self) {
            try await known.accept(key: Data([1]), for: mac) { _ in false }
        }
        #expect(!FileManager.default.fileExists(atPath: folder.acceptedKeysFile.path))

        #expect(try await known.accept(key: Data([1]), for: mac) { $0 == first })
        #expect(try JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.acceptedKeysFile))
            == ["mac:5900": first])

        // Also for a new process.
        let later = KnownServers(folder: folder)
        try await later.check(key: Data([1]), for: mac)
        #expect(try await !later.accept(key: Data([1]), for: mac) { _ in Issue.record("Asked again"); return false })

        // Another key is refused with both shown, and does not take its place.
        let second = KnownServers.fingerprint(ofKey: Data([2]))
        let refusals = [
            await #expect(throws: ToolError.self) { try await later.check(key: Data([2]), for: mac) },
            await #expect(throws: ToolError.self) {
                _ = try await later.accept(key: Data([2]), for: mac) { _ in Issue.record("Asked"); return true }
            },
        ]
        for refusal in refusals {
            let text = try #require(refusal).message
            #expect(text.contains(first) && text.contains(second) && text.contains("trust forget vm"))
        }
        #expect(try await later.fingerprint(of: mac.server) == first)

        // Another server is not covered, and after forget this one is not either.
        await #expect(throws: ToolError.self) {
            try await later.check(key: Data([1]), for: Profile(name: "other", host: "other", user: "agent"))
        }
        try await later.forget(mac.server)
        await #expect(throws: ToolError.self) { try await later.check(key: Data([1]), for: mac) }
    }

    @Test func anAgentAcceptsOnlyTheKeyItNamed() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let known = KnownServers(folder: folder)
        let first = KnownServers.fingerprint(ofKey: Data([1])), second = KnownServers.fingerprint(ofKey: Data([2]))
        await #expect(throws: ToolError.self) { try await known.accept(key: Data([1]), for: mac, expecting: second) }
        #expect(!FileManager.default.fileExists(atPath: folder.acceptedKeysFile.path))
        #expect(try await known.accept(key: Data([1]), for: mac, expecting: first))
        try await known.check(key: Data([1]), for: mac)
        #expect(try await !known.accept(key: Data([1]), for: mac, expecting: first))
        // It does not replace a key, also when named right.
        await #expect(throws: ToolError.self) { try await known.accept(key: Data([2]), for: mac, expecting: second) }
        #expect(try await known.fingerprint(of: mac.server) == first)
    }

    /// An early build saved the first key it met, without asking a person.
    @Test func aKeyThatAnEarlyBuildSavedIsNotAccepted() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try JSONEncoder().encode([mac.server: KnownServers.fingerprint(ofKey: Data([1]))])
            .write(to: folder.url.appendingPathComponent("known-servers.json"))
        await #expect(throws: ToolError.self) { try await KnownServers(folder: folder).check(key: Data([1]), for: mac) }
    }

    @Test func aDamagedListTrustsNobody() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: folder.acceptedKeysFile)
        await #expect(throws: ToolError.self) { try await KnownServers(folder: folder).check(key: Data([1]), for: mac) }
        await #expect(throws: ToolError.self) {
            try await KnownServers(folder: folder).accept(key: Data([1]), for: mac) { _ in true }
        }
    }
}

/// Plays the server: hands out bytes and keeps what was sent.
actor FakeConnection: RFBConnection {
    private var incoming: Data
    private(set) var sent: [Data] = []
    private(set) var closed = false
    /// Whether a read past the end waits for close, like a silent server.
    private let staysOpen: Bool
    private var waiting: CheckedContinuation<Void, Never>?
    init(incoming: Data, staysOpen: Bool = false) {
        self.incoming = incoming
        self.staysOpen = staysOpen
    }

    func connect() async throws {}
    func read(exactly count: Int) async throws -> Data {
        if incoming.count < count {
            if staysOpen, !closed { await withCheckedContinuation { waiting = $0 } }
            throw VNCProtocolError.connectionClosed
        }
        defer { incoming = Data(incoming.dropFirst(count)) }
        return Data(incoming.prefix(count))
    }
    func read(upTo maxCount: Int) async throws -> Data {
        guard !incoming.isEmpty else { throw VNCProtocolError.connectionClosed }
        return try await read(exactly: min(maxCount, incoming.count))
    }
    func send(_ data: Data) async throws { sent.append(data) }
    func close() async {
        closed = true
        waiting?.resume()
        waiting = nil
    }
    func setDisconnectHandler(_ handler: (@Sendable (VNCProtocolError) -> Void)?) async {}
}

@Suite struct PinnedConnectionTests {
    static let version = Data("RFB 003.889\n".utf8)
    static let key = Data([0x30, 1, 2, 3])
    static let keyBody = Data([0, 1, 0, 0, 0, 4]) + key + Data([0])
    static let keyMessage = Data([0, 0, 0, UInt8(keyBody.count)]) + keyBody
    static let login = Data([0, 0, 0, 13]) + PinnedConnection.srpRequestHead + Data("login".utf8)
    /// The mode 0001, which macOS accepts again from whoever recorded it.
    static let plainLogin = Data([0, 0, 0, 13, 0x01, 0x00, 0x52, 0x53, 0x41, 0x31, 0x00, 0x01]) + Data("login".utf8)

    @Test func aLoginThatCouldBeReplayedStaysIn() async throws {
        for data in [Self.plainLogin, Data([1]), Data()] {
            let fake = FakeConnection(incoming: Self.keyMessage)
            let connection = PinnedConnection(base: fake) { _ in }
            try await connection.send(Self.version)
            try await connection.send(PinnedConnection.keyRequest)
            await #expect(throws: VNCProtocolError.self) { try await connection.send(data) }
            await #expect(throws: VNCProtocolError.self) { try await connection.send(Self.login) }
            #expect(await fake.sent == [Self.version, PinnedConnection.keyRequest])
        }
    }

    @Test func handsTheKeyOnAndThenLetsTheLoginOut() async throws {
        let fake = FakeConnection(incoming: Self.keyMessage + Data([9, 9]))
        let connection = PinnedConnection(base: fake) { #expect($0 == Self.key) }
        try await connection.send(Self.version)
        try await connection.send(PinnedConnection.keyRequest)
        #expect(try await connection.read(exactly: 4) == Self.keyMessage.prefix(4))
        #expect(try await connection.read(upTo: 3) == Self.keyBody.prefix(3))
        // The rest of the message together with what came after it.
        #expect(try await connection.read(exactly: Self.keyBody.count - 3 + 1) == Self.keyBody.dropFirst(3) + Data([9]))
        try await connection.send(PinnedConnectionTests.login)
        #expect(await fake.sent == [Self.version, PinnedConnection.keyRequest, PinnedConnectionTests.login])
    }

    @Test func alwaysAsksForTheChoiceOfASession() async throws {
        let fake = FakeConnection(incoming: Self.keyMessage)
        let connection = PinnedConnection(base: fake) { _ in }
        for data in [Self.version, PinnedConnection.keyRequest, PinnedConnectionTests.login, Data([0x81]), Data([0x81])] {
            try await connection.send(data)
        }
        // Only the first byte after the login, not one that comes later.
        #expect(await fake.sent.suffix(2) == [Data([0xC1]), Data([0x81])])
    }

    @Test func aRefusedKeyKeepsTheLoginIn() async throws {
        let fake = FakeConnection(incoming: Self.keyMessage)
        let connection = PinnedConnection(base: fake) { _ in throw ToolError("changed") }
        try await connection.send(Self.version)
        await #expect(throws: ToolError("changed")) { try await connection.send(PinnedConnection.keyRequest) }
        await #expect(throws: VNCProtocolError.self) { try await connection.send(PinnedConnectionTests.login) }
        await #expect(throws: VNCProtocolError.self) { try await connection.send(PinnedConnection.keyRequest) }
        #expect(await fake.sent == [Self.version, PinnedConnection.keyRequest])
    }

    @Test func onlyAnAcceptedKeyLetsTheLoginOut() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let known = KnownServers(folder: folder)
        func attempt() async throws -> [Data] {
            let fake = FakeConnection(incoming: Self.keyMessage)
            let connection = PinnedConnection(base: fake) { try await known.check(key: $0, for: mac) }
            try await connection.send(Self.version)
            try? await connection.send(PinnedConnection.keyRequest)
            try? await connection.send(PinnedConnectionTests.login)
            return await fake.sent
        }
        // The second one stands for a connection that is restored by itself.
        for _ in 1...2 { #expect(try await attempt() == [Self.version, PinnedConnection.keyRequest]) }
        #expect(!FileManager.default.fileExists(atPath: folder.acceptedKeysFile.path))

        _ = try await known.accept(key: Self.key, for: mac) { _ in true }
        #expect(try await attempt().last == PinnedConnectionTests.login)
    }

    @Test(arguments: [30, 2, 1, 36, 33] as [UInt8])
    func otherSecurityTypesAreNotSent(type: UInt8) async throws {
        let fake = FakeConnection(incoming: Data())
        let connection = PinnedConnection(base: fake) { _ in }
        try await connection.send(Self.version)
        await #expect(throws: VNCProtocolError.self) { try await connection.send(Data([type])) }
        #expect(await fake.sent == [Self.version])
    }

    @Test(arguments: [
        Data([0, 0, 0, 2, 0, 1]),
        Data([0xFF, 0xFF, 0xFF, 0xFF]),
        Data([0, 0, 0, 7, 0, 1, 0, 0, 0, 9, 1]),
        Data([0, 0, 0, 7, 0, 1, 0, 0, 0, 0, 1]),
    ])
    func damagedKeyMessages(message: Data) async throws {
        let fake = FakeConnection(incoming: message)
        let connection = PinnedConnection(base: fake) { _ in Issue.record("There is no key to check") }
        try await connection.send(Self.version)
        await #expect(throws: VNCProtocolError.self) { try await connection.send(PinnedConnection.keyRequest) }
        await #expect(throws: VNCProtocolError.self) { try await connection.send(PinnedConnectionTests.login) }
    }
}

@Suite struct ServerKeyFetchTests {
    static let version = PinnedConnectionTests.version
    static let types = Data([3, 30, 33, 2])

    @Test func getsTheKeyAndSendsNoLogin() async throws {
        let fake = FakeConnection(incoming: Self.version + Self.types + PinnedConnectionTests.keyMessage + Data([0, 0, 0, 0]))
        #expect(try await ServerKey.fetch(over: fake) == PinnedConnectionTests.key)
        #expect(await fake.sent == [Self.version, PinnedConnection.keyRequest])
        #expect(await fake.closed)
    }

    static let badStarts: [Data] = [
        Data(),
        Data("HTTP/1.1 400".utf8),
        Data("RFB 003.003\n".utf8 + [0, 0, 0, 33]),
        version,
        Data(version + [0, 0, 0, 0, 2, 0x6E, 0x6F]),
        Data(version + [2, 30, 2]),
        Data(version + [5, 33]),
    ]

    @Test(arguments: badStarts)
    func noKeyIsAskedForAfterABadStart(incoming: Data) async throws {
        let fake = FakeConnection(incoming: incoming)
        await #expect(throws: (any Error).self) { try await ServerKey.fetch(over: fake) }
        #expect(await !fake.sent.contains(PinnedConnection.keyRequest))
        #expect(await fake.closed)
    }

    @Test(arguments: [
        Data(),
        Data([0, 0]),
        Data([0, 0, 0x40, 1] + [UInt8](repeating: 0, count: 0x4001)),
        Data([0xFF, 0xFF, 0xFF, 0xFF]),
        Data([0, 0, 0, 2, 0, 1]),
        Data([0, 0, 0, 20, 0, 1, 0, 0]),
        Data([0, 0, 0, 7, 0, 1, 0, 0, 0, 9, 1]),
        Data([0, 0, 0, 7, 0, 1, 0, 0, 0, 0, 1]),
    ])
    func badKeyMessages(message: Data) async throws {
        let fake = FakeConnection(incoming: Self.version + Self.types + message)
        await #expect(throws: VNCProtocolError.self) { try await ServerKey.fetch(over: fake) }
        #expect(await fake.sent == [Self.version, PinnedConnection.keyRequest])
        #expect(await fake.closed)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [Data(), Data(version + types + [0, 0, 0, 20])])
    func aSilentServerIsGivenUp(incoming: Data) async throws {
        let fake = FakeConnection(incoming: incoming, staysOpen: true)
        await #expect(throws: ToolError("The server did not show its key in 0 s.")) {
            try await ServerKey.fetch(over: fake, seconds: 0.2)
        }
    }
}
