import AppKit
import ScreenSharingCore

/// The window of one Mac: its session, how far the connection is, and its files.
@MainActor @Observable
final class Viewing: Identifiable {
    enum Phase: Equatable {
        case closed
        case connecting(since: Date)
        /// Nothing was sent yet: the app has no password for this Mac.
        case needsPassword
        /// Refused before the login: this Mac shows another key than the accepted one.
        case keyChanged(offered: String)
        case failed(RemoteSession.Failure)
        case connected(since: Date)
    }

    let id: UUID
    let session = RemoteSession()
    var phase = Phase.closed
    var copies: [FileCopy] = []
    private(set) var wantsControl = true
    /// Where the agent has pointed last.
    var agentPlace: PixelPoint?
    /// Whether the keyboard goes to the other Mac.
    var hasKeyboard = true
    var pictureSize: PictureSize
    /// A short answer to a command, shown for some seconds.
    var notice: Notice?
    private(set) var thumbnail: CGImage?

    struct Notice: Equatable {
        let text: String
        let isProblem: Bool
        var file: URL?
    }

    @ObservationIgnored private unowned let app: AppModel
    @ObservationIgnored private var connecting: Task<Void, Never>?
    /// The person and an agent can wait for the same login.
    @ObservationIgnored private var login: (id: UUID, choice: SessionChoice, task: Task<Void, any Error>)?
    @ObservationIgnored private var agentIsComing = false
    @ObservationIgnored private var noticeEnd: Task<Void, Never>?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var typing: Task<Void, Never>?

    init(_ id: UUID, app: AppModel) {
        (self.id, self.app) = (id, app)
        pictureSize = app.preferences.pictureSize
        wantsControl = app.preferences.startsWithControl
    }

    var connection: Connection? { app.connection(id) }
    var name: String { connection?.profile.name ?? "" }
    var isOpen: Bool { phase != .closed }
    var mayChange: Bool { session.personMayAct }
    /// An agent works here now, so also a look at the clipboard could disturb it.
    var isForAgent: Bool { session.agent != nil && session.control != .person }

    // MARK: - Connecting

    /// Keeps the key that was offered: the check runs outside of the main actor.
    private final class Offered: @unchecked Sendable {
        private let lock = NSLock()
        private var _fingerprint: String?
        var fingerprint: String? {
            get { lock.withLock { _fingerprint } }
            set { lock.withLock { _fingerprint = newValue } }
        }
    }

    /// The key of the Mac was not the accepted one.
    private struct OtherKey: Error { let offered: String }

    private var isUp: Bool { [.connected, .reconnecting].contains(session.link) }

    /// Makes the connection, or waits for the one that is being made.
    private func logIn(_ choice: SessionChoice) async throws {
        // One that was cancelled can still be on its way out.
        if let login, !login.task.isCancelled {
            if login.choice == choice { return try await login.task.value }
            login.task.cancel()
        }
        guard let connection, let accepted = connection.acceptedKey else { throw ToolError("The key of this Mac is not accepted yet.") }
        watching?.cancel()
        let number = UUID(), offered = Offered()
        let task = Task {
            do {
                try await session.connect(choice) {
                    .init(profile: connection.profile, password: connection.password.value) {
                        offered.fingerprint = KnownServers.fingerprint(ofKey: $0)
                        guard offered.fingerprint == accepted else { throw ToolError("The key is not the accepted one.") }
                    }
                }
                try Task.checkCancellation()
            } catch {
                guard !Task.isCancelled, session.failure == .key, let key = offered.fingerprint else { throw error }
                app.keyChanged(id, offered: key)
                throw OtherKey(offered: key)
            }
            app.wasUsed(id)
            watch()
        }
        login = (number, choice, task)
        defer { if login?.id == number { login = nil } }
        try await task.value
    }

    /// Opens it for the person. If an agent is in, they only watch.
    func connect(_ choice: SessionChoice? = nil) {
        guard let connection, connection.acceptedKey != nil else { return }
        connecting?.cancel()
        let isForAgent = agentIsComing || session.agent != nil
        // The agent brings its own login, so there is one that works.
        guard isForAgent || !connection.password.value.isEmpty else { return phase = .needsPassword }
        phase = .connecting(since: Date())
        hasKeyboard = true
        if isForAgent { wantsControl = false }
        connecting = Task {
            do {
                await session.personJoins()
                // Up can also be one that was about to end, which nobody follows any more.
                if isUp { watch() } else { try await logIn(choice ?? login?.choice ?? connection.session) }
                try Task.checkCancellation()
                if wantsControl, !connection.profile.readOnly { await session.takeControl() }
                phase = .connected(since: Date())
            } catch {
                guard !Task.isCancelled else { return }
                if let error = error as? OtherKey { phase = .keyChanged(offered: error.offered) } else {
                    phase = .failed(session.failure ?? .other(error.localizedDescription))
                }
            }
        }
    }

