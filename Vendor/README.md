# rootshell-vnc

`rootshell-vnc` is a copy of [kitknox/rootshell-vnc](https://github.com/kitknox/rootshell-vnc) v0.1.63
(commit d92ebd12b8c68cc24ac29361a0e60b5236758dae, MIT license) without its `Examples`, `Packages` and `Tools`, and with
the changes below. To see them all, compare `Vendor/rootshell-vnc` with that commit.

How to take a new version: [the skill `update-library`](../.claude/skills/update-library/SKILL.md).

Changes, for Standard mode with a Mac if nothing else is said:

- `VNCConfiguration.standardUpdateIntervalMilliseconds`: the interval in the subscription for updates (message 0x09),
  which was always 0.
- `VNCSession.setPictureUpdatesPaused(_:)`: tells the Mac to send no updates (interval -1), and to go on.
- `VNCSession.refreshedImage(timeout:)`: asks for the whole picture and waits until it has come and is sharp.
- With a subscription the client sends no request (message 3) after an update any more. It did so when the decoder was
  fast, and such a request asks for an update whatever the interval is.
- `VNCFileTransferController.upload(_:toRemoteFolder:newFolder:)` and `startDownload(paths:)` are public, so files go
  without a drag. `newFolder` puts them into a new folder that only the user of the session can open.
- `VNCFileTransfer.remoteNames`: the names that the Mac gave to uploaded items.
- `VNCConfiguration.requireStreamEncryption`, off by default: a connection, also an automatic reconnect, fails with
  `VNCProtocolError.encryptionRefused` when the server does not start encryption, and is not tried again by itself. High Performance
  ignores it. `encryptionNotStarted` is the same for a first update without a stream key, so that an app can tell it from the others.
- `VNCSession.isStreamEncryptionVerified`: the server has sent an encrypted record, so it has the key.
- Stricter checks of when a stream key is taken, and of what is used before it.
- `startDownload(paths:)` takes only what was asked for: an item with another name, or a second one, ends its session.
  `requestedName(ofPath:)` tells the name.
- On macOS every downloaded item gets `com.apple.quarantine` as soon as it is made. If that fails, the items are deleted.
- `MacAuthenticator.requiresSRP` and `VNCConfiguration.requiresSRPForMacAuthentication`: type 33 only in its SRP mode. The
  request of that mode had fields that macOS 27.3.1 does not accept. The trials with other key derivations are gone, and
  the sizes that come from the server have limits.
- No resources: `Localizable.xcstrings` is deleted, `Package.swift` does not name it, and `Sources/rootshellVNC/BundleModule.swift` stands in
  for the `Bundle.module` that SwiftPM made for it. So the texts are the English ones in the code, and `macrein` is one file. The accessor of
  SwiftPM ends the program when the bundle is missing.

To run the tests of the library: `swift test --package-path Vendor/rootshell-vnc`.
