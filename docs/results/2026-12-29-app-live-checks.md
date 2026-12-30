# MacRein.app: the first checks on a real Mac

Date: 2026-12-29. A build before 2.0.0. This Mac: M1 Pro, macOS 27.4 beta. The other Mac: a VM with macOS 27.3.1 (26C91), 1280 x 800,
with one user at its screen and another one who connects. Nobody was at this Mac, so nothing was shown on its screen.

Each result came in one of two ways:

- **Code**: the code of the app (its model, its view, its rules for agents, the relay) in a test process on this Mac, a debug build without a
  window and without the sandbox. Input went into the real view as AppKit events.
- **App**: the signed app with its profile, in the sandbox, with the real Keychain. It ran inside of the VM and connected to the address of the
  same VM. It was operated through its window.

## Results

| Check | Way | Result |
|---|---|---|
| Key compared with the command that the app shows | Code, App | The same. Another answer is called different, and the key can't be accepted |
| Login from the sandbox, password from the Keychain | App | Works, also after a new start of the app. Session `own` |
| Another key, a wrong password | Code | No login after 0.5 s; "login" as the reason after 10 s |
| Picture, whole screen moves | Code | 53.8 pictures a second. 45 % of a core, but in a debug build |
| Click, drag of a window, scroll both ways | Code | Works |
| A click through the window | App | Hits what is shown, with bars at both sides |
| Keyboard with a Ukrainian layout | Code | Letters exactly as pressed, though the VM has only ABC. ⌘A and ⌘C work |
| Clipboard both ways: Cyrillic, emoji, line break | Code | Exact |
| Files both ways: small, empty, Cyrillic name, folder with 40 files, 100 MB | Code | Checksums the same. 100 MB in 0.7 s there and 1.6 s back |
| Broken line | Code | Came back in 7 of 8 breaks, about 12 s with the question at the screen. The one that did not is fault 1 |
| Agent with "Always" and with "Ask" | Code | Allow, only watch, deny and no answer after 30 s do what they say |
| Takeover in a drag, in a long text, in a credential | Code | 0.02 s, 0.01 s, 0.02 s. No key and no button stayed down in the VM |
| Stop in a long text | Code | 0.02 s. After it the agent is refused, under another name too |
| `add_connection`, `accept_key` | Code | A second name for a Mac that has "Never" waits for the person. Another fingerprint is not saved |
| `type_credential` into a text and into a password field | Code | Exact, Return is not pressed |
| Relay started by Terminal: connect, `send_files`, disconnect | App | Works, nothing was blocked, no question from macOS |

## "Data Access Blocked" for Terminal

It came from the scripts of step 0, not from the relay. They looked into the container of the app from Terminal. The same look, alone, was refused
again: macOS noted a denied `kTCCServiceSystemPolicyAppDataDetailed` for Terminal. With only the relay nothing like it happened. The socket and the files of
a call are in the App Group, for which the relay has the entitlement, and Terminal is not asked about. **So the App Group stays.**

## Faults that were found, all corrected

| | Fault | Test that fails without the change |
|---|---|---|
| 1 | After a break, macOS now and then sends its first picture before it encrypts. The connection was refused, rightly, but not tried again | `aReconnectWithoutEncryptionIsTriedOnceMore` |
| 2 | A copy of several items where one failed said that the rest was downloaded, and did not save it | `whatCameBeforeAFailedItemIsKept` |
| 3 | What Stop cut off began a second entry in Activity | `stopHoldsForAnotherName` |
| 4 | A window that was closed and opened again at once took over the login that had just been cancelled | `aWindowThatIsOpenedAgainAtOnce` |
| 5 | `send_files` of several items into a folder that was not there failed in 1 of about 20 tries: the Mac makes the folder for each item at the same time | `theFirstFileGoesAlone` |
| 6 | The picture stood at the left edge instead of in the middle, while the place of a click was counted as if it were in the middle | `aPictureStaysInTheMiddle` |
| 7 | A window that opened in the moment in which the last agent left was thrown out with it | `aWindowThatOpensWhileTheAgentLeaves` |
| 8 | A cancelled login that ended late closed the next one | `aLoginThatWasCancelledLeavesTheNextOneAlone` |
| 9 | "Connect" was cut off in a window of the first size, and three fields told their hint instead of their name | None, seen in the window |

1 is in the library, see `Vendor/README.md`. 5 and 8 are in the code that `macrein` shares.
The code of 1 to 8 was used again on the VM after the change. Of 1, 3 and 4 the exact moment did not come again there, so only their tests show it.
The signed app of the second round, below, has all of them.

## Second round: the signed universal build, in VMs only

