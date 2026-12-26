import Foundation
import Testing
@testable import ScreenSharingCore

@Suite struct LocalFilesTests {
    @Test func movesWithoutReplacing() throws {
        let folder = temporaryFolder().url
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: target.appendingPathComponent("a.txt"))
        var names: [String] = []
        for _ in 0..<2 {
            let file = folder.appendingPathComponent("a.txt")
            try Data("new".utf8).write(to: file)
            names.append(try LocalFiles.move(file, into: target).lastPathComponent)
        }
        #expect(names == ["a 2.txt", "a 3.txt"])
        #expect(try String(contentsOf: target.appendingPathComponent("a.txt"), encoding: .utf8) == "old")
    }

    /// SCREEN_SHARING_TEST_VOLUME may name a folder on another volume, where a move is a copy.
    @Test func keepsTheMarkOfADownload() throws {
        let folder = temporaryFolder().url
        defer { try? FileManager.default.removeItem(at: folder) }
        let other = ProcessInfo.processInfo.environment["SCREEN_SHARING_TEST_VOLUME"]
        let target = (other.map { URL(fileURLWithPath: $0) } ?? folder).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: target) }
        let app = folder.appendingPathComponent("Some.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: app.appendingPathComponent("run"))
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("link").path, withDestinationPath: "run")
        let mark = "0081;1;test;"
        for item in ["", "run", "link"] {
            let path = app.appendingPathComponent(item).path
            try #require(setxattr(path, "com.apple.quarantine", mark, mark.utf8.count, 0, XATTR_NOFOLLOW) == 0)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.appendingPathComponent("run").path)

        let moved = try LocalFiles.move(app, into: target)
        for item in ["", "run", "link"] {
            var value = [UInt8](repeating: 0, count: 100)
            let count = getxattr(moved.appendingPathComponent(item).path, "com.apple.quarantine", &value, 100, 0, XATTR_NOFOLLOW)
            // A copy to another volume keeps the flags, which count, but not who downloaded it.
            #expect(String(decoding: value.prefix(max(0, count)), as: UTF8.self).hasPrefix("0081;"), "\(item)")
        }
        let mode = try FileManager.default.attributesOfItem(atPath: moved.appendingPathComponent("run").path)[.posixPermissions]
        // Volumes without permissions, such as exFAT, have their own answer.
        if other == nil { #expect(mode as? Int == 0o555) }
    }

    @Test func refusesWhatCannotBeSent() throws {
        let folder = temporaryFolder().url
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try LocalFiles.checkSource(folder)
        try LocalFiles.checkFolder(folder)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/etc/hosts")
        for path in [link, folder.appendingPathComponent("none"), URL(fileURLWithPath: "/dev/null")] {
            #expect(throws: ToolError.self) { try LocalFiles.checkSource(path) }
        }
        #expect(throws: ToolError.self) { try LocalFiles.checkFolder(folder.appendingPathComponent("none")) }
    }
}
