#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Test the same dependency configuration that the caller will package.
if ! xcrun --find xctest >/dev/null 2>&1; then
    echo "Select full Xcode to run the required native regression tests." >&2
    exit 1
fi
swift run "$@" VoiceBarCoreTests
swift test "$@"
