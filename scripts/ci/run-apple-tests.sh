#!/usr/bin/env bash
# Run a partition on the existing build. A missing suite or an all-skipped wide run fails.
set -euo pipefail
selection="$(python3 scripts/ci/partition.py "$GROUP" filters)"
required="$(python3 scripts/ci/partition.py "$GROUP" required)"
read -r -a filters <<< "$selection"
read -r -a expected <<< "$required"
bundle="$RESULTS/test-$GROUP.xcresult"
echo "Testing $GROUP on $DESTINATION"
xcodebuild -project OpenTodo.xcodeproj test-without-building \
    -scheme OpenTodo -destination "$DESTINATION" \
    -parallel-testing-enabled NO "${filters[@]}" \
    -test-timeouts-enabled YES -collect-test-diagnostics never \
    -default-test-execution-time-allowance 180 -maximum-test-execution-time-allowance 180 \
    -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$bundle" || {
    code=$?
    if [[ $code != 65 || ${GITHUB_EVENT_NAME:-} != pull_request || ! $GROUP =~ ^(drag|accent)$ ]]; then
        exit "$code"
    fi
    # Defer only a completed single-method failure to the explicit assertion step.
    xcrun xcresulttool get test-results tests --path "$bundle" > "$RESULTS/$GROUP.json"
    python3 scripts/ci/private_result.py classify "$GROUP" "$RESULTS/$GROUP.json"
    echo "failed=true" >> "$GITHUB_OUTPUT"
    exit 0
}
xcrun xcresulttool get test-results tests --path "$bundle" > "$RESULTS/$GROUP.json"
python3 scripts/ci/apple_plan.py "$RESULTS/$GROUP.json" "${expected[@]}" | tee -a "$GITHUB_STEP_SUMMARY"
