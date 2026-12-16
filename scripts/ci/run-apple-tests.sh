#!/usr/bin/env bash
# Run a partition on the existing build. The wide shard also checks a fresh native iPad.
set -euo pipefail
selection="$(python3 scripts/ci/partition.py "$GROUP" filters)"
required="$(python3 scripts/ci/partition.py "$GROUP" required)"
read -r -a filters <<< "$selection"
read -r -a expected <<< "$required"
run_partition() {
    local label="$1" destination="$2"
    bundle="$RESULTS/test-$label.xcresult"
    echo "Testing $label on $destination"
    xcodebuild -project OpenTodo.xcodeproj test-without-building \
        -scheme OpenTodo -destination "$destination" \
        -parallel-testing-enabled NO "${filters[@]}" \
        -test-timeouts-enabled YES -collect-test-diagnostics never \
        -default-test-execution-time-allowance 180 -maximum-test-execution-time-allowance 180 \
        -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$bundle" || {
        code=$?
        if [[ $code != 65 || ${GITHUB_EVENT_NAME:-} != pull_request || ! $GROUP =~ ^(drag|accent)$ ]]; then
            exit "$code"
        fi
        # Defer only a completed single-method failure to the explicit assertion step.
        xcrun xcresulttool get test-results tests --path "$bundle" > "$RESULTS/$label.json"
        python3 scripts/ci/private_result.py classify "$GROUP" "$RESULTS/$label.json"
        echo "failed=true" >> "$GITHUB_OUTPUT"
        exit 0
    }
    xcrun xcresulttool get test-results tests --path "$bundle" > "$RESULTS/$label.json"
    python3 scripts/ci/apple_plan.py "$RESULTS/$label.json" "${expected[@]}" | tee -a "$GITHUB_STEP_SUMMARY"
}

run_partition "$GROUP" "$DESTINATION"
if [[ $GROUP == wide ]]; then
    # Public and private navigation jobs share this entry point. Reuse the universal
    # build, but never inherit a compact window from a previous iPhone-only install.
    xcrun simctl shutdown "${DESTINATION##*id=}" || true
    ipad=$(xcrun simctl create "Dayline iPad ${RUNNER_NAME:-local} $$" \
        com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB \
        com.apple.CoreSimulator.SimRuntime.iOS-27-2)
    trap 'xcrun simctl delete "$ipad"' EXIT
    xcrun simctl bootstatus "$ipad" -b
    run_partition ipad "platform=iOS Simulator,id=$ipad"
fi
