import ScreenSharingCore
import SwiftUI
import UniformTypeIdentifiers

/// The window of one Mac.
struct ViewerView: View {
    let app: AppModel
    @Bindable var viewing: Viewing
    @State private var showsFiles = false
    @State var showsAgent = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if case .connected = viewing.phase { ControlBar(app: app, viewing: viewing) }
            HStack(spacing: 0) {
                ZStack {
                    if case .connected = viewing.phase {
                        ScreenView(viewing: viewing, agentName: agent?.name ?? "")
                            .border(agent != nil && viewing.session.control == .agent ? Look.agent : .clear, width: 2)
                        if viewing.session.link == .reconnecting {
                            StateCard(symbol: "antenna.radiowaves.left.and.right", color: .accentColor, title: "Connecting again…", text: "The connection broke.") {}
                                .background(.regularMaterial, in: .rect(cornerRadius: 12))
                        }
                    } else { StateView(app: app, viewing: viewing) { dismiss() } }
                    notices
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showsAgent, let agent, case .connected = viewing.phase {
                    Divider()
                    AgentPanel(app: app, viewing: viewing, client: agent).frame(width: 250)
                }
            }
            if case .connected = viewing.phase { StatusBar(app: app, viewing: viewing) }
        }
        .navigationTitle(viewing.name)
        .navigationSubtitle(viewing.connection?.profile.login ?? "")
        .toolbar { if case .connected = viewing.phase { tools } }
        .focusedSceneValue(\.viewing, viewing)
    }

    @ViewBuilder private var notices: some View {
        VStack(spacing: 8) {
            if isPlain, !viewing.hasKeyboard {
                Label("The keyboard is yours. Click the picture or press ⌃⌥esc to give it to \(viewing.name).", systemImage: "keyboard").modifier(Bubble())
            }
            Spacer()
            if let notice = viewing.notice {
                HStack {
                    Label(notice.text, systemImage: notice.isProblem ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(notice.isProblem ? AnyShapeStyle(Look.problem) : AnyShapeStyle(.primary))
                    if let file = notice.file { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                }
                .modifier(Bubble())
            }
        }
        .padding(16)
    }

    private var agent: AgentClient? { app.agents.client(on: viewing.id) }
    /// While an agent has control, nothing here may disturb it.
    private var mayUseTools: Bool { agent == nil || viewing.session.control == .person }
    private var isPlain: Bool { if case .connected = viewing.phase { viewing.wantsControl } else { false } }
    private var isReadOnly: Bool { viewing.connection?.profile.readOnly == true }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        if agent == nil {
            ToolbarItem(placement: .principal) {
                Picker("Control", selection: .init { viewing.wantsControl && !isReadOnly } set: { viewing.setControl($0) }) {
                    Label("Control", systemImage: "cursorarrow").tag(true)
                    Label("View Only", systemImage: "eye").tag(false)
                }
                .pickerStyle(.segmented).labelStyle(.titleAndIcon).disabled(isReadOnly)
                .help(isReadOnly ? "This Mac is read-only" : "Who gets your mouse and keyboard")
            }
        }
        ToolbarItemGroup(placement: .principal) {
            if mayUseTools {
            Menu { KeysMenu(viewing: viewing) } label: { Label("Keys", systemImage: "keyboard").labelStyle(.titleAndIcon) }
                .disabled(!viewing.mayChange)
            Menu { ClipboardMenu(viewing: viewing) } label: { Label("Clipboard", systemImage: "clipboard").labelStyle(.titleAndIcon) }
            Button { showsFiles.toggle() } label: { Label("Files", systemImage: "folder").labelStyle(.titleAndIcon) }
                .popover(isPresented: $showsFiles, arrowEdge: .bottom) { FilesView(app: app, viewing: viewing) }
            }
            Button { viewing.savePicture() } label: { Label("Save Picture", systemImage: "camera") }
                .help("Save a picture of this screen to \(app.preferences.saveFolderName)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Size", selection: $viewing.pictureSize) { ForEach(PictureSize.allCases) { Text($0.title).tag($0) } }.pickerStyle(.menu)
            if agent != nil {
                Button { showsAgent.toggle() } label: { Label("Agent", systemImage: "sidebar.right") }.help("Show what the agent does")
            }
            Button(agent == nil ? "Disconnect" : "Leave") { dismiss() }
                .help(agent == nil ? "End the connection" : "Close this window. The agent stays connected")
        }
    }
}

private struct Bubble: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.callout).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: .capsule)
    }
}

