import Foundation
import MCP

/// What the tools do to a remote screen. The real one is `ScreenController`.
@MainActor
public protocol RemoteScreen: AnyObject {
    /// The profile of the connection, also while it is being restored.
    var profile: Profile? { get }
    func perform(_ command: Command) async throws -> CallTool.Result
}

/// Checks a tool call and runs calls one after another.
@MainActor
public final class ToolService {
    private let screen: any RemoteScreen
    private var last: Task<Void, Never>?

    public init(screen: any RemoteScreen) { self.screen = screen }

    public func call(_ tool: String, _ arguments: [String: Value]) async -> CallTool.Result {
        let command: Command
        do { command = try Command(tool: tool, arguments: arguments) } catch { return Self.failure(error) }

        // A click must not get between the keys of a text of another call.
        let previous = last
        let task = Task { () -> CallTool.Result in
            await previous?.value
            do {
                if command.changesRemote, let profile = screen.profile, profile.readOnly {
                    throw ToolError("The profile \"\(profile.name)\" is read-only, so \(tool) is refused.")
                }
                return try await screen.perform(command)
            } catch {
                return Self.failure(error)
            }
        }
        last = Task { _ = await task.value }
        return await task.value
    }

    static func failure(_ error: any Error) -> CallTool.Result {
        .error((error as? LocalizedError)?.errorDescription ?? String(describing: error))
    }
}
