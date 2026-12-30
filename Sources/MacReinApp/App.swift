import AppKit
import Security
import ScreenSharingCore
import SwiftUI
import UserNotifications

@main
struct MacReinApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate

    var body: some Scene {
        Window("Connections", id: "main") {
            Group {
                if let app = delegate.app { MainView(app: app) } else { StartProblem(text: delegate.problem) }
            }
            .modifier(Windows(app: delegate.app))
        }
        .defaultSize(width: 1000, height: 620)
        // A relay starts the app only to have somebody to talk to.
        .defaultLaunchBehavior(Delegate.isInBackground ? .suppressed : .presented)
        .commands { AppCommands(app: delegate.app) }

        WindowGroup("Viewer", id: "viewer", for: UUID.self) { $id in
            if let app = delegate.app, let id, app.connection(id) != nil {
                let viewing = app.viewing(id)
                ViewerView(app: app, viewing: viewing)
                    .frame(minWidth: 640, minHeight: 420)
                    .modifier(Windows(app: app))
                    .onDisappear { Task { await viewing.close() } }
            } else { Removed() }
        }
        .defaultSize(width: 1180, height: 780)
        // A window from the last time would connect without a click.
        .restorationBehavior(.disabled)

        MenuBarExtra(isInserted: .init { delegate.app?.preferences.showsInMenuBar == true } set: { delegate.app?.preferences.showsInMenuBar = $0 }) {
            if let app = delegate.app { MenuBarView(app: app) { app.answer($0) } }
        } label: {
            if let app = delegate.app { MenuBarLabel(app: app).modifier(Windows(app: app)) }
        }
        .menuBarExtraStyle(.window)

        Settings { if let app = delegate.app { SettingsView(app: app).modifier(Windows(app: app)) } }
    }
}

/// The window of a Mac that was removed from the list closes itself.
private struct Removed: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Color.clear.onAppear { dismiss() } }
}

/// Lets the model open windows, which only a view can do.
private struct Windows: ViewModifier {
    let app: AppModel?
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { Self.connect(app, openWindow) }
    }

    static func connect(_ app: AppModel?, _ openWindow: OpenWindowAction) {
        app?.openViewer = {
            Delegate.comeForward()
            openWindow(id: "viewer", value: $0)
        }
        app?.openMain = {
            Delegate.comeForward()
            openWindow(id: "main")
        }
    }
}

struct AppCommands: Commands {
    let app: AppModel?
    @FocusedValue(\.viewing) private var viewing

    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // The menu is there without any window and without the item in the menu bar.
        let _ = Windows.connect(app, openWindow)
        CommandGroup(replacing: .newItem) {
            Button("Add Mac…") {
                app?.openMain()
                app?.sheet = .edit(nil)
            }
            .keyboardShortcut("n")
            if let count = app?.oldProfiles?.profiles.count, count > 0 {
                Button("Import from macrein…") {
                    app?.openMain()
                    app?.importOldProfiles()
                }
            }
        }
        CommandGroup(before: .sidebar) {
            ForEach(Array(AppModel.Section.allCases.enumerated()), id: \.element) { number, section in
                Button(section.title) {
                    app?.openMain()
                    app?.section = section
                }
                .keyboardShortcut(KeyEquivalent(Character("\(number + 1)")))
            }
            Divider()
        }
        CommandMenu("Keys") {
            if let viewing { KeysMenu(viewing: viewing).disabled(!viewing.mayChange) } else { Text("Open the window of a Mac first") }
        }
        CommandMenu("Clipboard") {
            if let viewing { ClipboardMenu(viewing: viewing).disabled(viewing.isForAgent) } else { Text("Open the window of a Mac first") }
        }
    }
}

extension FocusedValues {
    @Entry var viewing: Viewing?
}

