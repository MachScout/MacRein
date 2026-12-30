import Foundation
import ScreenSharingCore

/// The settings of an AI app where its MCP servers are, and how `macrein` gets
/// into them. All else in the file stays as it is, letter for letter.
enum ClientApp: String, CaseIterable, Identifiable {
    case claudeCode, codex
    var id: Self { self }
    var title: String { self == .claudeCode ? "Claude Code" : "Codex" }
    /// In the home folder.
    var file: String { self == .claudeCode ? ".claude.json" : ".codex/config.toml" }

    func command(_ relay: String) -> String {
        let path = "'" + relay.replacing("'", with: "'\\''") + "'"
        return self == .claudeCode ? "claude mcp add --scope user macrein -- \(path)" : "codex mcp add macrein -- \(path)"
    }

    /// For any app that takes the usual JSON.
    static func json(_ relay: String) -> String { "{\"mcpServers\": {\"macrein\": {\"command\": \(quoted(relay))}}}" }

    struct Change: Equatable {
        /// What is there for macrein now.
        let old: String?
        let new: String
        /// The whole file after the change.
        let text: String
        /// Not if macrein is started from the right place already.
        let isNeeded: Bool
    }

    /// Throws if the file is not as expected. Then it is not touched.
    func change(_ text: String, relay: String) throws -> Change {
        self == .claudeCode ? try Self.changeJSON(text, relay) : try Self.changeTOML(text, relay)
    }

    private static let odd = ToolError("MacRein does not understand this file well enough to change it. Use the command instead.")

    /// Fits JSON and TOML.
    private static func quoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    // MARK: - JSON

    private static func changeJSON(_ text: String, _ relay: String) throws -> Change {
        let new = "{\"command\": \(quoted(relay))}"
        guard !text.allSatisfy(\.isWhitespace) else {
            return Change(old: nil, new: new, text: "{\n  \"mcpServers\": {\n    \"macrein\": \(new)\n  }\n}\n", isNeeded: true)
        }
        guard let before = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw odd }
        var bytes = Array(text.utf8)
        let json = JSONPlaces(bytes: bytes)
        let root = try json.members(at: json.skipSpace(0))
        var old: String?
        func insert(_ name: String, _ value: String, into object: JSONPlaces.Object) {
            // On a line of its own where the others are.
            var space = Array(bytes[(object.start + 1)..<(object.members.first?.key.lowerBound ?? object.start + 1)])
            if !space.contains(10) { space = [] }
            bytes.insert(contentsOf: space + Array("\"\(name)\": \(value)\(object.members.isEmpty ? "" : ",\(space.isEmpty ? " " : "")")".utf8), at: object.start + 1)
        }
        if let servers = try root.value(of: "mcpServers") {
            guard bytes[servers.lowerBound] == UInt8(ascii: "{") else { throw odd }
            let all = try json.members(at: servers.lowerBound)
            if let place = try all.value(of: "macrein") {
                old = String(decoding: bytes[place], as: UTF8.self)
                bytes.replaceSubrange(place, with: Array(new.utf8))
            } else { insert("macrein", new, into: all) }
        } else { insert("mcpServers", "{\"macrein\": \(new)}", into: root) }

        // Nothing else may differ.
        let after = String(decoding: bytes, as: UTF8.self)
        guard var result = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
              var servers = result["mcpServers"] as? [String: Any],
              (servers["macrein"] as? [String: String]) == ["command": relay] else { throw odd }
        servers["macrein"] = (before["mcpServers"] as? [String: Any])?["macrein"]
        result["mcpServers"] = before["mcpServers"] == nil && servers.isEmpty ? nil : servers
        guard NSDictionary(dictionary: result).isEqual(to: before) else { throw odd }
        let there = (before["mcpServers"] as? [String: Any])?["macrein"] as? [String: Any]
        let isRight = there?["command"] as? String == relay && (there?["args"] as? [Any])?.isEmpty != false
        return Change(old: old, new: new, text: after, isNeeded: !isRight)
    }

    // MARK: - TOML

    private static func changeTOML(_ text: String, _ relay: String) throws -> Change {
        let header = "[mcp_servers.macrein]", command = "command = \(quoted(relay))"
        let new = "\(header)\n\(command)"
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func trimmed(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }
        // Other ways to write the same table, which only a real parser could tell apart.
        guard !text.contains("\"\"\""), !text.contains("'''"),
              !lines.contains(where: { trimmed($0).hasPrefix("mcp_servers") || (trimmed($0).hasPrefix("[") && $0.contains("macrein") && !trimmed($0).hasPrefix("[mcp_servers.macrein")) })
        else { throw odd }
        guard let start = lines.firstIndex(where: { trimmed($0) == header }) else {
            guard !text.contains("mcp_servers.macrein") else { throw odd }
            while lines.last?.isEmpty == true { lines.removeLast() }
            return Change(old: nil, new: new, text: (lines + (lines.isEmpty ? [] : [""]) + [header, command, ""]).joined(separator: "\n"), isNeeded: true)
        }
        let end = lines[(start + 1)...].firstIndex { trimmed($0).hasPrefix("[") } ?? lines.endIndex
        let old = lines[start..<end].map(trimmed).filter { !$0.isEmpty }
        var table = [header, command]
        for line in lines[(start + 1)..<end].map(trimmed) where !line.isEmpty {
            if line.hasPrefix("#") { table.append(line); continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { trimmed(String($0)) }
            guard parts.count == 2, parts[0].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { throw odd }
            // A list over several lines would not end here.
            guard parts[1].count(where: { $0 == "[" }) == parts[1].count(where: { $0 == "]" }) else { throw odd }
            if parts[0] != "command", parts[0] != "args" { table.append(line) }
        }
        lines.replaceSubrange(start..<end, with: table + (end < lines.endIndex ? [""] : lines.last == "" ? [""] : []))
        return Change(old: old.joined(separator: "\n"), new: table.joined(separator: "\n"), text: lines.joined(separator: "\n"), isNeeded: !old.contains(command))
    }
}

