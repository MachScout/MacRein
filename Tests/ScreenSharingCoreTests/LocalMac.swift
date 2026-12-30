import CryptoKit
import Foundation
import RFBProtocol
import Security
@testable import RFBTransport

/// A Mac at 127.0.0.1 that takes the SRP login of type 33 and shows two pixels.
/// Each connection plays the next part; the last part is played again.
final class LocalMac: @unchecked Sendable {
    enum Part: Equatable {
        /// What a Mac does.
        case encrypts
        /// Somebody removed SetEncryption from its capabilities.
        case stripped
        /// Sends its first update before the key, as if it was not asked for one.
        case unanswered
        /// A picture comes with the key, and then nothing changes. What came
        /// in plaintext has another color than what comes encrypted.
        case still
        /// Like `still`, but sends only a bell after the key, no picture.
        case onlyPlaintextPicture
        /// Loses the connection after the key and before anything encrypted.
        case breaks
        /// The same in a session of its own, which the library then does not
        /// restore: the Mac also closes it when the user logs out.
        case closes
        /// Relayed the login to the Mac, but has no key: makes up a stream key.
        case relay
        /// Has the public key of the Mac, but does not know the account.
        case impostor
        /// Shows 8 x 8 white pixels in Apple's own encoding, so that the viewer
        /// subscribes to updates. Offers to copy files, but never does. What it
        /// receives is kept.
        case records
        /// Like `records`, with a picture of its own: 4 bytes for each pixel.
        case shows(width: Int, height: Int, pixels: Data)
        /// Takes the login and then asks its user, who does not answer.
        case waits
    }

    let port: UInt16
    private let parts: [Part]
    private let listener: Int32
    private let privateKey: SecKey
    let publicKey: Data
    private let lock = NSLock()
    private var client: Int32 = -1
    private var _connections = 0
    var connections: Int { lock.withLock { _connections } }
    private var _received: [Int: Data] = [:]
    /// What a connection has sent to this Mac after the key, counted from 1.
    func received(_ connection: Int = 1) -> Data { lock.withLock { _received[connection] ?? Data() } }

    convenience init(_ parts: Part...) throws { try self.init(parts) }

