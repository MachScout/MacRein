import ScreenSharingCore
import SwiftUI

struct SheetView: View {
    let app: AppModel
    let sheet: AppModel.Sheet

    var body: some View {
        switch sheet {
        case .edit(let id): EditView(app: app, old: app.connection(id))
        case .compareKey(let id): if let connection = app.connection(id) { CompareKeyView(app: app, connection: connection) }
        case .keyChanged(let id):
            if let connection = app.connection(id), let offered = app.changedKeys[id] {
                KeyChangedView(app: app, connection: connection, offered: offered) { app.sheet = nil }
            }
        case .keys: AcceptedKeysView(app: app)
        case .review(let id): if let connection = app.connection(id) { ReviewView(app: app, connection: connection) }
        case .credential(let id): CredentialEditView(app: app, old: app.vault.credentials.first { $0.id == id })
        }
    }
}

// MARK: - Add and edit

struct EditView: View {
    let app: AppModel
    let old: Connection?
    @State private var draft: Draft
    @State private var problem: String?
    @FocusState private var isAddressFocused: Bool

    init(app: AppModel, old: Connection?) {
        (self.app, self.old) = (app, old)
        _draft = State(initialValue: old.map(Draft.init)
            ?? Draft(access: app.vault.settings.accessOfNewMacs, session: app.preferences.newMacsConnectTo))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Address") {
                        HStack {
                            TextField("Address", text: $draft.host, prompt: Text("Name or IP address")).focused($isAddressFocused)
                            Text("Port")
                            TextField("Port", text: $draft.port).frame(width: 60)
                        }
                        .labelsHidden()
                    }
                    TextField("Name", text: $draft.name, prompt: Text("Same as the address")).accessibilityLabel("Name")
                    TextField("User", text: $draft.user, prompt: Text("User of that Mac")).accessibilityLabel("User")
                    SecureField("Password", text: $draft.password, prompt: Text(draft.keepsPassword(of: old) ? "Saved. Type to replace it" : "Password of that user"))
                        .accessibilityLabel("Password")
                } footer: {
                    Text("The password is kept in the Keychain, for this user, address and port.").font(.callout).foregroundStyle(.secondary)
                }
                Section {
                    Picker("Connect to", selection: $draft.session) {
                        Text("Screen on the Mac").tag(SessionChoice.console)
                        Text("Separate session").tag(SessionChoice.own)
                    }
                    .pickerStyle(.segmented)
                    Toggle(isOn: $draft.readOnly) {
                        Text("Read-only")
                        Text("No input, no clipboard changes, no uploads. For you and for agents.")
                    }
                }
                Section("AI access") {
                    Picker("AI access", selection: $draft.access) {
                        ForEach(AgentAccess.all, id: \.self) { access in
                            VStack(alignment: .leading, spacing: 1) {
                                Label(access.title, systemImage: access.symbol)
                                Text(access.meaning).font(.callout).foregroundStyle(.secondary)
                            }
                            .tag(access)
                        }
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Look.problem) } else if needsKey {
                    Text("Next: compare the key of this Mac.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { app.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Save") { save(connects: false) }
                Button("Save and Connect") { save(connects: true) }.keyboardShortcut(.defaultAction)
            }
            .font(.callout).padding(16)
        }
        .frame(width: 520).frame(maxHeight: Look.sheetHeight).fixedSize(horizontal: false, vertical: true)
        .navigationTitle(old == nil ? "Add a Mac" : "Edit \(old!.profile.name)")
        .safeAreaInset(edge: .top, spacing: 0) {
            Text(old == nil ? "Add a Mac" : "Edit \(old!.profile.name)").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading).padding([.top, .horizontal], 20)
        }
        .onAppear { isAddressFocused = old == nil }
        .onChange(of: draft) { problem = nil }
    }

    private var needsKey: Bool {
        guard let old, old.acceptedKey != nil else { return true }
        return draft.host.lowercased() != old.profile.host.lowercased() || draft.port != "\(old.profile.port)"
    }

    private func save(connects: Bool) {
        let result = app.save(draft)
        problem = result.problem
        guard let id = result.id else { return }
        app.sheet = nil
        if connects { app.connect(id) }
    }
}

