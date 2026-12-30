import ScreenSharingCore
import SwiftUI

/// Above the picture. It says in words who has control.
struct ControlBar: View {
    enum State: Equatable { case works(String), idle(String), paused(String), person(String), stopped }
    let app: AppModel
    let viewing: Viewing

    var body: some View {
        // An agent becomes idle without any event.
        TimelineView(.periodic(from: .now, by: 1)) { time in
            if let state { bar(state, time.date) }
        }
    }

    private var state: State? {
        if let client = app.agents.client(on: viewing.id) {
            return switch viewing.session.control {
            case .agent: viewing.session.isAgentIdle ? .idle(client.name) : .works(client.name)
            case .paused: .paused(client.name)
            case .person: .person(client.name)
            case .stopped: .stopped
            }
        }
        return viewing.connection?.isStopped == true ? .stopped : nil
    }

    private func bar(_ state: State, _ now: Date) -> some View {
        HStack(spacing: 10) {
            Image(systemName: state.symbol).foregroundStyle(state.color).frame(width: 18).accessibilityHidden(true)
            Text(text(state, now)).fontWeight(.semibold).lineLimit(1)
            Spacer(minLength: 12)
            buttons(state)
        }
        .buttonStyle(.bordered).buttonBorderShape(.capsule)
        .padding(.horizontal, 12).frame(minHeight: 40)
        .background(state.color.opacity(state == .stopped ? 0 : 0.12)).background(.background)
        .overlay(alignment: .bottom) { Divider() }
        .help(state.help)
    }

    private func text(_ state: State, _ now: Date) -> String {
        switch state {
        case .works(let agent): "\(agent) has control. You are watching."
        case .idle(let agent):
            "\(agent) is connected but idle." + (app.agents.client(on: viewing.id)?.lastAction.map { " Last action \(Self.ago($0.at, now))." } ?? "")
        case .paused(let agent): "You paused \(agent). Nobody has control."
        case .person(let agent): "You have control. \(agent) is paused."
        case .stopped: "You stopped agents on \(viewing.name)."
        }
    }

    static func ago(_ date: Date, _ now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        return seconds < 60 ? "\(seconds) s ago" : seconds < 3600 ? "\(seconds / 60) min ago" : "\(seconds / 3600) h ago"
    }

    @ViewBuilder private func buttons(_ state: State) -> some View {
        let id = viewing.id, agents = app.agents
        switch state {
        case .works, .idle:
            Button("Pause", systemImage: "pause") { Task { await agents.pause(id) } }
            takeControl
        case .paused:
            Button("Resume Agent", systemImage: "play") { Task { await agents.giveBack(id) } }
            takeControl
        case .person:
            Button("Give Back Control", systemImage: "cursorarrow") { Task { await agents.giveBack(id) } }
                .buttonStyle(.borderedProminent).tint(Look.agentFill)
        case .stopped:
            Button("Allow Again") { Task { await agents.allowAgain(id) } }
            if viewing.session.control != .person, viewing.connection?.profile.readOnly != true {
                Button("Control It Myself") { Task { await viewing.takeControl() } }
            }
        }
        if state != .stopped { StopButton("Stop Agents Here") { await agents.stop(id) } }
    }

    @ViewBuilder private var takeControl: some View {
        if viewing.connection?.profile.readOnly != true {
            Button("Take Control", systemImage: "hand.raised") { Task { await app.agents.takeControl(viewing.id) } }
        }
    }
}

extension ControlBar.State {
    var color: Color { switch self { case .works, .idle: Look.agent; case .paused: Look.warning; case .person: .accentColor; case .stopped: Look.problem } }
    var symbol: String {
        switch self { case .works: "cursorarrow"; case .idle: "clock"; case .paused: "pause"; case .person: "hand.raised"; case .stopped: "stop" }
    }
    var help: String {
        switch self {
        case .works: "Your mouse and keyboard do nothing on the remote Mac, so watching never disturbs the agent."
        case .idle: "The picture stays live while you watch."
        case .paused: "The connection stays. Every call of the agent, also a screenshot, is answered with “Paused by the person”."
        case .person: "The agent can’t see the screen, the clipboard or files, so you can type something private. It stays paused if you close the window."
        case .stopped: "No agent can connect, whatever name it uses, until you allow it again."
        }
    }
}

