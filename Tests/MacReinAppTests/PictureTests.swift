import AppKit
@testable import ScreenSharingCore
import SwiftUI
import Testing
@testable import MacReinApp

/// Draws each screen with invented Macs, in light and dark, to look at them.
/// Off, unless `MACREIN_PICTURES` names a folder. No window comes to the screen.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MACREIN_PICTURES"] != nil)) struct PictureTests {
    private let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MACREIN_PICTURES"] ?? "/dev/null")
    private static let key = "SHA256:q7VdaLxNbmTecRk4dpZ0ceYw9HfbJ3sgUa6FhoE5giM="
    private static let otherKey = "SHA256:Zt4mWc8RrPq1xKs6Yb0uHn3vJd7LgAe5TfQi9oNkC2w="

    private func draw(_ name: String, _ size: CGSize?, _ view: some View, isWindow: Bool = true) async throws {
        for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: AnyView(view.environment(\.controlActiveState, .key)))
            if isWindow { host.sceneBridgingOptions = [.toolbars, .title] }
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size ?? host.fittingSize),
                styleMask: isWindow ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: look)
            window.backgroundColor = .windowBackgroundColor
            window.contentView = host
            window.setContentSize(size ?? host.fittingSize)
            for _ in 0..<12 {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(60))
            }
            let whole = try #require(isWindow ? host.superview : host)
            let scale = 2
            let picture = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(whole.bounds.width) * scale, pixelsHigh: Int(whole.bounds.height) * scale,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            picture.size = whole.bounds.size
            window.appearance?.performAsCurrentDrawingAppearance {
                let context = NSGraphicsContext(bitmapImageRep: picture)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                NSColor.windowBackgroundColor.setFill()
                whole.bounds.fill()
                NSGraphicsContext.restoreGraphicsState()
                whole.cacheDisplay(in: whole.bounds, to: picture)
                // The material behind a sidebar is made by the window server, which has no part in this.
                for list in Self.views(NSTableView.self, in: whole) where whole.bounds.width > 900 && list.bounds.width < 260 {
                    // The selection is drawn by hand below: the tint would make it black.
                    let selected = list.selectedRowIndexes.map { list.convert(list.rect(ofRow: $0), to: whole) }
                    list.selectionHighlightStyle = .none
                    guard let part = list.bitmapImageRepForCachingDisplay(in: list.bounds) else { continue }
                    list.cacheDisplay(in: list.bounds, to: part)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    var place = list.convert(list.bounds, to: whole)
                    if whole.isFlipped { place.origin.y = whole.bounds.height - place.maxY }
                    let side = NSRect(x: 0, y: 0, width: place.maxX, height: whole.bounds.height - 44)
                    NSColor.underPageBackgroundColor.withAlphaComponent(1).setFill()
                    // Below is what stays there: agents and settings.
                    let bottom = list.enclosingScrollView?.contentInsets.bottom ?? 40
                    side.intersection(NSRect(x: 0, y: bottom, width: side.width, height: side.height - bottom)).fill()
                    for var row in selected {
                        if whole.isFlipped { row.origin.y = whole.bounds.height - row.maxY }
                        NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
                        NSBezierPath(roundedRect: row.insetBy(dx: 10, dy: 0), xRadius: 6, yRadius: 6).fill()
                    }
                    // Its text is black here in both looks, and gets its color from the material.
                    let tint = NSImage(size: part.size, flipped: false) { rect in
                        part.draw(in: rect)
                        NSColor.labelColor.setFill()
                        rect.fill(using: .sourceAtop)
                        return true
                    }
                    tint.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
            let data = try #require(picture.representation(using: .png, properties: [:]))
            try data.write(to: folder.appendingPathComponent("\(name)-\(suffix).png"))
            window.close()
        }
    }

    private static func views<V: NSView>(_ kind: V.Type, in view: NSView) -> [V] {
        ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }

    /// A desk that nobody has: a gradient, a menu bar, two windows and a dock.
    private static func desk(_ width: Int, _ height: Int) -> Data {
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            let colors = [CGColor(srgbRed: 0.16, green: 0.32, blue: 0.62, alpha: 1), CGColor(srgbRed: 0.72, green: 0.48, blue: 0.62, alpha: 1)]
            context.drawLinearGradient(
                CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!, start: .zero, end: CGPoint(x: width, y: height), options: [])
            func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ gray: Double, _ alpha: Double = 1) {
                context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: alpha))
                context.addPath(CGPath(
                    roundedRect: CGRect(x: x * Double(width), y: y * Double(height), width: w * Double(width), height: h * Double(height)),
                    cornerWidth: 6, cornerHeight: 6, transform: nil))
                context.fillPath()
            }
            box(0, 0.97, 1, 0.03, 1, 0.7)
            box(0.12, 0.3, 0.5, 0.55, 0.97)
            box(0.12, 0.8, 0.5, 0.05, 0.86)
            for line in 0..<9 { box(0.15, 0.74 - Double(line) * 0.045, 0.2 + Double(line * 7 % 5) * 0.05, 0.015, 0.75) }
            box(0.5, 0.18, 0.38, 0.42, 0.13)
            for line in 0..<6 { box(0.52, 0.52 - Double(line) * 0.045, 0.1 + Double(line * 3 % 4) * 0.05, 0.015, 0.6) }
            box(0.3, 0.02, 0.4, 0.08, 1, 0.5)
        }
        return bytes
    }

    private func many() throws -> (app: AppModel, ids: [String: UUID]) {
        var all = [
            mac("Studio", host: "studio.local", key: Self.key), mac("Build mini", host: "10.0.0.12", user: "builder", key: Self.key),
            mac("Test bench", host: "bench.local", key: Self.key), mac("Old laptop", host: "laptop.local", key: Self.key),
        ]
        (all[1].access, all[1].profile.readOnly, all[2].access) = (.ask, true, .always)
        all[0].lastUsed = Date()
        all[1].lastUsed = Date() - 90_000
        all[2].lastUsed = Date() - 400_000
        all[2].forgetKey()
        all[2].acceptKey(Self.key, isCompared: false)
        let app = try model(all)
        app.keyChanged(all[3].id, offered: Self.otherKey)
        return (app, Dictionary(uniqueKeysWithValues: all.map { ($0.profile.name, $0.id) }))
    }

    @Test func listAndSheets() async throws {
        let size = CGSize(width: 1000, height: 560)
        let folder = ConfigFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent("macrein-picture-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        for name in ["one", "two", "three"] { try ProfileStore(folder: folder).save(Profile(name: name, host: "\(name).local", user: "me")) }
        try await draw("01-first-start", size, MainView(app: try model(old: Import(folder: folder, passwords: .none))))

        let (app, ids) = try many()
        let studio = app.viewing(ids["Studio"]!)
        studio.phase = .connected(since: Date() - 1500)
        try await draw("02-connections", size, MainView(app: app))

        try await draw("03-add", nil, EditView(app: app, old: nil), isWindow: false)
        try await draw("03-edit", nil, EditView(app: app, old: app.connection(ids["Build mini"])), isWindow: false)
        let new = mac("New mini", host: "new-mini.local", key: nil)
        try await draw("04-key-to-compare", nil, CompareKeyView(app: app, connection: new, offer: .key(Self.key)), isWindow: false)
        try await draw("04-key-same", nil, CompareKeyView(app: app, connection: new, offer: .key(Self.key), pasted: Self.key), isWindow: false)
        try await draw("04-key-other", nil, CompareKeyView(app: app, connection: new, offer: .key(Self.key), pasted: Self.otherKey), isWindow: false)
        try await draw("04-no-key", nil, CompareKeyView(app: app, connection: new, offer: .none("Connection refused")), isWindow: false)
        try await draw("05-key-changed", nil, KeyChangedView(
            app: app, connection: app.connection(ids["Old laptop"])!, offered: Self.otherKey) {}, isWindow: false)
        try await draw("17-accepted-keys", nil, AcceptedKeysView(app: app), isWindow: false)
        for (name, tab) in [("general", SettingsView.Tab.general), ("viewer", .viewer), ("agents", .agents)] {
            try await draw("17-settings-\(name)", nil, SettingsView(app: app, tab: tab), isWindow: false)
        }
    }

    @Test func viewerAndFiles() async throws {
        let (width, height) = (1440, 900)
        let mac = try LocalMac(.shows(width: width, height: height, pixels: Self.desk(width, height)))
        defer { mac.stop() }
        let app = try many().app
        var connection = MacReinAppTests.mac("Mac mini", host: "127.0.0.1", password: "secret", key: KnownServers.fingerprint(ofKey: mac.publicKey))
        connection.profile.port = mac.port
        try app.vault.save(connection)
        let viewing = app.viewing(connection.id)
        viewing.connect()
        for _ in 0..<1500 where viewing.session.picture == nil { try await Task.sleep(for: .milliseconds(20)) }
        // The invented Mac has an ordinary address for the picture.
        for _ in 0..<100 where viewing.session.control != .person { try await Task.sleep(for: .milliseconds(20)) }
        var shown = try #require(app.connection(connection.id))
        shown.profile = Profile(name: "Mac mini", host: "mini.local", user: "tester")
        try app.vault.save(shown)
        let size = CGSize(width: 1180, height: 780)
        try await draw("06-viewer", size, ViewerView(app: app, viewing: viewing))
        viewing.hasKeyboard = false
        viewing.show("Your text is on the clipboard of Mac mini.")
        try await draw("06-viewer-keyboard-released", size, ViewerView(app: app, viewing: viewing))

        let get = FileCopy(.get(["/a/Report.pdf", "/a/Data.csv"]), from: "Mac mini", to: "Downloads")
        (get.done, get.total) = (31_000_000, 84_000_000)
        let sent = FileCopy(.send([URL(fileURLWithPath: "/a/Build.zip")]), from: "", to: "Mac mini")
        (sent.state, sent.done, sent.total, sent.folder) = (.done, 12_400_000, 12_400_000, "/private/tmp/macrein-1A2B3C4D")
        let broken = FileCopy(.get(["/a/Movie.mov"]), from: "Mac mini", to: "Downloads")
        (broken.state, broken.done) = (.failed("No data for 60 seconds. The last file may not be whole. It can’t be continued."), 512_000_000)
        viewing.copies = [get, sent, broken]
        try await draw("07-files", nil, FilesView(app: app, viewing: viewing, copied: .files(["/a/Notes.txt", "/a/Plan.key"])), isWindow: false)
        viewing.copies = []
        try await draw("07-files-none", nil, FilesView(app: app, viewing: viewing, copied: .none(
            "No files are copied on Mac mini. Select them there in Finder and press ⌥⌘C, not ⌘C.")), isWindow: false)
        await app.closeAll()
    }

    @Test func states() async throws {
        let (app, ids) = try many()
        let viewing = app.viewing(ids["Studio"]!), size = CGSize(width: 760, height: 480)
        let phases: [(String, Viewing.Phase)] = [
            ("connecting", .connecting(since: Date())), ("no-password", .needsPassword), ("key-changed", .keyChanged(offered: Self.otherKey)),
            ("login-refused", .failed(.login)), ("no-answer", .failed(.noAnswer("Connection refused"))),
            ("no-local-network", .failed(.noAnswer("Timed out"))), ("nobody-let-you-in", .failed(.time)),
            ("not-safe", .failed(.notSafe("the Mac offered no encryption"))),
        ]
        for (name, phase) in phases {
            viewing.phase = phase
            try await draw("08-\(name)", size, ViewerView(app: app, viewing: viewing))
        }
        // This one needs a Mac that has taken the login.
        let mac = try LocalMac(.waits)
        defer { mac.stop() }
        var connection = try #require(app.connection(ids["Test bench"]))
        connection.profile = Profile(name: "Test bench", host: "127.0.0.1", port: mac.port, user: "tester")
        connection.password = Secret("secret")
        connection.acceptKey(KnownServers.fingerprint(ofKey: mac.publicKey), isCompared: true)
        try app.vault.save(connection)
        let waiting = app.viewing(connection.id)
        waiting.connect()
        for _ in 0..<500 where !waiting.session.isKeyChecked { try await Task.sleep(for: .milliseconds(20)) }
        waiting.phase = .connecting(since: Date() - 31)
        try await draw("08-another-user", size, ViewerView(app: app, viewing: waiting))
        await app.closeAll()
    }

    @Test func agents() async throws {
        let (width, height) = (1440, 900), place = AgentPlace.test()
        let mac = try LocalMac(.shows(width: width, height: height, pixels: Self.desk(width, height)))
        defer {
            mac.stop()
            try? FileManager.default.removeItem(at: place.folder)
        }
        let vault = try many().app.vault
        var settings = vault.settings
        settings.areAgentsOn = true
        try vault.save(settings)
        var mini = MacReinAppTests.mac("Mac mini", host: "127.0.0.1", password: "secret", key: KnownServers.fingerprint(ofKey: mac.publicKey))
        (mini.profile.port, mini.access) = (mac.port, .always)
        try vault.save(mini)
        let app = AppModel(vault: vault, preferences: Preferences(nil), log: Activity(folder: nil), place: place)
        app.agents.listen(check: { _ in })
        app.showsThumbnails = true
        let relay = "/Applications/MacRein.app/Contents/Helpers/macrein"
        app.section = .agents
        try await draw("12-agent-access", CGSize(width: 1000, height: 760), MainView(app: app))
        try await draw("12-agent-access-detail", CGSize(width: 760, height: 760), AgentAccessView(app: app, relay: relay))
        let old = "{\n  \"mcpServers\": {\n    \"macrein\": {\n      \"command\": \"/usr/local/bin/macrein\"\n    }\n  }\n}\n"
        for client in ClientApp.allCases {
            let change = try client.change(client == .claudeCode ? old : "model = \"x\"\n", relay: relay)
            try await draw("12-change-\(client)", nil, ClientSettingsView(app: app, client: client, relay: relay, change: change), isWindow: false)
        }

        app.section = .connections
        let one = await TestAgent("claude-code", at: place), two = await TestAgent("codex-mcp-client", at: place)
        #expect(await one.call("connect", ["profile": "Mac mini"]).isError == false)
        var shown = try #require(app.connection(mini.id))
        shown.profile = Profile(name: "Mac mini", host: "mini.local", user: "tester")
        try app.vault.save(shown)
        let viewing = app.viewing(mini.id)
        for _ in 0..<500 where viewing.session.picture == nil { try await Task.sleep(for: .milliseconds(20)) }
        _ = await one.call("type_text", ["text": "hello"])
        _ = await one.call("key", ["keys": "cmd+s"])
        _ = await one.call("click", ["x": 700, "y": 420])
        async let asked = two.call("connect", ["profile": "Build mini"])
        for _ in 0..<500 where app.agents.rules.requests.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let request = try #require(app.agents.rules.requests.first)

        let list = CGSize(width: 1000, height: 620), window = CGSize(width: 1180, height: 780)
        try await draw("02-connections-agents", list, MainView(app: app))
        try await draw("09-question", nil, RequestView(app: app, request: request, isReady: true, hasKeyboard: true), isWindow: false)
        try await draw("09-question-too-early", nil, RequestView(app: app, request: request, isReady: false, hasKeyboard: false), isWindow: false)
        try await draw("09-always", nil, RequestView(app: app, request: request, isReady: true, hasKeyboard: true, doubt: .always), isWindow: false)
        try await draw("09-never", nil, RequestView(app: app, request: request, isReady: true, hasKeyboard: true, doubt: .never), isWindow: false)
        try await draw("11-menu-bar", nil, MenuBarView(app: app) { _ in }, isWindow: false)
        app.agents.answer(request, .deny)
        _ = await asked

        app.connect(mini.id)
        for _ in 0..<500 where viewing.phase == .closed { try await Task.sleep(for: .milliseconds(20)) }
        async let click = one.call("click", ["x": 300, "y": 420])
        _ = await click
        try await draw("10-watch", window, ViewerView(app: app, viewing: viewing))
        await app.agents.takeControl(mini.id)
        try await draw("20-you-have-control", window, ViewerView(app: app, viewing: viewing))
        await app.agents.pause(mini.id)
        try await draw("20-paused", window, ViewerView(app: app, viewing: viewing))
        await app.agents.stop(mini.id)
        try await draw("20-stopped", window, ViewerView(app: app, viewing: viewing))
        try await draw("02-connections-stopped", list, MainView(app: app))
        app.section = .activity
        try await draw("16-activity", CGSize(width: 1100, height: 640), MainView(app: app))
        await app.agents.endAll()
        await app.closeAll()
    }

    @Test func credentials() async throws {
        let (app, ids) = try many()
        app.section = .credentials
        let size = CGSize(width: 1000, height: 560)
        try await draw("13-no-credentials", size, MainView(app: app))
        var settings = app.vault.settings
        settings.areAgentsOn = true
        try app.vault.save(settings)

        let added = try app.agents.rules.add(
            Profile(name: "sandbox-vm", host: "192.168.64.15", user: "dev"), password: Secret("x"), by: "Claude Code")
        _ = try app.agents.rules.acceptKey(Data("sandbox".utf8), of: "sandbox-vm", expecting: KnownServers.fingerprint(ofKey: Data("sandbox".utf8)))
        let studio = ids["Studio"]!, bench = ids["Test bench"]!
        func add(_ name: String, _ note: String, _ user: String, _ macs: Set<UUID>, asks: Bool, isOn: Bool, used: Date?, isShared: Bool = false) throws -> Credential {
            let credential = Credential(name: name, note: note, userName: user, value: Secret("x"))
            try app.vault.save(credential, isShared: isShared)
            var rules = CredentialRules(connections: macs, asksEachTime: asks, isOn: isOn)
            rules.lastUsed = used
            try app.vault.save(rules, for: credential.id)
            return credential
        }
        let admin = try add("Test admin", "Local administrator for installers", "tester", [bench, studio], asks: false, isOn: true, used: Date())
        let staging = try add("Staging login", "Web app on the staging server", "qa@example.com", [bench], asks: true, isOn: true, used: Date() - 90_000)
        _ = try add("Disk image", "Opens the encrypted test image", "", [bench], asks: false, isOn: false, used: nil)
        _ = try add("Lab account", "From another app", "lab", [], asks: true, isOn: false, used: nil, isShared: true)
        try await draw("13-credentials", size, MainView(app: app))
        var draft = CredentialDraft()
        try await draw("14-add-empty", nil, CredentialEditView(app: app, old: nil), isWindow: false)
        (draft.name, draft.note, draft.userName, draft.value) = ("Test admin 2", "Local administrator for installers", "tester", "hidden")
        (draft.rules.connections, draft.rules.asksEachTime) = ([bench], true)
        try await draw("14-add", nil, CredentialEditView(app: app, old: nil, draft: draft), isWindow: false)
        try await draw("14-edit", nil, CredentialEditView(app: app, old: admin), isWindow: false)

        app.section = .connections
        try await draw("15-list", size, MainView(app: app))
        try await draw("15-review", nil, ReviewView(app: app, connection: #require(app.connection(added.id))), isWindow: false)
        try await draw("15-menu-bar", nil, MenuBarView(app: app) { _ in }, isWindow: false)
        // The same Mac as one that asks.
        var other = try #require(app.connection(ids["Build mini"]!))
        other.forgetKey()
        other.acceptKey(KnownServers.fingerprint(ofKey: Data("sandbox".utf8)), isCompared: true)
        try app.vault.save(other)
        try await draw("15-list-same-key", size, MainView(app: app))
        try await draw("15-review-same-key", nil, ReviewView(app: app, connection: #require(app.connection(added.id))), isWindow: false)
        let request = AgentRules.Request(client: .init(name: "Claude Code"), connection: bench, credential: staging.id)
        try await draw("09-question-credential", nil, RequestView(app: app, request: request, isReady: true, hasKeyboard: true), isWindow: false)
        try await draw("09-question-can-type", nil, RequestView(
            app: app, request: AgentRules.Request(client: .init(name: "Claude Code"), connection: bench), isReady: true, hasKeyboard: true), isWindow: false)
        app.section = .agents
        try await draw("12-rules", CGSize(width: 1000, height: 860), MainView(app: app))
    }
}
