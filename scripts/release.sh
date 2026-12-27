#!/bin/bash
# Builds, signs, notarizes and packs the commit of this checkout: build/release/macrein-<version>.zip
# NOTARY_PROFILE names a profile of notarytool in the Keychain, made once with: xcrun notarytool store-credentials
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
fail() { echo "release.sh: $*" >&2; exit 1; }
profile=${NOTARY_PROFILE:?name a profile of notarytool}
[ -z "$(git status --porcelain)" ] || fail "there are changes that are not committed"
scripts/check-repo.py
version=$(sed -nE 's/^let version = "(.*)"$/\1/p' Sources/macrein/main.swift)
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')}
[ -n "$identity" ] || fail "no Developer ID Application certificate"
out=$root/build/release name=macrein-$version
rm -rf "$out"; mkdir -p "$out/$name"

# SwiftPM writes the path of the build folder into the program, so it is built outside of the home folder.
work=$(mktemp -d /private/tmp/macrein-build.XXXXXX); trap 'rm -rf "$work"' EXIT
git archive HEAD | tar -x -C "$work"
. scripts/release-flags.sh
swift build --package-path "$work" -c release --product macrein --arch arm64 --arch x86_64 "${release_flags[@]}"
bin=$(swift build --package-path "$work" -c release --arch arm64 --arch x86_64 --show-bin-path)
cp "$bin/macrein" "$out/$name/"
# Only the program is packed. With a bundle of its own the library would stop the program at its first message.
[ -z "$(find "$bin" -maxdepth 1 -name '*rootshellVNC.bundle')" ] || fail "rootshellVNC has resources again: see Vendor/README.md"
cp README.md LICENSE THIRD_PARTY_NOTICES.txt "$out/$name/"
# The program has to start with what every macOS has, so it looks for libraries nowhere else, such as in Xcode.
otool -l "$out/$name/macrein" | awk '$1 == "path" && $2 != "/usr/lib/swift" {print $2}' | sort -u | while read -r path; do
  install_name_tool -delete_rpath "$path" "$out/$name/macrein" 2>/dev/null
done
for arch in $(lipo -archs "$out/$name/macrein"); do
  others=$(otool -arch "$arch" -L "$out/$name/macrein" | awk 'NR > 1 && $1 !~ "^(/usr/lib|/System)/" {print $1}')
  [ -z "$others" ] || fail "$arch needs a library that is not a part of every macOS: $others"
done
strip -S "$out/$name/macrein"
codesign --force --options runtime --timestamp --identifier com.machscout.macrein --sign "$identity" "$out/$name/macrein"
codesign --verify --strict "$out/$name/macrein"
if LC_ALL=C grep -rlaF "$HOME/" "$out/$name"; then fail "these files hold paths of this Mac"; fi
[ "$("$out/$name/macrein" --version)" = "$version" ] || fail "the program has another version"

(cd "$out" && ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent "$name" "$name.zip")
# A ticket can't be stapled to a program without a bundle: Gatekeeper asks Apple for it.
xcrun notarytool submit "$out/$name.zip" --keychain-profile "$profile" --wait --output-format json > "$out/notary.json"
status=$(plutil -extract status raw "$out/notary.json")
if [ "$status" != Accepted ]; then
  xcrun notarytool log "$(plutil -extract id raw "$out/notary.json")" --keychain-profile "$profile" >&2
  fail "Apple says $status"
fi
(cd "$out" && shasum -a 256 "$name.zip" > "$name.zip.sha256" && cat "$name.zip.sha256")
git rev-parse HEAD > "$out/commit"
echo "ready: $out/$name.zip"
