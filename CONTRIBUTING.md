# Contributing

Bug reports, ideas and pull requests are welcome in [MachScout/MacRein](https://github.com/MachScout/MacRein).

## Bugs and ideas

[Open an issue](https://github.com/MachScout/MacRein/issues/new/choose). A good bug report has:

- the version of MacRein (`macrein --version`, or *About MacRein* in the app), and of macOS on both Macs;
- what you did, what you expected and what happened;
- the message of the error. Look through it first: it can hold names, addresses and paths.

A security problem goes to [SECURITY.md](SECURITY.md) instead.

## Pull requests

1. For a larger change open an issue first, so that nobody works for nothing.
2. Fork the repository and make a branch from `master`. One change for each pull request.
3. Follow [AGENTS.md](AGENTS.md): it has the rules for code, tests and documents, for people and for coding agents.
   [Development](docs/development.md) tells how to build and test.
4. Say what you checked, on which macOS, and what you did not check.

Development goes on in a private repository, and `master` here changes only with a release. So an accepted pull request is taken over there as
one commit with you as its author, and comes back here with the next release. The pull request is then closed with a note, not merged with the
button.

Contributions are under the [MIT license](LICENSE), like the rest.
