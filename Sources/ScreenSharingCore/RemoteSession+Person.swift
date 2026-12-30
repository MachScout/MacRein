import CoreGraphics
import Foundation
import RFBProtocol
import rootshellVNC

/// What a person sees of a session and does with it. Each change of the remote
/// Mac needs control, and a Mac that is read-only takes none.
extension RemoteSession {
    /// Why there is no connection, as far as it helps to choose what to do next.
    public enum Failure: Equatable, Sendable {
        /// The check of the key said no. Whoever made the check knows why.
        case key
        case login
        /// Nothing answered, so no login has gone out.
        case noAnswer(String)
        /// The Mac took the login and then did not go on.
        case time
        case notSafe(String)
        case other(String)

        init(_ error: any Error, _ last: VNCProtocolError?, isKeyRefused: Bool, isKeyKnown: Bool, ranOutOfTime: Bool) {
            let text = error.localizedDescription
            self = switch last {
            case _ where isKeyRefused: .key
            case .encryptionRefused(let detail): .notSafe(detail)
            case .authenticationFailed: .login
            case _ where !isKeyKnown: .noAnswer(text)
            case _ where ranOutOfTime: .time
            default: .other(text)
            }
        }
    }

    /// The connection as the library has it now.
    public enum Link: Equatable, Sendable { case none, connecting, connected, reconnecting, lost(Failure) }

    public var link: Link {
        guard let session else { return .none }
        return switch session.connectionState {
        case .connected: .connected
        case .connecting: .connecting
        case .reconnecting: .reconnecting
        case .idle, .disconnecting, .disconnected: .lost(.other("The Mac closed the connection."))
        case .failed(let reason):
            .lost(Failure(ToolError(reason), session.lastError, isKeyRefused: false, isKeyKnown: true, ranOutOfTime: false))
        }
    }

    public var isEncrypted: Bool {
        session?.isStreamEncryptionVerified == true && session?.negotiatedContentEncryption.map { $0 != .none } == true
    }

    // MARK: - Picture

    /// Draws the live picture; give it a size with `setViewBounds`.
    public var renderer: StandardFramebufferLayerRenderer? { session?.standardFramebufferRenderer }
    public var screen: FramebufferSize {
        FramebufferSize(width: session?.framebufferWidth ?? 0, height: session?.framebufferHeight ?? 0)
    }
    /// The Mac sends the shape of its pointer, not a picture with it.
    public var cursor: (image: CGImage, hotSpot: CGPoint)? {
        session?.remoteCursor.map { ($0.image, CGPoint(x: $0.hotspotX, y: $0.hotspotY)) }
    }
    public var picture: CGImage? { isEncrypted ? session?.currentImage : nil }

    // MARK: - Input

    public var personMayAct: Bool {
        control == .person && wantedControl == .person && profile?.readOnly != true && (try? connected()) != nil
    }

    public func personKey(_ keysym: UInt32, down: Bool) {
        if personMayAct { send(key: keysym, down: down) }
    }

    public func personPointer(buttons: UInt8, x: UInt16, y: UInt16) {
        if personMayAct { send(buttons: buttons, x: x, y: y) }
    }

    public func personScroll(_ event: AppleScrollEvent) {
        if personMayAct { session?.sendScrollEvent(event) }
    }

    /// The window is no longer in front, so nobody would let go of what is down.
    public func personLetsGo() {
        if personMayAct { letGo() }
    }

    public func personPress(_ combination: KeyCombination) async throws {
        try checkPersonMayAct()
        letGo()
        try await press(combination, check: checkPersonMayAct)
    }

    /// Types a text as keys and stops when control is lost.
    public func personType(_ text: String) async throws {
        let keysyms = try Keysym.forText(text)
        letGo()
        for keysym in keysyms {
            try checkPersonMayAct()
            try Task.checkCancellation()
            send(key: keysym, down: true)
            await pause(8)
            // Whoever took control has let go of it, and may hold it now.
            try checkPersonMayAct()
            send(key: keysym, down: false)
            await pause(8)
        }
        try await flush(connected())
    }

    private func checkPersonMayAct() throws {
        _ = try connected()
        guard profile?.readOnly != true else { throw ToolError("This Mac is read-only.") }
        guard personMayAct else { throw ToolError("Take control first.") }
    }

    // MARK: - Clipboard

    public func personClipboard() async throws -> String { try await clipboardText() }

    public func personSetClipboard(_ text: String) async throws {
        try checkPersonMayAct()
        let session = try connected()
        session.sendClipboardText(text)
        try await flush(session)
    }

    // MARK: - Files

    public var transfers: [VNCFileTransfer] { session?.fileTransfers.transfers ?? [] }

    /// Paths of files that somebody copied with "Copy as Pathname".
    public func personCopiedFiles() async throws -> [String] {
        try RemotePaths.parse(try await clipboardText(), intoFolder: true)
    }

    public func personGets(_ paths: [String]) throws -> UUID {
        let files = try connected().fileTransfers
        guard files.canDownload else { throw ToolError("This Mac does not send files.") }
        try paths.forEach(RemotePaths.checkName)
        return files.startDownload(paths: paths)
    }

    /// Into a new folder, which only the user of the session can open.
    public func personSends(_ files: [URL]) throws -> (id: UUID, folder: String) {
        try checkPersonMayAct()
        let transfers = try connected().fileTransfers
        guard transfers.canUpload else { throw ToolError("This Mac does not take files.") }
        try files.forEach(LocalFiles.checkSource)
        let name = "macrein-\(UUID().uuidString.prefix(8))"
        return (transfers.upload(files, toRemoteFolder: Self.remoteFolder, newFolder: name), "\(Self.remoteFolder)/\(name)")
    }

    public func cancelTransfer(_ id: UUID) { session?.fileTransfers.cancel(id) }
    public func transferWasSaved(_ id: UUID) { session?.fileTransfers.downloadWasSaved(id) }
}