/// Shortcuts that macOS here would keep for itself.
struct KeysMenu: View {
    let viewing: Viewing
    static let keys: [[(name: String, keys: String)]] = [
        [("⌘⇥  Switch App", "cmd+tab"), ("⌘Space  Spotlight", "cmd+space"), ("⌥⌘esc  Force Quit", "opt+cmd+esc")],
        [("⌃↑  Mission Control", "ctrl+up"), ("⌃↓  App Windows", "ctrl+down"), ("⌃←  Space on the Left", "ctrl+left"), ("⌃→  Space on the Right", "ctrl+right")],
        [("⇧⌘3  Picture of the Screen", "shift+cmd+3"), ("⇧⌘4  Picture of an Area", "shift+cmd+4"), ("⇧⌘5  Screenshot Tools", "shift+cmd+5")],
        [("⌃⌘Q  Lock Screen", "ctrl+cmd+q")],
    ]

    var body: some View {
        ForEach(Self.keys.indices, id: \.self) { group in
            if group > 0 { Divider() }
            ForEach(Self.keys[group], id: \.keys) { key in Button(key.name) { viewing.press(key.keys) } }
        }
    }
}

struct ClipboardMenu: View {
    let viewing: Viewing

    var body: some View {
        Button("Get Text from \(viewing.name)", systemImage: "arrow.down") { viewing.getText() }.keyboardShortcut("c", modifiers: [.control, .command])
        Button("Send My Text", systemImage: "arrow.up") { viewing.sendText() }.keyboardShortcut("v", modifiers: [.control, .command])
            .disabled(!viewing.mayChange)
        Button("Type My Text as Keys", systemImage: "keyboard") { viewing.typeText() }.disabled(!viewing.mayChange)
        Divider()
        Text("Files: copy them there with ⌥⌘C, then choose Get Copied Files.")
    }
}

struct StatusBar: View {
    let app: AppModel
    let viewing: Viewing

    var body: some View {
        HStack(spacing: 14) {
            Label(about, systemImage: viewing.session.isEncrypted ? "lock" : "lock.open").foregroundStyle(.secondary)
            Spacer()
            if app.agents.client(on: viewing.id) == nil { Label(viewing.session.control == .person ? "You have control" : "You are watching", systemImage: viewing.session.control == .person ? "person" : "eye")
                .foregroundStyle(.tint).fontWeight(.medium) }
            if let connection = viewing.connection {
                HStack(spacing: 6) {
                    Text("AI access").foregroundStyle(.secondary)
                    AccessPicker(access: connection.access, mac: connection.profile.name) { app.setAccess($0, of: connection.id) }.fixedSize()
                }
            }
        }
        .font(.callout).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 6).background(.bar)
    }

    private var about: String {
        let session = viewing.session, screen = session.screen
        return (session.isEncrypted ? "Encrypted. " : "") + (session.requestedSession == .own ? "Separate session. " : "Screen on the Mac. ")
            + "\(screen.width) × \(screen.height)"
    }
}

// MARK: - Before and after the connection

struct StateView: View {
    let app: AppModel
    let viewing: Viewing
    let close: () -> Void
    @State private var password = ""
    @State private var problem: String?

    private var profile: Profile? { viewing.connection?.profile }
    private var user: String { profile?.user ?? "" }

