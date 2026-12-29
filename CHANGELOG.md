# Changelog

Versions follow [Semantic Versioning](https://semver.org).

## Unreleased

### Changed

- rootshell-vnc is v0.1.64 now. A `screenshot` after a pause waits for a picture that the Mac made after the request, and does not take
  one that was still on its way.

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
