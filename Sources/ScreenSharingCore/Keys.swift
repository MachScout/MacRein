import Foundation

/// A key with its modifiers, such as `cmd+shift+a`, as X11 keysyms.
public struct KeyCombination: Equatable, Sendable {
    public let modifiers: [UInt32]
    public let key: UInt32

    /// macOS reads Meta as Option and Super as Command.
    static let modifierNames: [String: UInt32] = [
        "cmd": 0xFFEB, "command": 0xFFEB,
        "shift": 0xFFE1,
        "ctrl": 0xFFE3, "control": 0xFFE3,
        "alt": 0xFFE7, "opt": 0xFFE7, "option": 0xFFE7,
    ]

    static let keyNames: [String: UInt32] = {
        var names: [String: UInt32] = [
            "return": 0xFF0D, "enter": 0xFF0D, "tab": 0xFF09, "space": 0x20,
            "escape": 0xFF1B, "esc": 0xFF1B,
            "backspace": 0xFF08, "delete": 0xFF08, "forward_delete": 0xFFFF,
            "home": 0xFF50, "left": 0xFF51, "up": 0xFF52, "right": 0xFF53, "down": 0xFF54,
            "page_up": 0xFF55, "page_down": 0xFF56, "end": 0xFF57, "plus": 0x2B,
        ]
        for number in 1...12 { names["f\(number)"] = 0xFFBE + UInt32(number - 1) }
        return names
    }()

    public init(parsing text: String) throws {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !parts.contains("") else {
            throw ToolError("\"\(text)\" is not a key. Use for example return, cmd+s, cmd+shift+a, or plus for +.")
        }
        var modifiers: [UInt32] = []
        for part in parts.dropLast() {
            guard let modifier = Self.modifierNames[part.lowercased()] else {
                throw ToolError("\"\(part)\" is not a modifier. Use cmd, shift, ctrl or alt.")
            }
            guard !modifiers.contains(modifier) else {
                throw ToolError("The modifier \"\(part)\" is there twice in \"\(text)\".")
            }
            modifiers.append(modifier)
        }
        if let named = Self.keyNames[last.lowercased()] {
            key = named
        } else if let modifier = Self.modifierNames[last.lowercased()], modifiers.isEmpty {
            key = modifier
        } else if last.count == 1, let keysym = Keysym.forCharacter(Character(last.lowercased())) {
            // Cmd+A means the key A; Shift has to be named.
            key = keysym
        } else {
            throw ToolError(
                "\"\(last)\" is not a key. Use one character or one of: "
                    + Self.keyNames.keys.sorted().joined(separator: ", ") + ".")
        }
        self.modifiers = modifiers
    }

    /// Its name for a list that is kept, only with Command or Control: one key
    /// after another, also with Shift or Option, can spell a password.
    public var shortcutName: String? {
        guard modifiers.contains(where: { [0xFFEB, 0xFFE3].contains($0) }) else { return nil }
        let signs: [(UInt32, String)] = [(0xFFE3, "⌃"), (0xFFE7, "⌥"), (0xFFE1, "⇧"), (0xFFEB, "⌘")]
        let name = Self.keyNames.filter { $0.value == key }.keys.max { ($0.count, $0) < ($1.count, $1) }
        let code = key >= 0x0100_0000 ? key - 0x0100_0000 : key
        let last = name ?? Unicode.Scalar(code).map { String($0).uppercased() } ?? "a key"
        return signs.filter { modifiers.contains($0.0) }.map(\.1).joined() + (last.count > 1 ? " \(last.replacing("_", with: " "))" : last)
    }
}

public enum Keysym {
    /// The keysym of a character that is one Unicode scalar when composed.
    public static func forCharacter(_ character: Character) -> UInt32? {
        let scalars = String(character).precomposedStringWithCanonicalMapping.unicodeScalars
        guard let scalar = scalars.first, scalars.count == 1 else {
            return character == "\r\n" ? 0xFF0D : nil
        }
        switch scalar.value {
        case 0x0A, 0x0D: return 0xFF0D
        case 0x09: return 0xFF09
        case 0x20...0x7E, 0xA0...0xFF: return scalar.value
        // macOS 27.3.1 drops characters above U+FFFF, such as emoji, without a word.
        case 0x100...0xFFFF: return 0x0100_0000 | scalar.value
        default: return nil
        }
    }

    /// Keysyms for a whole text, or an error before anything is typed.
    public static func forText(_ text: String) throws -> [UInt32] {
        try text.map { character in
            guard let keysym = forCharacter(character) else {
                let code = character.unicodeScalars.map { String(format: "U+%04X", $0.value) }
                throw ToolError(
                    "Can't type the character \(code.joined(separator: " ")); nothing was typed. "
                        + "Use clipboard_set and cmd+v for it.")
            }
            return keysym
        }
    }
}
