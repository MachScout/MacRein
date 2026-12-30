# MacRein

See and control other Macs through the Screen Sharing that is built into macOS: yourself, and with AI agents. Nothing is installed on the
other Mac. There are two downloads:

- **MacRein.app**, for you and your agents. A window for your Macs, with an [MCP](https://modelcontextprotocol.io) server inside. You decide which agent may use which Mac, watch
  it, take control or stop it.
- **`macrein`**, the MCP server alone. One file for the command line, without windows or questions: for scripts, and for Macs where nobody sits.

Take the app if you are not sure. It needs nothing else.

> [!WARNING]
> MacRein has had no independent security review. An agent can control the other Mac and copy files in both
> directions with your rights on this Mac. Use a Mac and an account that are only for tests.
> [What it protects against, and what not](https://github.com/MachScout/MacRein/blob/master/THREAT-MODEL.md)

## Quick start

You need macOS 15 or later on this Mac. On the other Mac turn on *System Settings → General → Sharing → Screen Sharing* and allow the user.

### MacRein.app

1. Unpack `MacRein-app-<version>.zip` from the [releases](https://github.com/MachScout/MacRein/releases), and move MacRein to the Applications folder.
2. Open it, choose **Add Mac**, and compare the key that it shows with the one of that Mac.
3. For agents: turn them on in **Agent Access**, and add MacRein to Claude Code, Codex or another MCP client there.

[Guide to the app](https://github.com/MachScout/MacRein/blob/master/docs/guide/app.md)

### `macrein` alone

1. Unpack `macrein-<version>.zip`, and open Terminal there.
2. Add the Mac. Before you accept its key,
   [compare the fingerprint](https://github.com/MachScout/MacRein/blob/master/docs/guide/security.md#comparing-the-key) on the Mac itself.

   ```bash
   ./macrein profile add vm --host 192.168.64.5 --user agent
   ./macrein trust accept vm
   ./macrein password set vm
   ```

3. Let your MCP client start `macrein` without arguments. Many clients take this:

   ```json
   {"mcpServers": {"macrein": {"command": "/path/to/macrein"}}}
   ```

Then ask the agent to connect to `vm` and take a screenshot.
[Setup](https://github.com/MachScout/MacRein/blob/master/docs/guide/setup.md)

## What agents can do

- **Screen and input:** screenshots of all or a part, click, drag, scroll, type, key combinations.
- **Clipboard and files:** text, and files and folders in both directions, without Finder.
- **Sessions:** the screen that is on the Mac now, or a separate login. If another user has the screen, macOS asks them first.
- **Only encrypted,** and only to a Mac whose key was accepted. The password is in your Keychain and is never sent.
- **Low load:** nobody looks, no pictures. In
  [our test](https://github.com/MachScout/MacRein/blob/master/docs/results/2026-12-26-macos-27.3.1.md#traffic) 15 idle seconds took 0.7 MB instead of 7.4 MB.

[All tools and their limits](https://github.com/MachScout/MacRein/blob/master/docs/guide/tools.md)

## Limits

- The other Mac was macOS 13.6 (with 1.0.0) and 27.3.1, in virtual machines. With macOS 15 there, login and encryption worked, but we have not seen its picture.
- Not tried on a Mac with Intel, though both downloads are built for it.
- MacRein.app was tried with a test agent, not yet with Claude Code or Codex.
- No sound, no High Performance mode, no choice of one display out of several. Agents see pixels, not the Accessibility tree.

## More

[All documents](https://github.com/MachScout/MacRein/blob/master/docs/README.md) ·
[Changes](https://github.com/MachScout/MacRein/blob/master/CHANGELOG.md) ·
[Contributing](https://github.com/MachScout/MacRein/blob/master/CONTRIBUTING.md) ·
[MIT license](https://github.com/MachScout/MacRein/blob/master/LICENSE) ·
[Third-party notices](https://github.com/MachScout/MacRein/blob/master/THIRD_PARTY_NOTICES.txt)

The protocol is spoken by a [changed copy](https://github.com/MachScout/MacRein/blob/master/Vendor/README.md) of
[rootshell-vnc](https://github.com/kitknox/rootshell-vnc) by Kit Knox. MacRein is not affiliated with Apple.
