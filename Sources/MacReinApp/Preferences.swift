import Foundation
import ScreenSharingCore

/// Settings without weight for security. They are in the user defaults.
@MainActor @Observable
final class Preferences {
    /// Without it nothing is kept: for tests.
    @ObservationIgnored private let defaults: UserDefaults?

    var newMacsConnectTo: SessionChoice { didSet { defaults?.set(newMacsConnectTo.rawValue, forKey: "newMacsConnectTo") } }
    var pictureSize: PictureSize { didSet { defaults?.set(pictureSize.rawValue, forKey: "pictureSize") } }
    var startsWithControl: Bool { didSet { defaults?.set(startsWithControl, forKey: "startsWithControl") } }
    /// A bookmark: it is what lets the sandbox into this folder after a restart.
    private var saveFolder: Data? { didSet { defaults?.set(saveFolder, forKey: "saveFolder") } }

    var showsInMenuBar: Bool { didSet { defaults?.set(showsInMenuBar, forKey: "showsInMenuBar") } }
    /// Bookmarks that only let the app read, to tell whether macrein is in there.
    private var clientFiles: [String: Data] { didSet { defaults?.set(clientFiles, forKey: "clientFiles") } }

    init(_ defaults: UserDefaults?) {
        self.defaults = defaults
        newMacsConnectTo = defaults?.string(forKey: "newMacsConnectTo").flatMap(SessionChoice.init) ?? .console
        pictureSize = defaults?.string(forKey: "pictureSize").flatMap(PictureSize.init) ?? .fit
        startsWithControl = defaults?.object(forKey: "startsWithControl") as? Bool ?? true
        saveFolder = defaults?.data(forKey: "saveFolder")
        showsInMenuBar = defaults?.object(forKey: "showsInMenuBar") as? Bool ?? true
        clientFiles = defaults?.dictionary(forKey: "clientFiles") as? [String: Data] ?? [:]
    }

    private var chosen: URL? {
        var isOld = false
        return saveFolder.flatMap { try? URL(resolvingBookmarkData: $0, options: .withSecurityScope, bookmarkDataIsStale: &isOld) }
    }

    var usesDownloads: Bool { saveFolder == nil }
    var saveFolderName: String { chosen?.lastPathComponent ?? "Downloads" }

    /// nil is Downloads.
    func saveFiles(to folder: URL?) throws {
        saveFolder = try folder?.bookmarkData(options: .withSecurityScope)
    }

    func withSaveFolder<T>(_ work: (URL) throws -> T) throws -> T {
        guard saveFolder != nil else {
            return try work(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
        }
        guard let chosen else {
            throw ToolError("The folder for received files is gone. Choose another one in Settings.")
        }
        let isOpen = chosen.startAccessingSecurityScopedResource()
        defer { if isOpen { chosen.stopAccessingSecurityScopedResource() } }
        return try work(chosen)
    }

    // MARK: - Settings of AI apps

    func remember(_ file: URL, of client: ClientApp) {
        clientFiles[client.rawValue] = try? file.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    }

    func hasRelay(_ relay: String, in client: ClientApp) -> Bool {
        var isOld = false
        guard let data = clientFiles[client.rawValue],
              let file = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &isOld) else { return false }
        let isOpen = file.startAccessingSecurityScopedResource()
        defer { if isOpen { file.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return (try? client.change(text, relay: relay))?.isNeeded == false
    }
}
