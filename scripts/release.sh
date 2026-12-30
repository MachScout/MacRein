#!/bin/bash
# Builds, signs, notarizes and packs the commit of this checkout into build/release, as two files:
# MacRein-app-<version>.zip, the app with its macrein inside, and macrein-<version>.zip, the program alone.
# MACREIN_PROFILE: the provisioning profile of the app for Developer ID, from outside of this repository.
# NOTARY_PROFILE names a profile of notarytool in the Keychain, made once with: xcrun notarytool store-credentials
# --no-upload does everything but notarizing: a trial. publish.sh does not take its files.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
fail() { echo "release.sh: $*" >&2; exit 1; }
case "${1:-}" in "") uploads=1;; --no-upload) uploads=;; *) fail "unknown: $1";; esac
[ -z "$uploads" ] || profile=${NOTARY_PROFILE:?name a profile of notarytool}
app_profile=${MACREIN_PROFILE:?name the provisioning profile of the app}
app_profile=$(cd "$(dirname "$app_profile")" && pwd)/$(basename "$app_profile")
[ -z "$(git status --porcelain)" ] || fail "there are changes that are not committed"
scripts/check-repo.py
version=$(sed -nE 's/^let version = "(.*)"$/\1/p' Sources/macrein/main.swift)
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')}
[ -n "$identity" ] || fail "no Developer ID Application certificate"
# Not MacRein-<version>: on most volumes that is the same name as macrein-<version>.
out=$root/build/release name=macrein-$version app_name=MacRein-app-$version
rm -rf "$out"; mkdir -p "$out/$name" "$out/$app_name"

# SwiftPM writes the path of the build folder into the program, so it is built outside of the home folder.
work=$(mktemp -d /private/tmp/macrein-build.XXXXXX); trap 'rm -rf "$work"' EXIT
git archive HEAD | tar -x -C "$work"
. scripts/release-flags.sh
FOR_RELEASE=1 MACREIN_PROFILE=$app_profile SIGN_IDENTITY=$identity "$work/scripts/build-app.sh"
app=$out/$app_name/MacRein.app
ditto "$work/build/app/MacRein.app" "$app"
bin=$(swift build --package-path "$work" -c release --arch arm64 --arch x86_64 --show-bin-path)
cp "$bin/macrein" "$out/$name/"
prepare_program "$out/$name/macrein"
codesign --force --options runtime --timestamp --identifier com.machscout.macrein --sign "$identity" "$out/$name/macrein"
for folder in "$out/$name" "$out/$app_name"; do cp README.md LICENSE THIRD_PARTY_NOTICES.txt "$folder/"; done

codesign --verify --strict "$out/$name/macrein"
codesign --verify --strict --deep "$app"
check_native "$out"
for program in "$out/$name/macrein" "$app/Contents/Helpers/macrein" "$app"; do
  # No pipe into grep -q: with pipefail its early end would count as a failure.
  about=$(codesign -dvv "$program" 2>&1)
  [[ $about == *"flags=0x10000(runtime)"* && $about == *Timestamp=* ]] || fail "$program has no hardened runtime or time stamp"
done
if LC_ALL=C grep -rlaF "$HOME/" "$out"; then fail "these files hold paths of this Mac"; fi
for program in "$out/$name/macrein" "$app/Contents/Helpers/macrein"; do
  # With a folder of its own, so that it does not touch what is in the home folder.
  [ "$(MACREIN_HOME=$work/home "$program" --version)" = "$version" ] || fail "$program has another version"
done
[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version" ] || fail "the app has another version"

pack() { (cd "$out" && rm -f "$1.zip" && ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent "$1" "$1.zip"); }
pack "$name"; pack "$app_name"
[ -n "$uploads" ] || { echo "not notarized, only for a trial: $out"; exit 0; }
for file in "$name" "$app_name"; do
  xcrun notarytool submit "$out/$file.zip" --keychain-profile "$profile" --wait --output-format json > "$out/$file.json"
  status=$(plutil -extract status raw "$out/$file.json")
  if [ "$status" != Accepted ]; then
    xcrun notarytool log "$(plutil -extract id raw "$out/$file.json")" --keychain-profile "$profile" >&2
    fail "Apple says $status to $file"
  fi
done
# A ticket can't be stapled to a program without a bundle: Gatekeeper asks Apple for it. The app carries its own.
xcrun stapler staple "$app"
xcrun stapler validate "$app"
pack "$app_name"
for file in "$name" "$app_name"; do (cd "$out" && shasum -a 256 "$file.zip" > "$file.zip.sha256" && cat "$file.zip.sha256"); done
git rev-parse HEAD > "$out/commit"
echo "ready: $out"