struct StartProblem: View {
    let text: String?
    var body: some View {
        StateCard(symbol: "exclamationmark.triangle", color: Look.problem, title: "MacRein can’t read its data", text: text ?? "") {
            Button("Quit") { NSApp.terminate(nil) }
        }
        .frame(minWidth: 480, minHeight: 300)
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private(set) var app: AppModel?
    private(set) var problem: String?

    private var desk: RequestDesk?

    /// Started by a relay: no window, no icon in the Dock until there is a window.
    static let isInBackground = CommandLine.arguments.contains("--background")

    /// Only after something that the person has clicked.
    static func comeForward() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if Self.isInBackground { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let app else { return }
        let desk = RequestDesk(app: app)
        self.desk = desk
        app.answer = { desk.answer($0) }
        app.agents.listen()
        guard !Self.isTest else { return }
        UNUserNotificationCenter.current().delegate = self
        app.agents.hasAdded = { mac, client in Task { await Self.notify(mac.id, mac.profile.name, client) } }
    }

    func applicationDidBecomeActive(_ notification: Notification) { app?.becameActive() }

    // MARK: - Notifications

    /// macOS asks the person at the first one. Without a yes there is the mark in the list and in the menu bar.
    private static func notify(_ id: UUID, _ mac: String, _ client: String) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(client) added \(mac)"
        content.body = "AI access: Always. Click to review."
        content.userInfo = ["mac": id.uuidString]
        try? await center.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = (response.notification.request.content.userInfo["mac"] as? String).flatMap(UUID.init) else { return }
        await MainActor.run { app?.review(id) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { .banner }

    /// Agents and the menu bar go on without a window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    override init() {
        super.init()
        do { app = try Self.start() } catch { problem = error.localizedDescription }
    }

    /// With `MACREIN_HOME` nothing of the person's is read or written: the store
    /// is in memory, and the Keychain is left alone.
    private static let isTest = ProcessInfo.processInfo.environment["MACREIN_HOME"]?.isEmpty == false

    private static func start() throws -> AppModel {
        let store: (own: any ItemStore, shared: any ItemStore, note: String?) =
            if isTest { (MemoryItems(), MemoryItems(), "Test run: nothing is kept after you quit.") }
            else if hasKeychainGroup { (KeychainItems.own, KeychainItems.shared, nil) }
            else {
                (LoginKeychainItems(service: "MacRein.app development"), MemoryItems(),
                 "This build has no provisioning profile. Passwords are in the login Keychain, where other programs can ask for them.")
            }
        // In the sandbox the home folder is that of the container.
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir), isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        let folder = isTest ? ConfigFolder() : ConfigFolder(url: home.appendingPathComponent(".config/macrein", isDirectory: true))
        // A damaged file of 1.x must not keep the app from starting.
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = try? Import(folder: folder, passwords: isTest ? .none : .keychain)
        return AppModel(
            vault: try Vault(own: store.own, shared: store.shared),
            preferences: Preferences(isTest ? nil : .standard), storeNote: store.note,
            oldProfiles: old?.profiles.isEmpty == false ? old : nil,
            log: Activity(folder: isTest ? nil : support.appendingPathComponent("MacRein/Activity", isDirectory: true)), place: .shared())
    }

    private static var hasKeychainGroup: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) != nil
    }

    /// The other Macs should not see a broken connection.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app else { return .terminateNow }
        let agents = app.agents, working = agents.working
        if !working.isEmpty {
            let alert = NSAlert()
            alert.messageText = working.count == 1 ? "An agent is working on \(working[0].profile.name)" : "Agents are working on \(working.count) Macs"
            alert.informativeText = "If you quit now, their connections end. Their programs have to be restarted to use MacRein again."
            alert.addButton(withTitle: "Go On")
            alert.addButton(withTitle: "Quit")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        guard !working.isEmpty || !agents.clients.isEmpty || app.viewings.values.contains(where: \.isOpen) else { return .terminateNow }
        if app.viewings.values.contains(where: { $0.copies.contains { $0.state == .running } }) {
            let alert = NSAlert()
            alert.messageText = "Files are being copied"
            alert.informativeText = "If you quit now, they will not be whole."
            alert.addButton(withTitle: "Go On")
            alert.addButton(withTitle: "Quit")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        Task {
            await agents.endAll()
            await app.closeAll()
            try? await Task.sleep(for: .milliseconds(200))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        // After a start by a relay macOS does not open the window by itself.
        guard let app, !sender.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return true }
        app.openMain()
        return false
    }
}
