import Foundation
import Observation

/// The time, which tests move by hand.
public struct Time: Sendable {
    public typealias Instant = ContinuousClock.Instant
    let now: @Sendable () -> Instant
    let sleep: @Sendable (_ until: Instant) async throws -> Void
    public static let real = Time(now: { ContinuousClock().now }, sleep: { try await ContinuousClock().sleep(until: $0) })
}

/// Who among the agents may connect to which Mac: the rules, the questions to
/// the person and their answers. It makes and ends sessions only through the
/// two closures.
@MainActor @Observable
public final class AgentRules {
    /// The name comes from the client itself, so nothing is decided by it.
    public struct Client: Equatable, Sendable {
        public let id: UUID
        public let name: String
        public init(id: UUID = UUID(), name: String) { (self.id, self.name) = (id, name) }
    }
    public enum Answer: Sendable { case allow, allowViewOnly, deny }
    public enum End: Sendable {
        /// By the person or a rule.
        case stopped
        /// By the agent, or because its client is gone.
        case left
    }

    /// A client and what it wants or has: a Mac, or a credential inside of it.
    fileprivate struct Pair: Hashable { let client: UUID, connection: UUID, credential: UUID? }
    fileprivate struct Subject: Hashable { let connection: UUID, credential: UUID? }

    public struct Request: Identifiable, Sendable {
        public let id = UUID()
        public let client: Client
        public let connection: UUID
        /// To type its password once. nil: to connect.
        public var credential: UUID?
        fileprivate var pair: Pair { Pair(client: client.id, connection: connection, credential: credential) }
        fileprivate var subject: Subject { Subject(connection: connection, credential: credential) }
    }

    private struct Attempt {
        let id = UUID()
        var result: (Result<Void, any Error>, at: Time.Instant)?
    }

    /// What became of a question to the person.
    public enum Event: Sendable { case asked, allowed, allowedViewOnly, denied, notAnswered, withdrawn }

    public typealias Begin = @MainActor (_ connection: Connection, _ client: UUID, _ viewOnly: Bool) async throws -> Void
    public typealias Finish = @MainActor (_ connection: UUID, _ client: UUID, _ end: End) async -> Void

    public let vault: Vault
    /// In the order they came. The first one is before the person.
    public private(set) var requests: [Request] = []
    /// When the first request counts as a no.
    public var answerUntil: Time.Instant? { alarm?.end }
    private var alarm: (request: UUID, end: Time.Instant, task: Task<Void, Never>)?
    @ObservationIgnored private var grants: [Pair: (viewOnly: Bool, until: Time.Instant)] = [:]
    @ObservationIgnored private var refusals: [Subject: (reason: String, until: Time.Instant)] = [:]
    @ObservationIgnored private var attempts: [Pair: Attempt] = [:]
    /// The client for each Mac that has a session or gets one now.
    private var sessions: [UUID: UUID] = [:]
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    private let time: Time
    private let begin: Begin
    private let finish: Finish
    private let tell: (Request, Event) -> Void

    /// Codex gives up a call after 60 s.
    static let callSeconds = 50
    private static let answerHoldsSeconds = 60
    private static let pauseAfterNoSeconds = 30

    public init(vault: Vault, time: Time = .real, begin: @escaping Begin, finish: @escaping Finish, tell: @escaping (Request, Event) -> Void = { _, _ in }) {
        (self.vault, self.time, self.begin, self.finish, self.tell) = (vault, time, begin, finish, tell)
    }

    /// The Mac that a client has or is getting, and the other way round.
    public func connection(of client: UUID) -> UUID? { sessions.first { $0.value == client }?.key }
    public func client(on connection: UUID) -> UUID? { sessions[connection] }

    // MARK: - For agents

    /// Answers after 50 s at the latest. The next call then joins what goes on.
    public func connect(_ name: String, for client: Client) async throws {
        let deadline = time.now() + .seconds(Self.callSeconds)
        let connection = try allowed(name)
        let pair = Pair(client: client.id, connection: connection.id, credential: nil)
        // What nobody has asked about for a while is not the answer to this call.
        if let result = attempts[pair]?.result, case .failure = result.0,
           time.now() >= result.at + .seconds(Self.answerHoldsSeconds) { attempts[pair] = nil }
        if attempts[pair] == nil {
            try checkFree(pair)
            let viewOnly = try await permission(for: connection, client, until: deadline)
            // Others went on while the person thought.
            let connection = try allowed(name)
            guard connection.id == pair.connection else { throw Self.unknown(name) }
            if attempts[pair] == nil {
                try checkFree(pair)
                start(connection, pair, viewOnly)
            }
        }
        guard await wait(until: deadline, for: { self.attempts[pair]?.result != nil || self.attempts[pair] == nil }) else {
            throw ToolError("Still connecting to \"\(name)\". Call connect again to go on waiting.")
        }
        guard let result = attempts.removeValue(forKey: pair)?.result else {
            _ = try allowed(name)
            throw ToolError("The connection to \"\(name)\" was ended.")
        }
        try result.0.get()
    }

