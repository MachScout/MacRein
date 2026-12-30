import ScreenSharingCore
import SwiftUI

/// The main window: the list of Macs, with what is open at the side.
struct MainView: View {
    @Bindable var app: AppModel
    @State private var search = ""
    @State private var removing: Connection?

    var body: some View {
        NavigationSplitView {
            Sidebar(app: app).navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
        } detail: {
            Group {
                switch app.section {
                case .activity: ActivityView(app: app)
                case .credentials: CredentialsView(app: app)
                case .agents: AgentAccessView(app: app)
                case .connections: connections
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let note = app.storeNote { StoreNote(text: note) }
            }
        }
        .sheet(item: $app.sheet) { SheetView(app: app, sheet: $0) }
        .confirmationDialog(
            "Remove \(removing?.profile.name ?? "")?", isPresented: .init { removing != nil } set: { if !$0 { removing = nil } },
            presenting: removing
        ) { connection in
            Button("Remove", role: .destructive) { app.remove(connection.id) }
        } message: { _ in
            Text("Its password and accepted key are deleted. An open window of it is closed.")
        }
        .alert("MacRein", isPresented: .init { app.problem != nil } set: { if !$0 { app.problem = nil } }) {
            Button("OK") {}
        } message: { Text(app.problem ?? "") }
        .alert("The Macs were imported", isPresented: .init { app.imported != nil } set: { _ in }, presenting: app.imported) { report in
            if report.imported.count > report.withoutPassword.count {
                Button("Delete the Old Data", role: .destructive) { app.finishImport(deletingOld: true) }
                Button("Keep It", role: .cancel) { app.finishImport(deletingOld: false) }
            } else {
                Button("OK") { app.finishImport(deletingOld: false) }
            }
        } message: { Text(Self.text(of: $0)) }
        .onAppear { app.showsThumbnails = true }
        .onDisappear { app.showsThumbnails = false }
    }

    private var connections: some View {
        Group {
            if app.vault.connections.isEmpty { FirstStart(app: app) } else {
                ConnectionList(app: app, search: search, removing: $removing)
                    .searchable(text: $search, placement: .toolbar, prompt: "Search")
            }
        }
        .navigationTitle("Connections")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { app.sheet = .edit(nil) } label: { Label("Add Mac", systemImage: "plus").labelStyle(.titleAndIcon) }
            }
        }
    }

    static func text(of report: Import.Report) -> String {
        func names(_ profiles: [Profile]) -> String { profiles.map(\.name).formatted(.list(type: .and)) }
        var text = ["Agents can’t use them until you allow it for each Mac."]
        if !report.known.isEmpty { text.append("Already here: \(names(report.known)).") }
        if !report.withoutPassword.isEmpty {
            text.append("No password was read for \(names(report.withoutPassword)). MacRein asks for it when you connect.")
        }
        if report.imported.count > report.withoutPassword.count {
            text.append("The command line tool macrein still has its own copy of the logins. If you delete it, macrein can no longer connect to these Macs.")
        }
        return text.joined(separator: "\n\n")
    }
}

struct StoreNote: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(Look.warning).padding(8)
            .frame(maxWidth: .infinity).background(.bar)
    }
}

struct Sidebar: View {
    @Bindable var app: AppModel

