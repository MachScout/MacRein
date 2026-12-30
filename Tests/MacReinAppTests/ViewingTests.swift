import AppKit
import Carbon.HIToolbox
import RFBProtocol
import ScreenSharingCore
import Testing
@testable import MacReinApp

/// The window of a Mac against a pretended one. One at a time: the logins take
/// seconds in a debug build.
@MainActor @Suite(.serialized) struct ViewingTests {
    private func with(
        _ parts: LocalMac.Part..., key: String? = nil, password: String = "secret", readOnly: Bool = false,
        _ body: (AppModel, Viewing, LocalMac) async throws -> Void
    ) async throws {
        let mac = try LocalMac(parts.isEmpty ? [.records] : parts)
        defer { mac.stop() }
        var connection = Connection(
            profile: Profile(name: "mac", host: "127.0.0.1", port: mac.port, user: "me", readOnly: readOnly), password: Secret(password), access: .never)
        connection.acceptKey(key ?? KnownServers.fingerprint(ofKey: mac.publicKey), isCompared: true)
        let app = try model([connection])
        app.connect(connection.id)
        let viewing = app.viewing(connection.id)
        try await body(app, viewing, mac)
        await app.closeAll()
        #expect(viewing.phase == .closed && viewing.session.link == .none)
    }

    private func eventually(_ seconds: Double = 20, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 50) where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    private func isConnected(_ viewing: Viewing) -> Bool { if case .connected = viewing.phase { true } else { false } }

