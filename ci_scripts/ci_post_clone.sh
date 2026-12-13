#!/bin/bash
# Xcode Cloud post-clone script: runs after Xcode Cloud clones the repository, in every action
# of every workflow. docs/release.md, "Xcode Cloud".
#
# It writes nothing. It checks that the clone builds the way the GitHub macOS job builds it:
# - no Config/Local.xcconfig (no team, no bundle ID prefix, no server address): test actions
#   build with the repository's placeholders and the UI tests run on fixtures (`--fixtures`),
#   never against a live account or server;
# - no Config/XcodeCloud.xcconfig in the repository (ci_pre_xcodebuild.sh writes it for
#   archive actions only, from Xcode Cloud's own variables);
# - the committed Package.resolved, which Xcode Cloud resolves Swift packages from.
set -euo pipefail

# shellcheck source=ci_scripts/common.sh
source "$(dirname "$0")/common.sh"
require_xcode_cloud
describe_action

cd "${CI_PRIMARY_REPOSITORY_PATH:?CI_PRIMARY_REPOSITORY_PATH is not set}"

[[ ! -e Config/Local.xcconfig ]] \
    || fail "Config/Local.xcconfig exists in the clone. It is per-machine and must never be committed (Config/Example.xcconfig)."
[[ ! -e "$XCODE_CLOUD_XCCONFIG" ]] \
    || fail "$XCODE_CLOUD_XCCONFIG exists in the clone. ci_pre_xcodebuild.sh writes it on Xcode Cloud; it must never be committed."
[[ -f "$PACKAGE_RESOLVED" ]] \
    || fail "$PACKAGE_RESOLVED is missing. Xcode Cloud resolves Swift packages only from it (docs/workflow.md, \"Xcode Cloud lane\")."

echo "Clone checked: no local configuration, Package.resolved present."
