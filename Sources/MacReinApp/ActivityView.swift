import ScreenSharingCore
import SwiftUI

/// What agents did in the last days: the visits, and the steps of one.
struct ActivityView: View {
    let app: AppModel
    @State private var mac: UUID?
    @State private var client: String?
    @State private var kind: Activity.Entry.Kind?
    @State private var search = ""
    @State private var isClearing = false

    private var log: Activity { app.agents.log }

    private var found: [Activity.Visit] {
        log.visits.reversed().filter { visit in
            (mac == nil || visit.connection == mac) && (client == nil || visit.client == client)
                && ((kind == nil && search.isEmpty) || visit.entries.contains(where: isFound))
        }
    }

    private func isFound(_ entry: Activity.Entry) -> Bool {
        (kind == nil || entry.kind == kind)
            && (search.isEmpty || [entry.text, entry.detail ?? "", entry.mac, entry.client].contains { $0.localizedCaseInsensitiveContains(search) })
    }

    var body: some View {
        let found = found
        HSplitView {
            list(found).frame(minWidth: 230, idealWidth: 250, maxWidth: 340)
            detail(found.first { $0.id == app.shownVisit } ?? found.first).frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            if log.visits.isEmpty {
                ContentUnavailableView("No agent was here", systemImage: "clock", description: Text("What agents do on your Macs is listed here for \(Activity.days) days."))
                    .background(.background)
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search")
        .toolbar {
            ToolbarItemGroup {
                Picker("Mac", selection: $mac) {
                    Text("All Macs").tag(UUID?.none)
                    ForEach(app.vault.connections) { Text($0.profile.name).tag(UUID?.some($0.id)) }
                }
                Picker("Agent", selection: $client) {
                    Text("All agents").tag(String?.none)
                    ForEach(Set(log.visits.map(\.client)).sorted(), id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Picker("Action", selection: $kind) {
                    Text("All actions").tag(Activity.Entry.Kind?.none)
                    ForEach(Activity.Entry.Kind.allCases, id: \.self) { Text($0.title).tag(Activity.Entry.Kind?.some($0)) }
                }
            }
        }
        .navigationTitle("Activity")
        .confirmationDialog("Clear the activity?", isPresented: $isClearing) {
            Button("Clear", role: .destructive) { log.clear() }
        } message: { Text("What agents did so far is deleted from this Mac.") }
    }

    private func list(_ found: [Activity.Visit]) -> some View {
        List(selection: .init { app.shownVisit ?? found.first?.id } set: { app.shownVisit = $0 }) {
            ForEach(Self.days(found), id: \.day) { group in
                Section(Self.title(group.day)) { ForEach(group.visits) { VisitRow(app: app, visit: $0).tag($0.id) } }
            }
        }
    }

    private static func days(_ visits: [Activity.Visit]) -> [(day: Date, visits: [Activity.Visit])] {
        Dictionary(grouping: visits) { Calendar.current.startOfDay(for: $0.start) }.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    private static func title(_ day: Date) -> String {
        Calendar.current.isDateInToday(day) ? "Today" : Calendar.current.isDateInYesterday(day) ? "Yesterday"
            : day.formatted(.dateTime.weekday(.wide).day().month())
    }

    @ViewBuilder private func detail(_ visit: Activity.Visit?) -> some View {
        VStack(spacing: 0) {
            if let visit {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(visit.client) on \(visit.mac)").font(.title3.bold())
                        Text("\(Self.title(visit.start)) \(visit.start.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if app.agents.isLive(visit) {
                        StopButton("Stop", on: visit.mac) { await app.agents.stop(visit.connection) }
                        Button("Watch", systemImage: "eye") { app.connect(visit.connection) }
                    }
                }
                .buttonStyle(.bordered).padding(12)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visit.entries.filter(isFound).reversed()) { EntryRow(entry: $0, isLast: $0.id == visit.entries.last?.id, showsResult: true) }
                    }
                }
            } else { Spacer() }
            Divider()
            HStack {
                Text("Kept for \(Activity.days) days on this Mac. Typed text, single keys, the clipboard, file contents and pictures are never kept.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Clear…") { isClearing = true }.disabled(log.visits.isEmpty)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(.background)
    }
}

extension Agents {
    /// Its agent is connected still.
    func isLive(_ visit: Activity.Visit) -> Bool { visit.outcome == nil && client(on: visit.connection)?.visit == visit.id }

    func state(of visit: Activity.Visit) -> (text: String, color: Color) {
        switch visit.outcome {
        case .finished: return ("Finished, \(visit.actions) \(visit.actions == 1 ? "action" : "actions")", Look.good)
        case .stopped: return ("Stopped by you", Look.problem)
        case .denied: return ("Denied by you", .secondary)
        case .notAnswered: return ("No answer, denied", Look.warning)
        case .never: return ("Refused: Never", .secondary)
        case .refused: return ("Refused: stopped", .secondary)
        case .withdrawn: return ("Withdrawn", .secondary)
        case .failed: return ("Could not connect", Look.problem)
        case .lost: return ("Connection lost", Look.problem)
        case .added: return (visit.entries.last?.text ?? "", Look.agent)
        case nil: break
        }
        if isLive(visit) {
            return switch session(visit.connection).control {
            case .person: ("You took control", .accentColor)
            case .paused: ("Paused", Look.warning)
            default: ("Working now", Look.agent)
            }
        }
        if rules.requests.contains(where: { clients[$0.client.id]?.visit == visit.id }) { return ("Waiting for you", Look.warning) }
        return clients.values.contains { $0.visit == visit.id } ? ("Connecting", Look.agent) : ("Ended", .secondary)
    }
}

private struct VisitRow: View {
    let app: AppModel
    let visit: Activity.Visit
    var body: some View {
        let state = app.agents.state(of: visit)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(visit.mac).fontWeight(.medium)
                Spacer()
                Text(visit.start.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(visit.client).foregroundStyle(.secondary)
                Spacer()
                Text(state.text).foregroundStyle(state.color).fontWeight(.medium)
            }
            .font(.caption)
        }
        .lineLimit(1).padding(.vertical, 3).accessibilityElement(children: .combine)
    }
}
