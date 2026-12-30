# Setup

This is for `macrein` alone, the MCP server as one file for the command line. [MacRein.app](app.md) has it inside and needs none of this.

## Requirements

- On this Mac: macOS 15 or later.
- On the other Mac, tested with macOS 13.6 and 27.3.1: *System Settings → General → Sharing → Screen Sharing*, with the user of the profile allowed.

Turn Screen Sharing on in System Settings. Turned on from a command line, it accepts the login, but macOS gives it neither the
picture nor input: screenshots are black, and `clipboard_set` says `Sent.` without an effect.

## Install

Unpack `macrein-<version>.zip` from the [releases](https://github.com/MachScout/MacRein/releases) and put `macrein` where you like: it is one file and needs
nothing next to it. The first start needs the internet, because macOS asks Apple about the program. Or [build it yourself](../development.md). The commands below expect `macrein` in the `PATH`; the whole path works too.

## Add a Mac

```bash
macrein profile add vm --host 192.168.64.5 --user agent
```

```bash
macrein trust accept vm
```

```bash
macrein password set vm
```

The second command shows the fingerprint of the key that the Mac offers and asks in the terminal whether to trust it.
[Compare it](security.md#comparing-the-key) before you type `yes`. Until a key is accepted, `connect` is refused. An agent can accept it
instead with the tool `accept_key`.

The third command asks for the password without showing it. It is kept in the login Keychain, for this user, host and port: after a
change of the host the password has to be set again.

Profiles are in `~/.config/macrein/profiles.json`; `MACREIN_HOME` names another folder.

```json
{"profiles": [{"name": "vm", "host": "192.168.64.5", "port": 5900, "user": "agent", "readOnly": false}]}
```

With `"readOnly": true` (`--read-only`) all input, `clipboard_set` and `send_files` are refused; `get_files` works.

## Connect a client

`macrein` without arguments talks MCP over standard input and output. Most clients take this:

```json
{"mcpServers": {"macrein": {"command": "/path/to/macrein"}}}
```

`macrein --help` lists all commands.
