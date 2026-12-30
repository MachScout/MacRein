---
name: release
description: Make and publish a version of MacRein - live checks, changelog, squash to master, notarized ZIP, tag and release in the public repository. Use only when the owner asks in this conversation for a release or for one of its steps.
disable-model-invocation: true
---

# Release

Publishing can't be taken back. The owner says which version, and says yes again after seeing what goes out.

## 1. Prepare, in a branch `release/<version>`

1. The version in `Sources/macrein/main.swift`. The app gets the same one.
2. `CHANGELOG.md`: what stands under *Unreleased* becomes `## <version> — <date>`. These are also the notes of the release. Write what a user
   notices, and what is known not to work.
3. `README.md` and the guides say what this version does.
4. `scripts/check-repo.py`, `scripts/test.sh`, the skill `live-checks`.

## 2. Bring it to master

One squash commit; the branch stays:

```bash
git switch master && git merge --squash release/<version> && git commit
git push origin master release/<version>
```

## 3. Pack

```bash
MACREIN_PROFILE=<file> NOTARY_PROFILE=<profile> scripts/release.sh
```

It refuses changes that are not committed, and packs two files into `build/release`: `MacRein-app-<version>.zip`, the app with a stapled
ticket, and `macrein-<version>.zip`, the program alone. `MACREIN_PROFILE` is the provisioning profile of the app for Developer ID; it stays
outside of the repository. With `--no-upload` nothing goes to Apple: that is a trial, and `publish.sh` does not take its files.

Then wait 10 minutes: macOS remembers for some minutes that Apple did not know the program yet, and blocks it. Try the ZIPs themselves, on
macOS 15 and on the newest one, and on a Mac with Intel if there is one (never with `arch -x86_64` on Apple silicon): unpack them into a new folder, open the app, `macrein --version`, and `connect` and `screenshot` against a
test Mac with both.

## 4. Publish

Once for each clone: `git remote add public https://github.com/MachScout/MacRein.git` and `git config core.hooksPath .githooks`.

```bash
scripts/publish.sh
```

only tells what would go out. Show that to the owner and wait for a yes, then the same with `--yes`. Afterwards look at the release as a
stranger does, without being signed in: the page, the ZIP and its checksum, the links of the README.

## If something is wrong

A published tag is never moved. Make the next patch version instead.
