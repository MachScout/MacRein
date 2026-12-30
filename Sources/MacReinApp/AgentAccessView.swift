import AppKit
import ScreenSharingCore
import SwiftUI

/// Whether agents may come at all, how their apps find MacRein, and the rules.
struct AgentAccessView: View {
    let app: AppModel
    /// For pictures; else that of this bundle.
    var relay = Agents.relay.path
    @State private var changing: ClientApp?
    @State private var isRelayGood: Bool?
    @State private var added: Set<ClientApp> = []

    private var settings: AgentSettings { app.vault.settings }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: .init { settings.areAgentsOn } set: { isOn in Task { await app.agents.change { $0.areAgentsOn = isOn } } }) {
                    Text("Let AI agents use MacRein").fontWeight(.medium)
                    Text("Programs on this Mac can reach your connections over MCP. Turning this off stops all agents.")
                }
                .toggleStyle(.switch)
                LabeledContent("What agents can reach now") {
                    HStack(spacing: 12) {
                        ForEach(AgentAccess.all, id: \.self) { access in
                            Label("\(app.vault.connections.count { $0.access == access }) \(access == .ask ? "Ask" : access.title)", systemImage: access.symbol)
                                .foregroundStyle(access == .always ? Look.agent : access == .ask ? .accentColor : .secondary)
                        }
                        Button("Change…") { app.section = .connections }
                    }
                }
            }
            Section {
                ForEach(ClientApp.allCases) { client in
                    LabeledContent {
                        Button(added.contains(client) ? "Show Settings…" : "Add…") { changing = client }
                    } label: {
                        Text(client.title)
                        Text(state(of: client).text).foregroundStyle(state(of: client).color)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent {
                        Button("Copy JSON", systemImage: "doc.on.doc") { copy(ClientApp.json(relay)) }
                    } label: {
                        Text("Another app")
                        Text("Any app that starts local MCP servers")
                    }
                    Text(ClientApp.json(relay)).font(.callout.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                }
            } header: { Text("Add to your AI apps") } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        if let isRelayGood {
                            Label(isRelayGood ? "macrein is in this app, and MacRein waits for agents" : problem, systemImage: isRelayGood ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(isRelayGood ? Look.good : Look.problem)
                        }
                        Button("Check Again") { check() }.buttonStyle(.link)
                    }
                    if let place { Label(place, systemImage: "exclamationmark.triangle").foregroundStyle(Look.warning) }
                    Text("You see each change to another app’s settings first. Only the macrein inside of this app works: a copy elsewhere is refused.")
                        .foregroundStyle(.secondary)
                }
                .font(.callout).frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
            }
            Section("Rules for agents") {
                Toggle(isOn: .init { settings.mayAddMacs } set: { isOn in Task { await app.agents.change { $0.mayAddMacs = isOn } } }) {
                    Text("Agents may add Macs")
                    Text("A Mac that an agent adds gets “Always” and no credentials. It is marked in the list until you have looked at it.")
                }
                Picker(selection: .init { settings.secondsToAnswer } set: { seconds in Task { await app.agents.change { $0.secondsToAnswer = seconds } } }) {
                    ForEach([30, 60, 120, 300], id: \.self) { Text($0 < 60 ? "After \($0) seconds" : $0 == 60 ? "After 1 minute" : "After \($0 / 60) minutes").tag($0) }
                } label: {
                    Text("Deny a request if I don’t answer")
                    Text("The agent is told that nobody answered.")
                }
            }
        }
        .formStyle(.grouped).navigationTitle("Agent Access")
        .sheet(item: $changing, onDismiss: check) { ClientSettingsView(app: app, client: $0, relay: relay) }
        .onAppear { check() }
    }

    private var problem: String { app.agents.problem ?? "macrein is missing in this app or was changed. Install MacRein again." }

    private func check() {
        isRelayGood = app.agents.problem == nil && FileManager.default.isExecutableFile(atPath: relay)
        added = Set(ClientApp.allCases.filter { app.preferences.hasRelay(relay, in: $0) })
    }

    /// The path in the settings must still be right tomorrow.
    private var place: String? {
        relay.contains("/AppTranslocation/") || relay.hasPrefix("/Volumes/")
            ? "Move MacRein to the Applications folder first and open it there. Else other apps will not find it later." : nil
    }

    private func state(of client: ClientApp) -> (text: String, color: Color) {
        let ids = app.agents.clients.filter { $0.value.name == client.title }.keys
        if app.agents.rules.requests.contains(where: { ids.contains($0.client.id) }) { return ("Waiting for your answer", Look.warning) }
        if !ids.isEmpty { return ("Connected now", Look.good) }
        return added.contains(client) ? ("Added", Look.good) : ("Not added here", .secondary)
    }
}

@MainActor private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Shows what would change in the settings of one app, and changes it.
struct ClientSettingsView: View {
    let app: AppModel
    let client: ClientApp
    let relay: String
    @State var file: ClientFile?
    @State var change: ClientApp.Change?
    @State private var problem: String?
    @State private var isDone = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isDone ? "\(client.title) knows MacRein now" : "Add MacRein to \(client.title)").font(.title3.bold())
            if isDone { Text("Start \(client.title) again, so that it reads its settings.").foregroundStyle(.secondary) } else if let change {
                if change.isNeeded {
                    if let old = change.old { part("Now", old, Look.problem) }
                    part(change.old == nil ? "This is added to ~/\(client.file)" : "After the change", change.new, Look.good)
                    Text("Nothing else in the file changes.").foregroundStyle(.secondary)
                } else {
                    part("This is in ~/\(client.file)", change.new, .secondary)
                    Text("It is right already.").foregroundStyle(.secondary)
                }
            } else {
                Text("MacRein may open only files that you choose. Choose ~/\(client.file), and you see the change before it is made.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                part("Or run this in a terminal", client.command(relay), .secondary)
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Look.problem).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if !isDone { Button("Copy Command") { copy(client.command(relay)) } }
                Spacer()
                Button(isDone ? "Done" : "Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if !isDone {
                    if let change, change.isNeeded { Button("Change the File") { write(change) }.keyboardShortcut(.defaultAction) } else if change == nil {
                        Button("Choose File…") { choose() }.keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(20).frame(width: 520)
    }

    private func part(_ title: String, _ text: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(text).font(.callout.monospaced()).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(color.opacity(0.1), in: .rect(cornerRadius: 6))
        }
    }

    private func choose() {
        let panel = NSOpenPanel(), name = (client.file as NSString).lastPathComponent
        (panel.showsHiddenFiles, panel.canChooseDirectories, panel.allowsMultipleSelection) = (true, false, false)
        panel.message = "Choose \(name), the settings of \(client.title). If there is none, use the command instead."
        panel.prompt = "Show the Change"
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir)) }
        panel.directoryURL = home?.appendingPathComponent(client.file)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            let file = try ClientFile(url, for: client)
            change = try client.change(file.read(), relay: relay)
            self.file = file
            if change?.isNeeded == false { app.preferences.remember(file.url, of: client) }
        }
    }

    private func write(_ change: ClientApp.Change) {
        attempt {
            try file?.apply(change, for: client, relay: relay)
            if let file { app.preferences.remember(file.url, of: client) }
            isDone = true
        }
    }

    private func attempt(_ work: () throws -> Void) {
        problem = nil
        do { try work() } catch {
            problem = error.localizedDescription
            change = nil
        }
    }
}
