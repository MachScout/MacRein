# rootshell-vnc

`rootshell-vnc` is a copy of [kitknox/rootshell-vnc](https://github.com/kitknox/rootshell-vnc) v0.1.64
(commit e5ee0ded1c9ff1280218cdca118a979326e6bf2a, MIT license) without its `Examples`, `Packages` and `Tools`, and with
the changes below. To see them all, compare `Vendor/rootshell-vnc` with that commit.

How to take a new version: [the skill `update-library`](../.claude/skills/update-library/SKILL.md).

Changes, for Standard mode with a Mac if nothing else is said:

- `VNCFileTransferController.upload(_:toRemoteFolder:newFolder:)` and `startDownload(paths:)` are public, so files go
  without a drag. `newFolder` puts them into a new folder that only the user of the session can open.
- `VNCFileTransfer.remoteNames`: the names that the Mac gave to uploaded items.
- `VNCConfiguration.requireStreamEncryption`, off by default: a connection, also an automatic reconnect, fails with
  `VNCProtocolError.encryptionRefused` when the server does not start encryption, and is not tried again by itself. High Performance
  ignores it. `encryptionNotStarted` is the same for a first update without a stream key, so that an app can tell it from the others.
  A reconnect that is refused for this is tried again once, if the session was encrypted before.
- `VNCSession.isStreamEncryptionVerified`: the server has sent an encrypted record, so it has the key.
- With `requireStreamEncryption`, only the stream key and the layout of the displays are used of what comes before the encryption.
- `startDownload(paths:)` takes only what was asked for: an item with another name, or a second one, ends its session.
  `requestedName(ofPath:)` tells the name.
- On macOS every downloaded item gets `com.apple.quarantine` as soon as it is made. If that fails, the items are deleted.
- `VNCSession.setStandardUpdateInterval(milliseconds:)` and `TransportSession.setAutoUpdateInterval(milliseconds:)`: another interval of the
  updates for a live connection. The library itself reads it only when it connects.
- The viewer calls itself MacRein: the other Mac shows this name when it asks its user.
- No resources: `Localizable.xcstrings` is deleted, `Package.swift` does not name it, and `Sources/rootshellVNC/BundleModule.swift` stands in
  for the `Bundle.module` that SwiftPM made for it. So the texts are the English ones in the code, and `macrein` is one file. The accessor of
  SwiftPM ends the program when the bundle is missing.

In the library itself since v0.1.64, so no changes of ours any more: the interval and the pause of the updates, `refreshedImage`, the SRP-only
login, and the checks of when a stream key is taken.

To run the tests of the library: `swift test --package-path Vendor/rootshell-vnc`.
