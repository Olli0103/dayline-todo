#!/usr/bin/env bash
# Compare both languages against the checked-in references, even after a failure.
set -euo pipefail
export TEST_RUNNER_TZ=Europe/Berlin
export TEST_RUNNER_SNAPSHOT_ARTIFACTS="$GITHUB_WORKSPACE/$RESULTS/snapshot-artifacts"
mkdir -p "$TEST_RUNNER_SNAPSHOT_ARTIFACTS"
# Wait for SpringBoard before launching the test host, including on a fresh runner.
xcrun simctl bootstatus "${DESTINATION##*id=}" -b
status=0
passes=(current)
if [[ "${REPEAT_SNAPSHOTS:-false}" == true ]]; then passes+=(baseline); fi
for pass in "${passes[@]}"; do
    export TEST_RUNNER_DAYLINE_SNAPSHOT_BASELINE="$pass"
    for region in en_US de_DE; do
        echo "::group::App snapshots ($pass, $region)"
        scripts/ci/xcodebuild.sh test-without-building \
            -scheme OpenTodoSnapshots -destination "$DESTINATION" \
            -testLanguage "${region%_*}" -testRegion "$region" \
            -collect-test-diagnostics never -derivedDataPath "$DERIVED_DATA" \
            -resultBundlePath "$RESULTS/test-screens-$region-$pass.xcresult" || status=1
        echo "::endgroup::"
    done
done
exit "$status"