The app as it would be released, but not notarized: universal, signed, with its profile, in the sandbox. It ran in a fresh copy of macOS 15.6.1 and in the
VM with macOS 27.3.1, and connected to the address of the VM it ran in. The agent was a script in Terminal that talks to the relay.

| Check | macOS | Result |
|---|---|---|
| Cold start by the relay | 15 | Answer to `initialize` after 1.5 s. No window, no Dock icon, no question from macOS |
| Login from the Keychain after a new start of the app, and of a newer build | 15 | Works, macOS asks nothing |
| Question of an agent over TextEdit | 15, 27 | The panel is there, and what is typed goes on into TextEdit. ⌃⌥⌘R gives the panel the keyboard; ⌘Return allows, Return alone does nothing, esc denies. After it TextEdit has the keyboard again |
| ⌃⌥⌘P and ⌃⌥⌘. from another app | 15, 27 | The agent is told "Paused by the person" and "The person ended this connection". After Stop it is refused, also after a new start of the app |
| Menu bar item: Watch, Resume, Stop | 15 | Works |
| Watch, Take Control, Give Back Control | 15 | Works, the agent waits meanwhile |
| Window opened 0.4 s before the last agent left (fault 7) | 15 | It stays connected |
| Window closed in the middle of a login and opened again at once (fault 8) | 15 | The second login goes through and stays |
| An agent adds a Mac | 15 | macOS asks about notifications then, and not before. After Allow the notification comes, and a click on it opens what was added |
| Local network | 15 | macOS asks in the name of MacRein, with its text, at the first connection |
| Credential for agents | 15 | Saved in the Keychain, there after a new start and a newer build, typed after "Allow Once", removed. It was in no answer |
| Names and values for VoiceOver | 15 | List, viewer, menu bar, panel, sheets and settings have them |
| `macrein` alone, outside of the app | 15 | Serves MCP |

More faults, all corrected, and looked at again in the VM:

| | Fault | Test that fails without the change |
|---|---|---|
| 10 | The panel with the question of an agent had no size, so nobody could see it. Only the menu bar item and the window told of the question | `twoRequestsAndTheKeyboard` |
| 11 | On macOS 15 nothing led back to Connections in the sidebar | None, seen in the window |
| 12 | After a start by an agent, opening the app showed no window | None, seen in the window |
| 13 | Without the right to the local network, macOS 15 gives the error of a Mac that is off, so MacRein did not name that reason. The sheet that compares keys never did | `times` |
| 14 | "Share Screen Request" on the other Mac named the viewer "rootshell" | None, seen in the dialog |
| 15 | The panel could be hard to read over a dark picture. On a screen of 800 points the buttons of "Add a Mac" were behind the Dock. A column was cut off | None, seen in the window |
| 16 | The command for the key, as the first one to ask Screen Sharing after a start of that Mac, printed a wrong fingerprint, so MacRein would have warned of another machine | None. After a fresh start it was wrong in all three tries that waited 1 s before the request, and right in both that waited 3 s and 5 s. It waits 5 s now |

10 was not found before because the pictures of the panel were made of its view, not of its window.

## Third round: the owner at the Mac

Date: 2026-12-30. The signed build with all of these corrections, in the sandbox, on a Mac with macOS 27.4 beta. The other Mac: the VM with macOS 27.3.1, its screen now
2560 x 1600. The agent was the same script in Terminal.

| Check | Result |
|---|---|
| Login from the app, after the key was accepted | Works. A user that is not on the other Mac was refused, with the right reason |
| Keyboard with a Ukrainian layout | Works |
| Question of an agent | Allowed, the agent was connected after 16 s and, the second time, after 6 s |
| Take Control, Give Back Control | The agent was told "Paused by the person" and went on 4 s later |
| Stop | The agent was told "The person ended this connection. Ask them before you connect again." |

The owner said that all was well with the steps for watching, taking control and stopping. Not reported: whether the panel left the keyboard to the other app, ⌘C and ⌘Tab,
notifications, the clipboard, files, VoiceOver, the import.

## Not checked

- VoiceOver by ear. Only its tree of names and values was read.
- The import of profiles, and a real AI app such as Claude Code or Codex.
- The picture of a Mac with macOS 15: Screen Sharing was switched on there from the command line, and then macOS gives it no right to the screen.
  So the picture stayed black there. Login, key and encryption worked.
- `get_files` of the relay in the sandbox: the folder in the test was missing, which it said. `get_files` worked in the other way.
- A screenshot over the relay from Terminal: it was only asked for before there was a connection.
- `send_files` at the login window of session `own`.
- An Intel Mac, notarization. The Intel half of the app was never started.

There is no switch to open MacRein at login, and none is planned: an AI app starts it when it needs it.