    /// The agent is done with its connection, or its client is gone.
    public func leave(_ client: UUID) async {
        withdraw { $0.client.id == client }
        grants = grants.filter { $0.key.client != client }
        showNext()
        for (connection, owner) in sessions where owner == client { await end(connection, .left) }
        attempts = attempts.filter { $0.key.client != client }
        changed()
    }

    /// The connection is gone by itself.
    public func ended(_ connection: UUID) {
        sessions[connection] = nil
        attempts = attempts.filter { $0.key.connection != connection }
        // Nothing can be typed there any more.
        withdraw { $0.connection == connection && $0.credential != nil }
        grants = grants.filter { $0.key.connection != connection || $0.key.credential == nil }
        showNext()
        changed()
    }

    /// Adds a Mac that all agents may use, unless `needsPerson` says otherwise
    /// once its key is known.
    @discardableResult
    public func add(_ profile: Profile, password: Secret, session: SessionChoice = .console, by agent: String) throws -> Connection {
        guard vault.settings.areAgentsOn else { throw Self.off }
        guard vault.settings.mayAddMacs else { throw ToolError("The person does not let agents add Macs. Ask them to add it.") }
        try Self.check(profile, password)
        guard !vault.connections.contains(where: { Self.address($0.profile) == Self.address(profile) }) else {
            throw ToolError("\(profile.server) is in the list already. Ask the person if you can't use it.")
        }
        try checkName(profile.name)
        var connection = Connection(profile: profile, password: password, access: .always, addedBy: agent)
        connection.session = session
        try vault.save(connection)
        return connection
    }

    public nonisolated static let maxNameLength = 60

