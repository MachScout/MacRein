# Development

The rules, also for coding agents, are in [AGENTS.md](../AGENTS.md).

## Build

Needs Swift 6.2.3 or later on macOS 15 or later.

```bash
scripts/build.sh
```

prints the path of the program. It is signed with a certificate from your Keychain if there is one, so that the Keychain knows the program
again after the next build; `SIGN_IDENTITY` names another certificate. Leave the program in the build folder: it needs the `.bundle` folder
next to it.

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

Against a real Mac: [the skill `live-checks`](../.claude/skills/live-checks/SKILL.md).

## Branches

`master` is what is released next, and it is public. Work goes on in branches of the private repository `MacRein-private`: `feature/…`,
`fix/…`, `docs/…`, `release/…`. A branch comes to `master` as one squash commit and stays in the private repository. The public repository
gets `master` and version tags together with a release; `.githooks/pre-push` refuses anything else.

## Versions

[Semantic Versioning](https://semver.org), tags without `v`. The version is in `Sources/macrein/main.swift` and has a section in
`CHANGELOG.md`. Steps of a release: [the skill `release`](../.claude/skills/release/SKILL.md).
