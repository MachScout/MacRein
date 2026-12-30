import AppKit
import ScreenSharingCore

/// What the windows share: the list of Macs, their sessions and the settings.
@MainActor @Observable
final class AppModel {
    let vault: Vault
    let preferences: Preferences
    /// Said in the window when passwords are not kept as in a release.
    let storeNote: String?
    private(set) var viewings: [UUID: Viewing] = [:]
    /// Keys that were refused since the start, for the list.
    private(set) var changedKeys: [UUID: String] = [:]
    var sheet: Sheet?
    var problem: String?
    private(set) var oldProfiles: Import?
    /// What was imported, until the person has decided about the old data.
    var imported: Import.Report?
    /// The list is on the screen, so small pictures are of use.
    @ObservationIgnored var showsThumbnails = false
    /// Opens the window of a Mac. SwiftUI gives this only to a view.
    @ObservationIgnored var openViewer: (UUID) -> Void = { _ in }
    @ObservationIgnored var openMain: () -> Void = {}
    /// Shows the question of an agent, with the keyboard.
    @ObservationIgnored var answer: (AgentRules.Request) -> Void = { _ in }

    enum Sheet: Identifiable, Equatable {
        case edit(UUID?)
        case compareKey(UUID)
        case keyChanged(UUID)
        case keys
        /// What an agent added.
        case review(UUID)
        case credential(UUID?)
        var id: String { "\(self)" }
    }

    /// What the main window shows.
    enum Section: Hashable, CaseIterable {
        case connections, activity, credentials, agents
        var title: String { switch self { case .connections: "Connections"; case .activity: "Activity"; case .credentials: "Credentials"; case .agents: "Agent Access" } }
    }
    var section = Section.connections
    /// The visit that the list of activity shows.
    var shownVisit: UUID?
    @ObservationIgnored private(set) lazy var agents = Agents(app: self, log: log, place: place, time: time)
    @ObservationIgnored private let log: Activity
    @ObservationIgnored private let place: AgentPlace?
    @ObservationIgnored private let time: Time

    init(
        vault: Vault, preferences: Preferences, storeNote: String? = nil, oldProfiles: Import? = nil,
        log: Activity = Activity(folder: nil), place: AgentPlace? = nil, time: Time = .real
    ) {
        (self.log, self.place, self.time) = (log, place, time)
        (self.vault, self.preferences, self.storeNote, self.oldProfiles) = (vault, preferences, storeNote, oldProfiles)
    }

    func connection(_ id: UUID?) -> Connection? { vault.connections.first { $0.id == id } }

    func viewing(_ id: UUID) -> Viewing {
        if let viewing = viewings[id] { return viewing }
        let viewing = Viewing(id, app: self)
        viewings[id] = viewing
        return viewing
    }

    /// By the person or an agent.
    func isInUse(_ id: UUID) -> Bool { viewings[id]?.isOpen == true || agents.client(on: id) != nil }

    // MARK: - Commands of the list

    /// Opens the window. Before the first connection the key has to be compared.
    func connect(_ id: UUID) {
        guard let connection = connection(id) else { return }
        guard connection.acceptedKey != nil else { return show(.compareKey(id)) }
        guard changedKeys[id] == nil else { return show(.keyChanged(id)) }
        let viewing = viewing(id)
        if !viewing.isOpen { viewing.connect() }
        openViewer(id)
    }

    /// In the main window, which can be closed.
    private func show(_ wanted: Sheet) {
        openMain()
        sheet = wanted
    }

    /// The button and a double click in the list.
    func open(_ id: UUID) {
        guard connection(id)?.needsReview == true, !isInUse(id) else { return connect(id) }
        review(id)
    }

    func review(_ id: UUID) {
        guard connection(id)?.isAddedByAgent == true else { return }
        section = .connections
        show(.review(id))
    }

    /// Another application can have changed the shared credentials.
    func becameActive() {
        try? vault.reloadShared()
        Task { await agents.rules.enforce() }
    }

    func setAccess(_ access: AgentAccess, of id: UUID) { Task { await agents.setAccess(access, of: id) } }

