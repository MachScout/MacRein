# Architecture

```
 MCP client ── stdio ── macrein ── ToolService ── ScreenController ── VNCSession (rootshell-vnc)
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
| `ScreenController` | The connection, the last picture, input, clipboard, files, the pause between calls |
| `PinnedConnection` | Between the library and the socket: lets the login out only to a server whose key is accepted, and only in the SRP mode |
| `KnownServers`, `ServerKey` | Accepted keys; getting a key without a login |
| `ProfileStore`, `PasswordStore` | `profiles.json`; passwords in the login Keychain |
| `LocalFiles`, `RemotePaths` | Where received files go; paths from the clipboard |

[rootshell-vnc](https://github.com/kitknox/rootshell-vnc) speaks the protocol and decodes the pictures. It is a copy in `Vendor/` because
MacRein needs [changes](../Vendor/README.md) in it. The [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) is pinned to an
exact version.
