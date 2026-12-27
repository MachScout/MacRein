#!/bin/bash
# Builds a release and signs it. The Keychain asks again for each unsigned
# build, because it knows a program by its signature.
# SIGN_IDENTITY: name of a certificate; without it the first Developer ID
# Application or Apple Development one is taken.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/release-flags.sh
swift build -c release --product macrein "${release_flags[@]}"
bin="$(swift build -c release --show-bin-path)/macrein"
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning |
  sed -nE 's/.*"((Developer ID Application|Apple Development): .*)"/\1/p' | sort -r | head -1)}"
if [ -n "$identity" ]; then
  codesign --force --options runtime --identifier com.machscout.macrein --sign "$identity" "$bin"
else
  echo "No certificate found: the build is not signed, and the Keychain will ask after each build." >&2
fi
echo "$bin"
