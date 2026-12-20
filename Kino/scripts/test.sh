#!/bin/bash
# Runs every test, in groups side by side.
# Usage: scripts/test.sh [folder of media files to try as well]
set -uo pipefail
cd "$(dirname "$0")/.."
LOGS=build/tests; rm -rf "$LOGS"; mkdir -p "$LOGS"
xcodegen generate --quiet
COMMON=(-project Kino.xcodeproj -scheme Kino -derivedDataPath build/test -destination "platform=macOS,arch=arm64")
xcodebuild "${COMMON[@]}" build-for-testing -quiet >"$LOGS/build.log" 2>&1 || { grep -E 'error' "$LOGS/build.log" | sort -u; exit 1; }
E=KinoTests/EngineTests
CODECS=$(grep -oE 'test[A-Za-z0-9]+PlaysThrough[A-Za-z]*' KinoTests/EngineTests.swift | sort -u)
group() {
    local name=$1; shift
    xcodebuild "${COMMON[@]}" -resultBundlePath "$LOGS/$name.xcresult" test-without-building "$@" >"$LOGS/$name.log" 2>&1
    local result=$?
    echo "$name: $(grep -E 'Executed [0-9]+ test' "$LOGS/$name.log" | tail -1 | xargs)"
    grep -E '\.swift:[0-9]+: error|^LIB' "$LOGS/$name.log"
    return $result
}
PIDS=()
group codecs-1 $(printf -- "-only-testing:$E/%s " $(echo "$CODECS" | awk 'NR % 2')) & PIDS+=($!)
group codecs-2 $(printf -- "-only-testing:$E/%s " $(echo "$CODECS" | awk 'NR % 2 == 0')) & PIDS+=($!)
group control -only-testing:$E $(printf -- "-skip-testing:$E/%s " $CODECS) & PIDS+=($!)
group model -only-testing:KinoTests/ModelTests -only-testing:KinoTests/LayoutTests -only-testing:KinoTests/WindowTests -only-testing:KinoTests/QueueTests -only-testing:KinoTests/SoundTests -only-testing:KinoTests/OsXLandTests & PIDS+=($!)
if [ -n "${1:-}" ]; then
    TEST_RUNNER_KINO_LIBRARY="$1" group library -only-testing:KinoTests/LibraryTests & PIDS+=($!)
fi
STATUS=0
for pid in "${PIDS[@]}"; do wait "$pid" || STATUS=1; done
exit $STATUS
