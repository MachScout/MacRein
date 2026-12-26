# Changelog

Versions follow [Semantic Versioning](https://semver.org).

## Unreleased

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
