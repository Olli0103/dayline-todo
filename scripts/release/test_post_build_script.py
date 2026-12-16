#!/usr/bin/env python3
"""Tests for post-build.sh on a throwaway repository with a local "origin" and a stand-in for
gh. Nothing goes to GitHub or App Store Connect: descriptions come from --bodies-dir and
"What to Test" is not uploaded (--no-upload, --dry-run).

Run: python3 -m unittest discover -s scripts/release -p 'test_*.py'
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

RELEASE = Path(__file__).resolve().parent
SCRIPT = RELEASE / "post-build.sh"
BUILD = "20261211.900"

PAGE = """<html><head></head><body>
    <!-- changelog:start -->
    <article class="release" id="v0-1-0-b20261210-1" data-commit="{commit}">
      <h2>Version 0.1.0 (20261210.1) <time datetime="2026-12-10">10 December 2026</time></h2>
      <p>Under-the-hood improvements.</p>
    </article>
    <!-- changelog:end -->
</body></html>
"""

FAKE_GH = """#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_GH_CALLS"
case "$1" in
    auth) echo fake-token ;;
    api) echo https://github.com/example/dayline/pull/7 ;;
esac
"""


class PostBuildTests(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = tempfile.TemporaryDirectory()
        base = Path(self.folder.name)
        self.origin = base / "origin.git"
        self.repo = base / "repo"
        self.bodies = base / "bodies"
        self.bin = base / "bin"
        self.calls = base / "gh-calls.txt"
        self.env = {
            **os.environ,
            "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
            "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            "FAKE_GH_CALLS": str(self.calls),
            "TMPDIR": str(base),
        }
        for name in ("OPENTODO_ASC_KEY_PATH", "OPENTODO_ASC_KEY_ID", "OPENTODO_ASC_ISSUER_ID",
                     "OPENTODO_ASC_ISSUER_ID_FILE", "GITHUB_TOKEN", "GH_TOKEN"):
            self.env.pop(name, None)
        self.bin.mkdir()
        (self.bin / "gh").write_text(FAKE_GH)
        (self.bin / "gh").chmod(0o755)
        self.bodies.mkdir()
        (self.bodies / "2.md").write_text(
            "## What to test\n\nSnooze a task.\n\n## Changelog\n\nNew: Snooze a task until tonight.\n", encoding="utf-8"
        )
        self.git(base, "init", "-q", "--bare", str(self.origin))
        self.git(base, "init", "-q", "-b", "main", str(self.repo))
        (self.repo / "scripts/release").mkdir(parents=True)
        for name in ("changelog.py", "testflight_notes.py"):
            shutil.copy(RELEASE / name, self.repo / "scripts/release" / name)
        (self.repo / "TestFlight").mkdir()
        (self.repo / "TestFlight/known-limits.en-US.txt").write_text("No widgets yet.\n", encoding="utf-8")
        (self.repo / "project.yml").write_text('settings:\n  base:\n    MARKETING_VERSION: "0.1.0"\n')
        (self.repo / ".gitignore").write_text("build/\n__pycache__/\n")
        (self.repo / "website").mkdir()
        (self.repo / "website/changelog.html").write_text(PAGE.format(commit="0" * 40), encoding="utf-8")
        self.commit("Initial commit")
        self.first = self.git(self.repo, "rev-parse", "HEAD")
        (self.repo / "website/changelog.html").write_text(PAGE.format(commit=self.first), encoding="utf-8")
        self.commit("Changelog: TestFlight build 20261210.1 (#1)")
        self.commit("WP-2: Snooze (#2)")
        self.built = self.git(self.repo, "rev-parse", "HEAD")
        self.git(self.repo, "remote", "add", "origin", str(self.origin))
        self.git(self.repo, "push", "-q", "origin", "main")

    def tearDown(self) -> None:
        self.folder.cleanup()

    def git(self, cwd: Path, *args: str) -> str:
        return subprocess.run(["git", *args], cwd=cwd, env=self.env, check=True, text=True,
                              stdout=subprocess.PIPE).stdout.strip()

    def commit(self, subject: str) -> None:
        self.git(self.repo, "add", "-A")
        self.git(self.repo, "commit", "-q", "--allow-empty", "-m", subject)

    def run_script(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["bash", str(SCRIPT), "--repo", "example/dayline", "--bodies-dir", str(self.bodies), *args],
            cwd=self.repo, env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )

    def assert_prints_only_build_and_paths(self, stdout: str) -> None:
        out = str(self.repo / "build/changelog" / BUILD)
        lines = stdout.strip().split("\n")
        self.assertEqual(lines[0], f"Build {BUILD}")
        for line in lines[1:]:
            self.assertIn(out, line)

    def test_dry_run_writes_locally_and_pushes_nothing(self) -> None:
        result = self.run_script("--dry-run", BUILD, self.built)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_prints_only_build_and_paths(result.stdout)
        out = self.repo / "build/changelog" / BUILD
        notes = (out / "WhatToTest.en-US.txt").read_text(encoding="utf-8")
        self.assertTrue(notes.startswith(f"Dayline build {BUILD} (iPhone, iPad, Mac, Apple Watch)\n"))
        self.assertIn("- Snooze a task until tonight.", notes)
        self.assertIn("PLEASE TEST\n1. Snooze a task.", notes)
        self.assertIn("KNOWN LIMITS\n- No widgets yet.", notes)
        diff = (out / "changelog.diff").read_text(encoding="utf-8")
        self.assertIn(f'id="v0-1-0-b20261211-900" data-commit="{self.built}"', diff)
        self.assertIn("website/changelog.xml", diff)
        for name in ("release-notes.md", "release-post.txt", "release-thread.txt", "post-build.log"):
            self.assertTrue((out / name).exists(), name)
        self.assertIn("Dry run: nothing is sent.", (out / "post-build.log").read_text(encoding="utf-8"))
        self.assertFalse(self.calls.exists(), "gh is not used")
        self.assertEqual(self.git(self.repo, "ls-remote", "--heads", "origin", "changelog/*"), "")
        self.assertEqual(self.git(self.repo, "status", "--porcelain"), "", "the checkout is not touched")
        self.assertEqual(self.git(self.repo, "worktree", "list").count("\n"), 0, "the worktree is removed")

    def test_pushes_the_branch_and_opens_the_pull_request(self) -> None:
        result = self.run_script("--no-upload", BUILD, self.built)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_prints_only_build_and_paths(result.stdout)
        out = self.repo / "build/changelog" / BUILD
        self.assertEqual((out / "pull-request.txt").read_text().strip(), "https://github.com/example/dayline/pull/7")
        calls = self.calls.read_text()
        self.assertIn("api -X POST repos/example/dayline/pulls", calls)
        self.assertIn(f"title=Changelog: TestFlight build {BUILD}", calls)
        self.assertIn(f"head=changelog/build-{BUILD}", calls)
        self.assertTrue((out / "pull-request.md").read_text().endswith("## Changelog\n\nnone\n"))
        branch = self.git(self.repo, "ls-remote", "--heads", "origin", f"changelog/build-{BUILD}")
        self.assertTrue(branch)
        files = self.git(self.repo, "diff-tree", "--no-commit-id", "--name-only", "-r", branch.split()[0])
        self.assertEqual(sorted(files.split()), [
            "TestFlight/WhatToTest.en-US.txt", "website/changelog.html", "website/changelog.xml",
        ])
        # A second run finds the branch and stops instead of overwriting it.
        again = self.run_script("--no-upload", BUILD, self.built)
        self.assertEqual(again.returncode, 1)
        self.assertIn("exists already", again.stderr)

    def test_refuses_bad_input(self) -> None:
        for args, message in (
            ((BUILD,), "give the build number and the commit"),
            (("1;x", self.built), "build number"),
            ((BUILD, "no-such-commit"), "is not a commit"),
            (("--version", "x", BUILD, self.built), "version"),
        ):
            with self.subTest(args=args):
                result = self.run_script("--dry-run", *args)
                self.assertEqual(result.returncode, 1)
                self.assertIn(message, result.stderr)
        self.git(self.repo, "checkout", "-q", "-b", "side")
        self.commit("Side work (#3)")
        result = self.run_script("--dry-run", BUILD, self.git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(result.returncode, 1)
        self.assertIn("not on origin/main", result.stderr)


if __name__ == "__main__":
    unittest.main()
