#!/usr/bin/env bash
set -euo pipefail

if ! xcrun simctl list runtimes -j | python3 -c 'import json,sys; sys.exit(not any(r["identifier"].endswith(".watchOS-27-0") and r["isAvailable"] for r in json.load(sys.stdin)["runtimes"]))'; then
  xcodebuild -downloadPlatform watchOS -buildVersion 27.0
fi
# Newly installed runtimes may not have any devices yet.
watch_type="$(xcrun simctl list devicetypes -j | python3 -c 'import json,sys; print(next(d["identifier"] for d in json.load(sys.stdin)["devicetypes"] if d["name"] == "Apple Watch Series 12 (46mm)"))')"

mkdir -p "$TEST_RUNNER_SNAPSHOT_ARTIFACTS"
udid=""
cleanup() {
    if [[ -n "$udid" ]]; then
        xcrun simctl shutdown "$udid" 2>/dev/null || true
        xcrun simctl delete "$udid" || true
        udid=""
    fi
}
trap cleanup EXIT

# CoreSimulator can report a completed boot before Xcode sees the destination.
# Retry only that lookup failure, before running either language.
for attempt in 1 2; do
    udid="$(xcrun simctl create "CI Watch snapshots" "$watch_type" com.apple.CoreSimulator.SimRuntime.watchOS-27-0)"
    DESTINATION="platform=watchOS Simulator,id=$udid"
    xcrun simctl bootstatus "$udid" -b
    log="$RESULTS/watch-build-$attempt.log"
    if scripts/ci/xcodebuild.sh build-for-testing -scheme OpenTodoWatchSnapshots \
        -destination "$DESTINATION" -destination-timeout 120 -derivedDataPath "$DERIVED_DATA" \
        -resultBundlePath "$RESULTS/build-watch-snapshots-$attempt.xcresult" 2>&1 | tee "$log"; then
        break
    else
        code=$?
    fi
    if [[ $attempt -eq 2 || $code -ne 70 ]] ||
        ! grep -Fq 'Unable to find a device matching the provided destination specifier' "$log"; then
        exit "$code"
    fi
    echo "::warning::Xcode could not find the booted Watch simulator. Recreating it once."
    cleanup
done

status=0
for region in en_US de_DE; do
  xcodebuild -project OpenTodo.xcodeproj test-without-building -scheme OpenTodoWatchSnapshots -destination "$DESTINATION" \
    -testLanguage "${region%_*}" -testRegion "$region" -collect-test-diagnostics never \
    -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$RESULTS/test-watch-$region.xcresult" || status=1
done
exit "$status"
