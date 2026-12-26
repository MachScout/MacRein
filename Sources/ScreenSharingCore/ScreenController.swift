import CoreGraphics
import Foundation
import MCP
import Observation
import RFBProtocol
import RFBTransport
import rootshellVNC

/// The one connection to a Mac and its last picture.
@MainActor
public final class ScreenController: RemoteScreen {
    public private(set) var profile: Profile?

    private let profiles: ProfileStore
    private let passwords: PasswordStore
    private let knownServers: KnownServers

    private var session: VNCSession?
    private var lastDisconnect: ContinuousClock.Instant?
    private var requestedSession = SessionChoice.console
    private var keyNote: KeyNote?
    private var frame: (image: CGImage, at: ContinuousClock.Instant)?
    /// The last picture of a connection that broke; the library still shows it.
    private var lostImage: CGImage?
    private var clipboardWaiter: CheckedContinuation<String?, Never>?
    private let clock = ContinuousClock()
    /// Whether the Mac was told to send no pictures, so that the last is old.
    private var paused = false
    private var pausing: Task<Void, Never>?

    /// What the check of the server's key said, written from the transport.
    private final class KeyNote: @unchecked Sendable {
        private let lock = NSLock()
        private var _fingerprint: String?
        private var _failure: ToolError?
        func passed(_ fingerprint: String) { lock.withLock { _fingerprint = fingerprint } }
        func failed(_ error: ToolError) { lock.withLock { _failure = error } }
        var fingerprint: String? { lock.withLock { _fingerprint } }
        var failure: ToolError? { lock.withLock { _failure } }
    }

    public init(folder: ConfigFolder, passwords: PasswordStore = PasswordStore()) {
        profiles = ProfileStore(folder: folder)
        knownServers = KnownServers(folder: folder)
        self.passwords = passwords
    }

    public func perform(_ command: Command) async throws -> CallTool.Result {
        pausing?.cancel()
        await pausing?.value
        defer { pauseWhenIdle() }
        // A restored connection needs a moment until the Mac has shown its key.
        if command.needsConnection, let session, session.connectionState.isConnected {
            _ = await waitForProof(of: session)
        }
        return try await run(command)
    }

    /// Nobody looks at the pictures between calls that are far apart, so the
    /// Mac is told to send none. Input and the clipboard work without them.
    private func pauseWhenIdle() {
        guard let session else { return }
        pausing = Task { [weak self, weak session] in
            var delay = Self.idleSeconds
            while (try? await Task.sleep(for: .seconds(delay))) != nil, let session {
                // The first thing that the Mac sends shows that it has the key.
                guard session.isStreamEncryptionVerified else {
                    delay = 1
                    continue
                }
                let paused = await session.setPictureUpdatesPaused(true)
                guard !Task.isCancelled || paused, let self, self.session === session else { return }
                self.paused = paused
                // Again, because a restored connection sends pictures.
                delay = 10
            }
        }
    }

    /// While the Mac sends nothing by itself, the last picture is an old one.
    private func refreshPicture() async throws {
        let session = try connected()
        guard paused || frame == nil else { return }
        // During the pause the Mac would answer with a coarse picture only.
        await session.setPictureUpdatesPaused(false)
        guard let image = await session.refreshedImage(timeout: .seconds(5)) else {
            _ = try connected()
            throw ToolError("The Mac did not send a picture in 5 seconds. Try again.")
        }
        paused = false
        frame = (image, clock.now)
    }

