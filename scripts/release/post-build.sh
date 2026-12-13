#!/usr/bin/env bash
# After a TestFlight build without a tag: the changelog entry, the build's "What to Test" in
# TestFlight and the changelog pull request, in one command (docs/release.md, "Builds without
# a tag").
#
# Usage (on the Mac that uploaded the build, from anywhere in the repository):
#   scripts/release/post-build.sh [--since <commit>] [--version <x.y.z>] [--no-upload]
#                                 [--dry-run] [--repo <owner/name>] [--bodies-dir <dir>]
#                                 <build number> <commit>
#
#   <build number>  The build's number, as archive.sh printed it (for example 20261210.1515).
#   <commit>        The commit the build was made from. It must be on origin/main.
#   --since         The commit of the previous build. Default: the one the newest entry on
#                   the changelog page names (its data-commit).
#   --version       Default: MARKETING_VERSION in project.yml.
#   --no-upload     Don't set "What to Test" in TestFlight (testflight_notes.py dry run).
#   --dry-run       Write everything locally, then stop: no upload, no push, no pull request.
#                   The changes are left in build/changelog/<build>/changelog.diff.
#   --repo          The GitHub repository (default: read from the remote "origin").
#   --bodies-dir    Read pull request descriptions from <dir>/<number>.md instead of GitHub.
#
# Steps, on a temporary worktree of origin/main (the checkout you run it in is not touched):
#   1. scripts/release/changelog.py build: the entry "Version <x.y.z> (<build>)" with
#      data-commit, website/changelog.xml, the tester notes, the release text and the social
#      drafts;
#   2. scripts/release/testflight_notes.py --upload: "What to Test" for the build in TestFlight,
#      once App Store Connect has processed it (the API key from the variables archive.sh
#      uses, and OPENTODO_EXPECT_BUNDLE_ID or OPENTODO_ASC_APP_ID);
#   3. a branch changelog/build-<build> and the pull request "Changelog: TestFlight build
#      <build>" (## Changelog: none), opened with `gh api` (REST).
#
# Output: build/changelog/<build>/ (git-ignored): the tester notes, release-notes.md,
# release-post.txt and release-thread.txt (drafts; nothing is posted), the pull request's
# address and post-build.log. On screen only the build number and these paths; the logs hold
# the details and no secret (the scripts print no key, token, team, bundle ID or server).
set -euo pipefail
# Written for the bash 3.2 in macOS.

fail() { echo "error: $*" >&2; exit 1; }
usage() { awk 'NR == 1 { next } /^# Steps,/ { exit } { sub(/^# ?/, ""); print }' "$0"; }

