#!/usr/bin/env bash
# Usage: bash scripts/ci/ipad-keyboard.sh SIMULATOR_UDID xcodebuild test-without-building ...
set -euo pipefail
device=$1
shift
folder=$(mktemp -d /tmp/dayline-ipad.XXXXXXXX)
cleanup() {
    if [[ -n ${helper:-} ]]; then
        kill "$helper" 2>/dev/null || true
        wait "$helper" 2>/dev/null || true
    fi
    rm -rf "$folder"
}
trap cleanup EXIT
xcrun --sdk macosx clang -fobjc-arc -framework Foundation scripts/ci/ipad-keyboard.m -o "$folder/keyboard"
"$folder/keyboard" "${DEVELOPER_DIR:-$(xcode-select -p)}" "$device" "$folder" &
helper=$!
for ((attempt=0; attempt<150; attempt++)); do
    [[ -f "$folder/ready" ]] && break
    kill -0 "$helper" 2>/dev/null || break
    sleep 0.1
done
[[ -f "$folder/ready" ]] || { echo "iPad keyboard failed to start" >&2; exit 1; }
TEST_RUNNER_DAYLINE_KEYBOARD="$folder" "$@"
kill -0 "$helper" || { echo "iPad keyboard helper stopped unexpectedly" >&2; exit 1; }