    var body: some View {
        List(selection: .init { AppModel.Section?.some(app.section) } set: { app.section = $0 ?? app.section }) {
            // The tag comes last: macOS 15 does not see it under a badge, and the row can't be chosen.
            Label("Connections", systemImage: "display").badge(app.vault.connections.count(where: \.needsReview))
                .tag(AppModel.Section.connections)
            Label("Activity", systemImage: "clock").tag(AppModel.Section.activity)
            Label("Credentials", systemImage: "key.horizontal").tag(AppModel.Section.credentials)
            Label("Agent Access", systemImage: "powerplug").tag(AppModel.Section.agents)
            let open = app.vault.connections.filter { app.isInUse($0.id) }
            if !open.isEmpty { Section("Live") { ForEach(open) { live($0) } } }
            let requests = app.agents.rules.requests
            if !requests.isEmpty {
                Section("Requests") {
                    ForEach(requests) { request in
                        Button { app.answer(request) } label: {
                            HStack {
                                row(app.connection(request.connection)?.profile.name ?? "", app.agents.wish(request), "questionmark.circle", Look.warning)
                                Spacer()
                                if request.id == requests.first?.id { Countdown(rules: app.agents.rules).font(.callout.weight(.medium)).foregroundStyle(Look.warning) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).help("Show the question")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                AgentsSwitch(app: app, title: app.vault.settings.areAgentsOn ? "Agents are on" : "Agents are off").fontWeight(.medium)
                Text(app.agents.summary).font(.callout).foregroundStyle(.secondary)
                if !app.agents.working.isEmpty || !app.agents.rules.requests.isEmpty {
                    HStack {
                        Button("Pause All") { Task { await app.agents.pauseAll() } }.disabled(app.agents.working.isEmpty)
                        StopButton("Stop All") { await app.agents.stopAll() }
                    }
                    .controlSize(.small)
                }
                SettingsLink { Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading) }
                    .buttonStyle(.plain).padding(.top, 4)
            }
            .padding(12)
        }
    }

    private func live(_ mac: Connection) -> some View {
        let agent = app.agents.client(on: mac.id)
        return HStack {
            Button { app.connect(mac.id) } label: {
                row(mac.profile.name, agent?.name ?? "You", agent == nil ? "person" : "cursorarrow", agent == nil ? .accentColor : Look.agent)
            }
            .buttonStyle(.plain).help("Show the window of \(mac.profile.name)")
            Spacer(minLength: 4)
            if agent != nil { StopButton("Stop", on: mac.profile.name) { await app.agents.stop(mac.id) }.controlSize(.small) }
        }
    }

    private func row(_ name: String, _ who: String, _ symbol: String, _ color: Color) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).fontWeight(.medium)
                Text(who).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
        } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }
}

