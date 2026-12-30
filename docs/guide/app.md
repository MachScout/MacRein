# MacRein.app

A window for your Macs: work on them yourself, let AI agents use them by your rules, and watch what they do. The MCP server
is inside, so nothing else is needed. For scripts, and for Macs where nobody sits, there is [`macrein` alone](setup.md).

## First start

You need macOS 15 or later here, and on the other Mac *System Settings → General → Sharing → Screen Sharing* with your user allowed.

1. Unpack `MacRein-app-<version>.zip` from the [releases](https://github.com/MachScout/MacRein/releases), and move MacRein to the Applications folder before the first start. Other apps remember where it is.
2. Choose **Add Mac**: address, user and password of the other Mac. A name is for you.
3. macOS 15 and later ask whether MacRein may find devices in the local network. Without it no Mac in your network answers. You change
   it in *System Settings → Privacy & Security → Local Network*.
4. [Compare the key](#keys).

The password is in a part of the Keychain that other programs can't open.

**Screen on the Mac** shows what is on that screen now. If somebody else uses it, macOS asks them first. **Separate session** logs in beside them.
**Read-only** refuses input, clipboard changes and uploads, for you and for agents.

## Keys

At the first connection MacRein shows the key of the Mac before your password goes anywhere. The window has a command: run it in Terminal on that
Mac and paste its answer. If it is the same, this is the Mac. If it differs, another machine may be answering at this address: don't connect.

A Mac that later shows another key is refused. Forget the old key only if you reinstalled or replaced that Mac, and compare the new one.
All accepted keys are in *Settings → General → Accepted keys*.

## Work on a Mac

- **Control** or **View Only** decides who gets your mouse and keyboard.
- Your keys go to the other Mac, also ⌘Tab from the menu **Keys** and ⌘W. **⌃⌥esc** gives the keyboard back to this Mac, and again to the other one.
- **⌃⌘C** gets the text that was copied there, **⌃⌘V** sends yours. Nothing crosses by itself.
- **Files**: drop them on the picture or choose them. They go to a new folder on the other Mac, whose path you can copy. To get files, select them
  there, press ⌥⌘C, and choose **Get Copied Files**. They go to Downloads, or where you want in Settings.

Files can't be sent at the login window of a separate session. There is no sound, no High Performance mode, and no choice of one display out of several.

## Let agents in

Agents are off until you turn on **Let AI agents use MacRein** in *Agent Access*. For each Mac you choose, and a new one starts with *Never*:

| AI access | What happens |
|---|---|
| Always | Agents connect without asking you |
| Ask every time | A question comes to the front, without taking your keyboard. No answer is a no |
| Never | Agents can't connect, and don't learn that the Mac is in the list |

In the question ⌘Return allows this session and esc refuses. **⌃⌥⌘R** gives the question the keyboard. **More** has view only, always and never.
The name of the agent comes from the agent itself, so allow only what you have started.

### Claude Code and Codex

In *Agent Access* choose **Add…** beside the app. MacRein can open only files that you choose: pick `~/.claude.json` or `~/.codex/config.toml`, look at the
change, and confirm it. Or copy the command and run it in Terminal:

```bash
claude mcp add --scope user macrein -- /Applications/MacRein.app/Contents/Helpers/macrein
```

```bash
codex mcp add macrein -- /Applications/MacRein.app/Contents/Helpers/macrein
```

Then start Claude Code or Codex again. For any other app take **Copy JSON**. MacRein starts by itself, without a window, when an agent needs it. A copy of this
`macrein` elsewhere is refused.

### Watch and stop

Open the window of a Mac while an agent works there: you see its screen, and beside it what the agent does. **Take Control** pauses the agent, and it sees
nothing until you give control back. If you close the window, the agent stays; if you had control, it stays paused.

**Stop** ends the session and keeps all agents away from that Mac until you allow them again. It is also in the menu bar. **⌃⌥⌘P** pauses all agents and
**⌃⌥⌘.** stops them, in every app.

*Activity* has what was done in the last 7 days, without typed text, single keys, the clipboard or pictures.

### Macs that an agent adds

An agent can add a Mac with a login that you gave it. The Mac gets **Always**, is marked **By an agent**, and macOS can tell you with a notification. Choose
**Review**: compare its key, then keep it, block agents or remove it. If it has the key of a Mac where you allow less, agents wait for you.
You can turn this off in *Agent Access*.

## Credentials for agents

In *Credentials* you save logins that an agent may use **inside** a Mac, such as a test administrator. The agent asks by name, and MacRein types. The
logins of your connections are never among them.

> [!WARNING]
> MacRein can't see which field it types into. An agent can have a password typed into a visible field and read it from the screen. Save only
> test accounts that you can replace.

Choose the Macs for each one. With **Ask me before each use** you confirm every time that the password is typed.

## Import from macrein 1.x

If this Mac has profiles of `macrein`, the first window offers to import them, and later *File → Import from macrein…* does. macOS can ask for each saved
password: that is the old place, which belongs to `macrein`. Imported Macs keep their accepted keys, marked as not compared by you, and start
with the AI access **Never**.

MacRein then asks whether to delete the old data. If you keep it, an agent that can run programs on this Mac can still use `macrein` alone
with these profiles, past your rules here.

## Without a mouse, and with VoiceOver

- ⌘1 to ⌘4 open *Connections*, *Activity*, *Credentials* and *Agent Access*. ⌘N adds a Mac.
- In a list Return does what a double click does, and Delete removes after a question.
- To reach every button with Tab turn on *System Settings → Keyboard → Keyboard navigation*.
- VoiceOver reads the names of the controls and says when an agent asks. The picture of the other Mac has only a name: use VoiceOver on that
  Mac for what is on it.
