# Threat model

For version 2.0. What stands before *MacRein.app* is about `macrein` alone. How the protection works in detail: [Security](docs/guide/security.md).

```
 agent ── stdio ── macrein ── network ── Screen Sharing of the remote Mac
                     │
          Keychain, ~/.config/macrein, your files
```

## What is protected

- the password of the account on the remote Mac;
- the screen, input, clipboard and files that go over the connection;
- your files on this Mac.

## Against whom

### Somebody in the network

| Attempt | Answer |
|---|---|
| Reads the traffic | Everything after the login is encrypted. A connection without encryption is refused, also when a broken one is restored |
| Gets the password | It is not sent, not even encrypted: the login uses SRP only, and there is no way back to an older kind |
| Answers in place of the Mac | The login goes out only to a key that was accepted. SRP also makes the other side prove that it knows the account |
| Changes the key later | Refused. Only a person can remove the accepted key, with `trust forget` |

**Not covered:**

- A first key that was accepted without comparing it. This is the same as with SSH.
- What the remote Mac itself allows. macOS also serves viewers that don't encrypt, so somebody who controls the network during a login may keep the
  Mac's side of that connection, although MacRein closes its own. Use a VPN or an SSH tunnel over a network that you do not trust.
- Blocking or slowing down the connection.

### The remote Mac

| Attempt | Answer |
|---|---|
| Sends other files than those asked for | An item with another name is refused |
| Overwrites files here, or plants hidden ones | Nothing is replaced. Hidden names from the clipboard are refused when you name a folder |
| Sends a harmful app or script | Everything received is marked as downloaded, so macOS checks it before it is first opened |

**Not covered:**

- Size. A hostile Mac can fill the disk or the memory, or stop MacRein with broken data.
- What files contain, and what is on the screen.

### MacRein.app

The app shows a remote Mac to a person, and lets agents use it by the rules of that person. Agents are off until the person turns them on.

| Attempt | Answer |
|---|---|
| Another program reads the saved passwords | They are in the data protection keychain, in a group that only programs of the same developer with a profile can open |
| A Mac answers with another key | Refused before the login. The person has to forget the old key and compare the new one |
| A key is accepted without a look | The button works only when the pasted answer of the Mac is the same, or the person says that they compared it. It never works after a different answer |
| A password goes to another address | A changed user, address or port needs its password again, and a changed address or port its key too |
| The remote Mac changes the clipboard here | It can't. Text goes in either direction only when the person asks for it |

Agents:

| Attempt | Answer |
|---|---|
| A false `macrein` connects to the app, or a false app waits for `macrein` | Each side checks the signature and name of the other process before it sends anything. The app takes only the `macrein` inside of itself |
| An agent uses a Mac that it should not | "Never" gives the same answer as a Mac that does not exist. "Ask" sends nothing to the Mac before the answer, and no answer is a no |
| A question comes up while the person types, and a key answers it | The panel does not take the keyboard. Allowing takes ⌘Return, and not in the first moment; Return alone does nothing |
| An agent goes on after Stop, under another name | Stop holds for the Mac, for all names, until the person allows agents again |
| An agent reads what the person does | While the person has control, each call of the agent is refused, also a screenshot and the clipboard |
| The list of what was done gives away secrets | It has no typed text, single keys, clipboard, pictures or contents of files. It does have names of files and shortcuts with Command or Control |
| The app changes settings of an AI app unseen | The person chooses the file and sees the change first. Nothing else in the file changes |
| An app in the sandbox reaches more than it needs | It can use the network, its own folders, Downloads, files that the person chooses, and the folder of `macrein` 1.x for the import. No other |
| An agent adds a Mac on "Never" or "Ask" again, under another name and address | The same address is refused. The same key makes the new one wait until the person allows it, also when the key of the old one is learned later |
| An agent changes a login of the person | It can only correct the login of a Mac that an agent added, at the same address, until the person has looked at it |
| An agent uses a credential on a Mac where it should not | Each has its own list of Macs and is off until the person turns it on. "Ask me before each use" needs one yes for each time that the password is typed |
| A password comes out in an answer, an error or the list of what was done | None of them has it, also not its length or a character that can't be typed. Errors about arguments name the argument and not its value |

**Not covered:**

- The name of an agent. It comes from the agent itself, and the question says so. Every program that you run can start the `macrein` in the app
  and use a Mac with "Always".
- Files here. `macrein` in the app reads and writes files with the rights of the AI app that started it, like `macrein` alone.
- A program that controls the mouse and keyboard of this Mac. It can answer the question like you.
- An administrator of this Mac, or a program that replaces the app.
- What an agent does with a credential on the remote Mac. MacRein can't see which field has the focus. An agent that wants the password can have
  it typed into a visible field, and read it in a screenshot or copy it. So save only test accounts that you can replace.
- A password that an agent gave with `add_connection`. The AI app had it before MacRein and may keep it.
- The same Mac under another address while the key of one of them is not known to MacRein yet.

A build without a provisioning profile keeps passwords in the login Keychain and says so. Agents can't connect to it. The import leaves the data of 1.x in its place
until the person chooses to delete it.

### What an agent sees

Text on the screen, on the clipboard, in files and in error messages comes from another computer, and can try to give the agent orders (prompt
injection). MacRein can't tell such text from any other. What limits the harm is the account on the remote Mac, a read-only profile, and what your
MCP client asks you before a call.

### The agent itself

An agent is trusted with everything that the tools can do. It never gets a password, a read-only profile refuses input, clipboard writes and
uploads, and no tool replaces an accepted key.

**Not covered:**

- `send_files` can send every file that you can read, and `get_files` can write into every folder that you can write to. There is no list of
  allowed folders, and MacRein asks nobody.
- With `accept_key` an agent can accept the first key of a Mac without a real comparison.
- An agent that also has a shell on this Mac can change profiles and keys like you.
- A changed profile, a deleted password or a removed key does not end a connection that is open.

### Other programs of the same user

The password is in the login Keychain, and macOS asks before it gives it to a program with another signature. The files in `~/.config/macrein` can be
read only by you.

**Not covered:** a program that runs as you can start `macrein`, change its profiles and accepted keys, or replace it. The same is true for an
administrator of this Mac.

## Not in this model

Weaknesses in macOS, in the MCP client, or in the hardware; an attacker who already controls one of the two Macs. Most of the code that reads data
from the network is in [rootshell-vnc](Vendor/README.md). It is in Swift, which prevents most memory faults, but parts of it are in C, and nobody
independent has reviewed it for MacRein.
