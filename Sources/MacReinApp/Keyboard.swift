import AppKit
import Carbon.HIToolbox
import ScreenSharingCore

/// One keyboard layout of macOS, which gives them only to the main thread.
@MainActor
struct Layout {
    private let data: Data

    private init?(_ source: TISInputSource?) {
        guard let source, let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    }

    /// The one that is chosen now. With an input method it is the layout under it.
    static var current: Layout? { Layout(TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()) }

    static func named(_ id: String) -> Layout? {
        let filter = [kTISPropertyInputSourceID: "com.apple.keylayout.\(id)"] as CFDictionary
        let found = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        return Layout(found?.first)
    }

    /// What the key gives, and "" for the first half of an accent. `dead` keeps
    /// that half for the next key.
    func text(_ key: UInt16, shift: Bool = false, option: Bool = false, caps: Bool = false, dead: inout UInt32) -> String {
        let modifiers = (shift ? shiftKey : 0) | (option ? optionKey : 0) | (caps ? alphaLock : 0)
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = data.withUnsafeBytes {
            UCKeyTranslate(
                $0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, key, UInt16(kUCKeyActionDown),
                UInt32(modifiers >> 8), UInt32(LMGetKbdType()), 0, &dead, characters.count, &length, &characters)
        }
        return status == noErr ? String(utf16CodeUnits: characters, count: length) : ""
    }
}

/// Turns keys of this Mac into those of the protocol.
///
/// A shortcut names the key, so command-C works with every layout here. Text
/// names the character, so it comes out the same with every layout there.
@MainActor
struct Keyboard {
    nonisolated struct Step: Equatable {
        let key: UInt32
        let down: Bool
        init(_ key: UInt32, _ down: Bool) { (self.key, self.down) = (key, down) }
    }

    private static let modifiers: [(flag: NSEvent.ModifierFlags, key: UInt32)] =
        [(.control, 0xFFE3), (.option, 0xFFE7), (.shift, 0xFFE1), (.command, 0xFFEB)]

    /// Keys without a character, or whose character is not what they do.
    private static let special: [Int: UInt32] = [
        kVK_Return: 0xFF0D, kVK_ANSI_KeypadEnter: 0xFF0D, kVK_Tab: 0xFF09, kVK_Space: 0x20, kVK_Delete: 0xFF08,
        kVK_Escape: 0xFF1B, kVK_ForwardDelete: 0xFFFF, kVK_Home: 0xFF50, kVK_LeftArrow: 0xFF51, kVK_UpArrow: 0xFF52,
        kVK_RightArrow: 0xFF53, kVK_DownArrow: 0xFF54, kVK_PageUp: 0xFF55, kVK_PageDown: 0xFF56, kVK_End: 0xFF57,
        kVK_F1: 0xFFBE, kVK_F2: 0xFFBF, kVK_F3: 0xFFC0, kVK_F4: 0xFFC1, kVK_F5: 0xFFC2, kVK_F6: 0xFFC3,
        kVK_F7: 0xFFC4, kVK_F8: 0xFFC5, kVK_F9: 0xFFC6, kVK_F10: 0xFFC7, kVK_F11: 0xFFC8, kVK_F12: 0xFFC9,
    ]

    private static let us = Layout.named("US")
    private var held: NSEvent.ModifierFlags = []
    /// What each key sent when it went down: with other modifiers it may give
    /// something else when it comes up.
    private var down: [UInt16: UInt32] = [:]
    private var dead: UInt32 = 0

    mutating func change(to flags: NSEvent.ModifierFlags) -> [Step] {
        let steps = Self.modifiers.compactMap { flag, key in
            held.contains(flag) == flags.contains(flag) ? nil : Step(key, flags.contains(flag))
        }
        held = flags
        return steps
    }

    mutating func press(_ key: UInt16, _ flags: NSEvent.ModifierFlags, layout: Layout? = .current) -> [Step] {
        let changed = change(to: flags)
        let isShortcut = !flags.isDisjoint(with: [.command, .control])
        if let code = Self.special[Int(key)] {
            dead = 0
            // macOS doesn't tell when a key comes up while command is down.
            if flags.contains(.command) { return changed + [Step(code, true), Step(code, false)] }
            down[key] = code
            return changed + [Step(code, true)]
        }
        if isShortcut {
            dead = 0
            var none: UInt32 = 0
            guard let code = Self.keysyms((Self.us ?? layout)?.text(key, dead: &none) ?? "").first else { return changed }
            return changed + [Step(code, true), Step(code, false)]
        }
        let text = layout?.text(
            key, shift: flags.contains(.shift), option: flags.contains(.option), caps: flags.contains(.capsLock), dead: &dead) ?? ""
        let codes = Self.keysyms(text)
        guard !codes.isEmpty else { return changed }
        // The character is made already, so option may not change it again there.
        if flags.contains(.option) || codes.count > 1 {
            let option = flags.contains(.option) ? [Step(0xFFE7, false)] : []
            return changed + option + codes.flatMap { [Step($0, true), Step($0, false)] } + option.map { Step($0.key, true) }
        }
        down[key] = codes[0]
        return changed + [Step(codes[0], true)]
    }

    mutating func release(_ key: UInt16) -> [Step] { down.removeValue(forKey: key).map { [Step($0, false)] } ?? [] }

    /// For when the keys go to somebody else. The session lets go of them itself.
    mutating func forget() { (held, down, dead) = ([], [:], 0) }

    private static func keysyms(_ text: String) -> [UInt32] {
        text.filter { !$0.unicodeScalars.contains { $0.value < 0x20 || (0xF700...0xF8FF).contains($0.value) } }
            .compactMap(Keysym.forCharacter)
    }
}

/// Shortcuts of MacRein itself while the keyboard belongs to the other Mac.
enum OwnShortcut {
    case getText, sendText, releaseKeyboard

    init?(_ key: UInt16, _ flags: NSEvent.ModifierFlags) {
        switch (Int(key), flags.intersection([.command, .control, .option, .shift])) {
        case (kVK_ANSI_C, [.control, .command]): self = .getText
        case (kVK_ANSI_V, [.control, .command]): self = .sendText
        case (kVK_Escape, [.control, .option]): self = .releaseKeyboard
        default: return nil
        }
    }
}
