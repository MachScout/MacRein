import CoreGraphics
import Foundation
import MCP
import Observation
import RFBProtocol
import RFBTransport
import rootshellVNC

/// One connection to a Mac, its last picture, and who works with it. An agent
/// and a person use the same one. What a person does with it is in
/// `RemoteSession+Person.swift`.
@MainActor @Observable
public final class RemoteSession {
    /// Whose clicks and keys go to the Mac.
    public enum Control: Equatable, Sendable {
        /// The agent's, if there is one.
        case agent
        /// Nobody's.
        case paused
        case person
        /// Nobody's, and the agent was sent away.
        case stopped
    }

    /// What a login needs. It is asked for at each try and not kept.
    public struct Login: Sendable {
        let profile: Profile
        let password: String
        let checkKey: PinnedConnection.KeyCheck
        public init(profile: Profile, password: String, checkKey: @escaping PinnedConnection.KeyCheck) {
            (self.profile, self.password, self.checkKey) = (profile, password, checkKey)
        }
    }

    /// Only what is so already: until the running action has ended and all
    /// buttons and keys are up, this is still the old one.
    public private(set) var control = Control.agent
    private(set) var wantedControl = Control.agent
    public private(set) var agent: UUID?
    private var isAgentLeaving = false
    /// The person let this agent only look.
    private var isViewOnly = false
    @ObservationIgnored private var runningCalls = 0
    /// Whether an action of the agent sends input now.
    @ObservationIgnored private var isActing = false
    private var agentTransfer: UUID?
    @ObservationIgnored private var lastCall: ContinuousClock.Instant
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    /// Whether a person looks at the live picture.
    public private(set) var isWatched = false
    @ObservationIgnored private var keysDown: [UInt32] = []
    @ObservationIgnored private var pointer: (buttons: UInt8, x: UInt16, y: UInt16) = (0, 0, 0)

    public private(set) var profile: Profile?
    private(set) var session: VNCSession?
    /// Why the last connection was not made, or ended, for somebody who shows it.
    public internal(set) var failure: Failure?
    /// Whether the login has gone out to a Mac whose key was right.
    public private(set) var isKeyChecked = false
    @ObservationIgnored private var lastDisconnect: ContinuousClock.Instant?
    public private(set) var requestedSession = SessionChoice.console
    @ObservationIgnored private var keyNote: KeyNote?
    @ObservationIgnored private var frame: (image: CGImage, at: ContinuousClock.Instant)?
    /// The last picture of a connection that broke; the library still shows it.
    @ObservationIgnored private var lostImage: CGImage?
    @ObservationIgnored private var clipboardWaiter: CheckedContinuation<String?, Never>?
    @ObservationIgnored let clock = ContinuousClock()
    /// Whether the Mac was told to send no pictures, so that the last is old.
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var pausing: Task<Void, Never>?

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

    /// Tests put a line here that breaks as they need it.
    var makeConnection: @Sendable (String, UInt16) -> any RFBConnection = { TCPConnection(host: $0, port: $1) }

