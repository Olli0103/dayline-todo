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
    -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$bundle"
xcrun xcresulttool get test-results tests --path "$bundle" > "$RESULTS/$GROUP.json"
python3 scripts/ci/apple_plan.py "$RESULTS/$GROUP.json" "${expected[@]}" | tee -a "$GITHUB_STEP_SUMMARY"
