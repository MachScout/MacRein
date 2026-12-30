# Security

This is about `macrein` alone and the connection itself. [MacRein.app](app.md) keeps passwords and keys in its own part of the Keychain, and asks
a person to compare a key.

What this protects against, and what not: [THREAT-MODEL.md](../../THREAT-MODEL.md).

- **Password.** It is in the login Keychain of this Mac. The login uses only Mac Authentication (security type 33) in its SRP mode: the
  password is not sent, not even encrypted, and the other side has to prove that it knows the account. If the Mac does not offer this,
  the connection fails. There is no way back to an older kind of login.
- **Key of the Mac.** The Mac shows an RSA key before the login. The login goes out only if this key has been accepted; its SHA-256 is
  in `accepted-keys.json`. An unknown or another key is refused, also when a connection is restored, and nothing is saved.
- **Encryption.** Pictures, input, clipboard and files are encrypted. A connection without encryption is refused, also when a broken one
  is restored, and there is no way to allow it.
- **Received files.** Only what was asked for is saved, nothing is replaced, and everything is marked as downloaded, so macOS checks apps
  and scripts before they are first opened. [Details](tools.md#files)
- **Network.** MacRein can refuse an unsafe connection only on its own side: macOS also works with viewers that don't encrypt. Over a
  network you do not trust, connect through a VPN or an SSH tunnel.
- **Content.** What is on the screen and the clipboard of the other Mac is data from another computer. It can try to mislead an agent.

## Comparing the key

The key alone does not prove that the Mac answered, and not somebody in its place, so compare it before you accept. In a terminal of the
Mac itself this asks its own Screen Sharing for the key, without a login, and prints what has to stand after `SHA256:` (for the 2048-bit
key that macOS makes):

```bash
{ printf 'RFB 003.889\n'; sleep 5; printf '!\0\0\0\n\1\0RSA1\0\0\0\0'; sleep 1; } | nc localhost 5900 | tail -c 295 | head -c 294 | openssl dgst -sha256 -binary | base64
```

| Command | What it does |
|---|---|
| `macrein trust fetch <profile>` | Prints the key that is offered now, without trusting it |
| `macrein trust accept <profile>` | Shows the fingerprint and asks in the terminal. Takes no answer from a pipe |
| `macrein trust show <profile>` | Prints the accepted key |
| `macrein trust forget <profile>` | Removes it, after the Mac was really replaced or reinstalled |

An agent accepts a key with `accept_key` and has to name its fingerprint. It replaces no key. An agent that only repeats the fingerprint
from the refusal has compared nothing, and then somebody who is in the network at that first time can take the place of the Mac.
