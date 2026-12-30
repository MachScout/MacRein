import AppKit
import Carbon.HIToolbox
import ScreenSharingCore
import SwiftUI

/// The question of *Ask every time*, over all windows. It never takes the
/// keyboard by itself, so nothing that is typed elsewhere can answer it.
@MainActor
final class RequestPanel: NSPanel {
    private let app: AppModel
    private let request: AgentRules.Request
    private var isReady = false
    /// A click that was meant for what was here before must not say yes.
    static let secondsUntilReady = 0.8

    init(app: AppModel, request: AgentRules.Request) {
        (self.app, self.request) = (app, request)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        (level, isFloatingPanel, hidesOnDeactivate, becomesKeyOnlyIfNeeded) = (.statusBar, true, false, true)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        (isOpaque, backgroundColor, hasShadow, isReleasedWhenClosed, animationBehavior) = (false, .clear, true, false, .none)
        title = request.credential == nil ? "An agent asks to connect" : "An agent asks to type a credential"
        draw()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.secondsUntilReady))
            self?.isReady = true
            self?.draw()
        }
    }

    private func draw() {
        let view = RequestView(app: app, request: request, isReady: isReady, hasKeyboard: isKeyWindow)
        if let host = contentView as? Host { host.rootView = view } else {
            let host = Host(rootView: view)
            // With another option its size is zero, and the panel can't be seen.
            host.sizingOptions = [.intrinsicContentSize]
            host.hasNewSize = { [weak self] in self?.place() }
            contentView = host
        }
        place()
    }

    /// The view changes its height by itself, as when it asks again.
    private final class Host: NSHostingView<RequestView> {
        var hasNewSize: () -> Void = {}
        override func invalidateIntrinsicContentSize() {
            super.invalidateIntrinsicContentSize()
            Task { hasNewSize() }
        }
    }

    /// Under the menu bar at the right, where the pointer is.
    private func place() {
        guard let content = contentView, let screen = screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }
        let size = content.fittingSize, area = screen.visibleFrame
        setFrame(NSRect(x: area.maxX - size.width - 12, y: area.maxY - size.height - 8, width: size.width, height: size.height), display: true)
    }

    func show() {
        place()
        orderFrontRegardless()
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: "\(app.agents.wish(request)) \(request.credential == nil ? "asks to connect to" : "is asked for on") \(app.connection(request.connection)?.profile.name ?? "a Mac")",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    // MARK: - Keyboard, only after the person has asked for it

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func becomeKey() { super.becomeKey(); draw() }
    override func resignKey() { super.resignKey(); draw() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool { answer(event) || super.performKeyEquivalent(with: event) }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, answer(event) { return }
        super.sendEvent(event)
    }

    /// Return alone does nothing: it is pressed too easily.
    private func answer(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !event.isARepeat else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (Int(event.keyCode), modifiers) {
        case (kVK_Escape, []): app.agents.answer(request, .deny)
        case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command): if isReady { app.agents.answer(request, .allow) }
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): break
        default: return false
        }
        return true
    }
}

/// Shows the first request that waits, and the shortcuts for agents.
@MainActor
final class RequestDesk {
    private let app: AppModel
    private(set) var panel: RequestPanel?
    private var shown: UUID?
    private let keys = HotKeys()

    init(app: AppModel) {
        self.app = app
        follow()
    }

    private func follow() {
        let (first, isWorking) = withObservationTracking {
            (app.agents.rules.requests.first, !app.agents.working.isEmpty)
        } onChange: { [weak self] in Task { @MainActor in self?.follow() } }
        if first?.id != shown {
            panel?.close()
            shown = first?.id
            panel = first.map { RequestPanel(app: app, request: $0) }
            panel?.show()
        }
        // Only while they are of use, so that others can have them.
        keys.set(kVK_ANSI_R, first == nil ? nil : { [weak self] in self?.panel?.makeKey() })
        let agents = app.agents
        keys.set(kVK_ANSI_P, isWorking ? { Task { await agents.pauseAll() } } : nil)
        keys.set(kVK_ANSI_Period, isWorking || first != nil ? { Task { await agents.stopAll() } } : nil)
    }

    func answer(_ request: AgentRules.Request) {
        guard request.id == shown else { return }
        panel?.show()
        panel?.makeKey()
    }
}

/// Control-Option-Command with a key, in all applications. This way needs no
/// right to watch the keyboard.
@MainActor
final class HotKeys {
    private var all: [UInt32: (key: EventHotKeyRef, action: () -> Void)] = [:]
    private var handler: EventHandlerRef?

    func set(_ code: Int, _ action: (() -> Void)?) {
        let code = UInt32(code)
        guard let action else {
            if let old = all.removeValue(forKey: code) { UnregisterEventHotKey(old.key) }
            return
        }
        if let old = all[code] { return all[code] = (old.key, action) }
        install()
        var key: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x4D52_4149, id: code)
        RegisterEventHotKey(code, UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &key)
        if let key { all[code] = (key, action) }
    }

    private func install() {
        guard handler == nil else { return }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let code = id.id, keys = Unmanaged<HotKeys>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { keys.all[code]?.action() }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}