    var body: some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity).background(.background)
    }

    @ViewBuilder private var content: some View {
        switch viewing.phase {
        case .connecting(let since): TimelineView(.periodic(from: since, by: 1)) { connecting(since, $0.date) }
        case .needsPassword:
            StateCard(symbol: "lock", color: .accentColor, title: "Password for \(user)", text: "MacRein has no password for this Mac yet.") {
                passwordField
            } buttons: {
                Button("Edit Connection…") { edit() }
                Button("Connect") { usePassword() }.keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }
        case .keyChanged(let offered):
            if let connection = viewing.connection {
                KeyChangedView(app: app, connection: connection, offered: offered) {
                    app.openMain()
                    close()
                }
                .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 12))
            }
        case .failed(let failure): failed(failure)
        case .closed, .connected: StateCard(symbol: "display", color: .secondary, title: "Not connected", text: "") { Button("Connect") { viewing.connect() } }
        }
    }

    /// The other Mac does not say that it is asking somebody. It is likely when
    /// it takes long after the login.
    static let secondsUntilSomebodyIsAsked = 10

    @ViewBuilder private func connecting(_ since: Date, _ now: Date) -> some View {
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        let isShared = viewing.connection?.session == .console
        if viewing.session.isKeyChecked, isShared, seconds >= Self.secondsUntilSomebodyIsAsked {
            StateCard(
                symbol: "person", color: Look.warning, title: "Another user may have the screen",
                text: """
                    macOS then asks them on that Mac to let you in.
                    Waiting \(Self.clock(seconds)) of \(Self.clock(RemoteSession.connectSeconds)). A separate session would not disturb them.
                    """
            ) {
                Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button("Open Separate Session") { viewing.connect(.own) }
            }
        } else {
            StateCard(
                symbol: "antenna.radiowaves.left.and.right", color: .accentColor, title: "Connecting…",
                text: viewing.session.isKeyChecked
                    ? "Key checked. Logging in as \(user). This takes a few seconds." : "Looking for \(profile?.host ?? "") and checking its key."
            ) {
                ProgressView().progressViewStyle(.linear).frame(width: 220)
            } buttons: { Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction) }
        }
    }

    static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    @ViewBuilder private func failed(_ failure: RemoteSession.Failure) -> some View {
        switch failure {
        case .login:
            StateCard(
                symbol: "lock", color: Look.problem, title: "The Mac refused this login",
                text: "The user name or the password is wrong, or \(user) may not use Screen Sharing on that Mac."
            ) { passwordField } buttons: {
                Button("Edit Connection…") { edit() }
                Button("Try Again") { if password.isEmpty { viewing.connect() } else { usePassword() } }.keyboardShortcut(.defaultAction)
            }
        case .noAnswer(let reason):
            problemCard("No answer from \(profile?.host ?? "")", Self.noAnswer(reason, port: profile?.port ?? 5900))
        case .time:
            StateCard(
                symbol: "clock", color: Look.warning, title: "Nobody let you in",
                text: "The Mac took the login, but did not open the screen in \(RemoteSession.connectSeconds) seconds. Another user may have it and was asked."
            ) {
                Button("Open Separate Session") { viewing.connect(.own) }
                Button("Try Again") { viewing.connect() }.keyboardShortcut(.defaultAction)
            }
        case .notSafe(let reason):
            problemCard("The connection was not safe", "It was closed: \(reason). Somebody in the network may be between this computer and the Mac, or the Mac is too old to encrypt a session.")
        case .key, .other:
            problemCard("Not connected", failure == .key ? "The key of this Mac could not be checked." : failure.text)
        }
    }

    /// When the person has not allowed MacRein the local network, the error is
    /// the one of a Mac that is off. Only a port that refuses shows that the
    /// network is there.
    static func noAnswer(_ reason: String, port: UInt16) -> String {
        let usual = "Port \(port) is closed or the Mac is off. Check that it is awake and that Screen Sharing is on in System Settings, General, Sharing."
        guard !reason.localizedCaseInsensitiveContains("refused"), !reason.contains("errno: 61") else { return usual }
        return usual + "\n\nOr macOS keeps MacRein from the local network: allow it in System Settings, Privacy & Security, Local Network."
    }

    private func problemCard(_ title: String, _ text: String) -> some View {
        StateCard(symbol: "exclamationmark.triangle", color: Look.problem, title: title, text: text) {
            Button("Edit Connection…") { edit() }
            Button("Try Again") { viewing.connect() }.keyboardShortcut(.defaultAction)
        }
    }

    private var passwordField: some View {
        VStack(spacing: 6) {
            SecureField("Password", text: $password, prompt: Text("Password for \(user)")).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 220)
                .onSubmit { if !password.isEmpty { usePassword() } }
            if let problem { Text(problem).font(.callout).foregroundStyle(Look.problem) }
        }
    }

    private func usePassword() {
        problem = app.setPassword(password, of: viewing.id)
        guard problem == nil else { return }
        password = ""
        viewing.connect()
    }

    private func edit() {
        app.openMain()
        app.sheet = .edit(viewing.id)
        close()
    }
}

extension RemoteSession.Failure {
    var text: String {
        switch self {
        case .noAnswer(let text), .notSafe(let text), .other(let text): text
        case .key, .login, .time: ""
        }
    }
}

struct StateCard<Middle: View, Buttons: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let text: String
    @ViewBuilder let middle: Middle
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.title2).foregroundStyle(color).frame(width: 44, height: 44)
                .background(color.opacity(0.14), in: .circle).accessibilityHidden(true)
            Text(title).font(.title3.bold())
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 420)
            middle
            HStack { buttons }.padding(.top, 14)
        }
        .padding(28)
    }
}

extension StateCard where Middle == EmptyView {
    init(symbol: String, color: Color, title: String, text: String, @ViewBuilder buttons: () -> Buttons) {
        self.init(symbol: symbol, color: color, title: title, text: text, middle: { EmptyView() }, buttons: buttons)
    }
}

// MARK: - Files

struct FilesView: View {
    enum Copied: Equatable { case asking, none(String), files([String]) }

    let app: AppModel
    let viewing: Viewing
    @State private var copied: Copied
    @State private var path = ""
    @State private var asksPath = false
    @State private var isChoosing = false