struct FirstStart: View {
    let app: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "display").font(.system(size: 44, weight: .light)).foregroundStyle(.tint).padding(.bottom, 8)
                .accessibilityHidden(true)
            Text("Connect to your first Mac").font(.title2.bold())
            Text("On the other Mac, open System Settings, General, Sharing. Turn on Screen Sharing and allow the user that you will connect as.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            HStack {
                Button { app.sheet = .edit(nil) } label: { Label("Add Mac", systemImage: "plus") }.buttonStyle(.borderedProminent)
                if let count = app.oldProfiles?.profiles.count, count > 0 {
                    Button(count == 1 ? "Import 1 Profile from macrein" : "Import \(count) Profiles from macrein") { app.importOldProfiles() }
                }
            }
            .controlSize(.large).padding(.top, 6)
            if app.oldProfiles?.profiles.isEmpty == false {
                Text("macOS can ask for each password that macrein has saved.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ConnectionList: View {
    let app: AppModel
    let search: String
    @Binding var removing: Connection?
    @State private var selection: UUID?

    private var found: [Connection] {
        app.vault.connections.filter {
            search.isEmpty || [$0.profile.name, $0.profile.host, $0.profile.user].contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        let inUse = found.filter { app.isInUse($0.id) }, others = found.filter { !app.isInUse($0.id) }
        Table(of: Connection.self, selection: $selection) {
            TableColumn("Name") { NameCell(connection: $0, viewing: app.viewings[$0.id]) }.width(min: 170, ideal: 190)
            TableColumn("Status") { StatusCell(status: .init($0, app), isStopped: $0.isStopped) }.width(min: 130, ideal: 165)
            TableColumn("AI access") { connection in
                AccessPicker(access: connection.access, mac: connection.profile.name) { app.setAccess($0, of: connection.id) }
            }.width(min: 145, ideal: 150, max: 180)
            TableColumn("Last used") { Text($0.lastUsed.map(Self.day) ?? "Never").foregroundStyle(.secondary) }.width(min: 70, ideal: 80)
            TableColumn("") { connection in
                Button(StatusCell.Status(connection, app).button) { app.open(connection.id) }.buttonStyle(.bordered)
                    .accessibilityLabel("\(StatusCell.Status(connection, app).button) \(connection.profile.name)")
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }.width(90)
        } rows: {
            if !inUse.isEmpty { Section("In use") { ForEach(inUse) { TableRow($0) } } }
            if inUse.isEmpty { ForEach(others) { TableRow($0) } } else if !others.isEmpty {
                Section("Other Macs") { ForEach(others) { TableRow($0) } }
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let connection = app.connection(id) {
                Button(StatusCell.Status(connection, app).button) { app.open(id) }
                if connection.isAddedByAgent {
                    if connection.needsReview, !app.isInUse(id) { Button("Connect") { app.connect(id) } } else { Button("Review…") { app.review(id) } }
                }
                Button("Edit…") { app.sheet = .edit(id) }
                Button("Compare Key…") { app.sheet = .compareKey(id) }
                if connection.isStopped { Button("Allow Agents Again") { Task { await app.agents.allowAgain(id) } } }
                if app.agents.client(on: id) != nil { Button("Stop Agents Here") { Task { await app.agents.stop(id) } } }
                Divider()
                Button("Remove…", role: .destructive) { removing = connection }
            }
        } primaryAction: { ids in
            if let id = ids.first { app.open(id) }
        }
        .onReturn { if let selection { app.open(selection) } }
        .onDeleteCommand { removing = app.connection(selection) }
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
    }

    static func day(_ date: Date) -> String {
        let day = Calendar.current.isDateInToday(date) ? "today" : date.formatted(.relative(presentation: .named, unitsStyle: .wide))
        return day.prefix(1).uppercased() + day.dropFirst()
    }
}

struct NameCell: View {
    let connection: Connection
    let viewing: Viewing?

    var body: some View {
        HStack(spacing: 10) {
            if viewing?.isOpen == true || viewing?.thumbnail != nil {
                Group {
                    if let picture = viewing?.thumbnail { Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fit) } else {
                        RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                    }
                }
                .frame(width: 64, height: 40).clipShape(.rect(cornerRadius: 4))
            } else {
                Image(systemName: "display").foregroundStyle(.secondary).frame(width: 24, height: 24)
                    .background(.quaternary, in: .rect(cornerRadius: 5)).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(connection.profile.name).fontWeight(.medium).layoutPriority(1)
                    if connection.profile.readOnly { Badge(text: "Read-only", color: .secondary) }
                    if connection.isAddedByAgent { Badge(text: "By an agent", color: connection.needsReview ? Look.agent : .secondary) }
                }
                Text(connection.profile.login).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .padding(.vertical, 3)
    }
}

extension Profile {
    /// As it is shown, with the port only where it is not the usual one.
    var login: String { "\(user) @ \(host)\(port == 5900 ? "" : ":\(port)")" }
}

struct StatusCell: View {
    enum Status: Equatable {
        case inUse(String, since: Date?), agent(String), asks(String), stopped, changedKey, sameKey(String), review, notCompared, notConnected

        @MainActor init(_ connection: Connection, _ app: AppModel) {
            if let client = app.agents.client(on: connection.id) { self = .agent(StatusCell.text(client.name, app.agents.session(connection.id))) }
            else if let request = app.agents.rules.requests.first(where: { $0.connection == connection.id }) { self = .asks(request.client.name) }
            else if let viewing = app.viewings[connection.id], viewing.isOpen {
                self = switch viewing.phase {
                case .connected(let since) where viewing.session.link == .reconnecting: .inUse("Connecting again…", since: since)
                case .connected(let since): .inUse(viewing.session.control == .person ? "You have control" : "You are watching", since: since)
                case .connecting: .inUse("Connecting…", since: nil)
                default: .inUse("Not connected", since: nil)
                }
            } else if app.changedKeys[connection.id] != nil { self = .changedKey } else if connection.isStopped { self = .stopped }
            else if let other = app.agents.rules.stricter(than: connection) { self = .sameKey(other.profile.name) }
            else if connection.needsReview { self = .review } else {
                self = connection.acceptedKey != nil && !connection.isKeyCompared ? .notCompared : .notConnected
            }
        }

        var button: String {
            switch self {
            case .inUse: "Show"
            case .agent: "Watch"
            case .changedKey, .sameKey, .review: "Review"
            case .asks, .stopped, .notCompared, .notConnected: "Connect"
            }
        }
    }

    let status: Status
    /// Said also while the person uses this Mac.
    var isStopped = false

    static func text(_ agent: String, _ session: RemoteSession) -> String {
        switch session.control {
        case .agent: session.isAgentIdle ? "\(agent) is idle" : "\(agent) has control"
        case .paused: "\(agent) is paused"
        case .person: "You have control"
        case .stopped: "Stopped"
        }
    }

    var body: some View {
        switch status {
        case .inUse(let text, let since):
            VStack(alignment: .leading, spacing: 1) {
                Label(text, systemImage: "person").foregroundStyle(.tint).fontWeight(.medium)
                if let since {
                    TimelineView(.everyMinute) { _ in
                        Text("Connected for \(Self.time(since: since))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if isStopped { Text("Agents stopped by you").font(.caption).foregroundStyle(Look.problem) }
            }
        case .agent(let text): Label(text, systemImage: "cursorarrow").foregroundStyle(Look.agent).fontWeight(.medium)
        case .asks(let agent): Label("\(agent) asks to connect", systemImage: "questionmark.circle").foregroundStyle(Look.warning).fontWeight(.medium)
        case .stopped: Label("Agents stopped by you", systemImage: "stop").foregroundStyle(Look.problem).fontWeight(.medium)
        case .changedKey: Label("Key changed. Refused", systemImage: "exclamationmark.triangle").foregroundStyle(Look.problem).fontWeight(.medium)
        case .sameKey(let name): Label("Has the key of \(name)", systemImage: "exclamationmark.triangle").foregroundStyle(Look.warning).fontWeight(.medium)
        case .review: Label("Look at what was added", systemImage: "eye").foregroundStyle(Look.agent).fontWeight(.medium)
        case .notCompared: Label("Key not compared by you", systemImage: "key").foregroundStyle(Look.warning).fontWeight(.medium)
        case .notConnected: Text("Not connected").foregroundStyle(.secondary)
        }
    }

    static func time(since date: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        return minutes < 1 ? "less than a minute" : minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(color).padding(.horizontal, 6).padding(.vertical, 2).fixedSize()
            .background(color.opacity(0.14), in: .capsule)
    }
}

extension View {
    /// Return does what a double click does.
    func onReturn(_ action: @escaping () -> Void) -> some View {
        onKeyPress(.return) {
            action()
            return .handled
        }
    }
}

struct AccessPicker: View {
    let access: AgentAccess
    let mac: String
    let set: (AgentAccess) -> Void
    var body: some View {
        Picker("AI access of \(mac)", selection: .init { access } set: { set($0) }) {
            ForEach(AgentAccess.all, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
        }
        .labelsHidden()
    }
}

extension AgentAccess {
    static let all: [AgentAccess] = [.always, .ask, .never]
    var title: String { switch self { case .always: "Always"; case .ask: "Ask every time"; case .never: "Never" } }
    var symbol: String { switch self { case .always: "checkmark.circle"; case .ask: "questionmark.circle"; case .never: "nosign" } }
    var meaning: String {
        switch self {
        case .always: "Agents connect without asking you."
        case .ask: "You get a prompt each time an agent wants to connect."
        case .never: "Agents can’t connect and don’t see this Mac."
        }
    }
}

/// Colors that the system has no name for, readable on both backgrounds.
enum Look {
    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
    /// So that the buttons of a tall sheet are not behind the Dock. What does not fit scrolls.
    @MainActor static var sheetHeight: CGFloat { min(760, (NSScreen.main?.visibleFrame.height ?? 760) - 80) }
    static let agent = color(0x7A3CC9, 0xC79BFF)
    /// Behind white text.
    static let agentFill = color(0x7A3CC9, 0x7A3CC9)
    static let good = color(0x1A7A3C, 0x62D188)
    static let warning = color(0x955200, 0xFFB454)
    static let problem = color(0xC22A22, 0xFF8078)
}