    init(_ parts: [Part]) throws {
        self.parts = parts
        privateKey = SecKeyCreateRandomKey([
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048,
        ] as CFDictionary, nil)!
        publicKey = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(privateKey)!, nil)! as Data
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let descriptor = listener
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, length) == 0 && listen(descriptor, 5) == 0
                    && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard ready else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else {
                    // Not sooner: the next pretended Mac can get the same number.
                    close(listener)
                    return
                }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                let part = lock.withLock {
                    self.client = client
                    _connections += 1
                    return parts[min(_connections, parts.count) - 1]
                }
                try? play(part, client)
                lock.withLock { self.client = -1 }
                close(client)
            }
        }
    }

    /// The connection breaks.
    func hangUp() { lock.withLock { if client >= 0 { _ = shutdown(client, SHUT_RDWR) } } }

    func stop() {
        hangUp()
        shutdown(listener, SHUT_RDWR)
    }

    private func play(_ part: Part, _ client: Int32) throws {
        func send(_ data: Data) {
            [UInt8](data).withUnsafeBytes {
                var sent = 0
                while sent < $0.count {
                    let count = Darwin.send(client, $0.baseAddress! + sent, $0.count - sent, 0)
                    guard count > 0 else { return }
                    sent += count
                }
            }
        }
        func read(_ count: Int) throws -> Data {
            var bytes = [UInt8](repeating: 0, count: count)
            guard recv(client, &bytes, count, MSG_WAITALL) == count else { throw POSIXError(.ECONNRESET) }
            return Data(bytes)
        }
        func message() throws -> Data { try read(try read(4).reduce(0) { $0 << 8 | Int($1) }) }
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }

        send(Data("RFB 003.889\n".utf8))
        _ = try read(12)
        send(Data([1, 33]))
        _ = try read(1)
        _ = try message()
        let key = Data([0, 1]) + number(publicKey.count) + publicKey + Data([0])
        send(number(key.count) + key)

        func reply(step: Int, _ message: Data) {
            let buffer = Data(message.dropFirst(4))
            let body = number(step) + SRPWireFields.uint16(buffer.count) + buffer
            send(number(body.count) + body)
        }
        let server = try TestSRPServer(password: part == .impostor ? "a guess" : "secret", iterations: 1000)
        _ = try message()
        reply(step: 1, server.challengeMessage)
        // Version, "RSA1", mode, u16 length, content.
        let login = try message()
        var fields = SRPWireFields(unwrapping: Data(count: 4) + login.dropFirst(10))
        let proof = (a: fields.mpi(), m1: fields.opaque())
        guard let verified = server.verify(a: proof.a, m1: proof.m1) else {
            reply(step: 0, TestSRPServer.confirmationMessage(m2: Data(repeating: 1, count: 64)))
            while true { _ = try read(1) }
        }
        let sessionKey = Data(SHA256.hash(data: verified.key).prefix(16))
        reply(step: 0, TestSRPServer.confirmationMessage(m2: verified.m2))
        if part == .waits { while true { _ = try read(1) } }
        send(Data(count: 4))
        _ = try read(1)

        // 2 x 1 pixels, and SetEncryption (0x12) in the list of commands.
        let isLive = if case .shows = part { true } else { part == .records }
        let commands = isLive
            ? Data([0, 0x02, 0x20, 0x02, 0xA0]) + Data(count: 11) // and 0x0e, 0x1e, 0x20, 0x22 for files
            : Data([0, 0, part == .stripped ? 0 : 0x20]) + Data(count: 13)
        let size = switch part {
        case .shows(let width, let height, _): SRPWireFields.uint16(width) + SRPWireFields.uint16(height)
        case .records: Data([0, 8, 0, 8])
        default: Data([0, 2, 0, 1])
        }
        let asks = part == .closes
        let name = Data([0, 0, 0, 0, 0, asks ? 0x56 : 0x52]) + commands + Data("Mac".utf8)
        send(size + PixelFormat.bgra8888.wireBytes() + number(name.count) + name)

        if asks {
            // Version 1, the offered actions, no names; then the chosen action.
            send(Data([0, 10, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0]))
            _ = try read(74)
            send(Data([0, 3, 0, 1, 0]))
        }

        var received = Data()
        let request = MessageWriter.writeAppleSetEncryption(level: 1)
        while received.range(of: request) == nil { received += try read(1) }
        let streamKey = Data((1...16).map { UInt8($0) })
        let streamIV = Data((33...48).map { UInt8($0) })
        let wrapped = part != .relay
            ? AppleEncryptedInput.encrypt(streamKey, key: sessionKey)!
                + AppleEncryptedInput.encrypt(streamIV, key: sessionKey)!
            : Data((1...32).map { UInt8($0) })
        let pixels = Data([0, 0, 0, 0, 0, 2, 0, 1]) + number(0) + Data(repeating: 0x55, count: 8)
        let still = part == .still
        let live = Data([0, 0, 0, 0]) + size + {
            guard case .shows(_, _, let pixels) = part else { return number(1011) + Data([0, 0, 0, 8, 0, 15, 25, 0, 0, 7, 0, 0]) }
            return number(0) + pixels
        }()
        let forged = Data([0, 0, 0, 0, 0, 2, 0, 1]) + number(0) + Data(repeating: 0xaa, count: 8)
        if part == .unanswered {
            send(Data([0, 0, 0, 1]) + forged)
            while true { _ = try read(1) }
        }
        send(Data([0, 0, 0, still || part == .onlyPlaintextPicture ? 2 : 1]) + Data(count: 8) + number(1103)
            + number(1) + wrapped + (still || part == .onlyPlaintextPicture ? forged : Data()))
        if part == .breaks || part == .closes {
            // Until the viewer has taken the key.
            received = Data()
            while received.range(of: ClientMessage.appleDecryptReceived.serialize()) == nil { received += try read(1) }
            guard part == .closes else { return }
            // In order, so without a reset for what was not read.
            shutdown(client, SHUT_WR)
            while true { _ = try read(1) }
        }

        let output = try AppleComCryptionChannel(key: streamKey, iv: streamIV)
        var sentRecords: UInt32 = 0
        func sendPixels() throws {
            var records = Data()
            sentRecords = try output.appendFramedRecords(
                of: Data([0, 0, 0, 1]) + (isLive ? live : pixels), firstPacketID: sentRecords, to: &records)
            send(records)
        }
        if part == .onlyPlaintextPicture {
            var records = Data()
            _ = try output.appendFramedRecords(of: Data([2]), firstPacketID: 0, to: &records)
            send(records)
        }
        if part == .encrypts || isLive { try sendPixels() }
        guard still || isLive else { while true { _ = try read(1) } }

        // It answers a request for the whole picture and nothing else.
        received = Data()
        let switched = ClientMessage.appleDecryptReceived.serialize()
        while received.range(of: switched) == nil { received += try read(1) }
        let input = try AppleComCryptionChannel(key: streamKey, iv: streamIV)
        var receivedRecords: UInt32 = 0
        while true {
            let head = try read(2)
            let record = head + (try read(Int(head[0]) << 8 | Int(head[1])))
            var offset = 0
            var plain = Data()
            _ = try input.decryptFramedRecords(
                in: record, offset: &offset, expectedPacketID: &receivedRecords, appendingTo: &plain)
            let received = plain
            lock.withLock { _received[_connections, default: Data()] += received }
            if plain.range(of: Data([3, 0, 0, 0, 0, 0]) + size) != nil {
                // Long enough for a call to come before the answer.
                usleep(500_000)
                try sendPixels()
            }
        }
    }
}

extension Data {
    func count(of part: Data) -> Int {
        var (count, start) = (0, startIndex)
        while let found = range(of: part, in: start..<endIndex) { (count, start) = (count + 1, found.upperBound) }
        return count
    }
}
