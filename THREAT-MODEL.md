# Threat model

For version 1.0. How the protection works in detail: [Security](docs/guide/security.md).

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