    func remove(_ id: UUID) {
        Task {
            do { try await agents.rules.remove(id) } catch { return problem = error.localizedDescription }
            changedKeys[id] = nil
            await viewings.removeValue(forKey: id)?.close()
        }
    }

    /// The history of what an agent does on a Mac now, or did last.
    func showHistory(of id: UUID) {
        shownVisit = agents.log.visits.last { $0.connection == id }?.id
        section = .activity
        openMain()
    }

    func wasUsed(_ id: UUID) { change(id) { $0.lastUsed = Date() } }

    // MARK: - Editing

    /// Saves what the person typed. Returns the text of a problem.
    func save(_ draft: Draft) -> (id: UUID?, problem: String?) {
        do {
            var connection = try draft.connection(in: vault)
            connection.isReviewed = true
            try vault.save(connection)
            if connection.acceptedKey == nil { changedKeys[connection.id] = nil }
            // The new rules hold for an agent that is in, too.
            Task { await agents.rules.enforce() }
            return (connection.id, nil)
        } catch { return (nil, error.localizedDescription) }
    }

    /// Returns the text of a problem.
    func setPassword(_ password: String, of id: UUID) -> String? {
        do {
            try Draft.check(password: password)
            guard var connection = connection(id) else { return nil }
            (connection.password, connection.isReviewed) = (Secret(password), true)
            try vault.save(connection)
            return nil
        } catch { return error.localizedDescription }
    }

    // MARK: - Credentials

    /// Returns the text of a problem.
    func save(_ draft: CredentialDraft, over old: Credential?) async -> String? {
        do {
            let credential = try draft.credential(old, in: vault)
            // One that is there gets its new limits first. One that is new stays off until it is saved.
            if old != nil { try await agents.rules.change(draft.rules, for: credential.id) }
            // No window offers sharing yet. What is shared already stays so, and nothing else becomes it.
            try vault.save(credential, isShared: vault.isShared(credential.id))
            if old == nil { try await agents.rules.change(draft.rules, for: credential.id) }
            return nil
        } catch { return error.localizedDescription }
    }

    func turn(_ credential: Credential, _ isOn: Bool) {
        var rules = vault.rules(for: credential.id)
        rules.isOn = isOn
        Task { await agents.change(rules, for: credential.id) }
        // Without a Mac it can't be used anywhere.
        if isOn, rules.connections.isEmpty { sheet = .credential(credential.id) }
    }

    func remove(_ credential: Credential) {
        attempt { try vault.removeCredential(credential) }
        Task { await agents.rules.enforce() }
    }

    // MARK: - Keys

    func keyChanged(_ id: UUID, offered: String) { changedKeys[id] = offered }

    func accept(_ fingerprint: String, for id: UUID) {
        change(id) {
            $0.acceptKey(fingerprint, isCompared: true)
            $0.isReviewed = true
        }
        changedKeys[id] = nil
        // An agent can have added the same Mac before its key was known here.
        Task { await agents.rules.enforce() }
    }

    func forgetKey(_ id: UUID) {
        change(id) { $0.forgetKey() }
        changedKeys[id] = nil
    }

    // MARK: - Import

    func importOldProfiles() {
        guard let oldProfiles else { return }
        Task {
            do { imported = try await oldProfiles.run(into: vault) } catch { problem = error.localizedDescription }
        }
    }

    func finishImport(deletingOld: Bool) {
        guard let report = imported, let oldProfiles else { return }
        imported = nil
        self.oldProfiles = nil
        guard deletingOld else { return }
        Task {
            do { try await oldProfiles.deleteOld(report) } catch { problem = error.localizedDescription }
        }
    }

    // MARK: -

    func closeAll() async { for viewing in viewings.values where viewing.isOpen { await viewing.close() } }

    private func change(_ id: UUID, _ change: (inout Connection) -> Void) {
        guard var connection = connection(id) else { return }
        change(&connection)
        attempt { try vault.save(connection) }
    }