    /// `copied` is for pictures; else the Mac is asked.
    init(app: AppModel, viewing: Viewing, copied: Copied = .asking) {
        (self.app, self.viewing) = (app, viewing)
        _copied = State(initialValue: copied)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Files").font(.headline)
                Spacer()
                Button("Send…", systemImage: "arrow.up") { isChoosing = true }.disabled(!viewing.mayChange)
                Button("Get Copied Files", systemImage: "arrow.down") { if case .files(let paths) = copied { viewing.get(paths) } }
                    .buttonStyle(.borderedProminent).disabled(!hasCopied)
            }
            offer
            HStack {
                Text("Save to").foregroundStyle(.secondary)
                SaveFolderMenu(app: app).fixedSize()
                Spacer()
                Button("Get by Path…") { asksPath.toggle() }
            }
            if asksPath {
                HStack {
                    TextField("Path", text: $path, prompt: Text("/Users/\(viewing.connection?.profile.user ?? "")/file.txt")).onSubmit(getPath)
                    Button("Get", action: getPath).disabled(!path.hasPrefix("/"))
                }
            }
            if !viewing.copies.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(viewing.copies) { copy in
                            if copy.id != viewing.copies.first?.id { Divider() }
                            CopyRow(copy: copy, viewing: viewing)
                        }
                    }
                }
                .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
            }
            Text("Drop files on the screen to send them. macOS checks received apps before you first open them.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 420)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { viewing.send(files) }
        }
        .task { await ask() }
    }

    private var hasCopied: Bool { if case .files = copied { true } else { false } }

    private var offer: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch copied {
            case .asking: Text("Looking at the clipboard of \(viewing.name)…").foregroundStyle(.secondary)
            case .none(let text): Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .files(let paths):
                Text(paths.count == 1 ? "1 file is copied on \(viewing.name)" : "\(paths.count) files are copied on \(viewing.name)").fontWeight(.medium)
                Text(paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(hasCopied ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.4)), in: .rect(cornerRadius: 8))
    }

    private func getPath() {
        guard path.hasPrefix("/") else { return }
        viewing.get([path])
        (path, asksPath) = ("", false)
    }

    private func ask() async {
        guard copied == .asking else { return }
        do { copied = .files(try await viewing.session.personCopiedFiles()) } catch {
            copied = .none("No files are copied on \(viewing.name). Select them there in Finder and press ⌥⌘C, not ⌘C.")
        }
    }
}

struct CopyRow: View {
    let copy: FileCopy
    let viewing: Viewing

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isFailed ? "exclamationmark.triangle" : copy.isDownload ? "arrow.down" : "arrow.up")
                .foregroundStyle(isFailed ? AnyShapeStyle(Look.problem) : AnyShapeStyle(.secondary)).frame(width: 24, height: 24)
                .accessibilityLabel(isFailed ? "Failed" : copy.isDownload ? "Received" : "Sent")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(isFailed && copy.done > 0 ? "\(copy.title) stopped at \(copy.done.formatted(.byteCount(style: .file)))" : copy.title)
                        .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if !isFailed { Text(copy.amount).foregroundStyle(.secondary).monospacedDigit() }
                }
                if case .failed(let reason) = copy.state { note(reason) } else { note(copy.place) }
                if copy.state == .running { ProgressView(value: copy.total > 0 ? Double(copy.done) / Double(copy.total) : nil).progressViewStyle(.linear) }
            }
            switch copy.state {
            case .running: Button("Cancel", systemImage: "xmark") { viewing.remove(copy) }.labelStyle(.iconOnly).accessibilityLabel("Cancel copying \(copy.title)").help("Cancel")
            case .failed:
                if !copy.files.isEmpty { showInFinder }
                Button("Start Again") { viewing.startAgain(copy) }
            case .done where !copy.files.isEmpty: showInFinder
            case .done:
                if let folder = copy.folder {
                    Button("Copy Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(folder, forType: .string)
                    }
                    .help("The folder on \(copy.to) with these files")
                }
            }
        }
        .padding(10)
    }

    private var showInFinder: some View { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(copy.files) } }
    private var isFailed: Bool { if case .failed = copy.state { true } else { false } }
    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

struct SaveFolderMenu: View {
    let app: AppModel
    @State private var isChoosing = false

    var body: some View {
        Menu(app.preferences.saveFolderName) {
            Button("Downloads") { app.attempt { try app.preferences.saveFiles(to: nil) } }
            Button("Other Folder…") { isChoosing = true }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
            app.attempt { try app.preferences.saveFiles(to: result.get()) }
        }
    }
}
