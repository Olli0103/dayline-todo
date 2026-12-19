#!/usr/bin/env bash
# Runs xcodebuild with the given arguments against OpenTodo.xcodeproj and shortens the log
# with xcbeautify when it is installed (GitHub's macOS images ship it). Exit status is
# xcodebuild's.
#
# Usage: scripts/ci/xcodebuild.sh build -scheme OpenTodo -destination 'generic/platform=macOS'
set -euo pipefail

cd "$(dirname "$0")/../.."

# Ephemeral CI builds have no editor consuming Xcode's symbol index. Keep
# archive and local behaviour intact, and always honour an explicit override.
if [[ ${GITHUB_ACTIONS:-} == true && ( ${1:-} == build || ${1:-} == build-for-testing ) ]]; then
    case " $* " in
        *" COMPILER_INDEX_STORE_ENABLE="*) ;;
        *) set -- "$@" COMPILER_INDEX_STORE_ENABLE=NO ;;
    esac
fi

if command -v xcbeautify >/dev/null 2>&1; then
    renderer="terminal"
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
        renderer="github-actions"
    fi
    xcodebuild -project OpenTodo.xcodeproj "$@" 2>&1 | xcbeautify --renderer "$renderer"
else
    xcodebuild -project OpenTodo.xcodeproj "$@"
fi
