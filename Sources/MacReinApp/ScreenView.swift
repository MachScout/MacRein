import AppKit
import RFBProtocol
import ScreenSharingCore
import SwiftUI
import rootshellVNC

/// The picture of the other Mac. The library draws it, and this view turns
/// mouse and keyboard into input, for which the library has nothing on macOS.
struct ScreenView: NSViewRepresentable {
    let viewing: Viewing
    var agentName = ""

    func makeNSView(context: Context) -> ScreenNSView { ScreenNSView(viewing) }

    func updateNSView(_ view: ScreenNSView, context: Context) {
        view.update(
            renderer: viewing.session.renderer, screen: viewing.session.screen, size: viewing.pictureSize,
            cursor: viewing.session.cursor, mayAct: viewing.session.control == .person, hasKeyboard: viewing.hasKeyboard)
        view.show(viewing.isForAgent ? viewing.agentPlace : nil, of: agentName)
    }
}

@MainActor
final class ScreenNSView: NSView {
    private let viewing: Viewing
    private var renderer: StandardFramebufferLayerRenderer?
    /// Holds the layer of the renderer, which goes back to its own origin with each picture.
    private let holder = CALayer()
    private var viewport = Viewport()
    private var keyboard = Keyboard()
    private var buttons: UInt8 = 0
    private var remoteCursor: (image: CGImage, hotSpot: CGPoint)?
    private var mayAct = false
    private var observers: [NSObjectProtocol] = []
    /// Where the agent has clicked. Only here, not on the other Mac.
    private let mark = AgentMark()
    private var markPlace: PixelPoint?

    init(_ viewing: Viewing) {
        self.viewing = viewing
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(holder)
        layer?.addSublayer(mark.layer)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Screen of \(viewing.name)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(
        renderer: StandardFramebufferLayerRenderer?, screen: FramebufferSize, size: PictureSize,
        cursor: (image: CGImage, hotSpot: CGPoint)?, mayAct: Bool, hasKeyboard: Bool
    ) {
        if renderer !== self.renderer {
            self.renderer?.containerLayer.removeFromSuperlayer()
            self.renderer = renderer
            if let renderer { holder.addSublayer(renderer.containerLayer) }
        }
        (viewport.screen, viewport.size) = (screen, size)
        remoteCursor = cursor
        // The session has let go of everything when control changed.
        if mayAct != self.mayAct { keyboard.forget(); buttons = 0 }
        self.mayAct = mayAct
        if !hasKeyboard { letGo() }
        place()
        window?.invalidateCursorRects(for: self)
    }

    func show(_ place: PixelPoint?, of agent: String) {
        markPlace = place
        mark.set(agent, scale: window?.backingScaleFactor ?? 2)
        self.place()
    }

    // MARK: - Layout

    private func place() {
        viewport.view = bounds.size
        viewport.pixels = window?.backingScaleFactor ?? 2
        guard let renderer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let picture = viewport.picture
        renderer.setPixelScale(viewport.pixels)
        renderer.setViewBounds(CGRect(origin: .zero, size: picture.size))
        holder.frame = picture
        mark.layer.isHidden = markPlace == nil
        if let markPlace {
            mark.layer.position = CGPoint(
                x: picture.minX + (CGFloat(markPlace.x) + 0.5) * viewport.scale, y: picture.minY + (CGFloat(markPlace.y) + 0.5) * viewport.scale)
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        place()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        place()
    }

    override func resetCursorRects() {
        guard mayAct, let remoteCursor else { return }
        let scale = viewport.scale
        let size = NSSize(width: CGFloat(remoteCursor.image.width) * scale, height: CGFloat(remoteCursor.image.height) * scale)
        guard size.width >= 1, size.height >= 1 else { return }
        let cursor = NSCursor(
            image: NSImage(cgImage: remoteCursor.image, size: size),
            hotSpot: NSPoint(x: remoteCursor.hotSpot.x * scale, y: remoteCursor.hotSpot.y * scale))
        addCursorRect(viewport.picture.intersection(bounds), cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: - Focus

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return letGo() }
        window.makeFirstResponder(self)
        observers = [NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.letGo() } }]
    }

    override func resignFirstResponder() -> Bool {
        letGo()
        return super.resignFirstResponder()
    }

    /// Whoever has the keyboard next does not send the ends of these keys.
    private func letGo() {
        keyboard.forget()
        buttons = 0
        viewing.session.personLetsGo()
    }

    // MARK: - Keyboard

    private var takesKeys: Bool { mayAct && viewing.hasKeyboard && window?.firstResponder === self }

    private func send(_ steps: [Keyboard.Step]) { for step in steps { viewing.session.personKey(step.key, down: step.down) } }

    override func keyDown(with event: NSEvent) {
        guard takesKeys else { return super.keyDown(with: event) }
        send(keyboard.press(event.keyCode, event.modifierFlags))
    }

    override func keyUp(with event: NSEvent) { send(keyboard.release(event.keyCode)) }

    override func flagsChanged(with event: NSEvent) {
        if takesKeys { send(keyboard.change(to: event.modifierFlags)) }
    }

