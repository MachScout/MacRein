#!/bin/bash
# Unit tests of MacRein, then of the library. No Mac, network or Keychain involved.
# Arguments go to swift test, for a part of MacRein's tests; then the library is left out.
set -euo pipefail
cd "$(dirname "$0")/.."
swift test "$@"
[ $# -gt 0 ] || swift test --package-path Vendor/rootshell-vnc