    private func run(_ command: Command) async throws -> CallTool.Result {
        switch command {
        case .connect(let name, let choice): return try await connect(name, choice)
        case .acceptKey(let name, let fingerprint):
            let profile = try profiles.profile(named: name)
            let key = try await ServerKey.fetch(from: profile)
            let isNew = try await knownServers.accept(key: key, for: profile, expecting: fingerprint)
            return .text(isNew
                ? "Saved. Connections to \(profile.server) are allowed with this key only."
                : "This key of \(profile.server) is accepted already.")
        case .disconnect:
            let name = profile?.name
            await disconnect()
            return .text(name.map { "Disconnected from \($0)." } ?? "There was no connection.")
        case .status: return try report(status())
        case .screenshot(let region, let scale, let format): return try await screenshot(region, scale, format)
        case .click(let point, let button, let count): try await click(point, button, count)
        case .move(let point):
            let session = try connected()
            let at = try size(session).check(point)
            session.sendPointerEvent(buttonMask: 0, x: at.x, y: at.y)
            try await flush(session)
        case .drag(let from, let to, let button, let ms): try await drag(from, to, button, ms)
        case .scroll(let point, let direction, let amount): try await scroll(point, direction, amount)
        case .typeText(let keysyms): try await type(keysyms)
        case .key(let combination): try await press(combination)
        case .clipboardGet: return .text(try await clipboardText())
        case .clipboardSet(let text):
            let session = try connected()
            session.sendClipboardText(text)
            try await flush(session)
        case .getFiles(let paths, let folder): return try await getFiles(paths, into: folder)
        case .sendFiles(let files, let folder): return try await sendFiles(files, to: folder)
        }
        return .text("Sent.")
    }

    // MARK: - Connection

    private static let connectSeconds = 45
    private static let settleSeconds = 2.5
    var proofSeconds = 15.0
    /// macOS 27.3.1 takes this only as a hint: 200 gave 12 updates a second of
    /// a moving screen, 0 gave 34, 100 gave 19, and 300 or more still 11.
    private static let updateMilliseconds = 200
    /// So a click and a screenshot right after it do not wait for a new picture.
    private static let idleSeconds = 3.0

    private func connect(
        _ name: String, _ choice: SessionChoice, retries: Int = 3, repeatsUnencrypted: Bool = true
    ) async throws -> CallTool.Result {
        // macOS 27.3.1 cleans up late after a viewer and then takes the next one with it.
        if let lastDisconnect { try await clock.sleep(until: lastDisconnect + .seconds(1.5)) }
        let start = clock.now
        if let session, session.connectionState.isConnected || session.connectionState.isConnecting {
            throw ToolError("There is a connection to \"\(profile?.name ?? "")\" already. Use disconnect first.")
        }
        await disconnect()

        let profile = try profiles.profile(named: name)
        let password = try passwords.password(for: profile)
        let note = KeyNote()
        let knownServers = knownServers

        var configuration = VNCConfiguration(
            enableHighPerformanceMode: false,
            videoQualityMode: .standard,
            displaySizingMode: .remoteDisplay,
            // Pictures and coordinates then have the same origin.
            displayMode: .allDisplaysCombined,
            enableRemoteAudio: false,
            remoteSystem: .mac,
            targetFrameRate: 10,
            reconnectionPolicy: VNCReconnectionPolicy(maximumAttempts: 3))
        configuration.standardUpdateIntervalMilliseconds = Self.updateMilliseconds
        configuration.requireStreamEncryption = true
        configuration.securityPolicy = .macAuthentication
        configuration.requiresSRPForMacAuthentication = true
        configuration.sessionPreference = choice == .own ? .separateSession : .shareConsole
        configuration.transportProvider = { host, port in
            PinnedConnection(base: TCPConnection(host: host, port: port)) { key in
                do {
                    try await knownServers.check(key: key, for: profile)
                    note.passed(KnownServers.fingerprint(ofKey: key))
                } catch {
                    let failure = error as? ToolError ?? ToolError("The server's key could not be checked: \(error)")
                    note.failed(failure)
                    throw failure
                }
            }
        }

        let session = VNCSession(configuration: configuration)
        session.onServerClipboardContent = { [weak self] content in
            self?.clipboardWaiter?.resume(returning: content.plainText)
            self?.clipboardWaiter = nil
        }
        self.session = session
        self.profile = profile
        requestedSession = choice
        keyNote = note
        followFrames(of: session)

        // The library waits without an end while the Mac asks the person at its screen.
        var ranOutOfTime = false
        let limit = Task { @MainActor in
            try await Task.sleep(for: .seconds(Self.connectSeconds))
            ranOutOfTime = true
            session.disconnect()
        }
        defer { limit.cancel() }
        var closedBeforeProof = false
        do {
            try await session.connect(credentials: VNCCredentials(
                host: profile.host, port: profile.port, password: password, username: profile.user))
            // Somebody who relays the login to the Mac gets this far, but does not
            // have the key that came out of it. Only the Mac can also send
            // something encrypted. If the connection breaks before that, the
            // library restores it in the meantime.
            guard await waitForProof(of: session) else {
                guard session.connectionState.isConnected else {
                    throw ToolError("The Mac did not finish the connection in time.")
                }
                throw ToolError("""
                    The other side took the login, but did not show in \(Int(proofSeconds)) s that it has the key of this \
                    connection. It may not be the Mac, so the connection was closed.
                    """)
            }
            if case .failed(let reason) = session.connectionState { throw ToolError(reason) }
            closedBeforeProof = !session.isStreamEncryptionVerified
            _ = try connected()
            guard session.getDiagnostics().selectedSecurityType == .macAuthentication else {
                throw ToolError("The login did not use security type 33.")
            }
        } catch {
            await disconnect()
            if let failure = note.failure { throw failure }
            // Now and then macOS 27.3.1 sends its first update before it has handled
            // the request for encryption. That connection is refused all the same,
            // and a new one is made, once: it can also be an attack.
            if repeatsUnencrypted, session.lastError == .encryptionNotStarted {
                limit.cancel()
                return try await connect(name, choice, retries: retries, repeatsUnencrypted: false)
            }
            if let refusal = Self.refusal(of: session) { throw refusal }
            if ranOutOfTime {
                throw ToolError("""
                    The Mac did not finish the connection in \(Self.connectSeconds) s. If another user has its screen, \
                    it may be asking them for permission: let them click Share Screen while connect waits, or use session own.
                    """)
            }
            // For some seconds after a viewer has left, macOS can close a new
            // connection before it shows its key, so no login has gone out yet.
            if retries > 0, note.fingerprint == nil, clock.now - start < .seconds(3) {
                limit.cancel()
                try await Task.sleep(for: .seconds(3))
                return try await connect(name, choice, retries: retries - 1, repeatsUnencrypted: repeatsUnencrypted)
            }
            // A connection that the Mac closed in order is not restored.
            if retries > 0, closedBeforeProof {
                limit.cancel()
                return try await connect(name, choice, retries: 0, repeatsUnencrypted: repeatsUnencrypted)
            }
            throw error
        }
        limit.cancel()
        _ = await wait(seconds: 10, until: { self.frame != nil || !session.connectionState.isConnected })
        // macOS 27.3.1 drops input that comes in the first 1.2 s without a word.
        try? await Task.sleep(for: .seconds(Self.settleSeconds))
        return try report(status())
    }

