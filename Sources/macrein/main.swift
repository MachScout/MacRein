import AppKit
import MCP
import ScreenSharingCore

let version = "2.0.0"
let usage = """
    MacRein: an MCP server for the Screen Sharing built into macOS.

    macrein                       serve MCP on standard input and output
    macrein profile list
    macrein profile add <name> --host <host> --user <user> [--port <port>] [--read-only]
    macrein profile remove <name>
    macrein password set <profile> [--stdin]
    macrein password delete <profile>
    macrein trust fetch <profile>      print the key the server offers now, without trusting it
    macrein trust accept <profile>     compare and trust that key; asks in the terminal
    macrein trust show <profile>
    macrein trust forget <profile>

    """

func fail(_ error: any Error) -> Never {
    let text = (error as? LocalizedError)?.errorDescription ?? "\(error)"
    FileHandle.standardError.write(Data("macrein: \(text)\n".utf8))
    exit(1)
}

/// Asks in the terminal without showing what is typed.
func askPassword(_ prompt: String) throws -> String {
    var buffer = [CChar](repeating: 0, count: 256)
    defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
    guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
        throw ToolError("There is no terminal to ask for the password in.")
    }
    return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// Shows the key and takes the answer in the terminal itself, not on standard
/// input or output, so that nobody confirms what they did not see.
func askToTrust(_ fingerprint: String, _ profile: Profile) throws -> Bool {
    let prompt = """
        Server:      \(profile.server)
        Fingerprint: \(fingerprint)

        This key came from whoever answers at this address now. That can be another machine in place of the Mac.
        Compare it first. This prints the fingerprint in a terminal of the Mac itself, after SHA256: here:

        \(KnownServers.commandOnTheMac)

        If it differs, do not accept.

        Type yes to trust this key:\u{20}
        """
    var buffer = [CChar](repeating: 0, count: 16)
    guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY | RPP_ECHO_ON) != nil else {
        throw noTerminal
    }
    return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == "yes"
}

let noTerminal = ToolError(
    "This command asks in a terminal and takes no answer from a pipe. Nothing was saved. Agents use the tool accept_key.")

