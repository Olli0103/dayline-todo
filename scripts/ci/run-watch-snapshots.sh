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

create_watch() {
    udid="$(xcrun simctl create "CI Watch snapshots" "$watch_type" com.apple.CoreSimulator.SimRuntime.watchOS-27-0)" || return 1
    xcrun simctl bootstatus "$udid" -b
}

# Each xcodebuild process resolves the destination independently. Share one
# replacement across build and both languages. Never retry a test assertion.
attempt=1
run_on_watch() {
    local bundle=$1 code log
    shift
    while true; do
        log="$RESULTS/$bundle-$attempt.log"
        if "$@" -scheme OpenTodoWatchSnapshots -destination "platform=watchOS Simulator,id=$udid" \
            -destination-timeout 120 -derivedDataPath "$DERIVED_DATA" \
            -resultBundlePath "$RESULTS/$bundle-$attempt.xcresult" 2>&1 | tee "$log"; then
            return 0
        else
            code=$?
        fi
        if [[ $attempt -eq 2 ]]; then return "$code"; fi
        if [[ $code -eq 70 ]] &&
            grep -Fq 'Unable to find a device matching the provided destination specifier' "$log"; then
            echo "::warning::Xcode lost the Watch simulator during $bundle. Recreating it once."
        elif [[ $code -eq 65 && $bundle == test-watch-* ]] &&
            grep -F 'Failed to install or launch the test runner' "$log" |
                grep -Fq 'Busy ("Application has termination assertions")' &&
            ! grep -Eq 'Test Case .*failed|Recorded an issue|Suite .*failed after' "$log"; then
            echo "::warning::Watch launch blocked by pending termination during $bundle. Recreating it once."
        else
            return "$code"
        fi
        attempt=2
        cleanup
        create_watch || return 1
    done
}

create_watch
run_on_watch build-watch-snapshots scripts/ci/xcodebuild.sh build-for-testing
status=0
for region in en_US de_DE; do
    run_on_watch "test-watch-$region" xcodebuild -project OpenTodo.xcodeproj test-without-building \
        -testLanguage "${region%_*}" -testRegion "$region" -collect-test-diagnostics never || status=1
done
exit "$status"
