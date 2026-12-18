"""Check the app snapshot runner without starting a simulator."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class AppSnapshots(unittest.TestCase):
    def simulate(self, failure):
        runner = Path(__file__).with_name("run-snapshots.sh").resolve()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "scripts/ci").mkdir(parents=True)
            for name, body in {
                "xcrun": 'echo "$*" >> calls\n[[ "$FAILURE" != boot ]]',
                "scripts/ci/xcodebuild.sh": """
while [[ "$1" != -testRegion ]]; do shift || exit 2; done
echo "$2" >> calls
[[ "$FAILURE" != "$2" ]]
""",
            }.items():
                script = root / name
                script.write_text("#!/usr/bin/env bash\n" + body + "\n")
                script.chmod(0o755)
            result = subprocess.run(
                ["bash", str(runner)],
                cwd=root,
                env={
                    **os.environ,
                    "PATH": tmp + os.pathsep + os.environ["PATH"],
                    "GITHUB_WORKSPACE": tmp,
                    "RESULTS": "results",
                    "DESTINATION": "platform=iOS Simulator,id=owned-device",
                    "DERIVED_DATA": "build",
                    "REPEAT_SNAPSHOTS": "false",
                    "FAILURE": failure,
                },
                capture_output=True,
            )
            return result.returncode, (root / "calls").read_text().splitlines()

    def test_boot_failure_stops_before_launch(self):
        code, calls = self.simulate("boot")
        self.assertNotEqual(code, 0)
        self.assertEqual(calls, ["simctl bootstatus owned-device -b"])

    def test_both_locales_run_once_and_a_failure_stays_red(self):
        for failure in ("", "en_US", "de_DE"):
            with self.subTest(failure=failure):
                code, calls = self.simulate(failure)
                self.assertEqual(code, 1 if failure else 0)
                self.assertEqual(calls, ["simctl bootstatus owned-device -b", "en_US", "de_DE"])
