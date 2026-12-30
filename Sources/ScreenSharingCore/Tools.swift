import Foundation
import MCP

/// The tools as MCP lists them.
public enum Tools {
    private static func tool(
        _ name: String, _ description: String, _ properties: [String: Value] = [:],
        required: [String] = [], readOnly: Bool = false
    ) -> Tool {
        Tool(
            name: name, description: description,
            inputSchema: [
                "type": "object",
                "properties": .object(properties),
                "required": .array(required.map { .string($0) }),
                "additionalProperties": false,
            ],
            annotations: .init(readOnlyHint: readOnly))
    }

    private static func pixel(_ text: String) -> Value {
        ["type": "integer", "minimum": 0, "description": .string(text)]
    }
    private static func oneOf(_ all: [String], _ text: String) -> Value {
        ["type": "string", "enum": .array(all.map { .string($0) }), "description": .string(text)]
    }
    private static let button = oneOf(MouseButton.allCases.map(\.rawValue), "left without it")

    /// Of `macrein` alone.
    public static let all = tools(
        profile: "Name of a profile on this Mac",
        session: "console, without it: the screen that is on the Mac now. own: log in to a separate session as the profile's user while somebody else uses the screen")

    /// Of MacRein.app.
    public static let ofApp = [
        tool("list_connections",
             "Lists the Macs that the person lets agents use in MacRein, with their state. access is always, or ask: then MacRein asks the person when you connect. A Mac that is not in the list can't be used: ask the person, or add it with add_connection if they gave you its login.",
             readOnly: true),
        tool("add_connection",
             "Adds a Mac to the list in MacRein, so that you and other agents can use it without a question. Only with a login that your user gave you for this. The person sees what was added. Then use accept_key and connect. A Mac that is in the list already is refused. If you gave a wrong login, call it again with the same name, host and port: that corrects it until the person has looked at it.",
             ["name": ["type": "string", "description": "A new name, up to \(AgentRules.maxNameLength) characters"],
              "host": ["type": "string", "description": "Name or IP address"],
              "port": ["type": "integer", "minimum": 1, "maximum": 65535, "description": "5900 without it"],
              "user": ["type": "string", "description": "User of that Mac"],
              "password": ["type": "string", "description": "Password of that user, up to 63 bytes. It is in no answer"],
              "session": oneOf(SessionChoice.allCases.map(\.rawValue), "console without it: the screen that is on the Mac now. own: a separate session of the user"),
              "read_only": ["type": "boolean", "description": "true: no input, no clipboard changes and no uploads"]],
             required: ["name", "host", "user", "password"]),
        tool("list_credentials",
             "Lists the credentials that the person lets you type inside the connected Mac: name, note and user name, never the password. asks means that MacRein asks the person before each password.",
             readOnly: true),
        tool("type_credential",
             "Types the user name or the password of a credential into what has the keyboard focus on the connected Mac. You never see the password. MacRein can't see where the focus is, and a password in a visible field is then on the screen for everybody: take a screenshot first, and call this only when the focus is in the right field, for a password in one that hides it. Does not press Return. MacRein may have to ask the person first, so it can answer that nobody has answered yet: then call it again.",
             ["name": ["type": "string", "description": "From list_credentials"],
              "part": oneOf(CredentialPart.allCases.map(\.rawValue), "What to type")],
             required: ["name", "part"]),
    ] + tools(
        profile: "Name of a connection, from list_connections",
        session: "Without it, what the person has chosen for this Mac. console: the screen that is on the Mac now. own: log in to a separate session as the connection's user while somebody else uses the screen",
        connect: " MacRein may have to ask the person first, so it can answer that nobody has answered yet or that it is still connecting: then call it again. If the person says no, do not try again without asking them.")

