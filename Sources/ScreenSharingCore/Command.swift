import Foundation
import MCP

public enum SessionChoice: String, CaseIterable, Codable, Sendable { case console, own }
public enum MouseButton: String, CaseIterable, Sendable {
    case left, middle, right
    public var mask: UInt8 {
        switch self {
        case .left: 1
        case .middle: 2
        case .right: 4
        }
    }
}
public enum ScrollDirection: String, CaseIterable, Sendable { case up, down, left, right }
public enum PictureFormat: String, CaseIterable, Sendable { case png, jpeg }

/// What `type_credential` types.
public enum CredentialPart: String, CaseIterable, Sendable { case userName = "user_name", password }

/// A tool call with checked arguments.
public enum Command: Equatable, Sendable {
    /// Without a session it is the usual one of the Mac.
    case connect(profile: String, session: SessionChoice?)
    case acceptKey(profile: String, fingerprint: String)
    case disconnect
    case listConnections
    case addConnection(Profile, password: Secret, session: SessionChoice)
    case listCredentials
    case typeCredential(name: String, CredentialPart)
    case status
    case screenshot(region: PixelRect?, scale: Double, format: PictureFormat)
    case click(PixelPoint, button: MouseButton, count: Int)
    case move(PixelPoint)
    case drag(from: PixelPoint, to: PixelPoint, button: MouseButton, milliseconds: Int)
    case scroll(PixelPoint, direction: ScrollDirection, amount: Int)
    case typeText([UInt32])
    case key(KeyCombination)
    case clipboardGet
    case clipboardSet(String)
    case getFiles(paths: [String]?, folder: URL?)
    case sendFiles([URL], folder: String?)

    /// Whether a read-only profile refuses it.
    public var changesRemote: Bool {
        switch self {
        case .connect, .acceptKey, .disconnect, .listConnections, .addConnection, .listCredentials, .status, .screenshot, .clipboardGet,
             .getFiles: false
        case .click, .move, .drag, .scroll, .typeText, .typeCredential, .key, .clipboardSet, .sendFiles: true
        }
    }

    var isTransfer: Bool {
        switch self {
        case .getFiles, .sendFiles: true
        default: false
        }
    }

    /// Clicks, keys and the clipboard. A change of control waits for its end.
    var isInput: Bool { changesRemote && !isTransfer }

    /// Whether it does something on the Mac, or reads from it.
    var needsConnection: Bool {
        switch self {
        case .connect, .acceptKey, .disconnect, .listConnections, .addConnection, .listCredentials, .status: false
        default: true
        }
    }

    static let maxTextLength = 5_000
    static let maxClipboardBytes = 1_000_000
    static let maxFiles = 200

    public init(tool: String, arguments: [String: Value]) throws {
        var a = Arguments(tool: tool, values: arguments)
        switch tool {
        case "connect":
            self = .connect(
                profile: try a.string("profile"),
                session: try a.optionalChoice("session"))
        case "accept_key":
            self = .acceptKey(profile: try a.string("profile"), fingerprint: try a.string("fingerprint"))
        case "disconnect": self = .disconnect
        case "list_connections": self = .listConnections
        case "add_connection":
            // No error here may have a value in it: one of them is a password.
            self = .addConnection(
                Profile(name: try a.string("name"), host: try a.string("host"), port: UInt16(try a.integer("port", in: 1...65535, default: 5900)),
                        user: try a.string("user"), readOnly: try a.flag("read_only")),
                password: Secret(try a.string("password")), session: try a.choice("session", default: .console))
        case "list_credentials": self = .listCredentials
        case "type_credential": self = .typeCredential(name: try a.string("name"), try a.choice("part", default: nil))
        case "status": self = .status
        case "screenshot":
            self = .screenshot(
                region: try a.region("region"),
                scale: try a.number("scale", in: 0.05...1, default: 1),
                format: try a.choice("format", default: .png))
        case "click":
            self = .click(
                try a.point("x", "y"),
                button: try a.choice("button", default: .left),
                count: try a.integer("count", in: 1...3, default: 1))
        case "move": self = .move(try a.point("x", "y"))
        case "drag":
            self = .drag(
                from: try a.point("from_x", "from_y"),
                to: try a.point("to_x", "to_y"),
                button: try a.choice("button", default: .left),
                milliseconds: try a.integer("duration_ms", in: 50...10_000, default: 500))
        case "scroll":
            self = .scroll(
                try a.point("x", "y"),
                direction: try a.choice("direction", default: nil),
                amount: try a.integer("amount", in: 1...100, default: 5))
        case "type_text":
            let text = try a.string("text")
            guard text.count <= Self.maxTextLength else {
                throw ToolError("type_text takes up to \(Self.maxTextLength) characters; use clipboard_set and cmd+v.")
            }
            self = .typeText(try Keysym.forText(text))
        case "key": self = .key(try KeyCombination(parsing: a.string("keys")))
        case "clipboard_get": self = .clipboardGet
        case "clipboard_set":
            let text = try a.string("text")
            guard text.utf8.count <= Self.maxClipboardBytes else {
                throw ToolError("clipboard_set takes up to \(Self.maxClipboardBytes) bytes.")
            }
            self = .clipboardSet(text)
        case "get_files":
            self = .getFiles(paths: try a.remotePaths("paths", upTo: Self.maxFiles), folder: try a.path("folder"))
        case "send_files":
            self = .sendFiles(try a.paths("paths", upTo: Self.maxFiles), folder: try a.remotePath("folder"))
        default: throw ToolError("There is no tool \"\(tool)\".")
        }
        try a.finish()
    }
}

/// Takes arguments one by one; what is left at the end is an error.
private struct Arguments {
    let tool: String
    var values: [String: Value]

