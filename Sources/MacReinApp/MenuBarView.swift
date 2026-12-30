import ScreenSharingCore
import SwiftUI

/// What stands in the menu bar: how many wait or work, not only by color.
struct MenuBarLabel: View {
    let app: AppModel
    var body: some View {
        let waiting = app.agents.rules.requests.count, working = app.agents.working.count
        HStack {
            Image(systemName: app.vault.settings.areAgentsOn ? "cursorarrow.rays" : "cursorarrow")
            if waiting > 0 { Text("\(waiting) waiting") } else if working > 0 { Text("\(working)") }
        }
        .accessibilityLabel("MacRein. Agents: \(app.agents.summary)")
    }
}

struct MenuBarView: View {
    let app: AppModel
    /// Shows the question and gives it the keyboard.
    let answer: (AgentRules.Request) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let agents = app.agents, working = agents.working, requests = agents.rules.requests
        VStack(alignment: .leading, spacing: 10) {
            AgentsSwitch(app: app, title: "Let AI agents use MacRein").fontWeight(.medium)
            if !working.isEmpty || !requests.isEmpty { Divider() }
            ForEach(working) { mac in agentRow(mac) }
            ForEach(requests) { request in
                HStack(spacing: 10) {
                    Image(systemName: "questionmark.circle").foregroundStyle(Look.warning).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.connection(request.connection)?.profile.name ?? "").fontWeight(.medium)
                        HStack(spacing: 4) {
                            Text(request.credential == nil ? "\(request.client.name) asks." : app.agents.wish(request))
                            if request.id == requests.first?.id { Countdown(rules: agents.rules) }
                        }
                        .font(.callout).foregroundStyle(Look.warning)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    if request.id == requests.first?.id { Button("Answer…") { close { answer(request) } } }
                }
            }
            ForEach(app.vault.connections.filter(\.isStopped)) { mac in
                HStack {
                    Label("Agents stopped on \(mac.profile.name)", systemImage: "stop").foregroundStyle(Look.problem)
                    Spacer()
                    Button("Allow Again") { Task { await agents.allowAgain(mac.id) } }.accessibilityLabel("Allow agents on \(mac.profile.name) again")
                }
            }
            ForEach(app.vault.connections.filter(\.needsReview)) { mac in
                HStack {
                    Label("Added: \(mac.profile.name)", systemImage: "plus").foregroundStyle(Look.agent).lineLimit(1)
                    Spacer()
                    Button("Review…") { close { app.review(mac.id) } }.accessibilityLabel("Review \(mac.profile.name)")
                }
            }
            if !working.isEmpty || !requests.isEmpty {
                Divider()
                if !working.isEmpty { MenuRow("Pause All Agents", "pause", "⌃⌥⌘P") { Task { await agents.pauseAll() } } }
                MenuRow("Stop All Agents", "stop", "⌃⌥⌘.", color: Look.problem) { Task { await agents.stopAll() } }
            }
            if !app.vault.connections.isEmpty {
                Divider()
                Text("Connect").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                ForEach(recent) { mac in
                    MenuRow(mac.profile.name, "display", app.viewings[mac.id]?.isOpen == true ? "Open" : "") { close { app.connect(mac.id) } }
                }
            }
            Divider()
            MenuRow("Open MacRein") { close { app.openMain() } }
            SettingsLink { Text("Settings…") }.buttonStyle(.plain)
            MenuRow("Quit MacRein") { NSApp.terminate(nil) }
        }
        .padding(14).frame(width: 300)
    }

    private var recent: [Connection] {
        Array(app.vault.connections.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }.prefix(6))
    }

    private func close(_ work: () -> Void) {
        dismiss()
        work()
    }

    private func agentRow(_ mac: Connection) -> some View {
        let agents = app.agents, client = agents.client(on: mac.id), control = agents.session(mac.id).control
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let picture = app.viewings[mac.id]?.thumbnail {
                    Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fit).frame(width: 64, height: 40).clipShape(.rect(cornerRadius: 4))
                } else { AgentIcon() }
                VStack(alignment: .leading, spacing: 1) {
                    Text(mac.profile.name).fontWeight(.medium)
                    Text(StatusCell.text(client?.name ?? "", agents.session(mac.id))).font(.callout).foregroundStyle(control == .agent ? Look.agent : Look.warning)
                    if let action = client?.lastAction {
                        TimelineView(.periodic(from: .now, by: 1)) { Text("\(action.text), \(ControlBar.ago(action.at, $0.date))") }
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }
            HStack {
                Button("Watch", systemImage: "eye") { close { app.connect(mac.id) } }.accessibilityLabel("Watch \(mac.profile.name)")
                if control == .agent { Button("Pause", systemImage: "pause") { Task { await agents.pause(mac.id) } }.accessibilityLabel("Pause the agent on \(mac.profile.name)") } else {
                    Button("Resume", systemImage: "play") { Task { await agents.giveBack(mac.id) } }.accessibilityLabel("Resume the agent on \(mac.profile.name)")
                }
                Spacer()
                StopButton("Stop", on: mac.profile.name) { await agents.stop(mac.id) }
            }
        }
    }
}

private struct MenuRow: View {
    let title: String, symbol: String?, note: String, color: Color, action: () -> Void
    init(_ title: String, _ symbol: String? = nil, _ note: String = "", color: Color = .primary, action: @escaping () -> Void) {
        (self.title, self.symbol, self.note, self.color, self.action) = (title, symbol, note, color, action)
    }
    var body: some View {
        Button(action: action) {
            HStack {
                if let symbol { Image(systemName: symbol).frame(width: 18).accessibilityHidden(true) }
                Text(title)
                Spacer()
                Text(note).foregroundStyle(.secondary)
            }
            .foregroundStyle(color).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct AgentsSwitch: View {
    let app: AppModel
    let title: String
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: .init { app.vault.settings.areAgentsOn } set: { isOn in Task { await app.agents.change { $0.areAgentsOn = isOn } } })
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}
