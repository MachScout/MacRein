# MacRein

MacRein is an [MCP](https://modelcontextprotocol.io) server that lets AI agents see and control macOS virtual machines and test Macs through
the built-in Screen Sharing. There is no daemon, and nothing to install on the remote Mac.

> [!WARNING]
> MacRein has had no independent security review. An agent can control the remote Mac and copy files in both
> directions with your rights on this Mac. Use a Mac and an account that are only for tests.
> [What it protects against, and what not](https://github.com/MachScout/MacRein/blob/master/THREAT-MODEL.md)

## What it can do

- **Screenshots:** the full screen or a region, with optional downscaling, as PNG or JPEG.
- **Input:** click, drag, scroll, type text, press key combinations.
- **Clipboard:** read and write text.
- **Files:** copy files and folders in both directions by path, without Finder.
- **Sessions:** share the current screen (`console`, the default) or log in to a separate one (`own`). If another user has the screen,
  macOS asks them first.
- **Low load:** the Mac is asked for few updates, and for none after 3 seconds without a call; the connection stays and input still works. In
  [our test](https://github.com/MachScout/MacRein/blob/master/docs/results/2026-12-26-macos-27.3.1.md#traffic) with a page that always
  moves, 15 idle seconds took 0.7 MB instead of 7.4 MB, and Screen Sharing on that Mac used about 0% CPU instead of 12% while paused.
- **Security:** encrypted connections only, and only to a Mac whose key was accepted. The password is in your Keychain and is never sent.
- **Read-only profiles:** `--read-only` refuses input, clipboard writes and uploads. Screenshots, clipboard reads and downloads still work.

## Quick start

You need macOS 15 or later on this Mac, an MCP client that starts local servers (stdio), and a connection to the remote Mac (TCP port 5900).

1. On the remote Mac turn on *System Settings → General → Sharing → Screen Sharing* and allow the user.
2. Unpack the [release](https://github.com/MachScout/MacRein/releases), keep `macrein` next to its `.bundle` folder, and open Terminal
   there. Or [build it](https://github.com/MachScout/MacRein/blob/master/docs/development.md).
3. Add the Mac with its address and user. Before you accept its key,
   [compare the fingerprint](https://github.com/MachScout/MacRein/blob/master/docs/guide/security.md#comparing-the-key) on the Mac itself.

   ```bash
   ./macrein profile add vm --host 192.168.64.5 --user agent
   ./macrein trust accept vm
   ./macrein password set vm
   ```

4. Let your MCP client start `macrein` without arguments. Many clients take this:

   ```json
   {"mcpServers": {"macrein": {"command": "/path/to/macrein"}}}
   ```

Then ask the agent to connect to `vm` and take a screenshot.

[Setup](https://github.com/MachScout/MacRein/blob/master/docs/guide/setup.md) ·
[Tools and limits](https://github.com/MachScout/MacRein/blob/master/docs/guide/tools.md) ·
[Security](https://github.com/MachScout/MacRein/blob/master/docs/guide/security.md) ·
[All documents](https://github.com/MachScout/MacRein/blob/master/docs/README.md)

## Limits

- [Tested](https://github.com/MachScout/MacRein/blob/master/docs/results/2026-12-26-version-1.0.md) with macOS 13.6 and 27.3.1 in virtual
  machines as the remote Mac. Versions between them should work, but were not tried.
- Standard mode only: no sound, no High Performance, no choice of a single display.
- The agent sees pixels. There is no Accessibility tree.
- `type_text` refuses emoji; `clipboard_set` and `cmd+v` carry them.

## Under the hood

The protocol is spoken by a slightly changed copy of [rootshell-vnc](https://github.com/kitknox/rootshell-vnc) by Kit Knox.
[The changes](https://github.com/MachScout/MacRein/blob/master/Vendor/README.md) are for less traffic, file transfer and a stricter connection.

## Contributing

Issues and pull requests are welcome: [how to](https://github.com/MachScout/MacRein/blob/master/CONTRIBUTING.md).

## License

[MIT](https://github.com/MachScout/MacRein/blob/master/LICENSE) ·
[Third-party notices](https://github.com/MachScout/MacRein/blob/master/THIRD_PARTY_NOTICES.txt)

MacRein is not affiliated with Apple.