func runCommand(_ arguments: [String]) async throws {
    let folder = ConfigFolder()
    let profiles = ProfileStore(folder: folder)
    let passwords = PasswordStore()

    switch (arguments.first, arguments.dropFirst().first, Array(arguments.dropFirst(2))) {
    case ("profile", "list", let rest) where rest.isEmpty:
        for profile in try profiles.load() {
            print("\(profile.name)\t\(profile.keychainAccount)\(profile.readOnly ? "\tread-only" : "")")
        }
    case ("profile", "add", var rest) where !rest.isEmpty:
        let name = rest.removeFirst()
        var options: [String: String] = [:]
        var readOnly = false
        while !rest.isEmpty {
            let option = rest.removeFirst()
            if option == "--read-only" { readOnly = true; continue }
            guard ["--host", "--user", "--port"].contains(option), !rest.isEmpty else {
                throw ToolError("Unknown or unfinished option \(option).\n\n\(usage)")
            }
            options[option] = rest.removeFirst()
        }
        guard let host = options["--host"], let user = options["--user"],
              let port = UInt16(options["--port"] ?? "5900") else {
            throw ToolError("A profile needs --host and --user, and a port from 1 to 65535.")
        }
        try profiles.save(Profile(name: name, host: host, port: port, user: user, readOnly: readOnly))
        print("Saved \(name) in \(folder.profilesFile.path)")
    case ("profile", "remove", let rest) where rest.count == 1:
        let profile = try profiles.profile(named: rest[0])
        try profiles.remove(named: rest[0])
        // Another profile may use the same account.
        if try !profiles.load().contains(where: { $0.keychainAccount == profile.keychainAccount }) {
            try passwords.delete(for: profile)
        }
    case ("password", "set", let rest) where rest.count == 1 || (rest.count == 2 && rest[1] == "--stdin"):
        let profile = try profiles.profile(named: rest[0])
        let password: String
        if rest.count == 2 {
            guard let line = readLine(strippingNewline: true) else { throw ToolError("Standard input is empty.") }
            password = line
        } else {
            password = try askPassword("Password for \(profile.keychainAccount): ")
        }
        try passwords.set(password, for: profile)
        print("Saved in the login Keychain for \(profile.keychainAccount)")
    case ("password", "delete", let rest) where rest.count == 1:
        try passwords.delete(for: profiles.profile(named: rest[0]))
    case ("trust", "fetch", let rest) where rest.count == 1:
        let profile = try profiles.profile(named: rest[0])
        let key = try await ServerKey.fetch(from: profile)
        print("""
            Server:      \(profile.server)
            Fingerprint: \(KnownServers.fingerprint(ofKey: key))
            NOT TRUSTED: this is only what answers at this address now. Nothing was checked or saved.
            """)
    case ("trust", "accept", let rest) where rest.count == 1:
        guard isatty(STDIN_FILENO) == 1 else { throw noTerminal }
        let profile = try profiles.profile(named: rest[0])
        let key = try await ServerKey.fetch(from: profile)
        let isNew = try await KnownServers(folder: folder).accept(key: key, for: profile) {
            try askToTrust($0, profile)
        }
        print(isNew
            ? "Saved. Connections to \(profile.server) are allowed with this key only."
            : "This key of \(profile.server) is accepted already: \(KnownServers.fingerprint(ofKey: key))")
    case ("trust", "show", let rest) where rest.count == 1:
        let profile = try profiles.profile(named: rest[0])
        print(try await KnownServers(folder: folder).fingerprint(of: profile.server) ?? "No key is accepted yet.")
    case ("trust", "forget", let rest) where rest.count == 1:
        let profile = try profiles.profile(named: rest[0])
        try await KnownServers(folder: folder).forget(profile.server)
        print("""
            No key of \(profile.server) is accepted now, so connections to it are refused.
            To accept one: macrein trust accept \(profile.name)
            """)
    case ("--version", _, _): print(version)
    case ("--help", _, _), ("-h", _, _), ("help", _, _): print(usage, terminator: "")
    default: throw ToolError("Unknown command.\n\n\(usage)")
    }
}

@MainActor
func serve() async throws {
    let screen = ScreenController(folder: ConfigFolder())
    let service = ToolService(screen: screen)
    let server = Server(name: "macrein", version: version)
    for tool in Tools.all {
        await server.addTool(tool) { arguments, _ in await service.call(tool.name, arguments) }
    }
    try await server.start(transport: StdioTransport())
    // The client went away: leave the Mac properly.
    let result: Result<Void, any Error>
    do { result = .success(try await server.waitUntilFinished()) } catch { result = .failure(error) }
    await screen.disconnect()
    try? await Task.sleep(for: .milliseconds(200))
    try result.get()
}

/// Inside of MacRein.app this program is only its relay. The profiles and
/// passwords of the command line are not touched then.
func relay(in app: URL, _ arguments: [String]) throws {
    switch arguments {
    case []: break
    case ["--version"]: return print(version)
    default: throw ToolError("This macrein belongs to \(app.lastPathComponent) and only serves MCP. Use the windows of MacRein for all else.")
    }
    guard let place = AgentPlace.shared() else { throw ToolError("This build of MacRein.app has no place to meet agents.") }
    let home = ProcessInfo.processInfo.environment["MACREIN_HOME"]
    try Relay(at: place, check: Peer.isOurs(Peer.app)) {
        let configuration = NSWorkspace.OpenConfiguration()
        (configuration.activates, configuration.addsToRecentItems) = (false, false)
        configuration.arguments = ["--background"]
        if let home, !home.isEmpty { configuration.environment = ["MACREIN_HOME": home] }
        // If this fails, nobody answers in time, and that is said.
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }.run()
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    if let program = Bundle.main.executableURL, let app = Relay.application(of: program) {
        try relay(in: app, arguments)
        exit(0)
    }
    // Only the default folder: with MACREIN_HOME the person has chosen another.
    if (ProcessInfo.processInfo.environment["MACREIN_HOME"] ?? "").isEmpty { try ConfigFolder().takeOver() }
    if arguments.isEmpty { try await serve() } else { try await runCommand(arguments) }
} catch {
    fail(error)
}
exit(0)
