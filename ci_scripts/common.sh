# Shared by the Xcode Cloud scripts in this folder (sourced, not run). docs/release.md, "Xcode Cloud".
# shellcheck shell=bash disable=SC2034  # the variables are used by the scripts that source this file
# Bash 3.2 (macOS /bin/bash): no associative arrays, no ${var,,}.

# Stops with a message on standard error; Xcode Cloud fails the action on a nonzero exit.
fail() {
    echo "error: $*" >&2
    exit 1
}

# These scripts only make sense on Xcode Cloud, which sets CI_XCODE_CLOUD=TRUE. On a Mac they
# would write into the working copy, so they refuse to run there.
require_xcode_cloud() {
    [[ "${CI_XCODE_CLOUD:-}" == "TRUE" ]] \
        || fail "$(basename "$0") runs only on Xcode Cloud (CI_XCODE_CLOUD is not TRUE). Locally, use scripts/release/archive.sh."
}

# One line about the running action. Never prints the bundle ID, the team or anything from the
# workflow's environment variables.
describe_action() {
    echo "Xcode Cloud: workflow '${CI_WORKFLOW:-?}', action ${CI_XCODEBUILD_ACTION:-?}," \
        "platform ${CI_PRODUCT_PLATFORM:-?}, scheme ${CI_XCODE_SCHEME:-?}," \
        "start condition ${CI_START_CONDITION:-?}${CI_PULL_REQUEST_NUMBER:+, pull request #$CI_PULL_REQUEST_NUMBER}."
}

# The xcconfig that ci_pre_xcodebuild.sh writes for an archive, relative to the repository root.
# Config/Base.xcconfig includes it after Local.xcconfig; it is git-ignored.
XCODE_CLOUD_XCCONFIG="Config/XcodeCloud.xcconfig"

# Package pins Xcode Cloud resolves from; it never resolves packages by itself.
PACKAGE_RESOLVED="OpenTodo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
