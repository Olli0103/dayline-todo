"""Exercise the shared navigation entry point without requiring CoreSimulator."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from apple_plan import REQUIRED_FLOWS
from partition import load_groups


class WideDestinationsTests(unittest.TestCase):
    def run_wide(self, skip_ipad):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            suites = [dict(name=suite, children=[
                dict(nodeType="Test Case", name=name + "()", result="Passed") for name in REQUIRED_FLOWS[suite]])
                for suite in load_groups()["wide"]]
            report = {"testNodes": [dict(name="OpenTodoUITests", children=suites)]}
            (root / "phone").write_text(json.dumps(report))
            if skip_ipad:
                suites[0]["children"][-1]["result"] = "Skipped"
            (root / "tablet").write_text(json.dumps(report))
            for tool, command in {
                "xcodebuild": 'echo "$*" >> "$RESULTS/builds"',
                "xcrun": """
echo "$*" >> "$RESULTS/calls"
case "$*" in
    "simctl create "*) echo owned-ipad ;;
    xcresulttool*test-wide.xcresult) cat "$RESULTS/phone" ;;
    xcresulttool*test-ipad.xcresult) cat "$RESULTS/tablet" ;;
    "simctl shutdown phone"|"simctl bootstatus owned-ipad -b"|"simctl delete owned-ipad") ;;
    *) exit 2 ;;
esac""",
            }.items():
                script = root / tool
                script.write_text("#!/bin/sh\n" + command + "\n")
                script.chmod(0o755)
            env = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"], GROUP="wide",
                       DERIVED_DATA=directory, RESULTS=directory, GITHUB_STEP_SUMMARY=str(root / "summary"),
                       DESTINATION="platform=iOS Simulator,id=phone")
            run = subprocess.run(["bash", "scripts/ci/run-apple-tests.sh"], env=env,
                                 capture_output=True, text=True)
            builds = (root / "builds").read_text().splitlines()
            self.assertEqual(len(builds), 2)
            for args, device in zip(builds, ["phone", "owned-ipad"]):
                self.assertIn("test-without-building", args)
                self.assertIn("platform=iOS Simulator,id=" + device, args)
            calls = (root / "calls").read_text().splitlines()
            self.assertIn("SimDeviceType.iPad-", next(c for c in calls if c.startswith("simctl create")))
            self.assertEqual(calls[-1], "simctl delete owned-ipad")
            return run

    def test_both_devices_pass(self):
        run = self.run_wide(False)
        self.assertEqual(run.returncode, 0, run.stderr)

    def test_phone_cannot_mask_skipped_ipad_case(self):
        run = self.run_wide(True)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("No passing cases for OpenTodoUITests/WideSidebarUITests/", run.stderr)
