#!/bin/bash
# Xcode Cloud pre-xcodebuild script: runs right before each xcodebuild command.
# docs/release.md, "Xcode Cloud".
#
# Build and test actions: nothing to do. They build like the GitHub macOS job, with the
# repository's placeholder bundle ID prefix and no team (the simulator needs no signing).
#
# Archive actions: a TestFlight build needs the real bundle ID and the team, which the repository
# never contains (they live in the untracked Config/Local.xcconfig on the owner's Mac). Xcode
# Cloud knows the bundle ID: CI_BUNDLE_ID is the bundle ID of the workflow's product (the App Store
# Connect app). The team comes from CI_TEAM_ID where Xcode Cloud sets it; it did not on the first
# archive (2026-12-08), and App Store Connect refuses custom variables named CI_*, so the workflow
# "TestFlight" sets XCODE_CLOUD_TEAM_ID instead. This script writes the two, and nothing else, into
# Config/XcodeCloud.xcconfig (git-ignored), which Config/Base.xcconfig includes. No server
# address: Release builds never embed one (Config/Base.xcconfig), and ci_post_xcodebuild.sh
# checks the archive as scripts/release/archive.sh does.
set -euo pipefail

# shellcheck source=ci_scripts/common.sh
source "$(dirname "$0")/common.sh"
require_xcode_cloud
describe_action

if [[ "${CI_XCODEBUILD_ACTION:-}" != "archive" ]]; then
    echo "Not an archive: building with the repository's placeholders, as the GitHub macOS job does."
    exit 0
fi

bundle_id="${CI_BUNDLE_ID:-}"
team="${CI_TEAM_ID:-${XCODE_CLOUD_TEAM_ID:-}}"
[[ "$bundle_id" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] \
    || fail "CI_BUNDLE_ID is missing or not a bundle ID."
[[ "$bundle_id" != com.example* ]] \
    || fail "CI_BUNDLE_ID is the placeholder prefix: the workflow's product must be the App Store Connect app (docs/release.md)."
[[ "$bundle_id" != *.watchkitapp ]] \
    || fail "The workflow's product is the Watch app. Choose the OpenTodo app as product; the Watch app ships inside its iOS archive."
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] \
    || fail "No team ID: CI_TEAM_ID is not set and XCODE_CLOUD_TEAM_ID (a custom environment variable of the workflow \"TestFlight\", docs/release.md) is missing or not a 10-character team ID."

cd "${CI_PRIMARY_REPOSITORY_PATH:?CI_PRIMARY_REPOSITORY_PATH is not set}"
[[ ! -e Config/Local.xcconfig ]] \
    || fail "Config/Local.xcconfig exists in the clone; it must never be committed."

python3 scripts/release/release_gate.py || fail "Release CI must pass before a Cloud archive"

cat >"$XCODE_CLOUD_XCCONFIG" <<EOF
// Written by ci_scripts/ci_pre_xcodebuild.sh on Xcode Cloud for this archive. Never commit it.
BUNDLE_ID_PREFIX = $bundle_id
DEVELOPMENT_TEAM = $team
EOF
echo "Wrote $XCODE_CLOUD_XCCONFIG: bundle ID prefix and team from Xcode Cloud (values not printed)."