/// Finds the places of members in a JSON text that has been checked already.
private struct JSONPlaces {
    struct Object {
        let start: Int
        let members: [(name: String, key: Range<Int>, value: Range<Int>)]
        /// The same name twice has no clear meaning.
        func value(of name: String) throws -> Range<Int>? {
            let all = members.filter { $0.name == name }
            guard all.count < 2 else { throw ToolError("\"\(name)\" is there twice in this file. Repair it first.") }
            return all.first?.value
        }
    }
    let bytes: [UInt8]
    private static let end = ToolError("The file ends too early.")

    func skipSpace(_ at: Int) -> Int {
        var at = at
        while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
        return at
    }

    private func skipString(_ start: Int) throws -> Int {
        var at = start + 1
        while at < bytes.count {
            if bytes[at] == UInt8(ascii: "\\") { at += 2; continue }
            if bytes[at] == UInt8(ascii: "\"") { return at + 1 }
            at += 1
        }
        throw Self.end
    }

    private func skipValue(_ start: Int) throws -> Int {
        guard start < bytes.count else { throw Self.end }
        var at = start, depth = 0
        while at < bytes.count {
            switch bytes[at] {
            case UInt8(ascii: "\""): at = try skipString(at) - 1
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return at }
                depth -= 1
                if depth == 0 { return at + 1 }
            case UInt8(ascii: ","), 0x20, 0x09, 0x0A, 0x0D: if depth == 0 { return at }
            default: break
            }
            at += 1
            if depth == 0, at <= bytes.count, bytes[at - 1] == UInt8(ascii: "\"") { return at }
        }
        throw Self.end
    }

    func members(at start: Int) throws -> Object {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "{") else { throw Self.end }
        var all: [(String, Range<Int>, Range<Int>)] = []
        var at = skipSpace(start + 1)
        while at < bytes.count, bytes[at] != UInt8(ascii: "}") {
            let key = at..<(try skipString(at))
            let name = try JSONDecoder().decode(String.self, from: Data(bytes[key]))
            at = skipSpace(key.upperBound)
            guard at < bytes.count, bytes[at] == UInt8(ascii: ":") else { throw Self.end }
            at = skipSpace(at + 1)
            let value = at..<(try skipValue(at))
            all.append((name, key, value))
            at = skipSpace(value.upperBound)
            if at < bytes.count, bytes[at] == UInt8(ascii: ",") { at = skipSpace(at + 1) }
        }
        return Object(start: start, members: all)
    }
}

/// A file that the person has chosen. The sandbox lets the app into no other.
struct ClientFile {
    let url: URL

    /// Must be the real file: a link would be replaced by a file.
    init(_ url: URL, for client: ClientApp) throws {
        let real = url.resolvingSymlinksInPath()
        guard real.lastPathComponent == (client.file as NSString).lastPathComponent else {
            throw ToolError("This is not \((client.file as NSString).lastPathComponent) of \(client.title).")
        }
        self.url = real
    }

    func read() throws -> String {
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else { throw ToolError("This file is not a text in UTF-8.") }
        return text
    }

    /// Writes what was shown, on top of what the file has now: the other app can
    /// have changed something else in it meanwhile.
    func apply(_ shown: ClientApp.Change, for client: ClientApp, relay: String) throws {
        let change = try client.change(read(), relay: relay)
        guard change.old == shown.old, change.new == shown.new else {
            throw ToolError("The file has changed since it was shown. Look at it again.")
        }
        let data = Data(change.text.utf8)
        let rights = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        do { try data.write(to: url, options: .atomic) } catch {
            // Where no new file can be made beside it.
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            try handle.truncate(atOffset: UInt64(data.count))
        }
        if let rights { try? FileManager.default.setAttributes([.posixPermissions: rights], ofItemAtPath: url.path) }
    }
}
