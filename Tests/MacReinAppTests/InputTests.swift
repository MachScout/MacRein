import AppKit
import Carbon.HIToolbox
import RFBProtocol
import ScreenSharingCore
import Testing
import rootshellVNC
@testable import MacReinApp

@MainActor @Suite struct KeyboardTests {
    private typealias Step = Keyboard.Step
    private let us = Layout.named("US")
    private let ukrainian = Layout.named("Ukrainian-PC")
    private let command: UInt32 = 0xFFEB, shift: UInt32 = 0xFFE1, option: UInt32 = 0xFFE7, control: UInt32 = 0xFFE3

    private func key(_ code: Int) -> UInt16 { UInt16(code) }
    private func tap(_ key: UInt32) -> [Step] { [Step(key, true), Step(key, false)] }

    @Test func aShortcutNamesTheKeyInEveryLayout() throws {
        for layout in [try #require(us), try #require(ukrainian)] {
            var keyboard = Keyboard()
            #expect(keyboard.change(to: .command) == [Step(command, true)])
            #expect(keyboard.press(key(kVK_ANSI_C), .command, layout: layout) == tap(0x63))
            #expect(keyboard.press(key(kVK_ANSI_Z), [.command, .shift], layout: layout) == [Step(shift, true)] + tap(0x7A))
            #expect(keyboard.press(key(kVK_ANSI_C), .control, layout: layout)
                == [Step(control, true), Step(shift, false), Step(command, false)] + tap(0x63))
            #expect(keyboard.change(to: []) == [Step(control, false)])
        }
    }

    @Test func textNamesTheCharacter() throws {
        var keyboard = Keyboard()
        // The letter es of the Ukrainian layout is on the key C.
        #expect(keyboard.press(key(kVK_ANSI_C), [], layout: try #require(ukrainian)) == [Step(0x0100_0441, true)])
        #expect(keyboard.release(key(kVK_ANSI_C)) == [Step(0x0100_0441, false)])
        #expect(keyboard.press(key(kVK_ANSI_A), .shift, layout: us) == [Step(shift, true), Step(0x41, true)])
        // Shift goes up first: what comes up is still what went down.
        #expect(keyboard.change(to: []) == [Step(shift, false)])
        #expect(keyboard.release(key(kVK_ANSI_A)) == [Step(0x41, false)])
        #expect(keyboard.press(key(kVK_ANSI_A), .capsLock, layout: us) == [Step(0x41, true)])
    }

    @Test func aHeldKeyRepeatsAndComesUpOnce() {
        var keyboard = Keyboard()
        for _ in 0..<3 { #expect(keyboard.press(key(kVK_ANSI_X), [], layout: us) == [Step(0x78, true)]) }
        #expect(keyboard.release(key(kVK_ANSI_X)) == [Step(0x78, false)])
        #expect(keyboard.release(key(kVK_ANSI_X)) == [])
    }

    @Test func optionGivesItsCharacterWithoutOption() {
        var keyboard = Keyboard()
        #expect(keyboard.press(key(kVK_ANSI_C), .option, layout: us)
            == [Step(option, true), Step(option, false)] + tap(0xE7) + [Step(option, true)])
        // With a key that has no character, option stays.
        #expect(keyboard.press(key(kVK_LeftArrow), .option, layout: us) == [Step(0xFF51, true)])
    }

    @Test func anAccentWaitsForItsLetter() {
        var keyboard = Keyboard()
        #expect(keyboard.press(key(kVK_ANSI_E), .option, layout: us) == [Step(option, true)])
        #expect(keyboard.press(key(kVK_ANSI_E), [], layout: us) == [Step(option, false), Step(0xE9, true)])
    }

    @Test func keysWithoutACharacter() {
        var keyboard = Keyboard()
        for (code, keysym) in [(kVK_Return, 0xFF0D), (kVK_Escape, 0xFF1B), (kVK_Delete, 0xFF08), (kVK_F5, 0xFFC2), (kVK_DownArrow, 0xFF54)] {
            // macOS marks the arrows and F keys with a modifier of their own.
            #expect(keyboard.press(key(code), .function, layout: us) == [Step(UInt32(keysym), true)])
            #expect(keyboard.release(key(code)) == [Step(UInt32(keysym), false)])
        }
        #expect(keyboard.press(key(kVK_Delete), .command, layout: us) == [Step(command, true)] + tap(0xFF08))
        #expect(keyboard.release(key(kVK_Delete)) == [])
    }

    @Test func threeShortcutsStayHere() {
        #expect(OwnShortcut(key(kVK_ANSI_C), [.control, .command]) == .getText)
        #expect(OwnShortcut(key(kVK_ANSI_V), [.control, .command, .capsLock]) == .sendText)
        #expect(OwnShortcut(key(kVK_Escape), [.control, .option]) == .releaseKeyboard)
        #expect(OwnShortcut(key(kVK_ANSI_C), .command) == nil)
        #expect(OwnShortcut(key(kVK_ANSI_C), [.control, .command, .shift]) == nil)
    }

    /// Without a mouse the keyboard has to come back too.
    @MainActor @Test func theSameShortcutGivesTheKeyboardBack() throws {
        let vault = try Vault(own: MemoryItems(), shared: MemoryItems())
        let mac = Connection(profile: Profile(name: "a", host: "a", user: "u"), password: Secret("p"), access: .never)
        try vault.save(mac)
        let app = AppModel(vault: vault, preferences: Preferences(nil)), viewing = app.viewing(mac.id)
        defer { withExtendedLifetime(app) {} }
        let view = ScreenNSView(viewing), window = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        func update(mayAct: Bool) {
            view.update(renderer: nil, screen: .init(width: 10, height: 10), size: .fit, cursor: nil, mayAct: mayAct, hasKeyboard: viewing.hasKeyboard)
        }
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: UInt16(kVK_Escape)))
        update(mayAct: true)
        window.makeFirstResponder(view)
        #expect(view.shortcut(event) && !viewing.hasKeyboard)
        // Something else in the window has it now.
        window.makeFirstResponder(nil)
        #expect(view.shortcut(event) && viewing.hasKeyboard && window.firstResponder === view)
        viewing.hasKeyboard = false
        update(mayAct: false)
        #expect(!view.shortcut(event) && !viewing.hasKeyboard, "Not while the person only watches")
    }

    /// The renderer puts its layer to its own origin with each picture. A click
    /// beside what the person sees would be the result.
    @MainActor @Test func aPictureStaysInTheMiddle() throws {
        let vault = try Vault(own: MemoryItems(), shared: MemoryItems())
        let mac = Connection(profile: Profile(name: "a", host: "a", user: "u"), password: Secret("p"), access: .never)
        try vault.save(mac)
        let app = AppModel(vault: vault, preferences: Preferences(nil))
        defer { withExtendedLifetime(app) {} }
        let view = ScreenNSView(app.viewing(mac.id)), renderer = StandardFramebufferLayerRenderer()
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        view.update(renderer: renderer, screen: .init(width: 10, height: 10), size: .fit, cursor: nil, mayAct: true, hasKeyboard: false)
        view.layoutSubtreeIfNeeded()
        let context = try #require(CGContext(
            data: nil, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        renderer.present(image: try #require(context.makeImage()), cropRegion: nil)
        let layer = renderer.containerLayer
        #expect(layer.convert(layer.bounds, to: view.layer) == CGRect(x: 100, y: 0, width: 100, height: 100))
    }

    @Test func everyEntryOfTheMenuIsAKey() throws {
        for entry in KeysMenu.keys.joined() { _ = try KeyCombination(parsing: entry.keys) }
    }
}

