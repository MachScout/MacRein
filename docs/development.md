# Development

The rules, also for coding agents, are in [AGENTS.md](../AGENTS.md).

## Build

Needs Swift 6.2.3 or later on macOS 15 or later.

```bash
scripts/build.sh
```

prints the path of the program. It is signed with a certificate from your Keychain if there is one, so that the Keychain knows the program
again after the next build; `SIGN_IDENTITY` names another certificate.

MacRein.app:

```bash
scripts/build-app.sh
```

puts it into `build/app`. `MACREIN_PROFILE` names a provisioning profile, which stays outside of the repository. Without one the app has no
Keychain group of its own: it keeps passwords in the login Keychain and says so in its window. Set `MACREIN_HOME` to a temporary folder for a
start during development: the app then keeps everything in memory, and reads neither the Keychain nor your profiles.

```bash
open -n --env MACREIN_HOME="$(mktemp -d)" build/app/MacRein.app
```

An AI app starts `build/app/MacRein.app/Contents/Helpers/macrein`, which needs a build with a profile. Give it the same `MACREIN_HOME` in the
entry of its settings, and use a copy of the settings: `CLAUDE_CONFIG_DIR` and `CODEX_HOME` name another folder.

`scripts/icon.py` draws the icon, and `actool` of Xcode 26 or later makes it, also tinted and for macOS 15. Without that Xcode the
build has no icon.

To see whether a release can be packed, without sending anything to Apple:

```bash
MACREIN_PROFILE=<file> scripts/release.sh --no-upload
```

## Checks

```bash
scripts/check-repo.py
```

```bash
scripts/test.sh
```

The first one looks at the repository: language, private data, version, notices, links. The second one runs the unit tests of MacRein and
then those of the library; with arguments, such as `--filter KeyTests`, only the first. Turn on the check before a push once for each clone:

```bash
git config core.hooksPath .githooks
```

To see the windows of the app without starting it, with invented Macs, in light and dark:

```bash
MACREIN_PICTURES=<an existing folder> scripts/test.sh --filter PictureTests
```

macOS makes the material of a sidebar and the selected part of a toolbar only on a real display, so they look different in these pictures.

Against a real Mac: [the skill `live-checks`](../.claude/skills/live-checks/SKILL.md).

## Branches

`master` is what is released next, and it is public. Work goes on in branches of the private repository `MacRein-private`: `feature/…`,
`fix/…`, `docs/…`, `release/…`. A branch comes to `master` as one squash commit and stays in the private repository. The public repository
gets `master` and version tags together with a release; `.githooks/pre-push` refuses anything else.

## Versions

[Semantic Versioning](https://semver.org), tags without `v`. The version is in `Sources/macrein/main.swift` and has a section in
`CHANGELOG.md`. Steps of a release: [the skill `release`](../.claude/skills/release/SKILL.md).