    /// Whether the Mac has shown that it has the key, or the connection is gone
    /// for good.
    private func waitForProof(of session: VNCSession) async -> Bool {
        await wait(seconds: proofSeconds, until: {
            if session.isStreamEncryptionVerified || self.keyNote?.failure != nil { return true }
            return switch session.connectionState {
            case .idle, .disconnected, .failed: true
            default: false
            }
        })
    }

    public func disconnect() async {
        endClipboardWait()
        if let session {
            if session.connectionState.isConnected { await session.flushPendingInput() }
            session.disconnect()
            lastDisconnect = clock.now
        }
        session = nil
        profile = nil
        keyNote = nil
        frame = nil
        lostImage = nil
        pausing?.cancel()
        paused = false
    }

    private func connected() throws -> VNCSession {
        guard let session else { throw ToolError("There is no connection. Use connect first.") }
        guard session.connectionState.isConnected else {
            if let failure = keyNote?.failure { throw failure }
            if let refusal = Self.refusal(of: session) { throw refusal }
            throw ToolError("The connection is not ready: \(Self.name(of: session.connectionState)).")
        }
        // The library refuses this itself, also after a reconnect. This is in
        // case it ever does not.
        guard let encryption = session.negotiatedContentEncryption, encryption != .none else {
            session.disconnect()
            lastDisconnect = clock.now
            session.lastError = .encryptionRefused("the session is not encrypted")
            throw Self.refusal(of: session)!
        }
        guard session.isStreamEncryptionVerified else {
            throw ToolError("""
                The other side has not shown yet that it has the key of this connection, so it may not be the Mac. \
                Try again in a second. If this stays, use disconnect and connect again.
                """)
        }
        return session
    }