@Suite struct ViewportTests {
    private func viewport(_ width: Int, _ height: Int, _ size: PictureSize = .fit) -> Viewport {
        Viewport(view: CGSize(width: 1000, height: 500), screen: .init(width: width, height: height), pixels: 2, size: size)
    }

    @Test func thePictureFitsWithBarsAtTwoSides() throws {
        let wide = viewport(2000, 500), high = viewport(500, 500)
        #expect(wide.picture == CGRect(x: 0, y: 125, width: 1000, height: 250))
        #expect(high.picture == CGRect(x: 250, y: 0, width: 500, height: 500))
        let middle = try #require(wide.pixel(at: CGPoint(x: 500, y: 250)))
        #expect(middle == (1000, 250))
    }

    @Test func theLastPixelCanBeReachedAndNothingBehindIt() throws {
        let viewport = viewport(500, 500)
        #expect(try #require(viewport.pixel(at: CGPoint(x: 749.9, y: 499.9))) == (499, 499))
        #expect(try #require(viewport.pixel(at: CGPoint(x: 5000, y: 5000))) == (499, 499))
        #expect(try #require(viewport.pixel(at: CGPoint(x: -5, y: -5))) == (0, 0))
    }

    @Test func aLargePictureMovesWithThePointer() throws {
        var viewport = viewport(4000, 500, .actual)
        #expect(viewport.picture.size == CGSize(width: 2000, height: 250))
        viewport.pointer = CGPoint(x: 0, y: 250)
        #expect(try #require(viewport.pixel(at: viewport.pointer)).x == 0)
        viewport.pointer.x = 999.9
        #expect(try #require(viewport.pixel(at: viewport.pointer)).x == 3999)
        #expect(viewport.picture.minY == 125)
    }

    @Test func withoutAPictureThereIsNoPixel() {
        #expect(viewport(0, 0).pixel(at: .zero) == nil)
        #expect(viewport(0, 0).picture == .zero)
    }

    @Test func aScrollKeepsItsFields() throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -30, wheel2: 12, wheel3: 0))
        let scroll = AppleScrollEvent(event, x: 3, y: 4)
        #expect((scroll.pointDeltaY, scroll.pointDeltaX) == (-30, 12))
        #expect(scroll.fixedDeltaY < 0 && scroll.fixedDeltaX > 0)
        #expect((scroll.x, scroll.y) == (3, 4))
        #expect(scroll.flags.contains(.continuous))
    }
}
