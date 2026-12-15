#!/usr/bin/env bash
# Build the app once per platform, then run unit and selected UI tests on that build.
set -euo pipefail
mkdir -p "$RESULTS"
finish() {
    python3 scripts/ci/report_timings.py results >> "$GITHUB_STEP_SUMMARY" || true
    if [[ "$PLATFORM" == Mac && -n "${RESULT_BUNDLE:-}" ]]; then
        scripts/ci/mac-ui-tests.sh report || rm -rf "$RESULT_BUNDLE"
    fi
}
trap finish EXIT
selection="$(python3 scripts/ci/apple_plan.py)"
read -r -a tests <<< "$selection"
filters=()
for test in "${tests[@]}"; do filters+=("-only-testing:$test"); done
echo "Selected: $selection"
bundle="$RESULTS/focused.xcresult"
if [[ "$PLATFORM" == Mac ]]; then
    swift test --package-path Packages/OpenTodoKit --force-resolved-versions --filter OpenTodoFeaturesTests
    # The ad-hoc signed scheme also builds the app-hosted unit tests. Its runner
    # disables automatic desktop captures and keeps the existing screen lock.
    scripts/ci/mac-ui-tests.sh build
    export ONLY_TESTING="$selection" RESULT_BUNDLE="$bundle"
    scripts/ci/mac-ui-tests.sh test
else
    destination="$(scripts/ci/ios-simulator-destination.py --name 'iPhone 18 Pro' --os 27.2 --per-runner "$RUNNER_NAME")"
    scripts/ci/xcodebuild.sh build-for-testing -scheme OpenTodo -destination "$destination" \
        -disableAutomaticPackageResolution -derivedDataPath "$DERIVED_DATA"
    xcrun simctl bootstatus "${destination##*id=}" -b
    scripts/ci/xcodebuild.sh test-without-building -scheme OpenTodo -destination "$destination" \
        -parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 180 \
        "${filters[@]}" -collect-test-diagnostics never -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$bundle"
fi
xcrun xcresulttool get test-results tests --path "$bundle" > "$RESULTS/tests.json"
python3 scripts/ci/apple_plan.py "$RESULTS/tests.json" | tee -a "$GITHUB_STEP_SUMMARY"