since="auto"
version=""
upload=1
dry_run=0
repo=""
bodies_dir=""
positional=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --since) [[ $# -ge 2 ]] || fail "--since needs a commit"; since="$2"; shift 2 ;;
        --version) [[ $# -ge 2 ]] || fail "--version needs a value"; version="$2"; shift 2 ;;
        --no-upload) upload=0; shift ;;
        --dry-run) dry_run=1; upload=0; shift ;;
        --repo) [[ $# -ge 2 ]] || fail "--repo needs owner/name"; repo="$2"; shift 2 ;;
        --bodies-dir) [[ $# -ge 2 ]] || fail "--bodies-dir needs a folder"; bodies_dir="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*) fail "unknown option $1 (see --help)" ;;
        *) positional+=("$1"); shift ;;
    esac
done
[[ ${#positional[@]} -eq 2 ]] || fail "give the build number and the commit (see --help)"
build="${positional[0]}"
commit_arg="${positional[1]}"
[[ "$build" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || fail "the build number must look like 20261210.1515 or 42"
[[ -z "$version" || "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "the version must look like 0.1.0"
if [[ -n "$bodies_dir" ]]; then
    [[ -d "$bodies_dir" ]] || fail "--bodies-dir is not a folder"
    bodies_dir="$(cd "$bodies_dir" && pwd -P)"
fi

root="$(git rev-parse --show-toplevel 2>/dev/null)" || fail "run it inside the repository"
cd "$root"
out="$root/build/changelog/$build"
mkdir -p "$out"
log="$out/post-build.log"
: >"$log"
step_failed() { fail "$1; see $log"; }

if [[ -z "$repo" ]]; then
    remote="$(git remote get-url origin 2>/dev/null)" || fail "no remote origin; give --repo owner/name"
    repo="$(printf '%s\n' "$remote" | sed -nE 's#^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)([^/]+/[^/]+)$#\2#p')"
    repo="${repo%.git}"
fi
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "could not tell the GitHub repository; give --repo owner/name"

git fetch -q origin main >>"$log" 2>&1 || step_failed "git fetch failed"
commit="$(git rev-parse -q --verify "$commit_arg^{commit}")" || fail "$commit_arg is not a commit here"
git merge-base --is-ancestor "$commit" origin/main || fail "the commit is not on origin/main; builds for testers come from main"

work="$(mktemp -d "${TMPDIR:-/tmp}/dayline-post-build.XXXXXX")"
cleanup() {
    git -C "$root" worktree remove --force "$work/tree" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
git worktree add -q --detach "$work/tree" origin/main >>"$log" 2>&1 || step_failed "could not make a worktree of origin/main"
tree="$work/tree"

echo "Build $build"

# 1. The changelog entry, the feed, the tester notes and the drafts.
sources=(--repo "$repo")
if [[ -n "$bodies_dir" ]]; then
    sources=(--bodies-dir "$bodies_dir")
elif [[ -z "${GITHUB_TOKEN:-}" ]]; then
    GITHUB_TOKEN="$(gh auth token 2>>"$log")" || step_failed "no GitHub token (gh auth login, or set GITHUB_TOKEN)"
fi
export GITHUB_TOKEN="${GITHUB_TOKEN:-}"
version_args=()
[[ -z "$version" ]] || version_args=(--version "$version")
python3 "$tree/scripts/release/changelog.py" build --root "$tree" --build "$build" --until "$commit" \
    --since "$since" --out-dir "$out" "${sources[@]}" ${version_args[@]+"${version_args[@]}"} >>"$log" 2>&1 \
    || step_failed "changelog.py build failed"
notes="$out/WhatToTest.en-US.txt"
cp "$tree/TestFlight/WhatToTest.en-US.txt" "$notes"
echo "Tester notes: $notes"
echo "Release text: $out/release-notes.md"
echo "Social drafts: $out/release-post.txt, $out/release-thread.txt"

# 2. "What to Test" in TestFlight.
upload_args=()
[[ $upload -eq 0 ]] || upload_args=(--upload)
python3 "$tree/scripts/release/testflight_notes.py" --build "$build" --file "$notes" \
    ${version_args[@]+"${version_args[@]}"} ${upload_args[@]+"${upload_args[@]}"} >>"$log" 2>&1 \
    || step_failed "testflight_notes.py failed (run it again on its own: scripts/release/testflight_notes.py --build $build --file $notes --upload)"
if [[ $upload -eq 1 ]]; then
    echo "TestFlight: What to Test set (details in $log)"
else
    echo "TestFlight: not uploaded (dry run in $log)"
fi

# 3. The pull request.
branch="changelog/build-$build"
git -C "$tree" add website/changelog.html website/changelog.xml TestFlight/WhatToTest.en-US.txt
if git -C "$tree" diff --cached --quiet; then
    echo "Pull request: none needed, the page already has this build ($log)"
    exit 0
fi
if [[ $dry_run -eq 1 ]]; then
    git -C "$tree" diff --cached >"$out/changelog.diff"
    echo "Dry run: changes in $out/changelog.diff; nothing pushed"
    exit 0
fi
if git ls-remote --exit-code --heads origin "$branch" >>"$log" 2>&1; then
    fail "the branch $branch exists already (perhaps with edits); delete it to write it afresh"
fi
git -C "$tree" commit -q -m "Changelog: TestFlight build $build" \
    -m "Written by scripts/release/post-build.sh from the pull requests merged since the previous build." \
    >>"$log" 2>&1 || step_failed "git commit failed"
git -C "$tree" push -q origin "HEAD:refs/heads/$branch" >>"$log" 2>&1 || step_failed "git push failed"
body="$out/pull-request.md"
cat >"$body" <<EOF
The changelog entry for TestFlight build $build on dayline-todo.app/changelog, its feed and the build's tester notes, written by \`scripts/release/post-build.sh\` from the \`## Changelog\` and \`## What to test\` sections of the pull requests merged since the previous build.

Polish a line in \`website/changelog.html\` if needed, then run \`python3 scripts/release/changelog.py feed\`. Merging deploys the site.

## Changelog

none
EOF
gh api -X POST "repos/$repo/pulls" -f "title=Changelog: TestFlight build $build" -f "head=$branch" \
    -f base=main -F "body=@$body" --jq .html_url >"$out/pull-request.txt" 2>>"$log" \
    || step_failed "could not open the pull request; the branch $branch is pushed: open it by hand"
echo "Pull request: $out/pull-request.txt"
