# Changelog

Versions follow [Semantic Versioning](https://semver.org).

## 2.0.0 — 2026-12-30

MacRein is an app now, too. There are two downloads: `MacRein-app-2.0.0.zip`, the app with the MCP server inside, and `macrein-2.0.0.zip`, the server
alone as before. Profiles, passwords and accepted keys of 1.x stay as they are, and the app can import them.

### Added

- **MacRein.app:** a list of your Macs, and a window to work on each one, with mouse, keyboard, clipboard and files. It needs macOS 15 or later.
  [Guide](https://github.com/MachScout/MacRein/blob/master/docs/guide/app.md)
- **Agents by your rules:** off until you turn them on, and then for each Mac always, after a question, or never. You see what an agent does, can pause it, take
  control and give it back, or stop agents on that Mac. *Activity* has what was done in the last 7 days, without typed text, the clipboard or pictures.
- **Macs from agents:** in the app an agent can add a Mac with a login that you gave it (`add_connection`). It gets "Always", and is marked until you have
  looked at it. If it is the same Mac as one with a stricter rule, agents wait for you.
- **Credentials for agents:** in the app you can save logins that agents have typed inside of a Mac (`list_credentials`, `type_credential`), each for the
  Macs that you choose, with a question before each use if you want one. The agent never gets the password as text, but it can see it if it is
  typed into a visible field, so save only test accounts.
- The tool `list_connections`, in the app.

### Changed

- When a Mac asks its user to share the screen, it names the viewer "MacRein" now, not "rootshell".
- rootshell-vnc is v0.1.64 now. A `screenshot` after a pause waits for a picture that the Mac made after the request, and does not take
  one that was still on its way.

### Fixed

- The command that prints the key of a Mac printed a wrong one if it was the first to ask Screen Sharing after a start of that Mac.
- `send_files` with several files into a folder that is not there yet could fail for all but one of them.
- A connection that was cancelled while the Mac asked its user could close the next one some seconds later.

### Known limits

- Not tried on a Mac with Intel, though both downloads are built for it.
- The app was tried with a script that acts as an MCP client, not yet with Claude Code or Codex.
- With macOS 15 on the other Mac, login and encryption worked, but we have not seen its picture.
- Files can't be sent at the login window of a separate session.
- No independent security review yet. Use it with Macs and accounts that are only for tests.

## 1.1.0 — 2026-12-27

### Changed

- `macrein` is one file now. The folder `rootshellVNC_rootshellVNC.bundle` is gone, and the program can be copied or moved by itself. After an
  update from 1.0.0 that folder can be deleted.

### Fixed

- 1.0.0 did not start on macOS 15: it ended at once with "Library not loaded: @rpath/libswiftCompatibilitySpan.dylib". This version starts there.
  Seen on macOS 15.6.1 with Apple silicon: the start, the list of tools, and `connect` up to a refused and a closed connection. No session with
  a Mac was tried from there.
- 1.0.0 ended at the first `connect` when the folder `rootshellVNC_rootshellVNC.bundle` was not next to it.

## 1.0.0 — 2026-12-26

The first public version.

### Highlights

- An MCP server for the Screen Sharing that is built into macOS. Nothing is installed on the other Mac.
- 15 tools: screen, mouse, keyboard, text clipboard, and files in both directions.
- The screen that is on the Mac now, or a separate session of the profile's user.
- Little traffic and CPU load: few updates of the picture, and none while nobody asks for one.
- Encrypted connections only, a login that does not send the password, and a server key that has to be accepted first.
- Read-only profiles.

### Notes

- Needs macOS 15 or later. Tested with macOS 13.6 and 27.3.1 in virtual machines as the remote Mac.
- No independent security review yet. Use it with Macs and accounts that are only for tests.
- No sound, no High Performance mode, no choice of one display out of several.
