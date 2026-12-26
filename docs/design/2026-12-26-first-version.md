# First version: design

Date: 2026-12-26.

## Goal

An agent sees and controls another Mac, first of all a virtual machine, with the full set of what Screen Sharing of macOS offers. Only for
macOS.

## Decisions

- **Only a client.** The other Mac needs Screen Sharing turned on and nothing else. No daemon there, and none here: one process that talks MCP
  over standard input and output.
- **The protocol, not the application.** Screen Sharing.app can only be told to open an address, so MacRein speaks the protocol itself, with
  Apple's own extensions: sessions, encryption, files.
- **rootshell-vnc as the library.** It is in Swift, has the MIT license and knows Apple's extensions. It is kept as a copy in the
  repository, because MacRein needs changes in it. What is useful for everybody is offered to its author.
- **Safe by default, without a way out.** Only the login that does not send the password, only encrypted connections, only accepted keys.
- **Few pictures.** An agent looks now and then, so the Mac is asked for few updates, and for none between calls.
- **Files without the clipboard.** macOS keeps files off a shared clipboard, so they go over the channel for drag and drop.

## Left out

- The elements of windows (Accessibility). The protocol does not carry them.
- High Performance mode, sound, virtual displays, a choice of one display out of several.
- Screen Sharing through an Apple Account, and what belongs to Apple Remote Desktop: packages, reports, Unix commands.
- Windows and Linux.