    /// Comes before the menus, so command-W closes a window there and not this one.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.isKeyWindow == true else { return super.performKeyEquivalent(with: event) }
        return shortcut(event) || super.performKeyEquivalent(with: event)
    }

    /// The same shortcut gives the keyboard back, so nobody needs a mouse for it.
    func shortcut(_ event: NSEvent) -> Bool {
        guard takesKeys else {
            guard mayAct, OwnShortcut(event.keyCode, event.modifierFlags) == .releaseKeyboard else { return false }
            window?.makeFirstResponder(self)
            viewing.hasKeyboard = true
            return true
        }
        switch OwnShortcut(event.keyCode, event.modifierFlags) {
        case .getText: viewing.getText()
        case .sendText: viewing.sendText()
        case .releaseKeyboard: viewing.hasKeyboard = false
        case nil: send(keyboard.press(event.keyCode, event.modifierFlags))
        }
        return true
    }

    // MARK: - Mouse

    private func pointer(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if viewport.size == .actual {
            viewport.pointer = point
            place()
        }
        guard let pixel = viewport.pixel(at: point) else { return }
        viewing.session.personPointer(buttons: buttons, x: pixel.x, y: pixel.y)
    }

    private func press(_ button: MouseButton, _ event: NSEvent) {
        window?.makeFirstResponder(self)
        let wasReleased = !viewing.hasKeyboard
        viewing.hasKeyboard = true
        // The click that takes the keyboard back is not one for the other Mac.
        guard mayAct, !wasReleased else { return }
        buttons |= button.mask
        pointer(event)
    }

    private func release(_ button: MouseButton, _ event: NSEvent) {
        guard buttons & button.mask != 0 else { return }
        buttons &= ~button.mask
        pointer(event)
    }

    override func mouseDown(with event: NSEvent) { press(.left, event) }
    override func mouseUp(with event: NSEvent) { release(.left, event) }
    override func rightMouseDown(with event: NSEvent) { press(.right, event) }
    override func rightMouseUp(with event: NSEvent) { release(.right, event) }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { press(.middle, event) } }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { release(.middle, event) } }
    override func mouseMoved(with event: NSEvent) { pointer(event) }
    override func mouseDragged(with event: NSEvent) { pointer(event) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event) }
    override func otherMouseDragged(with event: NSEvent) { pointer(event) }

    override func scrollWheel(with event: NSEvent) {
        guard let source = event.cgEvent, let pixel = viewport.pixel(at: convert(event.locationInWindow, from: nil)) else { return }
        viewing.session.personScroll(AppleScrollEvent(source, x: pixel.x, y: pixel.y))
    }

    // MARK: - Files

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        viewing.mayChange && !files(sender).isEmpty ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        viewing.send(files(sender))
        return true
    }
}

/// A ring with the name of the agent. The position of its layer is the point.
@MainActor
private final class AgentMark {
    let layer = CALayer()
    private let ring = CAShapeLayer(), tag = CATextLayer()
    private static let font = NSFont.systemFont(ofSize: 11, weight: .medium)

    init() {
        let color = NSColor(Look.agentFill)
        ring.path = CGPath(ellipseIn: CGRect(x: -12, y: -12, width: 24, height: 24), transform: nil)
        (ring.fillColor, ring.strokeColor, ring.lineWidth) = (color.withAlphaComponent(0.25).cgColor, color.cgColor, 2)
        (tag.backgroundColor, tag.foregroundColor, tag.cornerRadius) = (color.cgColor, NSColor.white.cgColor, 4)
        (tag.font, tag.fontSize, tag.alignmentMode, tag.truncationMode) = (Self.font, 11, .center, .end)
        layer.addSublayer(ring)
        layer.addSublayer(tag)
    }

    func set(_ name: String, scale: CGFloat) {
        guard tag.string as? String != name || tag.contentsScale != scale else { return }
        (tag.string, tag.contentsScale, tag.isHidden) = (name, scale, name.isEmpty)
        let width = (name as NSString).size(withAttributes: [.font: Self.font]).width
        tag.frame = CGRect(x: 14, y: 10, width: min(180, width + 12), height: 16)
    }
}

extension AppleScrollEvent {
    /// The fields as macOS has them, so that the other Mac scrolls as this one would.
    init(_ event: CGEvent, x: UInt16, y: UInt16) {
        func field(_ field: CGEventField) -> Int64 { event.getIntegerValueField(field) }
        func fixed(_ field: CGEventField) -> Int32 { Int32(clamping: Int64(event.getDoubleValueField(field) * 65536)) }
        self.init(
            deltaX: Int16(clamping: field(.scrollWheelEventDeltaAxis2)), deltaY: Int16(clamping: field(.scrollWheelEventDeltaAxis1)),
            fixedDeltaX: fixed(.scrollWheelEventFixedPtDeltaAxis2), fixedDeltaY: fixed(.scrollWheelEventFixedPtDeltaAxis1),
            pointDeltaX: Int32(clamping: field(.scrollWheelEventPointDeltaAxis2)),
            pointDeltaY: Int32(clamping: field(.scrollWheelEventPointDeltaAxis1)),
            scrollPhase: Phase(rawValue: UInt32(clamping: field(.scrollWheelEventScrollPhase))),
            momentumPhase: MomentumPhase(rawValue: UInt32(clamping: field(.scrollWheelEventMomentumPhase))) ?? .none,
            scrollCount: UInt32(clamping: max(1, field(.scrollWheelEventScrollCount))),
            flags: field(.scrollWheelEventIsContinuous) != 0 ? .continuous : [], x: x, y: y)
    }
}