    /// `now` is for tests, and only for what is told about an idle agent.
    public init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        self.now = now
        lastCall = now()
    }

    // MARK: - Agent

    private static let agentIdleSeconds = 30

    /// The agent has control, but has not called for a while.
    public var isAgentIdle: Bool {
        agent != nil && control == .agent && runningCalls == 0 && now() - lastCall >= .seconds(Self.agentIdleSeconds)
    }

    /// Takes no control from a person: the agent is then in, but paused.
    public func agentJoins(_ id: UUID, viewOnly: Bool = false) throws {
        guard session != nil else { throw Self.noConnection }
        guard agent == nil else { throw ToolError("Another agent is using this Mac. Try again later.") }
        agent = id
        isViewOnly = viewOnly
        lastCall = now()
        if control == .stopped { (control, wantedControl) = (.agent, .agent) }
    }

    /// The connection stays only for a person who watches.
    public func agentLeaves(_ id: UUID) async {
        guard agent == id, !isAgentLeaving else { return }
        isAgentLeaving = true
        cancelAgentTransfer()
        await handControl(to: wantedControl == .person ? .person : .agent)
        isAgentLeaving = false
        guard agent == id else { return }
        agent = nil
        if !isWatched { await disconnect(ifUnused: true) }
    }

    /// Whether the agent may do this now. Before a question to the person, whose yes would else be for nothing.
    public func check(_ command: Command, for id: UUID) throws {
        guard agent == id else { throw Self.noConnection }
        try checkAgentControl()
        if command.changesRemote, let profile, profile.readOnly {
            throw ToolError("\"\(profile.name)\" is read-only, so nothing was sent.")
        }
        if isViewOnly, command.changesRemote {
            throw ToolError("The person allowed this session to look only, so nothing was sent.")
        }
    }

    /// `secret` gives what `type_credential` types, at the last moment.
    public func perform(
        _ command: Command, for id: UUID, files: any AgentFiles = OwnFiles(), secret: () throws -> Secret = { throw ToolError("There is nothing to type.") }
    ) async throws -> CallTool.Result {
        if command == .status, session == nil { return try report(status()) }
        try check(command, for: id)
        runningCalls += 1
        defer {
            runningCalls -= 1
            lastCall = now()
        }
        pausing?.cancel()
        await pausing?.value
        defer { pauseWhenIdle() }
        // A restored connection needs a moment until the Mac has shown its key.
        if command.needsConnection, let session, session.connectionState.isConnected {
            _ = await waitForProof(of: session)
        }
        // On a dead line the waits above can end after another agent has joined.
        guard agent == id else { throw Self.noConnection }
        try checkAgentControl()
        isActing = command.isInput
        defer { isActing = false }
        let result: CallTool.Result
        do { result = try await run(command, files, secret) } catch {
            await files.done()
            throw error
        }
        await files.done()
        // What was read meanwhile is not for the agent any more. What was sent
        // is sent, and copied files are where the answer says.
        if !command.changesRemote, !command.isTransfer { try checkAgentControl() }
        return result
    }

    /// The safe points of an action are where it calls this.
    private func checkAgentControl() throws { try checkAgentControl(after: "") }

    private func checkAgentControl(after progress: String) throws {
        if isAgentLeaving { throw Self.noConnection }
        switch wantedControl {
        case .agent where control == .agent: return
        case .stopped:
            throw ToolError("Stopped by the person\(progress). connect is refused until they allow it again.")
        default: throw ToolError("Paused by the person\(progress). Try again later.")
        }
    }

    private static let noConnection = ToolError("There is no connection. Use connect first.")

    // MARK: - Person

    /// A live picture for a person, without a pause.
    public func personJoins() async {
        isWatched = true
        pausing?.cancel()
        await pausing?.value
        await applyRate()
        if paused { try? await refreshPicture() }
    }

    /// Leaves the agent as it was. If the person had control, it stays paused.
    /// `agentIsComing` keeps a connection that one is waiting for.
    public func personLeaves(agentIsComing: Bool = false) async {
        isWatched = false
        guard agent != nil else { return agentIsComing ? () : await disconnect(ifUnused: true) }
        if wantedControl == .person { await handControl(to: .paused) }
        guard !isWatched else { return }
        await applyRate()
        pauseWhenIdle()
    }

    public func pause() async { await handControl(to: .paused) }
    public func takeControl() async { await handControl(to: .person) }
    public func giveBackControl() async { await handControl(to: .agent) }

    /// Sends the agent away and ends its transfer. That it does not come back is
    /// for the rules of access.
    public func stop() async {
        // Before anything else, so that no action goes on meanwhile.
        wantedControl = .stopped
        cancelAgentTransfer()
        await handControl(to: .stopped)
        agent = nil
        if !isWatched { await disconnect(ifUnused: true) }
    }

    private func cancelAgentTransfer() {
        if let agentTransfer { session?.fileTransfers.cancel(agentTransfer) }
    }

    /// Ends the running action at its next safe point and lets go of everything
    /// that is down. The last change that was asked for wins.
    private func handControl(to next: Control) async {
        wantedControl = next
        if next != .agent || isAgentLeaving { endClipboardWait() }
        while isActing, wantedControl == next { await pause(5) }
        guard wantedControl == next else { return }
        letGo()
        control = next
        // Where nobody watches, `disconnect` comes next and does it.
        if let session, isWatched || !(next == .stopped || isAgentLeaving) { await flushShortly(session) }
    }

    /// Lets go of all keys and buttons.
    func letGo() {
        for key in keysDown.reversed() { send(key: key, down: false) }
        if pointer.buttons != 0 { send(buttons: 0, x: pointer.x, y: pointer.y) }
    }

    /// A line can be dead long before it is known to be, and then no write ends.
    private static let flushSeconds = 1.0

    private func flushShortly(_ session: VNCSession) async {
        guard session.connectionState.isConnected else { return }
        let end = clock.now + .seconds(Self.flushSeconds)
        _ = await flush(session, while: { clock.now < end })
    }

    /// Returns whether all input went out while `condition` was true.
    private func flush(_ session: VNCSession, while condition: () -> Bool) async -> Bool {
        var isDone = false
        Task {
            await session.flushPendingInput()
            isDone = true
        }
        repeat { await pause(2) } while !isDone && condition()
        return isDone
    }

    // MARK: - Rate of the pictures

    private var rate: (milliseconds: Int, limit: Int) {
        isWatched ? (0, 60) : (Self.updateMilliseconds, Self.picturesPerSecond)
    }

    var limitOfPictures: Int? { session?.configuration.targetFrameRate }

    /// Set when the Mac could not be told, because the connection was being made.
    @ObservationIgnored private var rateIsDue = false

    /// The session keeps both for the connections that it restores.
    private func applyRate() async {
        guard let session else { return }
        rateIsDue = false
        session.configuration.targetFrameRate = rate.limit
        if await !session.setStandardUpdateInterval(milliseconds: rate.milliseconds) { rateIsDue = true }
    }

    /// Nobody looks at the pictures between calls that are far apart, so the
    /// Mac is told to send none. Input and the clipboard work without them.
    private func pauseWhenIdle() {
        guard let session, !isWatched else { return }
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

    private func run(_ command: Command, _ own: any AgentFiles, _ secret: () throws -> Secret) async throws -> CallTool.Result {
        switch command {
        case .status: return try report(status())
        case .screenshot(let region, let scale, let format): return try await screenshot(region, scale, format)
        case .click(let point, let button, let count): try await click(point, button, count)
        case .move(let point):
            let session = try connected()
            let at = try size(session).check(point)
            send(buttons: 0, x: at.x, y: at.y)
            try await flush(session)
        case .drag(let from, let to, let button, let ms): try await drag(from, to, button, ms)
        case .scroll(let point, let direction, let amount): try await scroll(point, direction, amount)
        case .typeText(let keysyms): try await type(keysyms)
        case .typeCredential:
            _ = try connected()
            try checkAgentControl()
            // The usual error names the character that can't be typed.
            let value = try secret().value
            guard Credential.canBeTyped(value), let keysyms = try? Keysym.forText(value) else { throw ToolError("MacRein can't type this credential with keys. Nothing was typed.") }
            try await type(keysyms, isSecret: true)
        case .key(let combination): try await press(combination)
        case .clipboardGet: return .text(try await agentClipboardText())
        case .clipboardSet(let text):
            let session = try connected()
            session.sendClipboardText(text)
            try await flush(session)
        case .getFiles(let paths, let folder): return try await getFiles(paths, into: folder, own)
        case .sendFiles(let files, let folder): return try await sendFiles(files, to: folder, own)
        case .connect, .acceptKey, .disconnect, .listConnections, .addConnection, .listCredentials: throw ToolError("This is not for a connection that is there.")
        }
        return .text("Sent.")
    }

    // MARK: - Connection

    public static let connectSeconds = 45
    private static let settleSeconds = 2.5
    @ObservationIgnored var proofSeconds = 15.0
    /// macOS 27.3.1 takes this only as a hint: 200 gave 12 updates a second of
    /// a moving screen, 0 gave 34, 100 gave 19, and 300 or more still 11.
    private static let updateMilliseconds = 200
    private static let picturesPerSecond = 10
    /// So a click and a screenshot right after it do not wait for a new picture.
    private static let idleSeconds = 3.0

    public func connect(_ choice: SessionChoice, _ askLogin: () throws -> Login) async throws {
        try await connect(choice, askLogin, retries: 3, repeatsUnencrypted: true)
    }

    private func connect(
        _ choice: SessionChoice, _ askLogin: () throws -> Login, retries: Int, repeatsUnencrypted: Bool
    ) async throws {
        // macOS 27.3.1 cleans up late after a viewer and then takes the next one with it.
        if let lastDisconnect { try await clock.sleep(until: lastDisconnect + .seconds(1.5)) }
        let start = clock.now
        if let session, session.connectionState.isConnected || session.connectionState.isConnecting {
            throw ToolError("There is a connection to \"\(profile?.name ?? "")\" already. Use disconnect first.")
        }
        await disconnect()
        (failure, isKeyChecked) = (nil, false)

        let login = try askLogin()
        let profile = login.profile
        let note = KeyNote()

        var configuration = VNCConfiguration(
            enableHighPerformanceMode: false,
            videoQualityMode: .standard,
            displaySizingMode: .remoteDisplay,
            // Pictures and coordinates then have the same origin.
            displayMode: .allDisplaysCombined,
            enableRemoteAudio: false,
            remoteSystem: .mac,
            targetFrameRate: rate.limit,
            reconnectionPolicy: VNCReconnectionPolicy(maximumAttempts: 3))
        configuration.standardUpdateIntervalMilliseconds = rate.milliseconds
        configuration.requireStreamEncryption = true
        configuration.securityPolicy = .macAuthentication
        configuration.requiresSRPForMacAuthentication = true
        configuration.sessionPreference = choice == .own ? .separateSession : .shareConsole
        configuration.transportProvider = { [weak self, makeConnection] host, port in
            PinnedConnection(base: makeConnection(host, port)) { [weak self] key in
                do {
                    try await login.checkKey(key)
                    note.passed(KnownServers.fingerprint(ofKey: key))
                    Task { @MainActor [weak self] in self?.isKeyChecked = true }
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
                host: profile.host, port: profile.port, password: login.password, username: profile.user))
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
            // One that was cancelled can end late, and then there may be a new one.
            guard self.session === session || self.session == nil else { throw CancellationError() }
            await disconnect()
            if Task.isCancelled { throw CancellationError() }
            failure = Failure(
                error, session.lastError, isKeyRefused: note.failure != nil, isKeyKnown: note.fingerprint != nil,
                ranOutOfTime: ranOutOfTime)
            if let failure = note.failure { throw failure }
            // Now and then macOS 27.3.1 sends its first update before it has handled
            // the request for encryption. That connection is refused all the same,
            // and a new one is made, once: it can also be an attack.
            if repeatsUnencrypted, session.lastError == .encryptionNotStarted {
                limit.cancel()
                return try await connect(choice, askLogin, retries: retries, repeatsUnencrypted: false)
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
                return try await connect(choice, askLogin, retries: retries - 1, repeatsUnencrypted: repeatsUnencrypted)
            }
            // A connection that the Mac closed in order is not restored.
            if retries > 0, closedBeforeProof {
                limit.cancel()
                return try await connect(choice, askLogin, retries: 0, repeatsUnencrypted: repeatsUnencrypted)
            }
            throw error
        }
        limit.cancel()
        _ = await wait(seconds: 10, until: { self.frame != nil || !session.connectionState.isConnected })
        // macOS 27.3.1 drops input that comes in the first 1.2 s without a word.
        try? await Task.sleep(for: .seconds(Self.settleSeconds))
        pauseWhenIdle()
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

    public func disconnect() async { await disconnect(ifUnused: false) }

    /// `ifUnused` keeps it for somebody who came while the last input went out.
    private func disconnect(ifUnused: Bool) async {
        endClipboardWait()
        if let session {
            await flushShortly(session)
            // Somebody else has ended it meanwhile, and there may be a new one.
            guard self.session === session, !(ifUnused && (isWatched || agent != nil)) else { return }
            session.disconnect()
            lastDisconnect = clock.now
        }
        session = nil
        profile = nil
        keyNote = nil
        frame = nil
        lostImage = nil
        rateIsDue = false
        pausing?.cancel()
        paused = false
        agent = nil
        (keysDown, pointer) = ([], (0, 0, 0))
        // Stopped is told to an agent that still calls.
        if control != .stopped { (control, wantedControl) = (.agent, .agent) }
    }

    func connected() throws -> VNCSession {
        guard let session else { throw Self.noConnection }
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
        if rateIsDue { Task { await applyRate() } }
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
    func flush(_ session: VNCSession) async throws {
        // Stop does not wait for a dead line. What was sent stays before the end
        // of the connection or before what the person sends.
        let isDone = await flush(session, while: {
            self.session === session && wantedControl != .stopped && !(isAgentLeaving && isActing)
        })
        guard self.session === session else { throw Self.noConnection }
        if !isDone { try checkAgentControl() }
        _ = try connected()
    }

    func pause(_ milliseconds: Int) async {
        // Not cancellable: a button or a key must not stay down.
        await Task.detached { try? await Task.sleep(for: .milliseconds(milliseconds)) }.value
    }

    /// All buttons and keys go through these two, so that they can be let go.
    func send(buttons: UInt8, x: UInt16, y: UInt16) {
        pointer = (buttons, x, y)
        session?.sendPointerEvent(buttonMask: buttons, x: x, y: y)
    }

    func send(key: UInt32, down: Bool) {
        keysDown.removeAll { $0 == key }
        if down { keysDown.append(key) }
        session?.sendKeyEvent(downFlag: down, key: key)
    }

    private func click(_ point: PixelPoint, _ button: MouseButton, _ count: Int) async throws {
        let session = try connected()
        let at = try size(session).check(point)
        send(buttons: 0, x: at.x, y: at.y)
        await pause(30)
        for number in 1...count {
            try checkAgentControl()
            send(buttons: button.mask, x: at.x, y: at.y)
            await pause(40)
            send(buttons: 0, x: at.x, y: at.y)
            if number < count { await pause(60) }
        }
        try await flush(session)
    }

    private func drag(_ from: PixelPoint, _ to: PixelPoint, _ button: MouseButton, _ milliseconds: Int) async throws {
        let session = try connected()
        let start = try size(session).check(from)
        let end = try size(session).check(to)
        send(buttons: 0, x: start.x, y: start.y)
        await pause(30)
        send(buttons: button.mask, x: start.x, y: start.y)
        await pause(100)
        let steps = max(2, milliseconds / 16)
        for point in dragPath(from: from, to: to, steps: steps) {
            try checkAgentControl()
            send(buttons: button.mask, x: UInt16(point.x), y: UInt16(point.y))
            await pause(milliseconds / steps)
        }
        await pause(100)
        send(buttons: 0, x: end.x, y: end.y)
        try await flush(session)
    }

    private func scroll(_ point: PixelPoint, _ direction: ScrollDirection, _ amount: Int) async throws {
        let session = try connected()
        let at = try size(session).check(point)
        send(buttons: 0, x: at.x, y: at.y)
        await pause(30)
        // As in CGEvent: positive shows what is above or to the left.
        let sign = direction == .up || direction == .left ? 1 : -1
        let vertical = direction == .up || direction == .down
        for _ in 0..<amount {
            try checkAgentControl()
            session.sendScrollEvent(AppleScrollEvent(
                deltaX: vertical ? 0 : Int16(sign), deltaY: vertical ? Int16(sign) : 0,
                fixedDeltaX: vertical ? 0 : Int32(sign) << 16, fixedDeltaY: vertical ? Int32(sign) << 16 : 0,
                pointDeltaX: vertical ? 0 : Int32(sign * 10), pointDeltaY: vertical ? Int32(sign * 10) : 0,
                x: at.x, y: at.y))
            await pause(12)
        }
        try await flush(session)
    }

    /// Of a secret not even the length is told.
    private func type(_ keysyms: [UInt32], isSecret: Bool = false) async throws {
        let session = try connected()
        for (typed, keysym) in keysyms.enumerated() {
            try checkAgentControl(after: isSecret
                ? " while a credential was typed. A part of it can be in the field" : " after \(typed) of \(keysyms.count) characters were typed")
            send(key: keysym, down: true)
            await pause(8)
            send(key: keysym, down: false)
            await pause(8)
        }
        try await flush(session)
    }

    /// `check` throws if control was lost in a pause. Then all keys are up already.
    func press(_ combination: KeyCombination, check: () throws -> Void = {}) async throws {
        let session = try connected()
        for modifier in combination.modifiers { send(key: modifier, down: true) }
        await pause(20)
        try check()
        send(key: combination.key, down: true)
        await pause(75)
        try check()
        send(key: combination.key, down: false)
        for modifier in combination.modifiers.reversed() { send(key: modifier, down: false) }
        try await flush(session)
    }

    // MARK: - Clipboard

    /// A change of control ends the wait, and that is then what to tell.
    private func agentClipboardText() async throws -> String {
        do {
            let text = try await clipboardText()
            try checkAgentControl()
            return text
        } catch {
            try checkAgentControl()
            throw error
        }
    }

    func clipboardText() async throws -> String {
        let session = try connected()
        guard clipboardWaiter == nil else { throw ToolError("The clipboard is being read already. Try again in a second.") }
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
    static let remoteFolder = "/private/tmp"
    static let stallSeconds = 60

    private func getFiles(_ paths: [String]?, into folder: URL?, _ own: any AgentFiles) async throws -> CallTool.Result {
        let session = try connected()
        guard session.fileTransfers.canDownload else { throw ToolError("This Mac does not send files.") }
        if let folder { try await own.checkFolder(folder) }
        try checkAgentControl()
        let wanted = if let paths { paths } else { try RemotePaths.parse(try await agentClipboardText(), intoFolder: folder != nil) }
        let id = session.fileTransfers.startDownload(paths: wanted)
        let transfer = try await finish(id, session)
        let files = try await own.put(transfer.localURLs, into: folder)
        if files != transfer.localURLs { session.fileTransfers.downloadWasSaved(id) }
        let names = files.map(\.path)
        if let failure = Self.failure(of: transfer) {
            throw ToolError("Not all was copied: \(failure)"
                + (names.isEmpty ? "" : " These came, maybe not whole: \(names.joined(separator: ", "))"))
        }
        return try report([
            "files": .array(names.map { .string($0) }), "bytes": .int(Int(transfer.totalBytes)),
        ])
    }

    private func sendFiles(_ files: [URL], to folder: String?, _ own: any AgentFiles) async throws -> CallTool.Result {
        let session = try connected()
        guard session.fileTransfers.canUpload else { throw ToolError("This Mac does not take files.") }
        let files = try await own.take(files)
        // To take them can be a long copy, and the person may have stopped it
        // meanwhile: that is checked below.
        let new = folder == nil ? "macrein-\(UUID().uuidString)" : nil
        let target = folder ?? Self.remoteFolder
        let place = target.hasSuffix("/") ? target : target + "/"
        var names: [String] = [], bytes = 0
        // macOS 27.3.1 makes a missing folder for each item at the same time, and
        // then refuses all but one. So the first item goes alone.
        let parts = new == nil ? [files.prefix(1), files.dropFirst()] : [files[...]]
        for part in parts where !part.isEmpty {
            try checkAgentControl()
            let transfer = try await finish(session.fileTransfers.upload(Array(part), toRemoteFolder: target, newFolder: new), session)
            names += transfer.remoteNames.map { place + $0 }
            bytes += Int(transfer.totalBytes)
            if let failure = Self.failure(of: transfer) {
                throw ToolError("Not all was copied: \(failure)"
                    + (names.isEmpty ? "" : " These are there, maybe not whole: \(names.joined(separator: ", "))"))
            }
        }
        let paths = new.map { new in files.map { "\(place)\(new)/\($0.lastPathComponent)" } } ?? names
        return try report([
            "remote_files": .array(paths.map { .string($0) }), "bytes": .int(bytes),
        ])
    }

    /// Large files take their time, so only a transfer that stands still is given up.
    private func finish(_ id: UUID, _ session: VNCSession) async throws -> VNCFileTransfer {
        agentTransfer = id
        defer { agentTransfer = nil }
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
