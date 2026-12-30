#!/bin/bash
# Builds build/app/MacRein.app and signs it.
# MACREIN_PROFILE: a provisioning profile for com.machscout.macrein.app, from outside of this repository. Without it the
# app keeps passwords in the login Keychain and says so in its window, and agents can't connect.
# SIGN_IDENTITY: name of a certificate; without it the first Developer ID Application or Apple Development one is taken,
# and without any the app is signed for this Mac only.
# FOR_RELEASE=1 (release.sh): for Intel and Apple silicon, with a profile that is for every Mac and a time stamp.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/release-flags.sh
fail() { echo "build-app.sh: $*" >&2; exit 1; }
app=build/app/MacRein.app
if [ -n "${MACREIN_PROFILE:-}" ]; then
  wanted=$(plutil -extract com\\.apple\\.application-identifier raw App/MacRein.entitlements)
  given=$(security cms -D -i "$MACREIN_PROFILE" 2>/dev/null |
    plutil -extract Entitlements.com\\.apple\\.application-identifier raw -) || fail "can't read the profile"
  [ "$given" = "$wanted" ] || fail "the profile is for $given, not for $wanted"
fi
archs=() stamp=()
if [ -n "${FOR_RELEASE:-}" ]; then
  : "${MACREIN_PROFILE:?a release needs the profile}"
  security cms -D -i "$MACREIN_PROFILE" 2>/dev/null > /dev/null || fail "can't read the profile"
  [ "$(security cms -D -i "$MACREIN_PROFILE" 2>/dev/null | plutil -extract ProvisionsAllDevices raw - 2>/dev/null)" = true ] ||
    fail "the profile is not one for Developer ID"
  archs=(--arch arm64 --arch x86_64) stamp=(--timestamp)
fi
build() { swift build -c release ${archs[@]+"${archs[@]}"} "$@"; }
for product in MacReinApp macrein; do build --product $product "${release_flags[@]}"; done
bin=$(build --show-bin-path)
rm -rf build/app; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
cp "$bin/MacReinApp" "$app/Contents/MacOS/MacRein"
# Not in MacOS: on most volumes MacRein and macrein are one name.
relay=$app/Contents/Helpers/macrein; cp "$bin/macrein" "$relay"
cp App/Info.plist "$app/Contents/"
version=$(sed -nE 's/^let version = "(.*)"$/\1/p' Sources/macrein/main.swift)
for key in CFBundleShortVersionString CFBundleVersion; do plutil -replace $key -string "$version" "$app/Contents/Info.plist"; done
if xcrun --find actool >/dev/null 2>&1; then
  scripts/icon.py build/app/MacRein.icon
  xcrun actool build/app/MacRein.icon --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 15.0 \
    --app-icon MacRein --output-partial-info-plist build/app/icon.plist >/dev/null
  rm -r build/app/MacRein.icon build/app/icon.plist
fi
[ -f "$app/Contents/Resources/MacRein.icns" ] || {
  [ -z "${FOR_RELEASE:-}" ] || fail "no icon"
  echo "No Xcode 26 or later: this build has no icon." >&2
}
if [ -n "${FOR_RELEASE:-}" ]; then
  # Only programs go into the bundle. With a bundle of its own the library would stop the app.
  [ -z "$(find "$bin" -maxdepth 1 -name '*rootshellVNC.bundle')" ] || fail "rootshellVNC has resources again: see Vendor/README.md"
  prepare_program "$app/Contents/MacOS/MacRein"; prepare_program "$relay"
fi
cp LICENSE THIRD_PARTY_NOTICES.txt "$app/Contents/Resources/"

rights=build/app/rights.plist; cp App/MacRein.entitlements "$rights"
if [ -n "${MACREIN_PROFILE:-}" ]; then
  cp "$MACREIN_PROFILE" "$app/Contents/embedded.provisionprofile"
else
  # macOS ends a program that claims these without a profile.
  for right in com.apple.application-identifier com.apple.developer.team-identifier com.apple.security.application-groups keychain-access-groups; do
    plutil -remove "${right//./\\.}" "$rights"
  done
  echo "No MACREIN_PROFILE: this build keeps passwords in the login Keychain." >&2
fi
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning |
  sed -nE 's/.*"((Developer ID Application|Apple Development): .*)"/\1/p' | sort -r | head -1)}
# The relay may only meet the app in their shared folder. Without a profile the app can't, so the relay need not.
relay_rights=(); [ -z "${MACREIN_PROFILE:-}" ] || relay_rights=(--entitlements App/relay.entitlements)
codesign --force --options runtime ${stamp[@]+"${stamp[@]}"} --identifier com.machscout.macrein ${relay_rights[@]+"${relay_rights[@]}"} --sign "${identity:--}" "$relay"
codesign --force --options runtime ${stamp[@]+"${stamp[@]}"} --entitlements "$rights" --sign "${identity:--}" "$app"
rm "$rights"
codesign --verify --strict --deep "$app"
check_native "$app"
echo "$app"