struct StopButton: View {
    let title: String, mac: String?
    let action: () async -> Void
    /// `mac` for a button in a list, where only its place tells which Mac it is for.
    init(_ title: String, on mac: String? = nil, action: @escaping () async -> Void) { (self.title, self.mac, self.action) = (title, mac, action) }
    var body: some View {
        Button { Task { await action() } } label: { Label(title, systemImage: "stop").foregroundStyle(Look.problem) }
            .accessibilityLabel(mac.map { "Stop agents on \($0)" } ?? title)
    }
}

/// Beside the picture: who the agent is and what it does.
struct AgentPanel: View {
    let app: AppModel
    let viewing: Viewing
    let client: AgentClient

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                AgentIcon()
                VStack(alignment: .leading, spacing: 1) {
                    Text(client.name).fontWeight(.semibold).lineLimit(1)
                    Text("Name not verified").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Badge(text: state.0, color: state.1)
            }
            .padding(12)
            Divider()
            HStack {
                Text("Activity").font(.headline)
                Spacer()
                Button("History") { app.showHistory(of: viewing.id) }.buttonStyle(.link)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach((visit?.entries ?? []).suffix(100).reversed()) { entry in
                        EntryRow(entry: entry, isLast: entry.id == visit?.entries.last?.id, showsResult: false)
                    }
                }
            }
            let credentials = viewing.connection?.profile.readOnly == true ? [] : app.agents.credentials(on: viewing.id)
            if !credentials.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Credentials it may use here").foregroundStyle(.secondary)
                    Text(credentials.map(\.name).joined(separator: ", ")).lineLimit(3)
                }
                .font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(.background)
    }

    private var visit: Activity.Visit? { app.agents.log.visits.last { $0.id == client.visit } }

    private var state: (String, Color) {
        switch viewing.session.control {
        case .agent: viewing.session.isAgentIdle ? ("Idle", .secondary) : ("Working", Look.agent)
        case .paused, .person: ("Paused", Look.warning)
        case .stopped: ("Stopped", Look.problem)
        }
    }
}

struct AgentIcon: View {
    var body: some View {
        Image(systemName: "cursorarrow").foregroundStyle(Look.agent).frame(width: 34, height: 34)
            .background(Look.agent.opacity(0.14), in: .rect(cornerRadius: 8)).accessibilityHidden(true)
    }
}

struct EntryRow: View {
    let entry: Activity.Entry
    let isLast: Bool
    let showsResult: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: entry.kind.symbol).font(.caption).foregroundStyle(entry.kind == .pointer ? Look.agent : .secondary).frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.text).fontWeight(isLast ? .medium : .regular)
                if let detail = entry.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            if showsResult { Text(entry.result ?? "").font(.callout).foregroundStyle(.secondary).frame(width: 150, alignment: .leading) }
            Text(entry.time.formatted(date: .omitted, time: .standard)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .lineLimit(2).padding(.horizontal, 12).padding(.vertical, 6)
        .background(isLast ? Look.agent.opacity(0.1) : .clear)
        .accessibilityElement(children: .combine)
    }
}

extension Activity.Entry.Kind {
    var symbol: String {
        switch self {
        case .connection: "powerplug"; case .look: "camera"; case .pointer: "cursorarrow"; case .keys: "keyboard"
        case .clipboard: "clipboard"; case .files: "folder"; case .credential: "key.horizontal"; case .person: "person"
        }
    }
    var title: String {
        switch self {
        case .connection: "Connections"; case .look: "Screenshots"; case .pointer: "Mouse"; case .keys: "Keyboard"
        case .clipboard: "Clipboard"; case .files: "Files"; case .credential: "Credentials"; case .person: "What you did"
        }
    }
}

// MARK: - Question to the person

/// How long the first request still waits.
struct Countdown: View {
    let rules: AgentRules
    static func text(_ rules: AgentRules) -> String {
        guard let end = rules.answerUntil else { return "" }
        return StateView.clock(max(0, Int((end - ContinuousClock.now) / .seconds(1)) + 1))
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in Text(Self.text(rules)).monospacedDigit() }
    }
}

struct RequestView: View {
    enum Doubt { case always, never }
    let app: AppModel
    let request: AgentRules.Request
    /// Not at once, so that a click or key for another window does not answer.
    let isReady: Bool
    let hasKeyboard: Bool
    @State var doubt: Doubt?

