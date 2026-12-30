import Foundation
import MCP

/// The tools of `macrein` on its own: one agent, one connection at a time, and
/// profiles, keys and passwords where the command line keeps them.
@MainActor
public final class ScreenController: RemoteScreen {
    private let profiles: ProfileStore
    private let passwords: PasswordStore
    private let knownServers: KnownServers
    let session = RemoteSession()
    private let agent = UUID()

    public var profile: Profile? { session.profile }

    public init(folder: ConfigFolder, passwords: PasswordStore = PasswordStore()) {
        profiles = ProfileStore(folder: folder)
        knownServers = KnownServers(folder: folder)
        self.passwords = passwords
    }

    public func perform(_ command: Command) async throws -> CallTool.Result {
        switch command {
        case .connect(let name, let choice):
            try await session.connect(choice ?? .console) { [profiles, passwords, knownServers] in
                let profile = try profiles.profile(named: name)
                return .init(profile: profile, password: try passwords.password(for: profile)) {
                    try await knownServers.check(key: $0, for: profile)
                }
            }
            try session.agentJoins(agent)
            return try await session.perform(.status, for: agent)
        case .acceptKey(let name, let fingerprint):
            let profile = try profiles.profile(named: name)
            let key = try await ServerKey.fetch(from: profile)
            let isNew = try await knownServers.accept(key: key, for: profile, expecting: fingerprint)
            return .text(isNew
                ? "Saved. Connections to \(profile.server) are allowed with this key only."
                : "This key of \(profile.server) is accepted already.")
        case .disconnect:
            let name = profile?.name
            await disconnect()
            return .text(name.map { "Disconnected from \($0)." } ?? "There was no connection.")
        case .listConnections, .addConnection, .listCredentials, .typeCredential: throw ToolError("Only MacRein.app has this tool.")
        default: return try await session.perform(command, for: agent)
        }
    }

    public func disconnect() async { await session.disconnect() }
}
