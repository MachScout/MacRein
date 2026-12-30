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
            controller.session.proofSeconds = 5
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
            controller.session.proofSeconds = 1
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
            for _ in 0..<600 where !message.contains("not safe") {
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
            controller.session.proofSeconds = 1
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
