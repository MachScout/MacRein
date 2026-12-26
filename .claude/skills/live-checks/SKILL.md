---
name: live-checks
description: Check a change of MacRein against a real Mac with Screen Sharing. Use after changes in the connection, login, input, pictures, clipboard, files or the library, and before a release. Not for unit tests.
---

# Live checks

Unit tests never meet the Screen Sharing of macOS. Whatever touches the connection or time is proven only here.

## Before

1. A Mac that is only for tests, best a virtual machine, with Screen Sharing turned on in *System Settings*. Turned on from a command line it
   gives black pictures.
2. An account on it that is only for tests.
3. A configuration of its own: `export MACREIN_HOME=$(mktemp -d)`. Then `profile add`, `trust accept`, `password set`. The password goes into
   the login Keychain: never print it, and delete it afterwards with `password delete`.
4. `scripts/build.sh`; the program is the path that it prints.

## Run

```bash
SHOTS=/tmp/shots scripts/live.py <program> connect '{"profile":"test"}' screenshot '{}' disconnect '{}'
```

| Changed | Check |
|---|---|
| Login, keys, encryption | `connect` with an accepted key, with none and with another one; at least 20 connections in a row |
| Pictures, traffic | `screenshot` right after `connect`, after 10 seconds without a call, with `region` and `scale` |
| Input | `type_text` with Latin and other letters, `key` with modifiers, `click`, `drag`, `scroll`; look at a screenshot after each |
| Clipboard | `clipboard_set`, then `cmd+v` over there; `cmd+c` over there, then `clipboard_get` |
| Files | `send_files` and `get_files` with a folder, an empty file, a name that is not Latin, 100 MB; compare checksums |
| Sessions | `console`, and `own` while another user has the screen |
| The library | everything |

Before a release: everything in the table, with the packed program.

- `Sent.` only means that the input went out. Check over there what arrived.
- One good run proves little for a fault that comes now and then: repeat it, and write down how many times.

## After

Say what passed on which version of macOS, what failed and why, and what was not run. Numbers that others need go to
`docs/results/YYYY-MM-DD-topic.md`, without names, addresses or paths of your Macs. Delete the test's password, folder and files.
