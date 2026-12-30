import ScreenSharingCore
import SwiftUI

/// What agents can have typed inside of a Mac.
struct CredentialsView: View {
    let app: AppModel
    @State private var search = ""
    @State private var selection: UUID?
    @State private var removing: Credential?

    private var found: [Credential] {
        app.vault.credentials.filter {
            search.isEmpty || [$0.name, $0.note, $0.userName].contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Look.warning).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MacRein types the value. A screenshot can still reveal it.").fontWeight(.medium)
                    Text("Agents ask for a credential by its name and never get the value. But MacRein can’t see which field it types into. Use only test accounts that you can replace.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12).background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8)).padding(12)
            table
            Text("The logins of your connections are not here. Agents can’t use them inside a Mac. New Macs get no credentials until you choose them.")
                .font(.callout).foregroundStyle(.secondary).padding(12)
        }
        .navigationTitle("Credentials").navigationSubtitle("For agents to use inside a Mac")
        .searchable(text: $search, placement: .toolbar, prompt: "Search")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { app.sheet = .credential(nil) } label: { Label("Add Credential", systemImage: "plus").labelStyle(.titleAndIcon) }
            }
        }
        .confirmationDialog(
            "Remove \(removing?.name ?? "")?", isPresented: .init { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing
        ) { credential in Button("Remove", role: .destructive) { app.remove(credential) } } message: { Text(CredentialDraft.removal(of: $0, app)) }
    }

    private var table: some View {
        Table(of: Credential.self, selection: $selection) {
            TableColumn("Name and note for agents") { credential in
                VStack(alignment: .leading, spacing: 1) {
                    Text(credential.name).fontWeight(.medium)
                    Text(credential.note).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1).padding(.vertical, 3)
            }.width(min: 190, ideal: 220)
            TableColumn("User name") { Text($0.userName.isEmpty ? "None" : $0.userName).foregroundStyle($0.userName.isEmpty ? .secondary : .primary) }
                .width(min: 80, ideal: 120)
            TableColumn("Macs") { credential in
                let names = app.vault.connections.filter { app.vault.rules(for: credential.id).connections.contains($0.id) }.map(\.profile.name)
                Text(names.isEmpty ? "None" : names.joined(separator: ", ")).foregroundStyle(names.isEmpty ? .secondary : .primary).lineLimit(1)
            }.width(min: 90, ideal: 125)
            TableColumn("Each use") { Text(app.vault.rules(for: $0.id).asksEachTime ? "Ask me" : "Allowed").foregroundStyle(.secondary) }.width(70)
            TableColumn("Last used") { Text(app.vault.rules(for: $0.id).lastUsed.map(ConnectionList.day) ?? "Never").foregroundStyle(.secondary) }
                .width(min: 70, ideal: 85)
            TableColumn("On") { credential in
                Toggle("Agents can use \(credential.name)", isOn: .init { app.vault.rules(for: credential.id).isOn } set: { app.turn(credential, $0) })
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.width(44)
        } rows: { ForEach(found) { TableRow($0) } }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let credential = app.vault.credentials.first(where: { $0.id == id }) {
                Button("Edit…") { app.sheet = .credential(id) }
                Divider()
                Button("Remove…", role: .destructive) { removing = credential }
            }
        } primaryAction: { ids in if let id = ids.first { app.sheet = .credential(id) } }
        .onReturn { if let selection { app.sheet = .credential(selection) } }
        .onDeleteCommand { removing = app.vault.credentials.first { $0.id == selection } }
        .overlay {
            if found.isEmpty {
                if search.isEmpty { ContentUnavailableView("No credentials", systemImage: "key.horizontal", description: Text("Add a test account that agents may log in with inside a Mac.")) }
                else { ContentUnavailableView.search(text: search) }
            }
        }
    }
}

/// The fields of a credential and what agents may do with it.
struct CredentialDraft: Equatable {
    var name = "", note = "", userName = ""
    /// Empty when the saved one stays: it is never put into a field.
    var value = ""
    var rules = CredentialRules(asksEachTime: false, isOn: true)