    private static func tools(profile: String, session: String, connect: String = "") -> [Tool] { [
        tool("connect",
             "Connects to the Screen Sharing of a Mac and keeps the connection until disconnect. Answers with the size of the screen.\(connect)",
             ["profile": ["type": "string", "description": .string(profile)],
              "session": oneOf(SessionChoice.allCases.map(\.rawValue), session)],
             required: ["profile"]),
        tool("accept_key",
             "Trusts the key of a Mac that connect refused as not known. Sends no login. The key can come from another machine that answers in place of the Mac, so compare the fingerprint first with what the Mac itself prints, if there is another way to run a command on it, for example the tools of its virtual machine; put SHA256: in front of it: \(KnownServers.commandOnTheMac) Without such a way, accept it only if the user has told you to trust this Mac or its network. A key that differs from an accepted one is refused here: tell the user.",
             ["profile": ["type": "string", "description": .string(profile)],
              "fingerprint": ["type": "string", "description": "The whole fingerprint, with SHA256: in front. Only a key that has it is saved"]],
             required: ["profile", "fingerprint"]),
        tool("disconnect", "Ends the connection.", readOnly: true),
        tool("status", "Tells the state of the connection: profile, session, size of the screen, age of the last picture, encryption.",
             readOnly: true),
        tool("screenshot",
             "Shows the remote screen. After some seconds without a call it asks the Mac for a new picture, which can take a second. frame_age_ms is the time since the picture came, so it grows while nothing moves. A pixel of the picture is on the screen at region.x + px / scale, region.y + py / scale.",
             ["region": ["type": "object", "description": "Part of the screen, in its pixels; the whole without it",
                         "properties": ["x": pixel("Left"), "y": pixel("Top"),
                                        "width": pixel("Width"), "height": pixel("Height")],
                         "required": ["x", "y", "width", "height"], "additionalProperties": false],
              "scale": ["type": "number", "minimum": 0.05, "maximum": 1, "description": "1 without it"],
              "format": oneOf(PictureFormat.allCases.map(\.rawValue), "png without it; jpeg is smaller")],
             readOnly: true),
        tool("click", "Clicks at a point of the screen, in its pixels from the top left.",
             ["x": pixel("From the left"), "y": pixel("From the top"), "button": button,
              "count": ["type": "integer", "minimum": 1, "maximum": 3, "description": "2 for a double click"]],
             required: ["x", "y"]),
        tool("move", "Moves the pointer without a click.",
             ["x": pixel("From the left"), "y": pixel("From the top")], required: ["x", "y"]),
        tool("drag", "Presses a button at one point, moves to another, and lets go.",
             ["from_x": pixel("Start, from the left"), "from_y": pixel("Start, from the top"),
              "to_x": pixel("End, from the left"), "to_y": pixel("End, from the top"), "button": button,
              "duration_ms": ["type": "integer", "minimum": 50, "maximum": 10000, "description": "500 without it"]],
             required: ["from_x", "from_y", "to_x", "to_y"]),
        tool("scroll", "Scrolls at a point of the screen.",
             ["x": pixel("From the left"), "y": pixel("From the top"),
              "direction": oneOf(ScrollDirection.allCases.map(\.rawValue), "What comes into view: down shows what is below"),
              "amount": ["type": "integer", "minimum": 1, "maximum": 100, "description": "Lines, 5 without it"]],
             required: ["x", "y", "direction"]),
        tool("type_text", "Types a text into what has the keyboard focus. A line break presses Return.",
             ["text": ["type": "string"]], required: ["text"]),
        tool("key", "Presses a key, also with modifiers.",
             ["keys": ["type": "string", "description": "For example return, escape, cmd+s, cmd+shift+a"]],
             required: ["keys"]),
        tool("clipboard_get", "Gives the text on the clipboard of the remote Mac.", readOnly: true),
        tool("clipboard_set", "Puts a text on the clipboard of the remote Mac.",
             ["text": ["type": "string"]], required: ["text"]),
        tool("get_files",
             "Copies files and folders of the remote Mac to this Mac and answers with their paths here when all is copied. Without paths it takes those on the remote clipboard: select the files in Finder and press option+cmd+c first. After cmd+c it cannot work, because macOS keeps copied files from viewers. With folder, hidden files (names that begin with a dot) are only taken from paths, not from the clipboard. What comes is marked as downloaded, so macOS checks apps and scripts before they are first opened. Replaces nothing here: a name that is taken gets a number.",
             ["paths": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": .int(Command.maxFiles),
                        "description": "Whole paths on the remote Mac; those on its clipboard without it"],
              "folder": ["type": "string", "description": "Whole path of a folder on this Mac that exists; a new temporary folder without it"]]),
        tool("send_files",
             "Copies files and folders of this Mac into a folder of the remote Mac and answers with their paths there when all is copied. It does not go through the clipboard and needs no Finder window. Replaces nothing there: a name that is taken gets a number. To paste the files somewhere by hand, send them without folder, open the new folder in the Finder there with cmd+shift+g, then cmd+a and cmd+c.",
             ["paths": ["type": "array", "items": ["type": "string"], "minItems": 1,
                        "maxItems": .int(Command.maxFiles), "description": "Whole paths on this Mac"],
              "folder": ["type": "string", "description": "Whole path of a folder on the remote Mac, which makes it if it is missing; a new private one in /private/tmp without it"]],
             required: ["paths"]),
    ] }
}