    private var mac: Connection? { app.connection(request.connection) }
    private var name: String { mac?.profile.name ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) { if let doubt { sure(doubt) } else if let credential { use(credential) } else { question } }.padding(16)
            Divider()
            footer.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 380).background(.windowBackground, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
    }

    private var credential: Credential? { app.vault.credentials.first { $0.id == request.credential } }

    @ViewBuilder private func use(_ credential: Credential) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AgentIcon()
            VStack(alignment: .leading, spacing: 3) {
                Text("“\(request.client.name)” wants to type a password on \(name)").font(.headline)
                Text("MacRein types it into what has the focus there, and can’t see which field that is. Look at the screen first if you are not sure.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text("Credential").foregroundStyle(.secondary)
                Text([credential.name, credential.note].filter { !$0.isEmpty }.joined(separator: ". ")).fixedSize(horizontal: false, vertical: true)
            }
            if !credential.userName.isEmpty {
                Divider()
                GridRow {
                    Text("User name").foregroundStyle(.secondary)
                    Text(credential.userName)
                }
            }
        }
        .font(.callout).lineLimit(2).padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
        answers("Allow Once")
    }

    private func answers(_ yes: String) -> some View {
        HStack {
            Button { app.agents.answer(request, .deny) } label: { wide("Deny", "esc") }
            Button { app.agents.answer(request, .allow) } label: { wide(yes, "⌘↩").foregroundStyle(Look.agent) }.disabled(!isReady)
        }
        .controlSize(.large)
    }

    @ViewBuilder private var question: some View {
        HStack(alignment: .top, spacing: 12) {
            AgentIcon()
            VStack(alignment: .leading, spacing: 3) {
                Text("“\(request.client.name)” wants to control \(name)").font(.headline)
                Text("Allow it only if you started this task. The app gave this name itself, MacRein can’t verify it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        if let mac {
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Mac").foregroundStyle(.secondary)
                    Text("\(mac.profile.login), \(mac.session == .own ? "separate session" : "screen on the Mac")")
                }
                Divider()
                GridRow {
                    Text("It can").foregroundStyle(.secondary)
                    Text(mac.profile.readOnly ? "See the screen, read the clipboard, copy files from it" : "See the screen, click and type, use the clipboard, copy files both ways")
                        .fixedSize(horizontal: false, vertical: true)
                }
                let credentials = mac.profile.readOnly ? [] : app.agents.credentials(on: mac.id)
                if !credentials.isEmpty {
                    Divider()
                    GridRow {
                        Text("Can type").foregroundStyle(.secondary)
                        Text(credentials.map(\.name).joined(separator: ", ")).lineLimit(2)
                    }
                }
            }
            .font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
        }
        answers("Allow This Session")
    }

    private func wide(_ title: String, _ key: String) -> some View {
        HStack(spacing: 6) {
            Text(title).fontWeight(.medium)
            Text(key).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func sure(_ doubt: Doubt) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(doubt == .always ? "Always allow agents on \(name)?" : "Never allow agents on \(name)?").font(.headline)
            Text(doubt == .always
                ? "Every program that you run on this Mac can then use \(name) without asking you, under any name."
                : "Agents can’t connect and don’t see this Mac. You can change it in the list.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button { self.doubt = nil } label: { Text("Back").frame(maxWidth: .infinity) }
            Button {
                Task {
                    if doubt == .always { await app.agents.alwaysAllow(request) } else { await app.agents.setAccess(.never, of: request.connection) }
                }
            } label: { Text(doubt == .always ? "Always Allow" : "Never Allow").fontWeight(.medium).frame(maxWidth: .infinity) }
        }
        .controlSize(.large)
    }

    private var footer: some View {
        HStack(alignment: .center) {
            Image(systemName: "clock").foregroundStyle(Look.warning).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("Denied automatically in")
                    Countdown(rules: app.agents.rules).fontWeight(.semibold)
                    if app.agents.rules.requests.count > 1 { Text("· \(app.agents.rules.requests.count - 1) more") }
                }
                Text(hasKeyboard ? "This panel has the keyboard." : "Press ⌃⌥⌘R to answer from the keyboard.").font(.caption).foregroundStyle(.secondary)
            }
            .font(.callout).lineLimit(1)
            Spacer()
            if request.credential != nil { Button("Watch") { app.connect(request.connection) } } else { more }
        }
    }

    private var more: some View {
        Menu("More") {
            Button("Allow, View Only", systemImage: "eye") { app.agents.answer(request, .allowViewOnly) }
            Button("Always Allow on This Mac…", systemImage: "checkmark.circle") { doubt = .always }
            Button("Never Allow on This Mac…", systemImage: "nosign") { doubt = .never }
            Button("Open \(name) Myself", systemImage: "display") { app.connect(request.connection) }
        }
        .fixedSize().disabled(!isReady)
    }
}
