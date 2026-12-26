import Foundation
import MCP
import Testing
@testable import ScreenSharingCore

@MainActor final class FakeScreen: RemoteScreen {
    var profile: Profile?
    var performed: [Command] = []
    var running = 0
    init(readOnly: Bool) { profile = Profile(name: "mac", host: "mac", user: "me", readOnly: readOnly) }
    func perform(_ command: Command) async throws -> CallTool.Result {
        running += 1
        #expect(running == 1, "Calls must not overlap")
        try await Task.sleep(for: .milliseconds(5))
        running -= 1
        performed.append(command)
        return .text("ok")
    }
}

@MainActor @Suite struct ServiceTests {
    static let changing: [(String, [String: Value])] = [
        ("click", ["x": 1, "y": 1]), ("move", ["x": 1, "y": 1]),
        ("drag", ["from_x": 1, "from_y": 1, "to_x": 2, "to_y": 2]),
        ("scroll", ["x": 1, "y": 1, "direction": "up"]),
        ("type_text", ["text": "a"]), ("key", ["keys": "a"]), ("clipboard_set", ["text": "a"]),
        ("send_files", ["paths": ["/etc/hosts"]]),
    ]
    static let looking: [(String, [String: Value])] = [
        ("connect", ["profile": "mac"]), ("accept_key", ["profile": "mac", "fingerprint": "SHA256:x"]),
        ("disconnect", [:]), ("status", [:]),
        ("screenshot", [:]), ("clipboard_get", [:]), ("get_files", [:]),
    ]

    @Test func readOnlyRefusesEverythingThatChanges() async {
        let screen = FakeScreen(readOnly: true)
        let service = ToolService(screen: screen)
        for (tool, arguments) in Self.changing {
            #expect(await service.call(tool, arguments).isError == true, "\(tool)")
        }
        #expect(screen.performed.isEmpty)
        for (tool, arguments) in Self.looking {
            #expect(await service.call(tool, arguments).isError != true, "\(tool)")
        }
        // A new tool has to be put into one of the two lists.
        #expect(Set((Self.changing + Self.looking).map(\.0)) == Set(Tools.all.map(\.name)))
    }

    @Test func otherwiseAllIsDone() async {
        let screen = FakeScreen(readOnly: false)
        let service = ToolService(screen: screen)
        for (tool, arguments) in Self.changing {
            #expect(await service.call(tool, arguments).isError != true, "\(tool)")
        }
        #expect(screen.performed.count == Self.changing.count)
    }

    @Test func callsRunOneAfterAnother() async {
        let screen = FakeScreen(readOnly: false)
        let service = ToolService(screen: screen)
        await withTaskGroup(of: Void.self) { group in
            for x in 0..<10 { group.addTask { _ = await service.call("move", ["x": .int(x), "y": 0]) } }
        }
        #expect(screen.performed.count == 10)
    }

    @Test func wrongArgumentsAreAnErrorOfTheTool() async {
        let screen = FakeScreen(readOnly: false)
        #expect(await ToolService(screen: screen).call("click", [:]).isError == true)
        #expect(screen.performed.isEmpty)
    }
}

@Suite struct ProfileTests {
    @Test func savesAndLoads() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let store = ProfileStore(folder: folder)
        #expect(try store.load().isEmpty)
        let profile = Profile(name: "vm", host: "Mac.local", user: "agent", readOnly: true)
        try store.save(profile)
        #expect(try store.profile(named: "vm") == profile)
        #expect(profile.keychainAccount == "agent@mac.local:5900")
        let mode = try FileManager.default.attributesOfItem(atPath: folder.profilesFile.path)[.posixPermissions]
        #expect(mode as? Int == 0o600)
        try store.remove(named: "vm")
        #expect(throws: ToolError.self) { try store.profile(named: "vm") }
    }

    @Test func portAndReadOnlyMayBeLeftOut() throws {
        let profile = try JSONDecoder().decode(
            Profile.self, from: Data(#"{"name": "a", "host": "b", "user": "c"}"#.utf8))
        #expect(profile == Profile(name: "a", host: "b", port: 5900, user: "c", readOnly: false))
    }

    @Test func refusesWhatCannotWork() {
        #expect(throws: ToolError.self) { try Profile(name: "a", host: "", user: "c").validate() }
        #expect(throws: ToolError.self) { try Profile(name: "a", host: "b", user: "").validate() }
        #expect(throws: ToolError.self) {
            try Profile(name: "a", host: "b", user: String(repeating: "ї", count: 32)).validate()
        }
    }
}
