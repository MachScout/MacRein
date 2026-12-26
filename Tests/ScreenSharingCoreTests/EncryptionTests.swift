import CommonCrypto
import CryptoKit
import Foundation
import ImageIO
import MCP
import RFBProtocol
import Security
import Testing
@testable import RFBTransport
@testable import ScreenSharingCore

/// A Mac at 127.0.0.1 that takes the SRP login of type 33 and shows two pixels.
/// Each connection plays the next part; the last part is played again.
final class LocalMac: @unchecked Sendable {
    enum Part {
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

    init(_ parts: Part...) throws {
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
                guard client >= 0 else { return }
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
        close(listener)
    }

    private func play(_ part: Part, _ client: Int32) throws {
        func send(_ data: Data) { _ = [UInt8](data).withUnsafeBytes { Darwin.send(client, $0.baseAddress, $0.count, 0) } }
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
        send(Data(count: 4))
        _ = try read(1)

        // 2 x 1 pixels, and SetEncryption (0x12) in the list of commands.
        let commands = Data([0, 0, part == .stripped ? 0 : 0x20]) + Data(count: 13)
        let asks = part == .closes
        let name = Data([0, 0, 0, 0, 0, asks ? 0x56 : 0x52]) + commands + Data("Mac".utf8)
        send(Data([0, 2, 0, 1]) + PixelFormat.bgra8888.wireBytes() + number(name.count) + name)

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
                of: Data([0, 0, 0, 1]) + pixels, firstPacketID: sentRecords, to: &records)
            send(records)
        }
        if part == .onlyPlaintextPicture {
            var records = Data()
            _ = try output.appendFramedRecords(of: Data([2]), firstPacketID: 0, to: &records)
            send(records)
        }
        if part == .encrypts { try sendPixels() }
        guard still else { while true { _ = try read(1) } }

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
            if plain.range(of: Data([3, 0, 0, 0, 0, 0, 0, 2, 0, 1])) != nil {
                // Long enough for a call to come before the answer.
                usleep(500_000)
                try sendPixels()
            }
        }
    }
}

/// One at a time: the SRP logins take seconds in a debug build.
@MainActor @Suite(.serialized) struct EncryptionTests {
    private func with(
        _ parts: LocalMac.Part, _ next: LocalMac.Part? = nil,
        _ body: (ScreenController, LocalMac) async throws -> Void
    ) async throws {
        let mac = try next.map { try LocalMac(parts, $0) } ?? LocalMac(parts)
        let folder = temporaryFolder()
        defer {
            mac.stop()
            try? FileManager.default.removeItem(at: folder.url)
        }
        let profile = Profile(name: "mac", host: "127.0.0.1", port: mac.port, user: "me")
        try ProfileStore(folder: folder).save(profile)
        _ = try await KnownServers(folder: folder).accept(key: mac.publicKey, for: profile) { _ in true }
        let controller = ScreenController(folder: folder, passwords: PasswordStore(fixed: "secret"))
        try await body(controller, mac)
        await controller.disconnect()
    }

    private func status(_ controller: ScreenController) async throws -> String {
        "\(try await controller.perform(.status).content)"
    }

    /// Of the first pixel.
    private func color(_ controller: ScreenController) async throws -> UInt8? {
        let result = try await controller.perform(.screenshot(region: nil, scale: 1, format: .png))
        for case .image(let data, _, _, _) in result.content {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return pixel[0]
        }
        return nil
    }

    private func error(_ work: () async throws -> Void) async -> String {
        do { try await work() } catch let error as ToolError { return error.message } catch { return "other: \(error)" }
        return "none"
    }

    @Test func aMacThatEncryptsIsConnected() async throws {
        try await with(.encrypts) { controller, _ in
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            let state = try await status(controller)
            #expect(state.contains(#"\"encrypted\":true"#))
            _ = try await controller.perform(.move(PixelPoint(x: 1, y: 0)))
        }
    }

    @Test func aStrippedCapabilityIsRefusedOnce() async throws {
        try await with(.stripped) { controller, mac in
            let message = await error { _ = try await controller.perform(.connect(profile: "mac", session: .console)) }
            #expect(message.contains("not safe: the server does not offer to encrypt the session"))
            #expect(mac.connections == 1)
            let state = try await status(controller)
            #expect(state.contains("disconnected"))
        }
    }

    /// macOS does this now and then.
    @Test func aFirstUpdateWithoutAKeyIsTriedAgain() async throws {
        try await with(.unanswered, .encrypts) { controller, mac in
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            #expect(mac.connections == 2)
            let state = try await status(controller)
            #expect(state.contains(#"\"encrypted\":true"#))
        }
    }

    @Test func aMacThatNeverEncryptsIsRefusedAfterTheSecondTry() async throws {
        try await with(.unanswered) { controller, mac in
            let message = await error { _ = try await controller.perform(.connect(profile: "mac", session: .console)) }
            #expect(message.contains("not safe: the server did not encrypt the session"))
            #expect(mac.connections == 2)
            let state = try await status(controller)
            #expect(state.contains("disconnected"))
        }
    }

