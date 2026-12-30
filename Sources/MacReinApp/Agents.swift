import AppKit
import MCP
import ScreenSharingCore

/// The agents that are connected to this app: their clients, the rules for
/// them, and what the person does about them.
@MainActor @Observable
final class Agents {
    let log: Activity
    private(set) var clients: [UUID: AgentClient] = [:]
    /// Why no agent can come.
    private(set) var problem: String?
    @ObservationIgnored private let place: AgentPlace?
    @ObservationIgnored private var listener: AgentListener?
    @ObservationIgnored private unowned let app: AppModel
    @ObservationIgnored private let time: Time
    @ObservationIgnored private(set) lazy var rules = AgentRules(
        vault: app.vault, time: time,
        begin: { [unowned self] in try await begin($0, $1, viewOnly: $2) },
        finish: { [unowned self] in await finish($0, $1, $2) },
        tell: { [unowned self] in tell($0, $1) })

    init(app: AppModel, log: Activity, place: AgentPlace?, time: Time = .real) {
        (self.app, self.log, self.place, self.time) = (app, log, place, time)
        if place == nil { problem = "This build of MacRein is not signed for agents, so none can connect." }
    }

    static let relay = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/macrein")
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"

    /// Only the relay in this bundle may come, unless a test says otherwise.
    func listen(check: @escaping Peer.Check = Peer.isOurs(Peer.relay, at: Agents.relay)) {
        guard let place, listener == nil else { return }
        do {
            listener = try AgentListener(at: place, check: check) { [weak self] line in
                Task { @MainActor in await self?.serve(line, at: place) }
            }
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    func stopListening() {
        listener?.stop()
        listener = nil
    }

    private func serve(_ line: AgentLine, at place: AgentPlace) async {
        let client = AgentClient(self)
        clients[client.id] = client
        let service = ToolService(screen: client)
        await AgentServer.run(over: line, at: place, version: Self.version, files: { client.files = $0 }) { tool, arguments, name in
            client.setName(name)
            return await service.call(tool, arguments)
        }
        await rules.leave(client.id)
        clients[client.id] = nil
    }

    // MARK: - For the client

    func connection(_ id: UUID) -> Connection? { app.connection(id) }
    func session(_ id: UUID) -> RemoteSession { app.viewing(id).session }

    /// All that agents may know of.
    func reachable() -> [Connection] {
        app.vault.settings.areAgentsOn ? app.vault.connections.filter { $0.access != .never } : []
    }

    func state(of connection: Connection, for client: UUID) -> String {
        if connection.isStopped { return "stopped by the person" }
        if let other = rules.client(on: connection.id) { return other == client ? "connected to you" : "another agent is using it" }
        if connection.acceptedKey == nil { return connection.access == .always ? "key not accepted" : "the person has to accept its key" }
        return "ready"
    }

    func connect(_ name: String, for client: AgentClient) async throws {
        let known = app.vault.connections.first { $0.profile.name == name }
        do { try await rules.connect(name, for: .init(id: client.id, name: client.name)) } catch {
            // Told to the person, although the agent hears nothing of such a Mac.
            if app.vault.settings.areAgentsOn, let known {
                if known.access == .never { refused(client, known, "Refused: Never", .never) }
                else if known.isStopped { refused(client, known, "Refused: you stopped agents here", .refused) }
            }
            throw error
        }
    }

    func acceptKey(_ fingerprint: String, of name: String) async throws -> String {
        let profile = try rules.allowed(name).profile
        let key = try await ServerKey.fetch(from: profile)
        return try rules.acceptKey(key, of: name, expecting: fingerprint)
            ? "Saved. Connections to \"\(name)\" are allowed with this key only." : "This key of \"\(name)\" is accepted already."
    }

    /// Told to the person, by a notification where macOS lets it.
    @ObservationIgnored var hasAdded: (_ mac: Connection, _ client: String) -> Void = { _, _ in }

    func add(_ profile: Profile, _ password: Secret, _ session: SessionChoice, for client: AgentClient) throws -> String {
        let name = profile.name
        if rules.canCorrect(profile) {
            try rules.correct(name, user: profile.user, password: password)
            if let mac = app.vault.connections.first(where: { $0.profile.name == name }) { added(mac, client, "Corrected the login") }
            return "The login of \"\(name)\" is corrected. Use connect."
        }
        let mac = try rules.add(profile, password: password, session: session, by: client.name)
        added(mac, client, "Added this Mac")
        hasAdded(mac, client.name)
        return "\"\(name)\" is added. Now use accept_key: its key is not accepted yet. The person can look at what was added in MacRein."
    }

    /// A visit of its own, so that the one on another Mac goes on.
    private func added(_ mac: Connection, _ client: AgentClient, _ text: String) {
        log.add(.init(
            visit: UUID(), client: client.name, connection: mac.id, mac: mac.profile.name, kind: .connection, text: text,
            detail: "\(mac.profile.login). The password is not kept here", result: "AI access: \(mac.access.title)", outcome: .added))
    }

    // MARK: - Credentials

    /// Another application can have changed what is shared.
    func credentials(for client: AgentClient) throws -> [Credential] {
        try? app.vault.reloadShared()
        return try rules.credentials(for: client.id)
    }

    /// Those that agents can have typed on this Mac, for the person.
    func credentials(on connection: UUID) -> [Credential] {
        app.vault.credentials.filter {
            let rules = app.vault.rules(for: $0.id)
            return rules.isOn && rules.connections.contains(connection)
        }
    }

    func asks(_ credential: UUID) -> Bool { app.vault.rules(for: credential).asksEachTime }

    func type(_ name: String, _ part: CredentialPart, for client: AgentClient, on mac: Connection) async throws -> CallTool.Result {
        let command = Command.typeCredential(name: name, part), session = session(mac.id), start = Date(), visit = client.visit
        var credential: Credential?, isTaken = false
        func tell(_ result: String) {
            // What the agent calls it can be anything, also a password by mistake.
            guard let credential else { return add(client, mac, .credential, "Asked for a credential that is not for this Mac", result: result, in: visit) }
            let what = part == .password ? credential.name : "the user name of \(credential.name)"
            guard isTaken else { return add(client, mac, .credential, "Did not type \(what)", result: result, in: visit) }
            add(client, mac, .credential, "Typed \(what)", "MacRein typed the \(part == .password ? "value" : "name")", result: result, at: start, in: visit)
            client.did("Typed \(what)")
        }
        do {
            // Known also when it is refused.
            credential = try credentials(for: client).first { $0.name == name }
            try session.check(command, for: client.id)
            let found = try await rules.credential(name, part, for: .init(id: client.id, name: client.name))
            credential = found
            _ = try? app.vault.reloadShared()
            _ = try await session.perform(command, for: client.id) {
                let value = try rules.take(found.id, part, for: client.id)
                isTaken = true
                return value
            }
        } catch {
            tell(isTaken ? "Not finished" : "Not done")
            throw error
        }
        tell("Sent")
        return .text("Typed. Return was not pressed.")
    }

    // MARK: - Sessions

    private func begin(_ connection: Connection, _ id: UUID, viewOnly: Bool) async throws {
        guard let client = clients[id] else { throw ToolError("The client is gone.") }
        client.gone = nil
        let viewing = app.viewing(connection.id)
        do { try await viewing.letIn(id, viewOnly: viewOnly, client.choice) } catch {
            if rules.client(on: connection.id) == id { add(client, connection, .connection, "Could not connect", outcome: .failed) }
            throw error
        }
        // Stopped meanwhile: the rules send it away at once.
        guard rules.client(on: connection.id) == id else { return }
        let key = connection.isKeyCompared ? "Key compared by you" : "Key not compared by you"
        add(client, connection, .connection, "Connected", key + (connection.keyAcceptedAt.map { " on \($0.formatted(.dateTime.day().month()))" } ?? ""),
            result: connection.access == .always ? "Allowed: Always" : viewOnly ? "Allowed by you, view only" : "Allowed by you")
    }

    private func finish(_ id: UUID, _ clientID: UUID, _ end: AgentRules.End) async {
        let viewing = app.viewing(id)
        // Without a visit its end is told already.
        if let client = clients[clientID], client.visit != nil, let mac = connection(id) ?? client.last {
            if end == .stopped { client.gone = ToolError("The person ended this connection. Ask them before you connect again.") }
            let actions = log.visits.last { $0.id == client.visit }?.actions ?? 0
            add(client, mac, end == .stopped ? .person : .connection, end == .stopped ? "Stopped by you" : "Disconnected",
                actions == 1 ? "1 action" : "\(actions) actions", outcome: end == .stopped ? .stopped : .finished)
        }
        await viewing.sendAway(clientID, isStopped: end == .stopped)
    }

    /// The Mac or the network ended it.
    func wasLost(_ id: UUID, _ reason: String) {
        guard let clientID = rules.client(on: id) else { return }
        if let client = clients[clientID], let mac = connection(id) {
            client.gone = ToolError("The connection to \"\(mac.profile.name)\" was lost: \(reason) Use connect again.")
            add(client, mac, .connection, "The connection was lost", outcome: .lost)
        }
        rules.ended(id)
    }

    private func tell(_ request: AgentRules.Request, _ event: AgentRules.Event) {
        guard let client = clients[request.client.id], let mac = connection(request.connection) ?? client.last else { return }
        if let id = request.credential {
            // The session goes on, whatever the answer is.
            let name = app.vault.credentials.first { $0.id == id }?.name ?? "a credential"
            switch event {
            case .asked: return add(client, mac, .credential, "Asked to type \(name)")
            case .allowed, .allowedViewOnly: return add(client, mac, .person, "You allowed it to type \(name) once")
            case .denied: return add(client, mac, .person, "You did not allow it to type \(name)")
            case .notAnswered: return add(client, mac, .credential, "No answer about \(name), denied")
            case .withdrawn: return client.visit == nil ? () : add(client, mac, .credential, "The question about \(name) was withdrawn")
            }
        }
        switch event {
        case .asked: add(client, mac, .connection, "Asked to connect")
        case .allowed: add(client, mac, .person, "You allowed this session")
        case .allowedViewOnly: add(client, mac, .person, "You allowed this session, view only")
        case .denied: add(client, mac, .person, "Denied by you", outcome: .denied)
        case .notAnswered: add(client, mac, .connection, "No answer, denied", outcome: .notAnswered)
        case .withdrawn: add(client, mac, .connection, "The request was withdrawn", outcome: .withdrawn)
        }
    }

    // MARK: - Activity

    func did(_ command: Command, _ client: AgentClient, on mac: Connection, in visit: UUID?, since time: Date, _ result: Result<CallTool.Result, any Error>) {
        guard let (kind, text, detail) = command.activity else { return }
        var outcome = "Not done"
        if case .success(let result) = result {
            outcome = command.changesRemote && kind != .files ? "Sent" : "Done"
            if kind == .files, let bytes = Self.bytes(in: result) { outcome += ", \(bytes.formatted(.byteCount(style: .file)))" }
            if let place = command.place { app.viewing(mac.id).agentPlace = place }
        }
        add(client, mac, kind, text, detail, result: outcome, at: time, in: visit)
    }

    private static func bytes(in result: CallTool.Result) -> Int64? {
        struct Files: Decodable { let bytes: Int64 }
        for case .text(let text, _, _) in result.content {
            if let files = try? JSONDecoder().decode(Files.self, from: Data(text.utf8)) { return files.bytes }
        }
        return nil
    }

    private func add(
        _ client: AgentClient, _ mac: Connection, _ kind: Activity.Entry.Kind, _ text: String, _ detail: String? = nil,
        result: String? = nil, outcome: Activity.Entry.Outcome? = nil, at time: Date = Date(), in began: UUID? = nil
    ) {
        if client.last?.id != mac.id { client.visit = nil }
        // Begun in a visit that has ended since: it belongs there and starts no other.
        let isLate = began != nil && began != client.visit
        let visit = (isLate ? began : client.visit) ?? UUID()
        if !isLate { (client.visit, client.last) = (outcome == nil ? visit : nil, mac) }
        log.add(.init(
            time: time, visit: visit, client: client.name, connection: mac.id, mac: mac.profile.name, kind: kind, text: text,
            detail: detail, result: result, outcome: outcome))
    }

    /// An agent that tries again and again fills no list.
    private func refused(_ client: AgentClient, _ mac: Connection, _ text: String, _ outcome: Activity.Entry.Outcome) {
        if let last = log.visits.last(where: { $0.connection == mac.id && $0.client == client.name }), last.outcome == outcome,
           last.start > Date() - 60 { return }
        client.visit = nil
        add(client, mac, .connection, text, outcome: outcome)
    }

    private func note(_ id: UUID, _ text: String) {
        guard let client = client(on: id), let mac = connection(id) else { return }
        add(client, mac, .person, text)
    }

    // MARK: - For the person

    /// Who asks, and for what.
    func wish(_ request: AgentRules.Request) -> String {
        guard let id = request.credential else { return request.client.name }
        return "\(request.client.name): \(app.vault.credentials.first { $0.id == id }?.name ?? "a credential")"
    }

    /// The agent that is in, not one that is still on its way.
    func client(on connection: UUID) -> AgentClient? { app.viewings[connection]?.session.agent.flatMap { clients[$0] } }

    var working: [Connection] { app.vault.connections.filter { client(on: $0.id) != nil } }

    var summary: String {
        let working = working.count, waiting = rules.requests.count
        guard app.vault.settings.areAgentsOn else { return "No agent can connect" }
        if working + waiting == 0 { return "None is connected" }
        return [working > 0 ? "\(working) working" : nil, waiting > 0 ? "\(waiting) waiting" : nil].compactMap(\.self).joined(separator: ", ")
    }

    func pause(_ id: UUID) async {
        note(id, "You paused it")
        await session(id).pause()
    }

    func takeControl(_ id: UUID) async {
        note(id, "You took control")
        await app.viewing(id).takeControl()
    }

    func giveBack(_ id: UUID) async {
        note(id, "You gave control back")
        await app.viewing(id).giveBackControl()
    }

    func pauseAll() async {
        for mac in working where session(mac.id).control == .agent { await pause(mac.id) }
    }

    func stop(_ id: UUID) async { await attempt { try await self.rules.stop(id) } }
    func allowAgain(_ id: UUID) async { await attempt { try await self.rules.allowAgain(id) } }
    func stopAll() async { await attempt { try await self.rules.stopAll() } }

    func change(_ change: @escaping (inout AgentSettings) -> Void) async {
        var settings = app.vault.settings
        change(&settings)
        await attempt { try await self.rules.change(settings) }
    }

    func setAccess(_ access: AgentAccess, of id: UUID) async {
        guard var connection = connection(id), connection.access != access else { return }
        (connection.access, connection.isReviewed) = (access, true)
        await attempt { try await self.rules.change(connection) }
    }

    /// What the person decides about a Mac that an agent added.
    func keep(_ id: UUID, access: AgentAccess? = nil) async {
        guard var mac = connection(id) else { return }
        // The yes to the same key as a stricter Mac, which the review names.
        if access == nil, rules.needsPerson(mac) { mac.isConfirmed = true }
        if let access { mac.access = access }
        (mac.isReviewed, mac.keptAt) = (true, Date())
        await attempt { try await self.rules.change(mac) }
    }

    /// The person has seen it, so an agent can't change the login any more.
    func review(_ id: UUID) {
        guard var mac = connection(id), mac.isAddedByAgent, !mac.isReviewed else { return }
        mac.isReviewed = true
        do { try app.vault.save(mac) } catch { app.problem = error.localizedDescription }
    }

    func change(_ rules: CredentialRules, for credential: UUID) async {
        await attempt { try await self.rules.change(rules, for: credential) }
    }

    func answer(_ request: AgentRules.Request, _ answer: AgentRules.Answer) { rules.answer(request.id, answer) }

    /// For all agents and from now on, so this request is answered too.
    func alwaysAllow(_ request: AgentRules.Request) async {
        await setAccess(.always, of: request.connection)
        if connection(request.connection)?.access == .always { answer(request, .allow) }
    }

    /// Before the app quits.
    func endAll() async {
        stopListening()
        for client in clients.keys { await rules.leave(client) }
    }

    private func attempt(_ work: () async throws -> Void) async {
        do { try await work() } catch { app.problem = error.localizedDescription }
    }
}

/// One client: what its tools do. It has one connection at a time.
@MainActor @Observable
final class AgentClient: RemoteScreen {
    let id = UUID()
    /// It comes from the client itself, so it proves nothing.
    private(set) var name = "An agent"
    private(set) var lastAction: (text: String, at: Date)?
    @ObservationIgnored var files: any AgentFiles = OwnFiles()
    @ObservationIgnored var choice: SessionChoice?
    @ObservationIgnored var visit: UUID?
    @ObservationIgnored var last: Connection?
    /// Why its last connection is gone, until the next one.
    @ObservationIgnored var gone: ToolError?
    @ObservationIgnored private unowned let agents: Agents

    init(_ agents: Agents) { self.agents = agents }

    private static let known = ["claude-code": "Claude Code", "codex-mcp-client": "Codex", "claude-ai": "Claude", "cursor-vscode": "Cursor"]

    func setName(_ given: String?) {
        guard let given else { return }
        // It stands in questions to the person, so it must not look like a part of them.
        let plain = given.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format }
        let text = String(String.UnicodeScalarView(plain)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let name = Self.known[text] ?? (text.count > 40 ? text.prefix(39) + "…" : text)
        if !name.isEmpty, name != self.name { self.name = name }
    }

    private var connection: Connection? { agents.rules.connection(of: id).flatMap(agents.connection) }
    var profile: Profile? { connection?.profile }

    func perform(_ command: Command) async throws -> CallTool.Result {
        switch command {
        case .listConnections:
            return .text(try Self.json(["connections": .array(agents.reachable().map { mac in
                ["name": .string(mac.profile.name), "access": .string(mac.access.rawValue), "read_only": .bool(mac.profile.readOnly),
                 "state": .string(agents.state(of: mac, for: id))]
            })]))
        case .connect(let name, let choice):
            self.choice = choice
            try await agents.connect(name, for: self)
            guard let connection else { throw gone ?? Self.none }
            return try await agents.session(connection.id).perform(.status, for: id)
        case .acceptKey(let name, let fingerprint): return .text(try await agents.acceptKey(fingerprint, of: name))
        case .addConnection(let profile, let password, let session): return .text(try agents.add(profile, password, session, for: self))
        case .disconnect:
            let name = profile?.name
            await agents.rules.leave(id)
            gone = nil
            return .text(name.map { "Disconnected from \"\($0)\"." } ?? "There was no connection.")
        default: break
        }
        guard let connection, agents.session(connection.id).agent == id else {
            guard command == .status else { throw gone ?? Self.none }
            return .text(try Self.json(["state": "disconnected"].merging(gone.map { ["error": .string($0.message)] } ?? [:]) { $1 }))
        }
        switch command {
        case .listCredentials:
            try agents.session(connection.id).check(command, for: id)
            return .text(try Self.json(["credentials": .array(agents.credentials(for: self).map { credential in
                ["name": .string(credential.name), "note": .string(credential.note), "user_name": .string(credential.userName),
                 "asks": .bool(agents.asks(credential.id))]
            })]))
        case .typeCredential(let name, let part):
            do { return try await agents.type(name, part, for: self, on: connection) } catch {
                if let gone, self.connection == nil { throw gone }
                throw error
            }
        default: break
        }
        let start = Date(), visit = visit, result: Result<CallTool.Result, any Error>
        do { result = .success(try await agents.session(connection.id).perform(command, for: id, files: files)) } catch { result = .failure(error) }
        if let text = command.activity?.text { lastAction = (text, Date()) }
        agents.did(command, self, on: connection, in: visit, since: start, result)
        // The session knows only that there is none.
        if case .failure = result, let gone, self.connection == nil { throw gone }
        return try result.get()
    }

    func did(_ text: String) { lastAction = (text, Date()) }

    private static let none = ToolError("There is no connection. Use connect first.")

    private static func json(_ value: [String: Value]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
