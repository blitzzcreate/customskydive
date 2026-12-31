#!/bin/bash
# Tests FridayCore on Linux using Docker. Mac-only code isn't built here; CI does that.
# Extra arguments go to the test runner, such as: --filter PhraseTests
set -euo pipefail
cd "$(dirname "$0")/.."
image=mirror.gcr.io/library/swift:6.2
libs=/tmp/friday-swiftlibs
docker run --rm -v "$PWD:/w" -w /w "$image" swift build --build-tests --scratch-path /w/.build/linux > /tmp/friday-build.log 2>&1 || { grep -E "error:" /tmp/friday-build.log | sort -u | head -30; exit 1; }
if [[ ! -d $libs ]]; then
    id=$(docker create "$image"); docker cp -q "$id:/usr/lib/swift/linux" "$libs.$$"; docker rm "$id" >/dev/null
    mv -T "$libs.$$" "$libs" 2>/dev/null || rm -rf "$libs.$$"
fi
LD_LIBRARY_PATH=$libs .build/linux/debug/FridayPackageTests.xctest --testing-library swift-testing --no-parallel "$@" 2>&1 | sed "s,\x1b\[[0-9;]*m,,g" | grep -vE "◇|✔ (Test|Suite) .* passed|↳"