    init() {}
    init(_ credential: Credential, rules: CredentialRules) {
        (name, note, userName, self.rules) = (credential.name, credential.note, credential.userName, rules)
    }

    @MainActor
    func credential(_ old: Credential?, in vault: Vault) throws -> Credential {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw ToolError("Enter a name. Agents ask for the credential by it.") }
        guard !vault.credentials.contains(where: { $0.name == name && $0.id != old?.id }) else {
            throw ToolError("There is a credential \"\(name)\" already.")
        }
        guard old != nil || !value.isEmpty else { throw ToolError("Enter the password.") }
        guard value.isEmpty || Credential.canBeTyped(value) else { throw ToolError("MacRein can’t type this password with keys. Use only letters, digits and signs.") }
        guard Credential.canBeTyped(userName) else { throw ToolError("MacRein can’t type this user name with keys.") }
        var credential = old ?? Credential(name: name, value: Secret(value))
        (credential.name, credential.note, credential.userName) = (name, note.trimmingCharacters(in: .whitespaces), userName)
        if !value.isEmpty { credential.value = Secret(value) }
        return credential
    }

    @MainActor static func removal(of credential: Credential, _ app: AppModel) -> String {
        app.vault.isShared(credential.id) ? "Another app shares it, and loses it too." : "Agents can’t use it any more."
    }
}

struct CredentialEditView: View {
    let app: AppModel
    let old: Credential?
    @State private var draft: CredentialDraft
    @State private var problem: String?
    @FocusState private var isNameFocused: Bool

    init(app: AppModel, old: Credential?, draft: CredentialDraft? = nil) {
        (self.app, self.old) = (app, old)
        _draft = State(initialValue: draft
            ?? old.map { CredentialDraft($0, rules: app.vault.rules(for: $0.id)) } ?? CredentialDraft())
    }