    func attempt(_ work: () throws -> Void) {
        do { try work() } catch { problem = error.localizedDescription }
    }
}

/// The fields of *Add a Mac* and *Edit*.
struct Draft: Equatable {
    let id: UUID?
    var host = "", port = "5900", name = "", user = ""
    /// Empty when the saved one stays: it is never put into a field.
    var password = ""
    var session = SessionChoice.console
    var readOnly = false
    var access = AgentAccess.never

    init(access: AgentAccess, session: SessionChoice) { (id, self.access, self.session) = (nil, access, session) }

    init(_ connection: Connection) {
        id = connection.id
        (host, port, name) = (connection.profile.host, "\(connection.profile.port)", connection.profile.name)
        (user, readOnly) = (connection.profile.user, connection.profile.readOnly)
        (session, access) = (connection.session, connection.access)
    }

    /// Whether the password that is saved for `connection` still fits. It is
    /// for one user at one address, so it is not sent to another.
    func keepsPassword(of connection: Connection?) -> Bool {
        guard let connection, !connection.password.value.isEmpty, let profile = try? profile() else { return false }
        return profile.keychainAccount == connection.profile.keychainAccount
    }

    private func profile() throws -> Profile {
        let host = host.trimmingCharacters(in: .whitespaces), name = name.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { throw ToolError("Enter the address of the Mac.") }
        guard !host.contains(where: \.isWhitespace) else { throw ToolError("An address has no spaces.") }
        guard let port = UInt16(port.trimmingCharacters(in: .whitespaces)), port > 0 else {
            throw ToolError("The port is a number from 1 to 65535. Screen Sharing uses 5900.")
        }
        guard !user.isEmpty else { throw ToolError("Enter the user of that Mac.") }
        guard user.utf8.count <= 63 else { throw ToolError("The user name is too long.") }
        return Profile(name: name.isEmpty ? host : name, host: host, port: port, user: user, readOnly: readOnly)
    }

    static func check(password: String) throws {
        guard !password.isEmpty else { throw ToolError("Enter the password.") }
        // A longer one would be cut off without a word in the login record.
        guard password.utf8.count <= 63 else { throw ToolError("The password is longer than the 63 bytes that Screen Sharing takes.") }
    }

    @MainActor
    func connection(in vault: Vault) throws -> Connection {
        let profile = try profile()
        let old = vault.connections.first { $0.id == id }
        for other in vault.connections where other.id != id {
            guard other.profile.name != profile.name else { throw ToolError("There is a Mac \"\(profile.name)\" already.") }
            guard other.profile.keychainAccount != profile.keychainAccount else {
                throw ToolError("\"\(other.profile.name)\" has this address and user already.")
            }
        }
        if !keepsPassword(of: old) || !password.isEmpty { try Self.check(password: password) }
        var connection = old ?? Connection(profile: profile, password: Secret(password), access: access)
        // Another address is another Mac until somebody has compared its key.
        if connection.profile.server != profile.server { connection.forgetKey() }
        connection.profile = profile
        if !password.isEmpty { connection.password = Secret(password) }
        (connection.session, connection.access) = (session, access)
        return connection
    }
}

/// How a key is shown and compared.
enum Fingerprint {
    /// Groups of four, which are easier to compare by eye.
    static func grouped(_ fingerprint: String) -> String {
        let value = fingerprint.replacing("SHA256:", with: "")
        return "SHA256:" + stride(from: 0, to: value.count, by: 4).map {
            String(value.dropFirst($0).prefix(4))
        }.joined(separator: " ")
    }

    /// nil while nothing is pasted. Takes the answer of the command with or
    /// without what stands before the key, and as this app shows it.
    static func isSame(_ pasted: String, as fingerprint: String) -> Bool? {
        func value(_ text: String) -> String {
            var text = text.filter { !$0.isWhitespace }
            if text.hasPrefix("SHA256:") { text.removeFirst(7) }
            while text.hasSuffix("=") { text.removeLast() }
            return text
        }
        let pasted = value(pasted)
        return pasted.isEmpty ? nil : pasted == value(fingerprint)
    }
}
