# Rules for work on MacRein

MacRein is an app and an MCP server for the Screen Sharing that is built into macOS. MacRein.app is for a person and their agents, and has the
server inside; `macrein` is the server alone, one file. Nothing is installed on the other Mac, and there is no daemon.

These rules are for people and for coding agents alike. `CLAUDE.md` only points here.

## Where things are

| Path | What |
|---|---|
| `Sources/macrein/` | The program: command line and MCP over standard input and output |
| `Sources/ScreenSharingCore/` | Everything else: profiles, Keychain, keys, connection, tools |
| `Sources/MacReinApp/`, `App/` | MacRein.app: its windows and models; what goes into the bundle |
| `Tests/` | Unit tests. No Mac, network or Keychain involved |
| `Vendor/rootshell-vnc/` | The library for the protocol, a changed copy. `Vendor/README.md` lists the changes |
| `scripts/` | Build, test, check, live tests, release |
| `docs/guide/` | For users. Kept up to date with the code |
| `docs/design/`, `docs/plans/`, `docs/results/` | Specifications, plans and what was measured, with a date. Not updated later |
| `.claude/skills/` | How to do recurring work; `.agents/skills` is a link to it |

How the parts fit together: [docs/architecture.md](docs/architecture.md).

## Language

- Everything in the repository is in English: code, comments, messages, documents, skills, commits, branch names.
- Plain words and short sentences. Say what a thing does and what it does not do. No marketing.
- No credit to AI tools anywhere: not in commits, pull requests, issues, code or documents. That means no "Generated with …", no
  `Co-Authored-By` of a tool, and no links to sessions.

## Branches and repositories

- Development is in the private repository `MachScout/MacRein-private` (`origin`). The public one, `MachScout/MacRein` (`public`), gets only
  `master` and version tags, when a version has been tested and is released.
- Work in a branch of its own: `feature/…`, `fix/…`, `docs/…`, `contrib/…`, `release/…`. Never commit to `master` directly.
- A branch comes to `master` as one squash commit with everything that belongs to the change: code, tests, guides.
- Pull requests from others come to the public repository. Take one over: `git fetch public pull/<n>/head:contrib/<n>-<topic>`, review it, run the
  checks, bring it to the private `master` as one squash commit with `--author` of the contributor. Read the code before you build or run it.
  After the release that has it, the owner closes the pull request with thanks and the version.
- Branches stay in the private repository after that. Don't delete them unless the owner asks.
- Whatever is on `master` becomes public. No names of other projects, no paths, addresses or names of a person's Macs, no secrets, no
  pictures with private data. `scripts/check-repo.py` finds the usual ones.
- Ask the owner before you describe a weakness of macOS or rootshell-vnc that is not fixed there yet.
- Agents push, merge to `master`, publish and release only when the owner has asked for it.

The subject of a commit says what is different now, in one sentence. The body says why, and what was checked.

## Before a change is done

```bash
scripts/check-repo.py    # language, private data, version, notices, links; one second
scripts/test.sh          # unit tests of MacRein and of the library
scripts/build.sh         # a signed release build
```

- New behavior has a test. A fault gets a test that fails without the fix.
- What touches the connection, input, pictures, clipboard or files is also checked on a real Mac: skill `live-checks`.
- Say what was not checked. A result that was not seen is not a result.
- A change that a user can notice changes its guide in `docs/guide/` and a line under *Unreleased* in `CHANGELOG.md`.
- A change of what an agent, the network or the remote Mac can do changes [THREAT-MODEL.md](THREAT-MODEL.md) too.
- A larger change begins with a short design in `docs/design/YYYY-MM-DD-topic.md`, approved by the owner. What was measured goes to
  `docs/results/`.

## Code

- Swift 6, no warnings added. Look at the neighbouring code first and write the same way: compact, few layers, no abstraction before there
  are two users of it.
- A comment tells why, or what was observed on which version of macOS. It does not repeat the code.
- Errors are `ToolError` with a message that says what to do next. An agent reads it.
- Change `Vendor/` as little as possible, and write each change into `Vendor/README.md`.
- New dependencies need a reason. After any change of them update `THIRD_PARTY_NOTICES.txt`.

## What must never happen

- A password in an answer, a log, an argument of a command or a test.
- A login to a Mac whose key has not been accepted, a connection without encryption, or a setting that allows one of them.
- An agent that replaces an accepted key. That stays with a person: `trust forget`.
- Tests that use the user's Keychain or `~/.config/macrein`. Set `MACREIN_HOME` to a temporary folder.
- Live checks on a Mac or VM that is not meant for tests.

## Skills

| Skill | When |
|---|---|
| `live-checks` | Checking a change against a real Mac |
| `update-library` | Taking a new version of rootshell-vnc |
| `release` | Making and publishing a version. Only when the owner asks |