    /// Follows a connection that is up: its end, and the small picture in the list.
    private func watch() {
        watching?.cancel()
        watching = Task {
            while !Task.isCancelled {
                let end: RemoteSession.Failure? = switch session.link {
                case .lost(let failure): failure
                case .none: .other("The connection was ended.")
                default: nil
                }
                if let end {
                    await session.disconnect()
                    guard !Task.isCancelled else { return }
                    app.agents.wasLost(id, end.text)
                    thumbnail = nil
                    if isOpen { phase = .failed(end) }
                    return
                }
                if app.showsThumbnails, let picture = session.picture { thumbnail = Self.small(picture) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Agent

    /// Lets an agent into the connection, and makes it if there is none.
    func letIn(_ agent: UUID, viewOnly: Bool, _ choice: SessionChoice?) async throws {
        guard let connection else { throw ToolError("This Mac is no longer in the list.") }
        guard !connection.password.value.isEmpty else { throw ToolError("MacRein has no password for this Mac. The person has to enter it there.") }
        if let choice, isUp, choice != session.requestedSession {
            throw ToolError("The person is connected to this Mac with session \(session.requestedSession.rawValue). Leave out session to join it, or ask them.")
        }
        agentIsComing = true
        defer { agentIsComing = false }
        agentPlace = nil
        if !isUp {
            do { try await logIn(choice ?? login?.choice ?? connection.session) } catch is OtherKey {
                throw ToolError("""
                    The key of "\(name)" is not the accepted one, so no login was sent. Another machine may be answering at this \
                    address. Only the person can accept a new key, in MacRein: stop here and tell them.
                    """)
            }
        }
        try session.agentJoins(agent, viewOnly: viewOnly)
    }

    /// Stopped by the person, or its client is gone. The person can go on alone.
    func sendAway(_ agent: UUID, isStopped: Bool) async {
        guard session.agent == agent else {
            // It is still on its way. Nobody else needs this login.
            guard agentIsComing, !isOpen else { return }
            login?.task.cancel()
            return await session.disconnect()
        }
        if !isOpen { watching?.cancel() }
        let hadControl = session.control == .person
        if isStopped {
            await session.stop()
            if isOpen, hadControl { await session.takeControl() }
        } else { await session.agentLeaves(agent) }
        agentPlace = nil
        if !isOpen { thumbnail = nil }
    }

    private static func small(_ picture: CGImage) -> CGImage? {
        let width = 128, height = max(1, picture.height * width / max(1, picture.width))
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.interpolationQuality = .medium
        context?.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context?.makeImage()
    }

    func close() async {
        for task in [connecting, typing, noticeEnd] { task?.cancel() }
        if !agentIsComing, session.agent == nil {
            login?.task.cancel()
            watching?.cancel()
        }
        copies.forEach { $0.follow?.cancel() }
        (phase, thumbnail, notice, copies) = (.closed, nil, nil, [])
        wantsControl = app.preferences.startsWithControl
        await session.personLeaves(agentIsComing: agentIsComing)
    }

    // MARK: - Control

    func setControl(_ wanted: Bool) {
        wantsControl = wanted
        guard case .connected = phase else { return }
        Task { if wanted { await session.takeControl() } else { await session.giveBackControl() } }
    }

    func takeControl() async {
        wantsControl = true
        await session.takeControl()
    }

    func giveBackControl() async {
        wantsControl = false
        await session.giveBackControl()
    }

    // MARK: - Commands

    func press(_ keys: String) { command { try await self.session.personPress(KeyCombination(parsing: keys)) } }

    func getText() {
        command {
            let text = try await self.session.personClipboard()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self.show("The text of \(self.name) is on your clipboard.")
        }
    }

    func sendText() {
        guard let text = myText() else { return }
        command {
            try await self.session.personSetClipboard(text)
            self.show("Your text is on the clipboard of \(self.name).")
        }
    }

    func typeText() {
        guard let text = myText() else { return }
        typing?.cancel()
        typing = command { try await self.session.personType(text) }
    }

    private func myText() -> String? {
        let text = NSPasteboard.general.string(forType: .string)
        if text?.isEmpty != false { show("There is no text on your clipboard.", isProblem: true) }
        return text?.isEmpty == false ? text : nil
    }

    func savePicture() {
        guard let picture = session.picture else { return }
        command {
            let time = Date().formatted(.verbatim(
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                timeZone: .current, calendar: .current))
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(self.name.replacing("/", with: "-")) \(time).png")
            guard let data = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) else { return }
            try data.write(to: file)
            let saved = try self.app.preferences.withSaveFolder { try LocalFiles.move(file, into: $0) }
            self.show("Saved \(saved.lastPathComponent)", file: saved)
        }
    }

    @discardableResult
    private func command(_ work: @escaping () async throws -> Void) -> Task<Void, Never> {
        Task {
            do { try await work() } catch is CancellationError {} catch { show(error.localizedDescription, isProblem: true) }
        }
    }

    func show(_ text: String, isProblem: Bool = false, file: URL? = nil) {
        notice = Notice(text: text, isProblem: isProblem, file: file)
        noticeEnd?.cancel()
        noticeEnd = Task {
            try? await Task.sleep(for: .seconds(isProblem ? 8 : 4))
            if !Task.isCancelled { notice = nil }
        }
    }

    // MARK: - Files

    func get(_ paths: [String]) { start(FileCopy(.get(paths), from: name, to: app.preferences.saveFolderName)) }
    func send(_ files: [URL]) {
        guard !files.isEmpty else { return }
        start(FileCopy(.send(files), from: "", to: name))
    }
    func startAgain(_ copy: FileCopy) {
        remove(copy)
        start(FileCopy(copy.what, from: copy.from, to: copy.to))
    }
    func remove(_ copy: FileCopy) {
        if let transfer = copy.transfer { session.cancelTransfer(transfer) }
        copy.follow?.cancel()
        copies.removeAll { $0.id == copy.id }
    }

    private func start(_ copy: FileCopy) {
        copies.insert(copy, at: 0)
        copy.follow = Task {
            do {
                switch copy.what {
                case .get(let paths): copy.transfer = try session.personGets(paths)
                case .send(let files): (copy.transfer, copy.folder) = try session.personSends(files)
                }
                try await finish(copy)
            } catch is CancellationError {
            } catch { copy.state = .failed(error.localizedDescription) }
        }
    }

    private func finish(_ copy: FileCopy) async throws {
        let clock = ContinuousClock()
        var moved = clock.now
        while let transfer = session.transfers.first(where: { $0.id == copy.transfer }) {
            if transfer.completedBytes != copy.done { moved = clock.now }
            (copy.done, copy.total) = (transfer.completedBytes, transfer.totalBytes)
            switch transfer.state {
            case .completed:
                if transfer.direction == .download { try save(transfer.localURLs, of: copy) }
                return copy.state = .done
            case .failed(let reason):
                try saveRest(transfer.localURLs, of: copy)
                throw ToolError(reason)
            case .cancelled: throw CancellationError()
            default: break
            }
            if clock.now - moved > .seconds(60) {
                session.cancelTransfer(transfer.id)
                throw ToolError("No data for 60 seconds. The last file may not be whole. It can’t be continued.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ToolError("The connection ended before all was copied.")
    }

    /// What came before one item failed is still of use.
    func saveRest(_ files: [URL], of copy: FileCopy) throws {
        if !files.isEmpty { try save(files, of: copy) }
    }

    private func save(_ files: [URL], of copy: FileCopy) throws {
        copy.files = try app.preferences.withSaveFolder { folder in try files.map { try LocalFiles.move($0, into: folder) } }
        copy.gotNumber = zip(files, copy.files).contains { $0.lastPathComponent != $1.lastPathComponent }
        if let transfer = copy.transfer { session.transferWasSaved(transfer) }
    }
}

/// One copy of files in the list of a window.
@MainActor @Observable
final class FileCopy: Identifiable {
    enum What: Equatable { case get([String]), send([URL]) }
    enum State: Equatable { case running, done, failed(String) }

    nonisolated let id = UUID()
    let what: What
    let from: String, to: String
    var state = State.running
    var done: Int64 = 0
    var total: Int64 = 0
    /// The folder on the other Mac.
    var folder: String?
    /// Where received files are now.
    var files: [URL] = []
    var gotNumber = false
    @ObservationIgnored var transfer: UUID?
    @ObservationIgnored var follow: Task<Void, Never>?

    init(_ what: What, from: String, to: String) { (self.what, self.from, self.to) = (what, from, to) }

    var isDownload: Bool { if case .get = what { true } else { false } }

    var title: String {
        let names = files.isEmpty ? what.names : files.map(\.lastPathComponent)
        return names.count == 1 ? names[0] : "\(names.first ?? "") and \(names.count - 1) more"
    }

    var amount: String {
        func text(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
        return switch state {
        case .running where total > 0: "\(text(done)) of \(text(total))"
        case .running: "Preparing"
        default: text(max(done, total))
        }
    }

    var place: String {
        if isDownload { return gotNumber ? "The name was taken, so it got a number" : "From \(from) to \(to)" }
        return "To \(folder ?? "/private/tmp") on \(to)"
    }
}

extension FileCopy.What {
    var names: [String] {
        switch self {
        case .get(let paths): paths.map { ($0 as NSString).lastPathComponent }
        case .send(let files): files.map(\.lastPathComponent)
        }
    }
}