    /// SRP proves that the server knows the account.
    @Test func anImpostorWithThePublicKeyDoesNotPassTheLogin() async throws {
        try await with(.impostor) { controller, _ in
            let message = await error { _ = try await controller.perform(.connect(profile: "mac", session: .console)) }
            #expect(message.contains("server proof did not match"))
            let state = try await status(controller)
            #expect(state.contains("disconnected"))
        }
    }

    /// Nothing changes on the screen, before or after the connection breaks. No
    /// call may fail for the missing proof.
    @Test func aStillScreenIsConnectedAndReconnectedWithoutDelay() async throws {
        try await with(.still) { controller, mac in
            controller.proofSeconds = 5
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            mac.hangUp()
            var messages: [String] = []
            for _ in 0..<1000 {
                try await Task.sleep(for: .milliseconds(20))
                let message = await error { _ = try await controller.perform(.move(PixelPoint(x: 1, y: 0))) }
                messages.append(message)
                if message == "none", mac.connections == 2 { break }
            }
            #expect(messages.last == "none", "\(Set(messages)), \(mac.connections) connections")
            #expect(!messages.contains { $0.contains("has not shown yet") })
        }
    }

    @Test func aScreenshotShowsOnlyWhatCameEncrypted() async throws {
        try await with(.still) { controller, _ in
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            let shown = try await color(controller)
            #expect(shown == 0x55)
        }
    }

    @Test func aPictureFromPlaintextIsNeverShown() async throws {
        try await with(.onlyPlaintextPicture) { controller, _ in
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            let state = try await status(controller)
            #expect(state.contains(#"\"frame_age_ms\":null"#))
            let message = await error { _ = try await color(controller) }
            #expect(message.contains("did not send a picture"))
        }
    }

    /// The last picture of the old connection is not taken for the new one.
    @Test func aScreenshotAfterAReconnectIsNew() async throws {
        try await with(.encrypts, .onlyPlaintextPicture) { controller, mac in
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            let shown = try await color(controller)
            #expect(shown == 0x55)
            mac.hangUp()
            var message = ""
            for _ in 0..<200 where !message.contains("did not send a picture") {
                try await Task.sleep(for: .milliseconds(50))
                message = await error { _ = try await color(controller) }
                if mac.connections == 2, message == "none" { break }
            }
            #expect(message.contains("did not send a picture"))
        }
    }

    /// It waits up to 5 s, long enough for a new connection to answer it.
    @Test func aClipboardCallEndsWithItsConnection() async throws {
        try await with(.encrypts, .still) { controller, mac in
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            let start = ContinuousClock.now
            let call = Task { @MainActor in await error { _ = try await controller.perform(.clipboardGet) } }
            try await Task.sleep(for: .milliseconds(300))
            mac.hangUp()
            let message = await call.value
            #expect(message.contains("not ready"))
            #expect(ContinuousClock.now - start < .seconds(3))
        }
    }

    @Test(arguments: [LocalMac.Part.breaks, .closes])
    func aConnectionLostBeforeTheProofIsMadeAgain(_ part: LocalMac.Part) async throws {
        try await with(part, .encrypts) { controller, mac in
            _ = try await controller.perform(.connect(profile: "mac", session: .own))
            #expect(mac.connections == 2)
            let state = try await status(controller)
            #expect(state.contains(#"\"encrypted\":true"#))
        }
    }

    @Test func aRefusalAfterALostConnectionEndsIt() async throws {
        try await with(.closes, .stripped) { controller, mac in
            let message = await error { _ = try await controller.perform(.connect(profile: "mac", session: .own)) }
            #expect(message.contains("not safe"))
            #expect(mac.connections == 2)
        }
    }

    @Test func aRelayOfTheLoginIsNotConnected() async throws {
        try await with(.relay) { controller, _ in
            controller.proofSeconds = 1
            let message = await error { _ = try await controller.perform(.connect(profile: "mac", session: .console)) }
            #expect(message.contains("It may not be the Mac"))
            let state = try await status(controller)
            #expect(state.contains("disconnected"))
        }
    }

    @Test func strippingOnReconnectEndsTheSessionAndSaysWhy() async throws {
        try await with(.encrypts, .stripped) { controller, mac in
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            mac.hangUp()
            var message = ""
            for _ in 0..<200 where !message.contains("not safe") {
                try await Task.sleep(for: .milliseconds(50))
                message = await error { _ = try await controller.perform(.move(PixelPoint(x: 1, y: 0))) }
            }
            #expect(message.contains("not safe: the server does not offer to encrypt the session"))
            let state = try await status(controller)
            #expect(state.contains("does not offer to encrypt"))
            try await Task.sleep(for: .seconds(2))
            #expect(mac.connections == 2)
        }
    }

    @Test func aRelayAfterAReconnectGetsNoInput() async throws {
        try await with(.encrypts, .relay) { controller, mac in
            controller.proofSeconds = 1
            _ = try await controller.perform(.connect(profile: "mac", session: .console))
            mac.hangUp()
            var message = ""
            for _ in 0..<200 where !message.contains("has not shown yet") {
                try await Task.sleep(for: .milliseconds(50))
                message = await error { _ = try await controller.perform(.move(PixelPoint(x: 1, y: 0))) }
            }
            #expect(message.contains("has not shown yet that it has the key"))
            let state = try await status(controller)
            #expect(state.contains(#"\"encrypted\":false"#))
        }
    }
}
