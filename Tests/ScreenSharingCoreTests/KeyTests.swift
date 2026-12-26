import Testing
@testable import ScreenSharingCore

@Suite struct KeyTests {
    @Test(arguments: [
        ("return", [], 0xFF0D), ("Escape", [], 0xFF1B), ("a", [], 0x61), ("F12", [], 0xFFC9),
        ("cmd+s", [0xFFEB], 0x73), ("cmd+shift+A", [0xFFEB, 0xFFE1], 0x61),
        ("ctrl + alt + delete", [0xFFE3, 0xFFE7], 0xFF08), ("cmd+plus", [0xFFEB], 0x2B),
        ("shift", [], 0xFFE1), ("cmd+ф", [0xFFEB], 0x0100_0444),
    ] as [(String, [UInt32], UInt32)])
    func parses(text: String, modifiers: [UInt32], key: UInt32) throws {
        let combination = try KeyCombination(parsing: text)
        #expect(combination.modifiers == modifiers)
        #expect(combination.key == key)
    }

    @Test(arguments: ["", "+", "cmd+", "cmd++", "hyper+a", "cmd+cmd+a", "command+cmd+a", "f13", "cmd+shift", "ab"])
    func refuses(text: String) {
        #expect(throws: ToolError.self) { try KeyCombination(parsing: text) }
    }

    @Test func text() throws {
        #expect(try Keysym.forText("Aé\n\t") == [0x41, 0xE9, 0xFF0D, 0xFF09])
        #expect(try Keysym.forText("Привіт".filter { "Пі".contains($0) }) == [0x0100_041F, 0x0100_0456])
        #expect(try Keysym.forText("a\r\nb") == [0x61, 0xFF0D, 0x62])
        // Two scalars that make up one letter.
        #expect(try Keysym.forText("и\u{306}") == [0x0100_0439])
    }

    @Test func refusesWhatIsNoKey() {
        #expect(throws: ToolError.self) { try Keysym.forText("ok 👨‍👩‍👧") }
        #expect(throws: ToolError.self) { try Keysym.forText("\u{1B}") }
    }
}
