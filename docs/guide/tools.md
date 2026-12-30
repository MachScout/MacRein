# Tools

| Tool | What it does |
|---|---|
| `connect` | Connects to `profile`. `session`: `console` (the screen that is on the Mac now) or `own` (a separate session) |
| `accept_key` | Trusts the key of a Mac that is not known yet, if it has the `fingerprint` given |
| `disconnect`, `status` | Ends the connection; tells its state |
| `screenshot` | The screen as PNG or JPEG, with `region` and `scale`, and the age of the picture |
| `click`, `move`, `drag`, `scroll` | Mouse |
| `type_text`, `key` | Keyboard; `key` takes combinations such as `cmd+shift+a` |
| `clipboard_get`, `clipboard_set` | Text on the clipboard of the other Mac |
| `get_files` | Copies files and folders from the other Mac: by `paths`, or those copied there with `option+cmd+c`. `folder` is where they go here |
| `send_files` | Copies files and folders into `folder` on the other Mac, or into a new private folder in `/private/tmp` |

Only in [MacRein.app](app.md):

| Tool | What it does |
|---|---|
| `list_connections` | The Macs that agents may use, and what each one needs |
| `add_connection` | Adds a Mac with a login that the user gave to the agent. Called again for the same Mac it corrects the login, until the person has looked at it |
| `list_credentials` | Name, note and user name of the credentials that may be typed on the connected Mac |
| `type_credential` | Types the `user_name` or the `password` of one into what has the focus there, without Return |

There `connect` and `type_credential` can answer that the person has not answered yet: call them again.

Coordinates are pixels of the framebuffer from the top left. A pixel of a screenshot is on the screen at
`region.x + px / scale`, `region.y + py / scale`.

## Files

macOS keeps files off the clipboard that it shares with a viewer, in both directions. So the files go over the channel that
Apple's viewer uses for drag and drop, and the clipboard only tells which ones:

- From the other Mac: select the files in the Finder there, press `option+cmd+c` (Copy as Pathname), then call `get_files`.
  With `paths` nothing has to be selected. After `cmd+c` only the names come, and `get_files` says so.
- To the other Mac: `send_files` with a `folder` puts them in place at once. `cmd+v` right after it pastes nothing. To
  paste them by hand, send them without `folder`, open the new folder with `cmd+shift+g`, then `cmd+a` and `cmd+c`.

The other Mac does not decide what is saved here:

- An item that has another name than the one that was asked for is refused, and nothing of it is saved. Upper and lower
  case may differ. So a path has to end in a name: `/` or one that ends in `..` cannot be copied.
  For a symbolic link give the path of what it points to.
- With `folder`, a name on the clipboard that begins with a dot, such as `.zshenv`, stops the whole call before anything is
  copied. Name such files in `paths`. Hidden files inside a folder that is copied do come.
- Everything received is marked as downloaded (`com.apple.quarantine`), so macOS checks apps and scripts before they are
  first opened. If the mark cannot be set, the item is not saved. Execute permissions are kept.

Files are read and written with the rights of the user of the session. Nothing is replaced: a name that is taken gets a
number. Extended attributes and resource forks of the other Mac are not copied. Without `folder` the received files are in the temporary folder
of this Mac.

## Traffic

The Mac sends pictures only while they are of use. It is asked for an update every 200 ms at most, and 3 seconds after the
last call for none at all; the connection stays, and input and the clipboard work. The next `screenshot` asks for a whole
new picture and waits until it is sharp: under 0.1 s on a moving screen, about 0.8 s on a still one. `status` tells in
`pictures_paused` whether the Mac sends nothing now.

## Known limits

- If another user has the screen, `console` makes the Mac ask them for permission, and `connect` waits 45 seconds for it.
  When they lock the screen, the picture stays at the last one. `frame_age_ms` grows only between calls that are less than
  3 seconds apart: after a pause the Mac is asked again, and what it answers then on a lock screen was not tried. With the profile's own user on the
  screen there is no question, and the lock screen is shown.
- `connect` takes some seconds, because the Mac drops input that comes too early.
- `type_text` refuses emoji, which the Mac drops. Use `clipboard_set` and `cmd+v`.
- Standard mode only: no High Performance, no sound, no choice of one display out of several.
- Files can't be sent at the login window of a separate session.
- A transfer of files that breaks is not taken up again, and can leave a file that is not whole. One that stands still for
  60 seconds is stopped.
- `Sent.` means that the input went out. The protocol has no answer to it, so look at a screenshot.
