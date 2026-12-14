#!/usr/bin/env python3
"""Tests of the owner's Labs signing tool (scripts/labs/labs-sign, docs/labs-access.md).

They build the tool and run it against a key made in a temporary folder, which is deleted
with the test: no key outlives a run, and the default key location is never touched. macOS
only (CryptoKit); skipped elsewhere, so they are not part of the Linux release tests.

Run: python3 -m unittest discover -s scripts/labs -p 'test_*.py'
"""

from __future__ import annotations

import os
import platform
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "scripts/labs/labs-sign"
CHALLENGE = "ABCD-EFGH-IJKL-MNOP"


@unittest.skipUnless(platform.system() == "Darwin" and shutil.which("swiftc"), "needs macOS and swiftc")
class LabsSignTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.folder.cleanup)
        cls.home = Path(cls.folder.name)
        cls.key = cls.home / "keys/test.pem"
        result = cls.run_tool("keygen", "--key", str(cls.key))
        assert result.returncode == 0, result.stderr

    @classmethod
    def run_tool(cls, *arguments: str, key_from_environment: str | None = None) -> subprocess.CompletedProcess:
        # Foundation can resolve the user's real home even with HOME overridden.
        # Always provide an isolated fallback for calls that omit --key.
        environment = {
            "PATH": os.environ["PATH"], "HOME": str(cls.home), "DAYLINE_LABS_SIGN_CACHE": str(cls.home / "cache")}
        if "DEVELOPER_DIR" in os.environ:
            environment["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
        environment["DAYLINE_LABS_SIGNING_KEY"] = key_from_environment or str(cls.home / "missing.pem")
        return subprocess.run([str(TOOL), *arguments], env=environment, capture_output=True, text=True, check=False)

    def issue(self, *arguments: str) -> str:
        result = self.run_tool("issue", "--key", str(self.key), "--challenge", CHALLENGE, *arguments)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_keygen_writes_a_private_file_and_prints_the_xcconfig_line(self) -> None:
        self.assertEqual(stat.S_IMODE(self.key.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.key.parent.stat().st_mode), 0o700)
        self.assertIn("BEGIN PRIVATE KEY", self.key.read_text())
        line = self.run_tool("public-key", "--key", str(self.key)).stdout.strip()
        self.assertRegex(line, r"^DAYLINE_LABS_PUBLIC_KEY = 0[23][0-9a-f]{64}$")
        # The same key through the environment variable.
        self.assertEqual(self.run_tool("public-key", key_from_environment=str(self.key)).stdout.strip(), line)

    def test_keygen_never_overwrites_a_key(self) -> None:
        before = self.key.read_text()
        result = self.run_tool("keygen", "--key", str(self.key))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("exists", result.stderr)
        self.assertEqual(self.key.read_text(), before)

    def test_keys_inside_a_git_checkout_are_refused(self) -> None:
        inside = ROOT / "labs-signing-key.pem"
        result = self.run_tool("keygen", "--key", str(inside))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("inside the git checkout", result.stderr)
        self.assertFalse(inside.exists())

    def test_a_key_readable_by_others_is_refused(self) -> None:
        loose = self.home / "loose.pem"
        shutil.copy(self.key, loose)
        loose.chmod(0o644)
        result = self.run_tool("public-key", "--key", str(loose))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("chmod 600", result.stderr)

    def test_without_a_key_nothing_is_issued(self) -> None:
        result = self.run_tool("issue", "--challenge", CHALLENGE)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertIn("No signing key", result.stderr)

    def test_an_issued_code_verifies_for_its_request_code_only(self) -> None:
        code = self.issue("--days", "7")
        self.assertRegex(code, r"^([A-Z2-7]{8}-){13}[A-Z2-7]{8}$")
        ok = self.run_tool("verify", "--key", str(self.key), "--challenge", CHALLENGE.lower(), "--code", code.lower())
        self.assertEqual(ok.returncode, 0, ok.stderr)
        other = self.run_tool("verify", "--key", str(self.key), "--challenge", "ABCD-EFGH-IJKL-MNOQ", "--code", code)
        self.assertNotEqual(other.returncode, 0)
        changed = re.sub(r"^.", "B" if code[0] != "B" else "C", code)
        self.assertNotEqual(
            self.run_tool("verify", "--key", str(self.key), "--challenge", CHALLENGE, "--code", changed).returncode, 0)

    def test_a_code_from_another_key_does_not_verify(self) -> None:
        other_key = self.home / "other/test.pem"
        self.assertEqual(self.run_tool("keygen", "--key", str(other_key)).returncode, 0)
        code = self.issue()
        result = self.run_tool("verify", "--key", str(other_key), "--challenge", CHALLENGE, "--code", code)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Not signed with this key", result.stderr)

    def test_bad_input_issues_nothing(self) -> None:
        for arguments in (
            ["--challenge", "ABCD"], ["--challenge", CHALLENGE, "--days", "0"],
            ["--challenge", CHALLENGE, "--days", "367"], ["--challenge", CHALLENGE, "--expires", "2001-01-01"],
            ["--challenge", CHALLENGE, "--expires", "2027-02-31"],
            ["--challenge", CHALLENGE, "--days", "3", "--expires", "2099-01-01"], ["--days", "3"],
            ["--challenge", CHALLENGE, "--forever", "yes"],
        ):
            with self.subTest(arguments=arguments):
                result = self.run_tool("issue", "--key", str(self.key), *arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