    @Test func aWindowWithControl() async throws {
        try await with { app, viewing, mac in
            #expect(await eventually { isConnected(viewing) })
            #expect(viewing.mayChange && viewing.connection?.lastUsed != nil)
            app.showsThumbnails = true
            #expect(await eventually { viewing.thumbnail != nil })

            // 80 x 80 points for 8 x 8 pixels, in a window that is never shown.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
            let view = ScreenNSView(viewing)
            window.contentView = view
            view.frame = NSRect(x: 0, y: 0, width: 80, height: 80)
            view.update(
                renderer: viewing.session.renderer, screen: viewing.session.screen, size: .fit, cursor: nil, mayAct: true, hasKeyboard: true)
            window.makeFirstResponder(view)
            func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) throws -> NSEvent {
                // Counted from below, as in AppKit.
                try #require(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1))
            }
            func pointer(_ buttons: UInt8, _ x: UInt16, _ y: UInt16) -> Data {
                ClientMessage.pointerEvent(buttonMask: buttons, x: x, y: y).serialize()
            }
            func key(_ keysym: UInt32, _ down: Bool) -> Data { ClientMessage.keyEvent(downFlag: down, key: keysym).serialize() }
            // A Mac has the right button at bit 1; the library changes it.
            view.rightMouseDown(with: try mouse(.rightMouseDown, 15, 75))
            view.rightMouseUp(with: try mouse(.rightMouseUp, 75, 5))
            #expect(await eventually(5) { mac.received().count(of: pointer(2, 1, 0)) == 1 && mac.received().count(of: pointer(0, 7, 7)) == 1 })

            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_LeftArrow)))
            view.keyDown(with: event)
            #expect(await eventually(5) { mac.received().count(of: key(0xFF51, true)) == 1 })
            // Another window comes to the front with the keys still down.
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            #expect(await eventually(5) { mac.received().count(of: key(0xFF51, false)) == 1 && mac.received().count(of: key(0xFFE1, false)) == 1 })

            // The first click after the release of the keyboard only takes it back.
            viewing.hasKeyboard = false
            view.keyDown(with: event)
            view.mouseDown(with: try mouse(.leftMouseDown, 35, 45))
            view.mouseUp(with: try mouse(.leftMouseUp, 35, 45))
            #expect(viewing.hasKeyboard)
            view.mouseDown(with: try mouse(.leftMouseDown, 45, 45))
            #expect(await eventually(5) { mac.received().count(of: pointer(1, 4, 3)) == 1 })
            #expect(mac.received().count(of: pointer(1, 3, 3)) == 0 && mac.received().count(of: key(0xFF51, true)) == 1)

            viewing.setControl(false)
            #expect(await eventually(5) { !viewing.mayChange })
            #expect(await eventually(5) { mac.received().count(of: pointer(0, 4, 3)) == 1 })
        }
    }

    @Test func aBrokenConnectionIsMadeAgain() async throws {
        try await with { _, viewing, mac in
            #expect(await eventually { isConnected(viewing) })
            mac.hangUp()
            #expect(await eventually { mac.connections == 2 && viewing.session.link == .connected })
            #expect(isConnected(viewing))
        }
    }

    /// Now and then a Mac sends its first update before it has handled the request for encryption.
    @Test func aReconnectWithoutEncryptionIsTriedOnceMore() async throws {
        try await with(.records, .unanswered, .records) { _, viewing, mac in
            #expect(await eventually { isConnected(viewing) })
            mac.hangUp()
            #expect(await eventually(60) { mac.connections == 3 && viewing.session.link == .connected && viewing.session.isEncrypted }, "\(mac.connections) \(viewing.session.link) \(viewing.phase)")
        }
        // It can also be an attack.
        try await with(.records, .unanswered) { _, viewing, mac in
            #expect(await eventually { isConnected(viewing) })
            mac.hangUp()
            #expect(await eventually(60) { if case .failed(.notSafe) = viewing.phase { true } else { false } }, "\(viewing.phase)")
            try await Task.sleep(for: .seconds(3))
            #expect(mac.connections == 3 && !viewing.session.isEncrypted, "\(mac.connections)")
        }
    }

    @Test func aWindowThatIsOpenedAgainAtOnce() async throws {
        try await with(.waits, .records) { app, viewing, _ in
            #expect(await eventually { viewing.session.isKeyChecked })
            await viewing.close()
            app.connect(viewing.id)
            #expect(await eventually(40) { isConnected(viewing) }, "\(viewing.phase)")
        }
    }

    @Test func whatCameBeforeAFailedItemIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let saved = folder.appendingPathComponent("saved", isDirectory: true), file = folder.appendingPathComponent("a.txt")
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("a".utf8).write(to: file)
        let known = mac("a"), app = try model([known]), copy = FileCopy(.get(["/a.txt", "/b"]), from: "a", to: "saved")
        try app.preferences.saveFiles(to: saved)
        try app.viewing(known.id).saveRest([], of: copy)
        #expect(copy.files.isEmpty)
        try app.viewing(known.id).saveRest([file], of: copy)
        #expect(copy.files.map(\.lastPathComponent) == ["a.txt"])
        #expect(try String(contentsOf: saved.appendingPathComponent("a.txt"), encoding: .utf8) == "a")
    }

    @Test func aReadOnlyMacIsOnlyWatched() async throws {
        try await with(readOnly: true) { _, viewing, _ in
            #expect(await eventually { isConnected(viewing) })
            #expect(!viewing.mayChange && viewing.session.control == .agent)
            viewing.send([URL(fileURLWithPath: "/etc/hosts")])
            #expect(await eventually(5) { viewing.copies.first?.state == .failed("This Mac is read-only.") })
        }
    }

    @Test func anotherKeyIsRefusedBeforeTheLogin() async throws {
        try await with(key: "SHA256:another") { app, viewing, mac in
            let offered = KnownServers.fingerprint(ofKey: mac.publicKey)
            #expect(await eventually { viewing.phase == .keyChanged(offered: offered) })
            #expect(app.changedKeys[viewing.id] == offered && viewing.connection?.lastUsed == nil)
        }
    }

    @Test func aWrongPassword() async throws {
        try await with(password: "wrong") { _, viewing, _ in
            #expect(await eventually { viewing.phase == .failed(.login) }, "\(viewing.phase)")
        }
    }

    @Test func aMacThatAsksItsUserCanBeLeft() async throws {
        try await with(.waits) { _, viewing, _ in
            #expect(await eventually { viewing.session.isKeyChecked })
            guard case .connecting = viewing.phase else {
                Issue.record("\(viewing.phase)")
                return
            }
        }
    }
}
