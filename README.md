# MacRein

See and control other Macs through the Screen Sharing that is built into macOS. Nothing is installed on the other Mac. Choose one download:

- **MacRein.app**: work on your Macs in a window, alone or with AI agents. The [MCP](https://modelcontextprotocol.io) server is inside. For each Mac you decide
  whether agents may connect always, after a question, or never. You watch them, take control or stop them.
- **`macrein`**: the MCP server alone, one file for the command line. For scripts, and for Macs that run without a person.

If you are not sure, take the app. You don't need both.

> [!WARNING]
> MacRein has had no independent security review. An agent can control the other Mac and copy files in both directions, here with the
> rights of the program that started it. Use a Mac and an account that are only for tests.
> [What it protects against, and what not](https://github.com/MachScout/MacRein/blob/master/THREAT-MODEL.md)

## Quick start

You need macOS 15 or later on this Mac. On the other Mac turn on *System Settings → General → Sharing → Screen Sharing* and allow the user.
Both downloads are in the [releases](https://github.com/MachScout/MacRein/releases).

### MacRein.app

1. Unpack `MacRein-app-<version>.zip`, move MacRein to the Applications folder, and open it.
2. Choose **Add Mac**, enter address, user and password, then **Save and Connect**. Allow MacRein to use the local network when macOS asks.
3. MacRein shows a command. Run it in Terminal on the other Mac and paste its answer: so you know that this is the right Mac.

For agents, also:

1. Set **AI access** of that Mac to **Ask every time**. A new Mac starts with **Never**.
2. In **Agent Access** turn on **Let AI agents use MacRein**, and choose **Add…** beside Claude Code or Codex, or **Copy JSON** and put it into the settings of another MCP client. Start the client again.
3. Close the window of the Mac, or choose **Give Back Control**: while you have control, agents wait.

Agents may then add Macs too, if you gave them a login. Such a Mac gets **Always**, and the agent can accept its key without you. The switch **Agents may add Macs** turns that off.
Every program that you run can use a Mac with **Always**, not only the AI app that you had in mind.

[Guide to the app](https://github.com/MachScout/MacRein/blob/master/docs/guide/app.md)

### `macrein` alone

1. Unpack `macrein-<version>.zip`, and open Terminal there. The first start needs the internet.
2. Add the Mac, with its address and user; `vm` is a name for it. Before you accept its key,
   [compare the fingerprint](https://github.com/MachScout/MacRein/blob/master/docs/guide/security.md#comparing-the-key) on the Mac itself.

   ```bash
   ./macrein profile add vm --host 192.168.64.5 --user agent
   ./macrein trust accept vm
   ./macrein password set vm
   ```

3. Let your MCP client start `macrein` without arguments, for example with this in its settings:

   ```json
   {"mcpServers": {"macrein": {"command": "/path/to/macrein"}}}
   ```

Then ask the agent to connect to `vm` and take a screenshot.
[Setup](https://github.com/MachScout/MacRein/blob/master/docs/guide/setup.md)

**From 1.x:** `macrein` works as before. The app has its own list of Macs, and its rules do not hold for `macrein` alone. It can
[import](https://github.com/MachScout/MacRein/blob/master/docs/guide/app.md#import-from-macrein-1x) your profiles.

## What agents can do

- **Screen and input:** screenshots of all or a part, click, drag, scroll, type, key combinations.
- **Clipboard and files:** text, and files and folders in both directions, without Finder.
- **Sessions:** the screen that is on the Mac now, or a separate login. If another user has the screen, macOS asks them before it is shared.
- **Only encrypted,** and only to a Mac whose key was accepted. The password of the connection is in your Keychain, and the login does not send it.
- **Low load:** pictures stop 3 seconds after the last call, if nobody watches.
  [Measured](https://github.com/MachScout/MacRein/blob/master/docs/results/2026-12-26-macos-27.3.1.md#traffic)

[All tools and their limits](https://github.com/MachScout/MacRein/blob/master/docs/guide/tools.md)

## Limits

- The other Mac was macOS 13.6 (with 1.0.0) and 27.3.1, in virtual machines. With macOS 15 there, login and encryption worked, but we have not seen its picture.
- Not tried on a Mac with Intel, though both downloads are built for it.
- MacRein.app was tried with a script that acts as an MCP client, not yet with Claude Code or Codex.
- No sound, no High Performance mode, no choice of one display out of several. Agents see pixels, not the Accessibility tree.

## More

[All documents](https://github.com/MachScout/MacRein/blob/master/docs/README.md) ·
[Changes](https://github.com/MachScout/MacRein/blob/master/CHANGELOG.md) ·
[Contributing](https://github.com/MachScout/MacRein/blob/master/CONTRIBUTING.md) ·
[MIT license](https://github.com/MachScout/MacRein/blob/master/LICENSE) ·
[Third-party notices](https://github.com/MachScout/MacRein/blob/master/THIRD_PARTY_NOTICES.txt)

The protocol is spoken by a [changed copy](https://github.com/MachScout/MacRein/blob/master/Vendor/README.md) of
[rootshell-vnc](https://github.com/kitknox/rootshell-vnc) by Kit Knox. MacRein is not affiliated with Apple.