    /// Why the library ended the session for its encryption, if it did.
    private static func refusal(of session: VNCSession) -> ToolError? {
        guard case .encryptionRefused(let detail) = session.lastError else { return nil }
        return ToolError("""
            The connection was refused because it is not safe: \(detail). Somebody in the network may be between \
            this computer and the Mac, or the Mac is too old to encrypt a session. It is not tried again by itself.
            """)
    }

    private static func name(of state: VNCConnectionState) -> String {
        switch state {
        case .idle, .disconnected: "disconnected"
        case .connecting: "connecting"
        case .connected: "connected"
        case .reconnecting(let attempt, _): "reconnecting, attempt \(attempt)"
        case .disconnecting: "disconnecting"
        case .failed(let reason): "failed: \(reason)"
        }
    }

    private func status() -> [String: Value] {
        guard let session, let profile else { return ["state": "disconnected"] }
        var status: [String: Value] = [
            "state": .string(Self.name(of: session.connectionState)),
            "profile": .string(profile.name),
            "read_only": .bool(profile.readOnly),
            "session_requested": .string(requestedSession.rawValue),
            "screen": ["width": .int(session.framebufferWidth), "height": .int(session.framebufferHeight)],
            "frame_age_ms": frame.map { .int(age(of: $0.at)) } ?? .null,
            "pictures_paused": .bool(paused),
        ]
        if session.connectionState.isConnected {
            // The answer to the Mac's question is known; without a question it chose.
            if session.serverCapabilities?.announcesSessionSelection == true {
                status["session"] = .string(requestedSession.rawValue)
            } else {
                status["session"] = "chosen_by_mac"
                status["session_note"] = "The Mac offered no choice of a session. Look at a screenshot to see which one this is."
            }
            // Without the proof, the key can be one that the other side made up.
            status["encrypted"] = .bool(
                session.isStreamEncryptionVerified && session.negotiatedContentEncryption.map { $0 != .none } ?? false)
            status["security_type"] = 33
        }
        if let refusal = Self.refusal(of: session) { status["error"] = .string(refusal.message) }
        if let note = keyNote {
            status["server_key"] = note.fingerprint.map { .string($0) } ?? .null
            if let failure = note.failure { status["error"] = .string(failure.message) }
        }
        return status
    }

    private func report(_ value: [String: Value]) throws -> CallTool.Result {
        .text(try Self.json(value))
    }

