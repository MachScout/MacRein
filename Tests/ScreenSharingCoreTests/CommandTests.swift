import Foundation
import MCP
import Testing
@testable import ScreenSharingCore

@Suite struct CommandTests {
    @Test func defaults() throws {
        #expect(try Command(tool: "connect", arguments: ["profile": "mac"])
            == .connect(profile: "mac", session: nil))
        #expect(try Command(tool: "screenshot", arguments: [:]) == .screenshot(region: nil, scale: 1, format: .png))
        #expect(try Command(tool: "click", arguments: ["x": 3, "y": 4])
            == .click(PixelPoint(x: 3, y: 4), button: .left, count: 1))
        #expect(try Command(tool: "scroll", arguments: ["x": 1, "y": 2, "direction": "down"])
            == .scroll(PixelPoint(x: 1, y: 2), direction: .down, amount: 5))
    }

    @Test func wholeNumbersMayBeWrittenAsDoubles() throws {
        #expect(try Command(tool: "move", arguments: ["x": 10.0, "y": 0]) == .move(PixelPoint(x: 10, y: 0)))
    }

    @Test func region() throws {
        #expect(try Command(tool: "screenshot", arguments: [
            "region": ["x": 1, "y": 2, "width": 3, "height": 4], "scale": 0.5, "format": "jpeg",
        ]) == .screenshot(region: PixelRect(x: 1, y: 2, width: 3, height: 4), scale: 0.5, format: .jpeg))
    }

    @Test(arguments: [
        ("connect", [:]),
        ("connect", ["profile": ""]),
        ("connect", ["profile": "mac", "session": "other"]),
        ("accept_key", ["profile": "mac"]),
        ("disconnect", ["now": true]),
        ("screenshot", ["scale": 0]),
        ("screenshot", ["scale": 1.5]),
        ("screenshot", ["scale": .double(.nan)]),
        ("screenshot", ["region": ["x": 0, "y": 0, "width": 0, "height": 5]]),
        ("screenshot", ["region": ["x": 0, "y": 0, "width": 5]]),
        ("screenshot", ["region": ["x": 0, "y": 0, "width": 5, "height": 5, "z": 1]]),
        ("click", ["x": 1]),
        ("click", ["x": -1, "y": 0]),
        ("click", ["x": 1.5, "y": 0]),
        ("click", ["x": "1", "y": 0]),
        ("click", ["x": 70_000, "y": 0]),
        ("click", ["x": 1, "y": 1, "count": 4]),
        ("click", ["x": 1, "y": 1, "button": "back"]),
        ("click", ["x": 1, "y": 1, "colour": "red"]),
        ("drag", ["from_x": 1, "from_y": 1, "to_x": 2]),
        ("scroll", ["x": 1, "y": 1]),
        ("type_text", ["text": ""]),
        ("type_text", ["text": "\u{07}"]),
        ("type_text", ["text": "a😀"]),
        ("key", ["keys": "cmd+"]),
        ("clipboard_set", [:]),
        ("format_disk", [:]),
    ] as [(String, [String: Value])])
    func refuses(tool: String, arguments: [String: Value]) {
        #expect(throws: ToolError.self) { try Command(tool: tool, arguments: arguments) }
    }

    @Test func files() throws {
        #expect(try Command(tool: "get_files", arguments: [:]) == .getFiles(paths: nil, folder: nil))
        #expect(try Command(tool: "get_files", arguments: ["paths": ["/a b"], "folder": "~/a"]) == .getFiles(
            paths: ["/a b"], folder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("a")))
        #expect(try Command(tool: "send_files", arguments: ["paths": ["/a/b.txt", "/a/x/../c"], "folder": "/tmp"])
            == .sendFiles([URL(fileURLWithPath: "/a/b.txt"), URL(fileURLWithPath: "/a/c")], folder: "/tmp"))
        let wrong: [Value] = [[], "/a", ["a.txt"], ["/a/x.txt", "/b/X.txt"], [1], [""],
                              .array((0...Command.maxFiles).map { .string("/\($0)") })]
        for paths in wrong {
            #expect(throws: ToolError.self) { try Command(tool: "send_files", arguments: ["paths": paths]) }
        }
        #expect(throws: ToolError.self) { try Command(tool: "get_files", arguments: ["paths": ["~/a"]]) }
        #expect(throws: ToolError.self) {
            try Command(tool: "send_files", arguments: ["paths": ["/a"], "folder": "~/a"])
        }
    }

    @Test func pathsAsFinderCopiesThem() throws {
        #expect(try RemotePaths.parse("/a/big.bin '/a/звіт #1.txt' '/a/it'\\''s'", intoFolder: false) == ["/a/big.bin", "/a/звіт #1.txt", "/a/it's"])
        #expect(try RemotePaths.parse("/a/b\\ c \"/a/d e\"\n", intoFolder: false) == ["/a/b c", "/a/d e"])
        // The last is what cmd+c leaves: names without folders.
        for text in ["", "a.txt", "/a b", "'/a", "/a\\", "big.bin\rзвіт.txt"] {
            #expect(throws: ToolError.self) { try RemotePaths.parse(text, intoFolder: false) }
        }
    }

    @Test(arguments: ["/x/.zshenv", "/x/.config/", "/x/.config/./", "/x/.\u{0301}a", "/x/\u{200C}.zshenv"])
    func hiddenNamesFromTheClipboardStayOutOfAFolder(path: String) throws {
        let error = #expect(throws: ToolError.self) {
            try RemotePaths.parse("/x/a.txt '\(path)'", intoFolder: true)
        }
        #expect(error?.localizedDescription.contains("in paths") == true)
        // A temporary folder gives a name no meaning, and the caller may name any.
        #expect(try RemotePaths.parse("/x/a.txt '\(path)'", intoFolder: false) == ["/x/a.txt", path])
        #expect(try Command(tool: "get_files", arguments: ["paths": [.string(path)], "folder": "/tmp"])
            == .getFiles(paths: [path], folder: URL(fileURLWithPath: "/tmp")))
    }

    @Test func visibleNamesFromTheClipboardGoIntoAFolder() throws {
        #expect(try RemotePaths.parse("/x/.git/a.txt /x/a.b '/x/звіт #1'", intoFolder: true)
            == ["/x/.git/a.txt", "/x/a.b", "/x/звіт #1"])
    }

    @Test(arguments: ["/", "//", "/x/..", "/x/../"])
    func getFilesNeedsANameAtTheEnd(path: String) {
        #expect(throws: ToolError.self) { try Command(tool: "get_files", arguments: ["paths": [.string(path)]]) }
        #expect(throws: ToolError.self) { try RemotePaths.parse(path, intoFolder: false) }
    }

    @Test func tooLongText() {
        #expect(throws: ToolError.self) {
            try Command(tool: "type_text", arguments: ["text": .string(String(repeating: "a", count: 5_001))])
        }
    }

    @Test func everyListedToolIsKnown() {
        for tool in Tools.all {
            do { _ = try Command(tool: tool.name, arguments: [:]) } catch {
                #expect(!error.localizedDescription.contains("There is no tool"), "\(tool.name)")
            }
        }
        #expect(Tools.all.count == 15)
    }

    /// A wrong argument is told without its value: one of them is a password.
    @Test(arguments: ["name", "host", "port", "user", "password", "session", "read_only", "part", "x"])
    func aWrongArgumentIsNotRepeated(_ wrong: String) throws {
        let good: [String: Value] = ["name": "n", "host": "h", "user": "u", "password": "MARKER-1", "port": 5900, "session": "console", "read_only": false]
        for bad in [Value.array(["MARKER-2"]), ["MARKER-3": "MARKER-4"], "MARKER-5"] {
            for tool in ["add_connection", "type_credential"] {
                var arguments = tool == "add_connection" ? good : ["name": "n", "part": "password"]
                arguments[wrong] = bad
                do {
                    let command = try Command(tool: tool, arguments: arguments)
                    var dumped = ""
                    dump(command, to: &dumped)
                    if tool == "add_connection" { for text in ["\(command)", dumped] { #expect(!text.contains("MARKER-1")) } }
                } catch { #expect(!"\(error)".contains("MARKER") && !error.localizedDescription.contains("MARKER")) }
            }
        }
    }

    @Test func onlyTheAppHasTheToolsForCredentials() {
        let new: Set = ["add_connection", "list_credentials", "type_credential"]
        #expect(new.isDisjoint(with: Tools.all.map(\.name)) && new.isSubset(of: Tools.ofApp.map(\.name)))
    }
}