    /// Stricter than for the person, who sees what they type. An address such
    /// as `vnc://user:password@mac` would put a password into the list.
    private static func check(_ profile: Profile, _ password: Secret) throws {
        let name = profile.name
        guard name.count <= maxNameLength, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.unicodeScalars.contains(where: { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) })
        else { throw ToolError("\"name\" has to be one line of 1 to \(maxNameLength) characters without spaces around it.") }
        guard profile.host.utf8.count <= 253, !profile.host.contains(where: { $0.isWhitespace || "/@?#\\\"".contains($0) }) else {
            throw ToolError("\"host\" has to be only a name or an IP address.")
        }
        guard profile.user.utf8.count <= 63 else { throw ToolError("\"user\" can have up to 63 bytes.") }
        guard (1...63).contains(password.value.utf8.count) else { throw ToolError("\"password\" has to have 1 to 63 bytes.") }
        try profile.validate()
    }

    /// Whether these are the name and address of a Mac that an agent added and
    /// the person has not looked at, so that `correct` is meant.
    public func canCorrect(_ profile: Profile) -> Bool {
        guard let connection = vault.connections.first(where: { $0.profile.name == profile.name }) else { return false }
        return connection.isAddedByAgent && !connection.isReviewed && connection.access != .never
            && Self.address(connection.profile) == Self.address(profile)
    }

    /// Corrects the login of a Mac that an agent added, until the person has
    /// looked at it.
    public func correct(_ name: String, user: String, password: Secret) throws {
        var connection = try allowed(name)
        guard connection.isAddedByAgent, !connection.isReviewed else {
            throw ToolError("Only the person can change \"\(name)\". Ask them to do it.")
        }
        guard vault.settings.mayAddMacs else { throw ToolError("The person does not let agents add Macs. Ask them to correct the login.") }
        connection.profile.user = user
        connection.password = password
        try Self.check(connection.profile, password)
        try vault.save(connection)
    }

    /// Saves the first key of a Mac. `key` is what the Mac offers now. Returns
    /// whether it is new.
    public func acceptKey(_ key: Data, of name: String, expecting fingerprint: String) throws -> Bool {
        var connection = try allowed(name)
        let offered = KnownServers.fingerprint(ofKey: key)
        if let known = connection.acceptedKey {
            guard known == offered else {
                throw ToolError("""
                    The key of "\(name)" is not the accepted one. Accepted: \(known). Now: \(offered). Another machine may \
                    be answering at this address. Only the person can accept a new key: stop here and tell them.
                    """)
            }
            return false
        }
        guard connection.access == .always else {
            throw ToolError("The person accepts the first key of \"\(name)\". Ask them to do it in MacRein.")
        }
        guard offered == fingerprint else {
            throw ToolError("\"\(name)\" offers another key than this one, so nothing was saved. Given: \(fingerprint). Offered now: \(offered).")
        }
        connection.acceptKey(offered, isCompared: false)
        try vault.save(connection)
        _ = try allowed(name)
        return true
    }

    // MARK: - Credentials

    /// Those that the client may have typed on the Mac that it has.
    public func credentials(for client: UUID) throws -> [Credential] {
        guard let id = connection(of: client), let connection = vault.connections.first(where: { $0.id == id }) else {
            throw ToolError("There is no connection. Use connect first.")
        }
        try check(connection)
        return vault.credentials.filter { isOn($0.id, on: id) }
    }

    /// The credential with this name, after the person has said yes if they want to be asked.
    public func credential(_ name: String, _ part: CredentialPart, for client: Client) async throws -> Credential {
        let found = try credentials(for: client.id).filter { $0.name == name }
        guard let credential = found.first else {
            throw ToolError("There is no such credential for this Mac. Use list_credentials.")
        }
        guard found.count == 1 else {
            throw ToolError("There is more than one credential with this name. The person has to rename one in MacRein: tell them.")
        }
        guard part == .password || !credential.userName.isEmpty else { throw ToolError("This credential has no user name.") }
        guard asks(credential.id, part), let connection = connection(of: client.id) else { return credential }
        try await ask(
            Request(client: client, connection: connection, credential: credential.id), until: time.now() + .seconds(Self.callSeconds),
            again: "type_credential")
        return credential
    }

    /// The value, once for each yes. The rules are looked at again, because the
    /// person can have changed them since.
    public func take(_ id: UUID, _ part: CredentialPart, for client: UUID) throws -> Secret {
        guard let credential = try credentials(for: client).first(where: { $0.id == id }), let connection = connection(of: client) else {
            throw ToolError("The person has turned this credential off. Nothing was typed.")
        }
        if asks(id, part) {
            guard let grant = grants.removeValue(forKey: Pair(client: client, connection: connection, credential: id)), time.now() < grant.until else {
                throw ToolError("The person has to allow this first. Nothing was typed. Call type_credential again.")
            }
        }
        var rules = vault.rules(for: id)
        rules.lastUsed = Date()
        // Only for the list, so it holds up nothing.
        try? vault.save(rules, for: id)
        return part == .password ? credential.value : Secret(credential.userName)
    }

    private func isOn(_ credential: UUID, on connection: UUID) -> Bool {
        let rules = vault.rules(for: credential)
        return rules.isOn && rules.connections.contains(connection)
    }

    /// Agents can read the user name, so a question about it would protect nothing.
    private func asks(_ credential: UUID, _ part: CredentialPart) -> Bool { part == .password && vault.rules(for: credential).asksEachTime }

    public func change(_ rules: CredentialRules, for credential: UUID) async throws {
        try vault.save(rules, for: credential)
        await enforce()
    }

    // MARK: - For the person

    public func answer(_ request: UUID, _ answer: Answer) {
        guard let request = requests.first(where: { $0.id == request }) else { return }
        guard answer != .deny else {
            return refuse(request, "The person said no.", .denied)
        }
        grants[request.pair] = (answer == .allowViewOnly, time.now() + .seconds(Self.answerHoldsSeconds))
        withdraw(answer == .allowViewOnly ? .allowedViewOnly : .allowed) { $0.id == request.id }
        showNext()
        changed()
    }

    /// The agent's session goes on if the new rules still allow it.
    public func change(_ connection: Connection) async throws {
        try vault.save(connection)
        await enforce()
    }

    public func change(_ settings: AgentSettings) async throws {
        try vault.save(settings)
        await enforce()
    }

    public func remove(_ connection: UUID) async throws {
        try vault.removeConnection(connection)
        await enforce()
    }

    /// Ends the session, for all clients until `allowAgain`.
    public func stop(_ connection: UUID) async throws { try await setStopped(connection, true) }
    public func allowAgain(_ connection: UUID) async throws { try await setStopped(connection, false) }

    /// Every Mac that an agent uses or asks for.
    public func stopAll() async throws {
        // One that can't be saved, or a line that is dead, does not hold up the others.
        let all = Set(sessions.keys).union(requests.map(\.connection)).map { connection in Task { try await stop(connection) } }
        for one in all { _ = await one.result }
        for one in all { try await one.value }
    }

    private func setStopped(_ id: UUID, _ isStopped: Bool) async throws {
        guard var connection = vault.connections.first(where: { $0.id == id }) else { return }
        connection.isStopped = isStopped
        do { try vault.save(connection) } catch {
            // It could not be saved, but the agent has to go all the same.
            if isStopped { await end(id, .stopped) }
            throw error
        }
        await enforce()
    }

    /// A Mac that an agent added, with the key of one that has a stricter rule:
    /// without the person this would be a way around that rule.
    public func needsPerson(_ connection: Connection) -> Bool { stricter(than: connection) != nil }

    public func stricter(than connection: Connection) -> Connection? {
        guard connection.isAddedByAgent, !connection.isConfirmed, let key = connection.acceptedKey else { return nil }
        return vault.connections.first {
            $0.id != connection.id && $0.acceptedKey == key && ($0.access != .always || $0.isStopped)
        }
    }

    // MARK: - Rules

    private static let off = ToolError("The person has turned agents off in MacRein. Ask them before you try again.")

    /// The same for a Mac that agents must not know of.
    private static func unknown(_ name: String) -> ToolError { ToolError("There is no connection \"\(name)\".") }

    /// The person can see and change `Mac.local` and `mac.local.` as they like,
    /// but it is one address.
    private static func address(_ profile: Profile) -> String {
        var host = profile.host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        return "\(host):\(profile.port)"
    }

    private func checkName(_ name: String) throws {
        guard !vault.connections.contains(where: { $0.profile.name == name }) else {
            throw ToolError("The name \"\(name)\" is taken. Use another one.")
        }
    }

    /// The Mac with this name, if agents may use it or ask for it.
    public func allowed(_ name: String) throws -> Connection {
        guard vault.settings.areAgentsOn else { throw Self.off }
        guard let connection = vault.connections.first(where: { $0.profile.name == name }) else { throw Self.unknown(name) }
        try check(connection)
        return connection
    }

    private func check(_ connection: Connection) throws {
        let name = connection.profile.name
        guard vault.settings.areAgentsOn else { throw Self.off }
        guard connection.access != .never else { throw Self.unknown(name) }
        guard !connection.isStopped else {
            throw ToolError("The person stopped agents on \"\(name)\". Ask them before you try again.")
        }
        guard !needsPerson(connection) else {
            throw ToolError("""
                "\(name)" has the key of another Mac in the list that agents can't use freely. The person has to confirm it \
                in MacRein first: tell them.
                """)
        }
    }

    private func isAllowed(_ id: UUID) -> Bool {
        guard let connection = vault.connections.first(where: { $0.id == id }) else { return false }
        return (try? check(connection)) != nil
    }

    /// One agent for each Mac, and one Mac for each agent.
    private func checkFree(_ pair: Pair) throws {
        if let owner = sessions[pair.connection] {
            throw owner == pair.client
                ? ToolError("There is a connection to this Mac already.")
                : ToolError("Another agent is using this Mac. Try again later.")
        }
        guard !sessions.values.contains(pair.client) else {
            throw ToolError("There is a connection to another Mac already. Use disconnect first.")
        }
    }

    /// Ends and forgets everything that the rules do not allow any more. After a
    /// change of the vault that did not go through here.
    public func enforce() async {
        func holds(_ connection: UUID, _ credential: UUID?) -> Bool {
            isAllowed(connection) && (credential.map { isOn($0, on: connection) && asks($0, .password) } ?? true)
        }
        withdraw { !holds($0.connection, $0.credential) }
        grants = grants.filter { holds($0.key.connection, $0.key.credential) }
        showNext()
        let all = sessions.keys.filter { !isAllowed($0) }.map { connection in Task { await end(connection, .stopped) } }
        for one in all { await one.value }
        changed()
    }

    private func end(_ connection: UUID, _ how: End) async {
        guard let client = sessions[connection] else { return }
        ended(connection)
        await finish(connection, client, how)
    }

    // MARK: - Asking

    private func permission(for connection: Connection, _ client: Client, until deadline: Time.Instant) async throws -> Bool {
        guard connection.access == .ask else { return false }
        // Their yes would be for nothing: the login goes only to an accepted key.
        guard connection.acceptedKey != nil else {
            throw ToolError("The person has to accept the key of \"\(connection.profile.name)\" in MacRein first. Ask them to do it.")
        }
        let viewOnly = try await ask(Request(client: client, connection: connection.id), until: deadline, again: "connect")
        _ = try allowed(connection.profile.name)
        return viewOnly
    }

    /// Returns whether the person allowed it only to look.
    @discardableResult
    private func ask(_ request: Request, until deadline: Time.Instant, again tool: String) async throws -> Bool {
        let pair = request.pair
        if let grant = grants[pair], time.now() < grant.until { return grant.viewOnly }
        grants[pair] = nil
        try checkRefusal(of: request.subject)
        if !requests.contains(where: { $0.pair == pair }) {
            requests.append(request)
            tell(request, .asked)
            showNext()
        }
        guard await wait(until: deadline, for: { !self.requests.contains { $0.pair == pair } }) else {
            throw ToolError("The person has not answered yet. Call \(tool) again to go on waiting.")
        }
        if let grant = grants[pair] { return grant.viewOnly }
        if let connection = vault.connections.first(where: { $0.id == request.connection }) { try check(connection) }
        try checkRefusal(of: request.subject)
        throw ToolError("The question to the person was withdrawn.")
    }

    private func checkRefusal(of subject: Subject) throws {
        guard let refusal = refusals[subject] else { return }
        let left = refusal.until - time.now()
        guard left > .zero else { return refusals[subject] = nil }
        throw ToolError("""
            \(refusal.reason) Ask your user before you try again. For \(left.components.seconds + (left.components.attoseconds > 0 ? 1 : 0)) s \
            MacRein does not ask them again.
            """)
    }

    private func withdraw(_ event: Event = .withdrawn, _ which: (Request) -> Bool) {
        let gone = requests.filter(which)
        requests.removeAll(where: which)
        for request in gone { tell(request, event) }
    }

    /// For all who wait for the same, so that nobody is worn down.
    private func refuse(_ request: Request, _ reason: String, _ event: Event) {
        refusals[request.subject] = (reason, time.now() + .seconds(Self.pauseAfterNoSeconds))
        withdraw(event) { $0.subject == request.subject }
        showNext()
        changed()
    }

    /// The time for an answer begins when the person can see the question.
    private func showNext() {
        guard alarm?.request != requests.first?.id else { return }
        alarm?.task.cancel()
        alarm = nil
        guard let request = requests.first else { return }
        let seconds = vault.settings.secondsToAnswer
        let end = time.now() + .seconds(seconds)
        alarm = (request.id, end, Task { [weak self, time] in
            guard (try? await time.sleep(end)) != nil, let self, alarm?.request == request.id else { return }
            refuse(request, "The person did not answer in \(seconds) s.", .notAnswered)
        })
    }

    private func start(_ connection: Connection, _ pair: Pair, _ viewOnly: Bool) {
        let attempt = Attempt()
        attempts[pair] = attempt
        sessions[pair.connection] = pair.client
        Task {
            let result: Result<Void, any Error>
            do { result = .success(try await begin(connection, pair.client, viewOnly)) } catch { result = .failure(error) }
            // It was ended while it began, so what has come of it goes too.
            guard attempts[pair]?.id == attempt.id else {
                if case .success = result, sessions[pair.connection] == nil {
                    await finish(pair.connection, pair.client, .stopped)
                }
                return
            }
            attempts[pair]?.result = (result, time.now())
            switch result {
            // A yes is for one session. After a failure it can be used again.
            case .success: grants[pair] = nil
            case .failure: sessions[pair.connection] = nil
            }
            changed()
        }
    }

    // MARK: - Waiting

    private func changed() {
        let all = waiters
        waiters = []
        all.forEach { $0.resume() }
    }

    private func wait(until deadline: Time.Instant, for condition: () -> Bool) async -> Bool {
        let alarm = Task { [time] in
            try await time.sleep(deadline)
            changed()
        }
        defer { alarm.cancel() }
        while !condition() {
            guard time.now() < deadline else { return false }
            await withCheckedContinuation { waiters.append($0) }
        }
        return true
    }
}
