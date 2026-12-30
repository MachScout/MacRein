#!/bin/bash
# Publishes the version that release.sh has packed: master and the tag go to the public repository, with a release and the two ZIPs.
# Without --yes it only checks and tells what it would do.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=MachScout/MacRein out=build/release
# git may have no login for github.com on this Mac, but gh has one.
git() { command git -c credential.helper= -c credential.helper='!gh auth git-credential' "$@"; }
fail() { echo "publish.sh: $*" >&2; exit 1; }
version=$(sed -nE 's/^let version = "(.*)"$/\1/p' Sources/macrein/main.swift)
zips=("MacRein-app-$version.zip" "macrein-$version.zip")
[ -z "$(git status --porcelain)" ] || fail "there are changes that are not committed"
[ "$(git remote get-url public)" = "https://github.com/$repo.git" ] || fail "the remote public has to be https://github.com/$repo.git"
[ "$(git config core.hooksPath)" = .githooks ] || fail "turn on the checks first: git config core.hooksPath .githooks"
[ -f "$out/commit" ] || fail "there is no notarized release in $out: run scripts/release.sh first, without --no-upload"
[ "$(cat "$out/commit")" = "$(git rev-parse HEAD)" ] || fail "$out was made from another commit: run scripts/release.sh again"
for zip in "${zips[@]}"; do (cd "$out" && shasum -a 256 -c -s "$zip.sha256") || fail "$zip has changed since it was made"; done
xcrun stapler validate -q "$out/MacRein-app-$version/MacRein.app" || fail "the app has no ticket"
spctl --assess --type execute "$out/MacRein-app-$version/MacRein.app" || fail "macOS does not accept the app"
# Right after notarization macOS may not know the program yet, and would block it for others too.
spctl --assess --type install "$out/macrein-$version/macrein" || fail "macOS does not accept the program: wait 10 minutes after release.sh"
git fetch -q origin
[ "$(git rev-parse origin/master)" = "$(git rev-parse HEAD)" ] || fail "this commit is not master of the private repository: push or pull first"
! gh release view "$version" --repo "$repo" >/dev/null 2>&1 || fail "$repo has a release $version already"
scripts/check-repo.py
awk -v v="## $version " 'index($0, v) == 1 {on = 1; next} /^## / {on = 0} on' CHANGELOG.md > "$out/notes.md"
[ -s "$out/notes.md" ] || fail "CHANGELOG.md has nothing about $version"

echo "To $repo go: master $(git rev-parse --short HEAD), the tag $version, a release with ${zips[*]} and these notes:"
cat "$out/notes.md"
echo "The commits that become public:"
git log --oneline
[ "${1:-}" = --yes ] || { echo "Nothing was done. To do it: scripts/publish.sh --yes"; exit 0; }
git rev-parse -q --verify "refs/tags/$version" >/dev/null || git tag -a "$version" -m "MacRein $version"
[ "$(git rev-parse "$version^{commit}")" = "$(git rev-parse HEAD)" ] || fail "the tag $version is on another commit"
git push origin "$version"
git push public HEAD:refs/heads/master "$version"
gh release create "$version" --repo "$repo" --verify-tag --title "MacRein $version" --notes-file "$out/notes.md" \
  "${zips[@]/#/$out/}" "$out/MacRein-app-$version.zip.sha256" "$out/macrein-$version.zip.sha256"
