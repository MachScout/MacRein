# Architecture

```
 MCP client ── stdio ── macrein ── ToolService ── ScreenController ── RemoteSession ── VNCSession (rootshell-vnc)
                                                                                           │
                                                                                    PinnedConnection
                                                                                           │ TCP 5900
                                                                              Screen Sharing of the other Mac
```

One process for each client. It holds one connection, and it ends with the client.

The program is signed as `com.machscout.macrein`. The Keychain knows it by this name and the certificate, so neither changes without a reason.

| Part | What it does |
|---|---|
| `macrein/main.swift` | Commands for a person (`profile`, `password`, `trust`), and the MCP server without arguments |
| `Tools`, `Command` | The tools as MCP lists them; a call with checked arguments |
| `ToolService` | Runs calls one after another, and refuses input for read-only profiles |
| `ScreenController` | The tools for one agent with one connection: takes the profile, password and accepted key from where the command line keeps them |
| `RemoteSession` | One connection: the last picture, input, clipboard, files, the rate and pause of the pictures, and who has control |
| `PinnedConnection` | Between the library and the socket: lets the login out only to a server whose key is accepted, and only in the SRP mode |
| `KnownServers`, `ServerKey` | Accepted keys; getting a key without a login |
| `ProfileStore`, `PasswordStore` | `profiles.json`; passwords in the login Keychain |
| `LocalFiles`, `RemotePaths` | Where received files go; paths from the clipboard |

MacRein.app. `macrein` alone uses none of it:

| Part | What it does |
|---|---|
| `RemoteSession+Person` | Pictures, input, clipboard and files for a person, and why a connection failed |
| `RemoteSession`, control | Pause, taking and giving back control, Stop, the live rate for somebody who watches |
| `Vault`, `ItemStore` | Connections, credentials and their rules; in memory, or in the data protection keychain |
| `Import` | Takes the profiles, keys and passwords of `macrein` 1.x, and deletes them there only when the person says so |
| `MacReinApp/AppModel`, `Viewing` | The list of Macs; one window with its session, its state and its files |
| `MacReinApp/ScreenView`, `Viewport`, `Keyboard` | The picture; from points to pixels; from keys of this Mac to keysyms |
| `AgentRules` | Which agent may connect to which Mac: always, ask, never, Stop, the questions, what an agent may add, which credentials it may have typed |
| `Relay`, `AgentLine` | `macrein` inside the bundle and the socket to the app, with the check of the program at the other end |
| `AgentServer` | The MCP server of one client, in the app |
| `AgentFiles` | Files of a client, which its relay reads and writes, because the app is in the sandbox |
| `MacReinApp/Agents`, `RequestPanel` | All clients, their connections, pause and Stop; the question to the person |
| `MacReinApp/Activity` | What agents did, for 7 days |
| `MacReinApp/CredentialViews` | The list of credentials, and the review of a Mac that an agent added |
| `MacReinApp/ClientSettings` | The entry of MacRein in the settings of an AI app |

```
 MCP client ── stdio ── macrein in the bundle ── socket ── MacRein.app ── ToolService, one for each client ── RemoteSession, one for each Mac
```

The same program is a relay only when it lies in `Contents/Helpers` of an application. Then it reads no profiles and has no commands: it starts
the app without a window if it does not run, and carries MCP. `macrein` alone works as before. It is not in `Contents/MacOS`, because `MacRein`
and `macrein` are one name on most volumes.

The socket is in the folder of the app group. Each frame is a byte for the kind (hello, MCP or files), four bytes for the length, and the
content. An agent's files go through a folder in the same place, one for each call, which is deleted after the call.

The person and an agent share one connection to a Mac. One of them has control.

`type_credential` takes the value only at the moment of typing, after the check of control, the rules and the yes of the person.

The app is in the sandbox. A shortcut goes out as the key of the US layout and text as its character, so both are right with any layout on
either side. The window lets go of all keys and buttons when it is no longer in front.

A change of control ends the running action at its next safe point and lets go of all buttons and keys. Only then `control` tells the new
state. A copy of files goes on during a pause, and Stop ends it. Stop holds for the Mac and not for the client, so another name does not help.

`scripts/build-app.sh` puts the bundle together: the app, `macrein` in `Contents/Helpers`, the icon that `scripts/icon.py` draws, and the
provisioning profile, which the Keychain group and the folder of the app group need. A release has two files, the app and `macrein` alone, each
for Intel and Apple silicon.

[rootshell-vnc](https://github.com/kitknox/rootshell-vnc) speaks the protocol and decodes the pictures. It is a copy in `Vendor/` because
MacRein needs [changes](../Vendor/README.md) in it. The [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) is pinned to an
exact version.