    private var title: String { old.map { "Edit \($0.name)" } ?? "Add a credential for agents" }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $draft.name, prompt: Text("Test admin")).accessibilityLabel("Name").focused($isNameFocused)
                    TextField("Note", text: $draft.note, prompt: Text("What it is for")).accessibilityLabel("Note")
                    TextField("User name", text: $draft.userName, prompt: Text("Can be empty")).accessibilityLabel("User name")
                } header: { Label("Agents can read this", systemImage: "eye").foregroundStyle(Look.agent) }
                Section {
                    SecureField("Password", text: $draft.value, prompt: Text(old == nil ? "" : "Saved. Type to replace it")).accessibilityLabel("Password")
                } header: { Label("Only MacRein can read this", systemImage: "lock") } footer: {
                    Text("Typed into a visible field, it can appear in the agent’s next screenshot.").font(.callout).foregroundStyle(.secondary)
                }
                Section("Macs where agents can use it") {
                    if app.vault.connections.isEmpty { Text("There are no Macs yet.").foregroundStyle(.secondary) }
                    ForEach(app.vault.connections) { mac in
                        Toggle(isOn: .init { draft.rules.connections.contains(mac.id) } set: { isOn in
                            if isOn { draft.rules.connections.insert(mac.id) } else { draft.rules.connections.remove(mac.id) }
                        }) {
                            HStack {
                                Text(mac.profile.name)
                                Spacer()
                                Text(Self.note(on: mac)).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox).disabled(mac.profile.readOnly && !draft.rules.connections.contains(mac.id))
                    }
                }
                Section {
                    Toggle(isOn: $draft.rules.asksEachTime) {
                        Text("Ask me before each use")
                        Text("Before each time that the password is typed.")
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Look.problem) } else {
                    Text("Saved in the Keychain of this Mac.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { app.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(old == nil ? "Add" : "Save") {
                    Task {
                        problem = await app.save(draft, over: old)
                        if problem == nil { app.sheet = nil }
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .font(.callout).padding(16)
        }
        .frame(width: 520).frame(maxHeight: Look.sheetHeight).fixedSize(horizontal: false, vertical: true)
        .safeAreaInset(edge: .top, spacing: 0) {
            Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding([.top, .horizontal], 20)
        }
        .onAppear { isNameFocused = old == nil }
        .onChange(of: draft) { problem = nil }
    }

    static func note(on mac: Connection) -> String {
        mac.profile.readOnly ? "Read-only, nothing can be typed" : "AI access: \(mac.access.title)\(mac.isAddedByAgent ? ", added by an agent" : "")"
    }
}

/// What an agent added, and what the person makes of it.
struct ReviewView: View {
    let app: AppModel
    let connection: Connection
    @State private var isRemoving = false

    var body: some View {
        let stricter = app.agents.rules.stricter(than: connection)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(connection.profile.name) was added by an agent").font(.headline)
                Text("\(when) by “\(connection.addedBy ?? "An agent")”, name not verified. \(connection.profile.login)")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            VStack(alignment: .leading, spacing: 10) {
                if let stricter {
                    row("exclamationmark.triangle", Look.warning, "It has the key of \(stricter.profile.name)",
                        "It is the same Mac or a copy of it. There, \(stricter.isStopped ? "you stopped agents" : "AI access is “\(stricter.access.title)”"). Agents can’t connect here until you allow it.") {}
                    Divider()
                }
                row(connection.access.symbol, Look.agent, "AI access", connection.access.meaning) {
                    AccessPicker(access: connection.access, mac: connection.profile.name) { app.setAccess($0, of: connection.id) }.fixedSize()
                }
                Divider()
                key
                Divider()
                row("lock", .secondary, "The agent gave the password", "It is in your Keychain. The agent’s app may keep it too.") {}
                Divider()
                let credentials = app.agents.credentials(on: connection.id).map(\.name)
                row("key.horizontal", .secondary, credentials.isEmpty ? "No credentials" : "Credentials",
                    credentials.isEmpty ? "Agents can’t use any saved credential here." : credentials.joined(separator: ", ")) {}
            }
            .padding(14).background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10)).padding(.horizontal, 20)
            Divider().padding(.top, 16)
            HStack {
                Button("Remove…", role: .destructive) { isRemoving = true }.foregroundStyle(Look.problem)
                Button("Block Agents") { finish(.never) }
                Spacer()
                Button("Later", role: .cancel) { app.sheet = nil }.keyboardShortcut(.cancelAction)
                // Not on Return, when it opens what is closed elsewhere.
                if stricter == nil { Button("Keep") { finish() }.keyboardShortcut(.defaultAction) } else { Button("Allow Agents Here") { finish() } }
            }
            .padding(16)
        }
        .frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .onAppear { app.agents.review(connection.id) }
        .confirmationDialog("Remove \(connection.profile.name)?", isPresented: $isRemoving) {
            Button("Remove", role: .destructive) {
                app.sheet = nil
                app.remove(connection.id)
            }
        } message: { Text("Its password and accepted key are deleted. An agent can add it again, unless you turn that off in Agent Access.") }
    }

    private var when: String {
        guard let date = connection.addedAt else { return "Added" }
        return "\(ConnectionList.day(date)) \(date.formatted(date: .omitted, time: .shortened))"
    }

    @ViewBuilder private var key: some View {
        if connection.acceptedKey == nil {
            row("key", .secondary, "No key is accepted yet", "Nobody can connect before that.") { compare }
        } else if connection.isKeyCompared {
            row("key", Look.good, "You compared the key", "This is the Mac you ran the command on.") {}
        } else {
            row("key", Look.warning, "The agent accepted the key", "You have not compared it with the Mac.") { compare }
        }
    }

    private var compare: some View { Button("Compare…") { app.sheet = .compareKey(connection.id) } }

    private func row(_ symbol: String, _ color: Color, _ title: String, _ text: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            control()
        }
    }

    private func finish(_ access: AgentAccess? = nil) {
        app.sheet = nil
        Task { await app.agents.keep(connection.id, access: access) }
    }
}
