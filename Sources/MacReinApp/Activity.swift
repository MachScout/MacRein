import Foundation
import ScreenSharingCore

/// What agents did, for 7 days. Typed text, single keys, the clipboard, the
/// contents of files, pictures and answers of a Mac never get in here.
@MainActor @Observable
final class Activity {
    struct Entry: Codable, Equatable, Identifiable, Sendable {
        enum Kind: String, Codable, CaseIterable, Sendable { case connection, look, pointer, keys, clipboard, files, credential, person }
        /// How a visit ended. What was under way then can come after it.
        enum Outcome: String, Codable, Sendable { case finished, stopped, denied, notAnswered, never, refused, withdrawn, failed, lost, added }

        var id = UUID()
        var time = Date()
        let visit: UUID
        let client: String
        let connection: UUID
        let mac: String
        let kind: Kind
        let text: String
        var detail: String?
        var result: String?
        var outcome: Outcome?
    }

    /// From the first question or connection of a client to its end.
    struct Visit: Identifiable, Equatable {
        let id: UUID
        var entries: [Entry]
        var client: String { entries[0].client }
        var mac: String { entries[0].mac }
        var connection: UUID { entries[0].connection }
        var start: Date { entries[0].time }
        var outcome: Entry.Outcome? { entries.last { $0.outcome != nil }?.outcome }
        var actions: Int { entries.count { $0.kind != .connection && $0.kind != .person } }
    }

    static let days = 7
    /// The newest is the last.
    private(set) var visits: [Visit] = []
    /// One file for each day. nil keeps nothing: for tests.
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private var file: (day: String, handle: FileHandle)?

    init(folder: URL?) {
        self.folder = folder
        load()
    }

    func add(_ entry: Entry) {
        put(entry)
        try? write(entry)
    }

    func clear() {
        visits = []
        file = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func put(_ entry: Entry) {
        // Nearly always one of the last.
        if let index = visits.lastIndex(where: { $0.id == entry.visit }) { visits[index].entries.append(entry) } else {
            visits.append(Visit(id: entry.visit, entries: [entry]))
        }
    }

    // MARK: - Files

    private static func day(_ date: Date) -> String {
        date.formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }

    private func write(_ entry: Entry) throws {
        guard let folder else { return }
        let day = Self.day(entry.time)
        if file?.day != day {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            deleteOld()
            let url = folder.appendingPathComponent("\(day).jsonl")
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            file = (day, handle)
        }
        try file?.handle.write(contentsOf: JSONEncoder().encode(entry) + [10])
    }

    private func files() -> [URL] {
        guard let folder, let all = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return all.filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func deleteOld() {
        let first = Self.day(Date() - TimeInterval((Self.days - 1) * 86_400))
        for file in files() where file.deletingPathExtension().lastPathComponent < first { try? FileManager.default.removeItem(at: file) }
        visits.removeAll { Self.day($0.entries.last?.time ?? .distantPast) < first }
    }

    private func load() {
        deleteOld()
        let decoder = JSONDecoder()
        for file in files() {
            // A line that a crash has cut off is left out.
            for line in ((try? Data(contentsOf: file)) ?? Data()).split(separator: 10) {
                if let entry = try? decoder.decode(Entry.self, from: line) { put(entry) }
            }
        }
    }
}

extension Command {
    /// What is kept about it. nil for what is only between the agent and MacRein.
    var activity: (kind: Activity.Entry.Kind, text: String, detail: String?)? {
        func at(_ point: PixelPoint) -> String { "\(point.x), \(point.y)" }
        func files(_ names: [String]) -> String { names.count == 1 ? names[0] : "\(names.count) files" }
        func list(_ names: [String]) -> String? { names.count == 1 ? nil : names.joined(separator: ", ") }
        switch self {
        case .connect, .acceptKey, .disconnect, .listConnections, .addConnection, .listCredentials, .typeCredential, .status: return nil
        case .screenshot(let region, _, _):
            return (.look, "Looked at the screen", region.map { "Region \($0.x), \($0.y), \($0.width) × \($0.height)" } ?? "Whole screen")
        case .click(let point, let button, let count):
            let how = button == .right ? "Right-clicked" : count == 2 ? "Double-clicked" : count == 3 ? "Triple-clicked" : "Clicked"
            return (.pointer, "\(how) at \(at(point))", nil)
        case .move(let point): return (.pointer, "Moved the pointer to \(at(point))", nil)
        case .drag(let from, let to, _, _): return (.pointer, "Dragged from \(at(from)) to \(at(to))", nil)
        case .scroll(let point, let direction, _): return (.pointer, "Scrolled \(direction.rawValue) at \(at(point))", nil)
        case .typeText: return (.keys, "Typed text", "The text is not kept")
        case .key(let combination):
            guard let name = combination.shortcutName else { return (.keys, "Pressed a key", "Single keys are not named") }
            return (.keys, "Pressed \(name)", nil)
        case .clipboardGet: return (.clipboard, "Read the clipboard", "The text is not kept")
        case .clipboardSet: return (.clipboard, "Changed the clipboard", "The text is not kept")
        case .getFiles(let paths, let folder):
            let to = folder.map { "To \(Self.short($0.path))" } ?? "To a temporary folder"
            // Those on the clipboard are a text on the clipboard.
            guard let names = paths?.map({ ($0 as NSString).lastPathComponent }) else { return (.files, "Got the files that were copied there", to) }
            return (.files, "Got \(files(names))", [to, list(names)].compactMap(\.self).joined(separator: ". "))
        case .sendFiles(let sources, let folder):
            let names = sources.map(\.lastPathComponent)
            let from = Set(sources.map { Self.short($0.deletingLastPathComponent().path) })
            let way = (from.count == 1 ? "From \(from.first!) to " : "To ") + (folder ?? "/private/tmp")
            return (.files, "Sent \(files(names))", [way, list(names)].compactMap(\.self).joined(separator: ". "))
        }
    }

    /// Where the agent points, for the mark on the picture.
    var place: PixelPoint? {
        switch self {
        case .click(let point, _, _), .move(let point), .scroll(let point, _, _): point
        case .drag(_, let to, _, _): to
        default: nil
        }
    }

    private static func short(_ path: String) -> String {
        guard let home = getpwuid(getuid()).map({ String(cString: $0.pointee.pw_dir) }), path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
