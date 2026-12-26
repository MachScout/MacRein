import Foundation
import RFBProtocol
import RFBTransport

/// A connection that lets a login out only with the SRP mode of security type 33
/// and only to a server whose key passed the check.
///
/// rootshell-vnc has no hook for the server's key, so this sits between it and
/// the socket. When the client asks for the key, this reads the answer itself,
/// checks it, and hands it on. Until then nothing but the protocol version and
/// that one request can be sent, whatever the client chooses to do.
public actor PinnedConnection: RFBConnection {
    public typealias KeyCheck = @Sendable (_ der: Data) async throws -> Void

    /// Type 33 followed by its length-prefixed request for the RSA key.
    static let keyRequest = Data(
        [0x21, 0, 0, 0, 10, 0x01, 0x00, 0x52, 0x53, 0x41, 0x31, 0, 0, 0, 0])
    static let maxKeyMessage = 16 * 1024
    /// Version, "RSA1" and the mode SRP, after the length of the message. The
    /// plain mode, 0001, is refused: whoever records such a login can use it
    /// again, which macOS 27.3.1 accepted.
    static let srpRequestHead = Data([0x01, 0x00, 0x52, 0x53, 0x41, 0x31, 0x00, 0x02])

    private enum Phase { case version, security, login, verified, refused }

    private let base: any RFBConnection
    private let checkKey: KeyCheck
    private var phase = Phase.version
    private var buffer = Data()
    private var sentClientInit = false

    /// What the client says first after the login, and what the Mac is told.
    /// Without 0x40 macOS 27.3.1 does not ask which session is wanted. If
    /// another user has the screen, it then opens a new session for the account
    /// that logged in instead of showing the screen. The client answers the
    /// question in any case, so it is always asked for.
    static let clientInit = Data([0x81])
    static let clientInitWithQuestion = Data([0xc1])

    public init(base: any RFBConnection, checkKey: @escaping KeyCheck) {
        self.base = base
        self.checkKey = checkKey
    }

    public func send(_ data: Data) async throws {
        switch phase {
        case .verified where !sentClientInit && data.count == 1:
            sentClientInit = true
            try await base.send(data == Self.clientInit ? Self.clientInitWithQuestion : data)
        case .verified:
            try await base.send(data)
        case .version where data.count == 12 && data.starts(with: Data("RFB ".utf8)):
            phase = .security
            try await base.send(data)
        case .security where data == Self.keyRequest:
            // Refused until the key has passed, also if this is cancelled.
            phase = .refused
            try await base.send(data)
            let head = try await base.read(exactly: 4)
            let length = head.reduce(0) { $0 << 8 | Int($1) }
            guard (7...Self.maxKeyMessage).contains(length) else {
                throw VNCProtocolError.protocolViolation("The server's key message has \(length) bytes")
            }
            let body = try await base.read(exactly: length)
            try await checkKey(Self.key(in: body))
            buffer = head + body
            phase = .login
        case .login where data.count > Self.srpRequestHead.count && data.dropFirst(4).starts(with: Self.srpRequestHead):
            phase = .verified
            try await base.send(data)
        default:
            phase = .refused
            throw VNCProtocolError.protocolViolation(
                "Only an SRP login with security type 33 and a checked server key is allowed; nothing was sent")
        }
    }

    /// version (2), key length (4), key in DER, one more byte.
    static func key(in body: Data) throws -> Data {
        let body = Data(body)
        guard body.count >= 7 else {
            throw VNCProtocolError.protocolViolation("The server's key message is too short")
        }
        let length = body[2..<6].reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, 6 + length <= body.count else {
            throw VNCProtocolError.protocolViolation("The server's key message is damaged")
        }
        return Data(body[6..<6 + length])
    }

    public func read(exactly count: Int) async throws -> Data {
        guard !buffer.isEmpty else { return try await base.read(exactly: count) }
        let first = takeBuffered(count)
        guard first.count < count else { return first }
        return first + (try await base.read(exactly: count - first.count))
    }

    public func read(upTo maxCount: Int) async throws -> Data {
        buffer.isEmpty ? try await base.read(upTo: maxCount) : takeBuffered(maxCount)
    }

    private func takeBuffered(_ count: Int) -> Data {
        let part = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return part
    }

    public func connect() async throws { try await base.connect() }
    public func close() async { await base.close() }
    public func setDisconnectHandler(_ handler: (@Sendable (VNCProtocolError) -> Void)?) async {
        await base.setDisconnectHandler(handler)
    }
    public func pathCharacteristics() async -> NetworkPathCharacteristics? {
        await base.pathCharacteristics()
    }
    public func remoteEndpointHost() async -> String? { await base.remoteEndpointHost() }
}