    mutating func take(_ name: String) -> Value? {
        guard let value = values.removeValue(forKey: name), !value.isNull else { return nil }
        return value
    }

    mutating func string(_ name: String) throws -> String {
        guard let value = take(name)?.stringValue, !value.isEmpty else {
            throw ToolError("\(tool) needs \"\(name)\", a text that is not empty.")
        }
        return value
    }

    /// Paths on the other Mac, whose home folder is not known here.
    private static func remote(_ value: Value, _ name: String, _ tool: String) throws -> String {
        guard let text = value.stringValue, text.hasPrefix("/"), !text.utf8.contains(0),
              text.utf8.count <= RemotePaths.maxLength else {
            throw ToolError("\"\(name)\" of \(tool) takes whole paths of the remote Mac, which start with /.")
        }
        return text
    }

    mutating func remotePaths(_ name: String, upTo limit: Int) throws -> [String]? {
        guard let value = take(name) else { return nil }
        guard let values = value.arrayValue, (1...limit).contains(values.count) else {
            throw ToolError("\"\(name)\" of \(tool) has to be a list of 1 to \(limit) paths.")
        }
        let paths = try values.map { try Self.remote($0, name, tool) }
        for path in paths { try RemotePaths.checkName(path) }
        return paths
    }

    mutating func remotePath(_ name: String) throws -> String? {
        try take(name).map { try Self.remote($0, name, tool) }
    }

    mutating func path(_ name: String) throws -> URL? {
        guard let value = take(name) else { return nil }
        return try Self.url(value, name, tool)
    }

    mutating func paths(_ name: String, upTo limit: Int) throws -> [URL] {
        guard let values = take(name)?.arrayValue, (1...limit).contains(values.count) else {
            throw ToolError("\(tool) needs \"\(name)\", a list of 1 to \(limit) paths.")
        }
        let urls = try values.map { try Self.url($0, name, tool) }
        // They come into one folder; volumes of a Mac mostly ignore the case.
        var names = Set<String>()
        for url in urls {
            let key = url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
            guard names.insert(key).inserted else {
                throw ToolError("\(tool) cannot take two items with the name \"\(url.lastPathComponent)\".")
            }
        }
        return urls
    }

    /// The server's own working folder means nothing to the caller.
    private static func url(_ value: Value, _ name: String, _ tool: String) throws -> URL {
        guard let text = value.stringValue, text.hasPrefix("/") || text.hasPrefix("~/"), !text.contains("\0") else {
            throw ToolError("\"\(name)\" of \(tool) takes whole paths, which start with / or ~/.")
        }
        return URL(fileURLWithPath: (text as NSString).expandingTildeInPath).standardizedFileURL
    }

    mutating func integer(_ name: String, in range: ClosedRange<Int>, default fallback: Int? = nil) throws -> Int {
        guard let value = take(name) else {
            if let fallback { return fallback }
            throw ToolError("\(tool) needs \"\(name)\", a whole number.")
        }
        guard let number = Self.whole(value), range.contains(number) else {
            throw ToolError("\"\(name)\" of \(tool) has to be a whole number from \(range.lowerBound) to \(range.upperBound).")
        }
        return number
    }

    /// Clients may write 10 as 10.0.
    private static func whole(_ value: Value) -> Int? {
        value.intValue ?? value.doubleValue.flatMap { Int(exactly: $0) }
    }

    mutating func number(_ name: String, in range: ClosedRange<Double>, default fallback: Double) throws -> Double {
        guard let value = take(name) else { return fallback }
        guard let number = value.doubleValue ?? value.intValue.map(Double.init), range.contains(number) else {
            throw ToolError("\"\(name)\" of \(tool) has to be a number from \(range.lowerBound) to \(range.upperBound).")
        }
        return number
    }

    mutating func choice<T>(_ name: String, default fallback: T?) throws -> T
    where T: RawRepresentable & CaseIterable, T.RawValue == String {
        let value = take(name)
        if value == nil, let fallback { return fallback }
        guard let choice = value?.stringValue.flatMap(T.init(rawValue:)) else {
            let all = T.allCases.map(\.rawValue).joined(separator: ", ")
            throw ToolError("\"\(name)\" of \(tool) has to be one of: \(all).")
        }
        return choice
    }

    mutating func flag(_ name: String) throws -> Bool {
        guard let value = take(name) else { return false }
        guard let flag = value.boolValue else { throw ToolError("\"\(name)\" of \(tool) has to be true or false.") }
        return flag
    }

    mutating func optionalChoice<T>(_ name: String) throws -> T? where T: RawRepresentable & CaseIterable, T.RawValue == String {
        guard let value = values[name], !value.isNull else {
            values[name] = nil
            return nil
        }
        return try choice(name, default: nil)
    }

    mutating func point(_ x: String, _ y: String) throws -> PixelPoint {
        let range = 0...Int(UInt16.max)
        return PixelPoint(x: try integer(x, in: range), y: try integer(y, in: range))
    }

    mutating func region(_ name: String) throws -> PixelRect? {
        guard let value = take(name) else { return nil }
        guard let object = value.objectValue else {
            throw ToolError("\"\(name)\" of \(tool) has to be an object with x, y, width and height.")
        }
        var inner = Arguments(tool: "\(name) of \(tool)", values: object)
        let range = 0...Int(UInt16.max)
        let rect = PixelRect(
            x: try inner.integer("x", in: range), y: try inner.integer("y", in: range),
            width: try inner.integer("width", in: 1...Int(UInt16.max)),
            height: try inner.integer("height", in: 1...Int(UInt16.max)))
        try inner.finish()
        return rect
    }

    func finish() throws {
        guard values.isEmpty else {
            throw ToolError("\(tool) does not know: \(values.keys.sorted().joined(separator: ", ")).")
        }
    }
}