    private static func json(_ value: [String: Value]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    /// Polls, since the session has no public callback for its state.
    private func wait(seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = clock.now + .seconds(seconds)
        while !condition() {
            guard clock.now < end, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    // MARK: - Picture

    private func followFrames(of session: VNCSession) {
        guard self.session === session else { return }
        let (image, isVerified) = withObservationTracking {
            (session.currentImage, session.isStreamEncryptionVerified)
        } onChange: { [weak self, weak session] in
            // Called before the change, so look again after it.
            Task { @MainActor in
                guard let self, let session else { return }
                self.followFrames(of: session)
            }
        }
        guard isVerified else {
            // The connection broke: nothing of it may answer for the next one.
            if frame != nil || lostImage != nil { lostImage = image }
            frame = nil
            endClipboardWait()
            return
        }
        if let image, image !== lostImage, image !== frame?.image { frame = (image, clock.now) }
    }

    private func age(of instant: ContinuousClock.Instant) -> Int {
        let age = instant.duration(to: clock.now).components
        return Int(age.seconds) * 1000 + Int(age.attoseconds / 1_000_000_000_000_000)
    }

    private func screenshot(_ region: PixelRect?, _ scale: Double, _ format: PictureFormat) async throws -> CallTool.Result {
        try await refreshPicture()
        guard let frame else { throw ToolError("The Mac has not sent a picture yet. Try again in a second.") }
        let region = try FramebufferSize(width: frame.image.width, height: frame.image.height).check(region)
        let mapping = PictureMapping(region: region, scale: scale)
        let data = try Picture.render(frame.image, mapping, format)
        let about: [String: Value] = [
            "width": .int(mapping.width), "height": .int(mapping.height), "scale": .double(scale),
            "region": ["x": .int(region.x), "y": .int(region.y),
                       "width": .int(region.width), "height": .int(region.height)],
            "screen": ["width": .int(frame.image.width), "height": .int(frame.image.height)],
            "frame_age_ms": .int(age(of: frame.at)),
        ]
        return .init(content: [
            .image(data, mimeType: format == .png ? "image/png" : "image/jpeg"),
            .text(try Self.json(about)),
        ])
    }

    // MARK: - Input

    private func size(_ session: VNCSession) -> FramebufferSize {
        FramebufferSize(width: session.framebufferWidth, height: session.framebufferHeight)
    }

    /// Input that was queued when the connection broke is lost: say so.
    private func flush(_ session: VNCSession) async throws {
        await session.flushPendingInput()
        _ = try connected()
    }

    private func pause(_ milliseconds: Int) async {
        // Not cancellable: a button or a key must not stay down.
        await Task.detached { try? await Task.sleep(for: .milliseconds(milliseconds)) }.value
    }

    private func click(_ point: PixelPoint, _ button: MouseButton, _ count: Int) async throws {
        let session = try connected()
        let at = try size(session).check(point)
        session.sendPointerEvent(buttonMask: 0, x: at.x, y: at.y)
        await pause(30)
        for number in 1...count {
            session.sendPointerEvent(buttonMask: button.mask, x: at.x, y: at.y)
            await pause(40)
            session.sendPointerEvent(buttonMask: 0, x: at.x, y: at.y)
            if number < count { await pause(60) }
        }
        try await flush(session)
    }

    private func drag(_ from: PixelPoint, _ to: PixelPoint, _ button: MouseButton, _ milliseconds: Int) async throws {
        let session = try connected()
        let start = try size(session).check(from)
        let end = try size(session).check(to)
        session.sendPointerEvent(buttonMask: 0, x: start.x, y: start.y)
        await pause(30)
        session.sendPointerEvent(buttonMask: button.mask, x: start.x, y: start.y)
        await pause(100)
        let steps = max(2, milliseconds / 16)
        for point in dragPath(from: from, to: to, steps: steps) {
            session.sendPointerEvent(buttonMask: button.mask, x: UInt16(point.x), y: UInt16(point.y))
            await pause(milliseconds / steps)
        }
        await pause(100)
        session.sendPointerEvent(buttonMask: 0, x: end.x, y: end.y)
        try await flush(session)
    }

    private func scroll(_ point: PixelPoint, _ direction: ScrollDirection, _ amount: Int) async throws {
        let session = try connected()
        let at = try size(session).check(point)
        session.sendPointerEvent(buttonMask: 0, x: at.x, y: at.y)
        await pause(30)
        // As in CGEvent: positive shows what is above or to the left.
        let sign = direction == .up || direction == .left ? 1 : -1
        let vertical = direction == .up || direction == .down
        for _ in 0..<amount {
            session.sendScrollEvent(AppleScrollEvent(
                deltaX: vertical ? 0 : Int16(sign), deltaY: vertical ? Int16(sign) : 0,
                fixedDeltaX: vertical ? 0 : Int32(sign) << 16, fixedDeltaY: vertical ? Int32(sign) << 16 : 0,
                pointDeltaX: vertical ? 0 : Int32(sign * 10), pointDeltaY: vertical ? Int32(sign * 10) : 0,
                x: at.x, y: at.y))
            await pause(12)
        }
        try await flush(session)
    }

    private func type(_ keysyms: [UInt32]) async throws {
        let session = try connected()
        for keysym in keysyms {
            session.sendKeyEvent(downFlag: true, key: keysym)
            await pause(8)
            session.sendKeyEvent(downFlag: false, key: keysym)
            await pause(8)
        }
        try await flush(session)
    }

    private func press(_ combination: KeyCombination) async throws {
        let session = try connected()
        for modifier in combination.modifiers { session.sendKeyEvent(downFlag: true, key: modifier) }
        await pause(20)
        session.sendKeyEvent(downFlag: true, key: combination.key)
        await pause(75)
        session.sendKeyEvent(downFlag: false, key: combination.key)
        for modifier in combination.modifiers.reversed() { session.sendKeyEvent(downFlag: false, key: modifier) }
        try await flush(session)
    }

    // MARK: - Clipboard

    private func clipboardText() async throws -> String {
        let session = try connected()
        guard session.supportsRemoteClipboardRequest else {
            throw ToolError("This Mac does not give its clipboard on request.")
        }
        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(5))
            self?.endClipboardWait()
        }
        defer { timeout.cancel() }
        let text = await withCheckedContinuation { continuation in
            clipboardWaiter = continuation
            session.requestRemoteClipboard()
        }
        // It may have broken while this waited.
        guard try connected() === session, let text else {
            throw ToolError("The Mac gave no text: its clipboard is empty, holds something else, or did not answer in 5 seconds.")
        }
        return text
    }

    private func endClipboardWait() {
        clipboardWaiter?.resume(returning: nil)
        clipboardWaiter = nil
    }

    // MARK: - Files

    // macOS 27.3.1 leaves files out of the clipboard it gives to a viewer
    // ("ignoring file"), and its agent may not put any on it. The files go over
    // the channel that Apple's viewer uses for drag and drop, without a drag.

    /// Everybody can write there, and macOS deletes what is old.
    private static let remoteFolder = "/private/tmp"
    private static let stallSeconds = 60

    private func getFiles(_ paths: [String]?, into folder: URL?) async throws -> CallTool.Result {
        let session = try connected()
        guard session.fileTransfers.canDownload else { throw ToolError("This Mac does not send files.") }
        if let folder { try LocalFiles.checkFolder(folder) }
        let wanted = if let paths { paths } else { try RemotePaths.parse(try await clipboardText(), intoFolder: folder != nil) }
        let id = session.fileTransfers.startDownload(paths: wanted)
        let transfer = try await finish(id, session)
        var files = transfer.localURLs
        if let folder, !files.isEmpty {
            let received = files
            files = try await Task.detached { try received.map { try LocalFiles.move($0, into: folder) } }.value
            session.fileTransfers.downloadWasSaved(id)
        }
        let names = files.map(\.path)
        if let failure = Self.failure(of: transfer) {
            throw ToolError("Not all was copied: \(failure)"
                + (names.isEmpty ? "" : " These came, maybe not whole: \(names.joined(separator: ", "))"))
        }
        return try report([
            "files": .array(names.map { .string($0) }), "bytes": .int(Int(transfer.totalBytes)),
        ])
    }

    private func sendFiles(_ files: [URL], to folder: String?) async throws -> CallTool.Result {
        let session = try connected()
        guard session.fileTransfers.canUpload else { throw ToolError("This Mac does not take files.") }
        try files.forEach(LocalFiles.checkSource)
        let new = folder == nil ? "macrein-\(UUID().uuidString)" : nil
        let target = folder ?? Self.remoteFolder
        let id = session.fileTransfers.upload(files, toRemoteFolder: target, newFolder: new)
        let transfer = try await finish(id, session)
        let place = target.hasSuffix("/") ? target : target + "/"
        let names = transfer.remoteNames.map { place + $0 }
        if let failure = Self.failure(of: transfer) {
            throw ToolError("Not all was copied: \(failure)"
                + (names.isEmpty ? "" : " These are there, maybe not whole: \(names.joined(separator: ", "))"))
        }
        let paths = new.map { new in files.map { "\(place)\(new)/\($0.lastPathComponent)" } } ?? names
        return try report([
            "remote_files": .array(paths.map { .string($0) }), "bytes": .int(Int(transfer.totalBytes)),
        ])
    }

    /// Large files take their time, so only a transfer that stands still is given up.
    private func finish(_ id: UUID, _ session: VNCSession) async throws -> VNCFileTransfer {
        var last: Int64 = -1
        var moved = clock.now
        while true {
            guard let transfer = session.fileTransfers.transfers.first(where: { $0.id == id }) else {
                throw ToolError("The transfer was lost.")
            }
            guard transfer.isActive else { return transfer }
            if transfer.completedBytes != last { (last, moved) = (transfer.completedBytes, clock.now) }
            if clock.now - moved > .seconds(Self.stallSeconds) {
                session.fileTransfers.cancel(id)
                throw ToolError("The transfer stood still for \(Self.stallSeconds) seconds and was stopped.")
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func failure(of transfer: VNCFileTransfer) -> String? {
        switch transfer.state {
        case .completed: nil
        case .failed(let reason): reason
        default: "it was cancelled."
        }
    }
}