// MARK: - Keys

/// The first connection, or a key that nobody has compared: what the Mac itself
/// says has to be the same as what came over the network.
struct CompareKeyView: View {
    enum Offer: Equatable { case waiting, none(String), key(String) }

    let app: AppModel
    let connection: Connection
    @State var offer = Offer.waiting
    @State var pasted = ""
    @State private var isComparedByEye = false
    @State private var tries = 0

    /// `offer` is for pictures and previews; else the Mac is asked.
    init(app: AppModel, connection: Connection, offer: Offer = .waiting, pasted: String = "") {
        (self.app, self.connection) = (app, connection)
        _offer = State(initialValue: offer)
        _pasted = State(initialValue: pasted)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(
                symbol: "key", color: .accentColor, title: "Is this really \(connection.profile.name)?",
                text: "\(connection.acceptedKey == nil ? "First connection to" : "The key of") \(connection.profile.host). Your password was not sent.")
            content.padding(.horizontal, 20)
            Divider().padding(.top, 16)
            HStack {
                Text("If they differ, MacRein doesn’t let you accept the key.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { app.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Accept and Connect") {
                    guard case .key(let key) = offer else { return }
                    app.accept(key, for: connection.id)
                    app.sheet = nil
                    app.connect(connection.id)
                }
                .keyboardShortcut(.defaultAction).disabled(!isAccepted)
            }
            .padding(16)
        }
        .frame(width: 560).fixedSize(horizontal: false, vertical: true)
        .task(id: tries) { await ask() }
    }

    @ViewBuilder private var content: some View {
        switch offer {
        case .waiting:
            HStack { ProgressView().controlSize(.small); Text("Asking \(connection.profile.host) for its key…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, minHeight: 120)
        case .none(let reason):
            VStack(spacing: 8) {
                Text("No key from \(connection.profile.host)").font(.headline)
                Text(StateView.noAnswer(reason, port: connection.profile.port)).help(reason)
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
                Button("Try Again") { offer = .waiting; tries += 1 }
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        case .key(let key):
            VStack(alignment: .leading, spacing: 14) {
                step(1, "Run this in Terminal on that Mac", copies: KnownServers.commandOnTheMac) {
                    Text(KnownServers.commandOnTheMac).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Divider()
                step(2, "Its answer must be the same as this", copies: String(key.dropFirst(7))) {
                    Text(Fingerprint.grouped(key)).font(.body.monospaced().weight(.medium)).textSelection(.enabled)
                }
                Divider()
                step(3, "Paste the answer, or compare by eye") {
                    TextField("Answer", text: $pasted, prompt: Text("Answer of the command")).labelsHidden().font(.body.monospaced())
                    switch Fingerprint.isSame(pasted, as: key) {
                    case true?: Label("The same. This is the Mac you ran it on.", systemImage: "checkmark.circle").foregroundStyle(Look.good).fontWeight(.medium)
                    case false?:
                        Label("Not the same. Another machine may be answering at this address. Don’t connect.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Look.problem).fontWeight(.medium)
                    case nil: EmptyView()
                    }
                    Toggle("I compared it by eye, every group is the same", isOn: $isComparedByEye)
                        .disabled(Fingerprint.isSame(pasted, as: key) == false)
                }
            }
            .padding(14).background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
        }
    }

    private func step(_ number: Int, _ title: String, copies: String? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)").font(.caption.bold()).foregroundStyle(.tint).frame(width: 20, height: 20).background(.tint.opacity(0.14), in: .circle)
                .accessibilityLabel("Step \(number)")
            VStack(alignment: .leading, spacing: 6) {
                Text(title).fontWeight(.medium)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let copies {
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copies, forType: .string)
                }
            }
        }
    }

    private var isAccepted: Bool {
        guard case .key(let key) = offer else { return false }
        return switch Fingerprint.isSame(pasted, as: key) { case true?: true; case false?: false; case nil: isComparedByEye }
    }

    private func ask() async {
        guard offer == .waiting else { return }
        do {
            let key = KnownServers.fingerprint(ofKey: try await ServerKey.fetch(from: connection.profile))
            if let accepted = connection.acceptedKey, accepted != key {
                app.keyChanged(connection.id, offered: key)
                app.sheet = .keyChanged(connection.id)
            } else { offer = .key(key) }
        } catch { offer = .none(error.localizedDescription) }
    }
}

struct KeyChangedView: View {
    let app: AppModel
    let connection: Connection
    let offered: String
    let close: () -> Void
    @State private var isForgetting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(
                symbol: "exclamationmark.triangle", color: Look.problem, title: "\(connection.profile.name) shows another key. Connection refused.",
                text: "Your password was not sent.")
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    key("Accepted", accepted, connection.acceptedKey ?? "", .primary)
                    Divider()
                    key("Offered now", connection.profile.host, offered, Look.problem)
                }
                .padding(14).background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
                Text("Did you reinstall or replace this Mac?").fontWeight(.medium)
                VStack(alignment: .leading, spacing: 4) {
                    Text("•  Yes: forget the old key, then compare the new one as on a first connection.")
                    Text("•  No: somebody may be answering in its place. Check the network first.")
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            Divider().padding(.top, 16)
            HStack {
                Button("Forget Old Key…", role: .destructive) { isForgetting = true }.foregroundStyle(Look.problem)
                Spacer()
                Button("Close") { close() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 560).fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Forget the accepted key of \(connection.profile.name)?", isPresented: $isForgetting) {
            Button("Forget Old Key", role: .destructive) {
                close()
                app.forgetKey(connection.id)
                app.sheet = .compareKey(connection.id)
            }
        } message: { Text("Do this only if the Mac was reinstalled or replaced. You compare the new key next.") }
    }

    private var accepted: String {
        guard let date = connection.keyAcceptedAt else { return "" }
        return date.formatted(.dateTime.day().month(.abbreviated)) + (connection.isKeyCompared ? ", by you" : "")
    }

    private func key(_ title: String, _ note: String, _ key: String, _ color: Color) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 100, alignment: .leading)
            Text(Fingerprint.grouped(key)).font(.callout.monospaced()).foregroundStyle(color).textSelection(.enabled)
        }
    }
}

struct AcceptedKeysView: View {
    let app: AppModel
    @State private var forgetting: Connection?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Accepted keys").font(.headline).padding(20)
            List(app.vault.connections.filter { $0.acceptedKey != nil }) { connection in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(connection.profile.name).fontWeight(.medium)
                            if !connection.isKeyCompared { Badge(text: "Not compared by you", color: Look.warning) }
                        }
                        Text(Fingerprint.grouped(connection.acceptedKey ?? "")).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Button("Forget…") { forgetting = connection }
                }
                .padding(.vertical, 3)
            }
            Divider()
            HStack {
                Text("Without its key, MacRein doesn’t connect to a Mac until you have compared it again.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { app.sheet = nil }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 600, height: 360)
        .confirmationDialog(
            "Forget the accepted key of \(forgetting?.profile.name ?? "")?", isPresented: .init { forgetting != nil } set: { if !$0 { forgetting = nil } },
            presenting: forgetting
        ) { connection in Button("Forget Key", role: .destructive) { app.forgetKey(connection.id) } }
    }
}

struct SheetHeader: View {
    let symbol: String
    let color: Color
    let title: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(color).frame(width: 38, height: 38)
                .background(color.opacity(0.14), in: .rect(cornerRadius: 9)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(20)
    }
}
