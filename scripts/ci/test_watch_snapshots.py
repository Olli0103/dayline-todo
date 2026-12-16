import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class WatchSnapshots(unittest.TestCase):
    def simulate(self, failure):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, script in {
                "xcrun": """
case "$2 $3" in
    "list runtimes") echo '{"runtimes":[{"identifier":"sim.watchOS-27-0","isAvailable":true}]}' ;;
    "list devicetypes") echo '{"devicetypes":[{"name":"Apple Watch Series 12 (46mm)","identifier":"type"}]}' ;;
    "create "*) grep -c 'simctl create' "$RESULTS/calls" ;;
esac
""",
                "xcbeautify": "cat",
                "xcodebuild": """
case "$3" in
    build-for-testing)
        case "$FAILURE" in
            compile) exit 65 ;;
            other) exit 70 ;;
            once|both) [[ "$*" != *"id=1 "* ]] && exit 0 ;;
            always) ;;
            *) exit 0 ;;
        esac
        echo 'xcodebuild: error: Unable to find a device matching the provided destination specifier:' >&2
        exit 70 ;;
    test-without-building)
        if [[ "$FAILURE" == both || ( "$FAILURE" == "$5" && "$*" == *"id=1 "* ) ]]; then
            echo 'xcodebuild: error: Unable to find a device matching the provided destination specifier:' >&2
            exit 70
        fi
        if [[ "$FAILURE" == busy* && "$*" == *en_US* && "$*" == *"id=1 "* ]]; then
            echo 'Failed to install or launch the test runner. Busy ("Application has termination assertions")'
            if [[ "$FAILURE" == busy_assertion ]]; then echo 'Test Case example failed'; fi
            exit 65
        fi
        if [[ "$FAILURE" == snapshot && "$*" == *en_US* ]]; then exit 65; fi ;;
esac
""",
            }.items():
                path = root / name
                path.write_text('#!/bin/bash\necho "$*" >> "$RESULTS/calls"\n' + script)
                path.chmod(0o755)
            env = dict(os.environ, PATH=tmp + os.pathsep + os.environ["PATH"], RESULTS=tmp,
                       TEST_RUNNER_SNAPSHOT_ARTIFACTS=tmp, DERIVED_DATA=tmp, FAILURE=failure)
            result = subprocess.run(["bash", "scripts/ci/run-watch-snapshots.sh"], env=env,
                                    capture_output=True, text=True)
            return result.returncode, (root / "calls").read_text()

    def test_recreate_only_for_missing_destination(self):
        code, calls = self.simulate("once")
        self.assertEqual(code, 0)
        self.assertEqual(calls.count("build-for-testing"), 2)
        self.assertEqual(calls.count("simctl delete"), 2)
        for region in ("en_US", "de_DE"):
            self.assertIn(f"-testRegion {region} -collect-test-diagnostics never -scheme OpenTodoWatchSnapshots "
                          "-destination platform=watchOS Simulator,id=2 ", calls)

    def test_only_the_missing_language_is_retried(self):
        for language in ("en", "de"):
            with self.subTest(language=language):
                code, calls = self.simulate(language)
                self.assertEqual(code, 0)
                self.assertEqual(calls.count("build-for-testing"), 1)
                self.assertEqual(calls.count("test-without-building"), 3)
                self.assertEqual(calls.count("-testLanguage " + language), 2)
                self.assertEqual(calls.count("simctl delete"), 2)
                self.assertIn(f"test-watch-{language}_{'US' if language == 'en' else 'DE'}-2.xcresult", calls)

    def test_busy_launch_only(self):
        for failure, expected, attempts in [("busy", 0, 2), ("busy_assertion", 1, 1)]:
            code, calls = self.simulate(failure)
            self.assertEqual(code, expected)
            self.assertEqual(calls.count("simctl create"), attempts)
            self.assertEqual(calls.count("build-for-testing"), 1)
            self.assertEqual(calls.count("-testLanguage en"), attempts)

    def test_build_and_tests_share_one_retry(self):
        code, calls = self.simulate("both")
        self.assertEqual(code, 1)
        self.assertEqual(calls.count("simctl create"), 2)
        self.assertEqual(calls.count("test-without-building"), 2)

    def test_build_failure_stops_before_tests(self):
        for failure, expected, attempts in [("always", 70, 2), ("other", 70, 1), ("compile", 65, 1)]:
            with self.subTest(failure=failure):
                code, calls = self.simulate(failure)
                self.assertEqual(code, expected)
                self.assertEqual(calls.count("build-for-testing"), attempts)
                self.assertNotIn("test-without-building", calls)

    def test_snapshot_failure_is_not_retried_or_masked(self):
        code, calls = self.simulate("snapshot")
        self.assertEqual(code, 1)
        self.assertEqual(calls.count("build-for-testing"), 1)
        self.assertEqual(calls.count("test-without-building"), 2)


if __name__ == "__main__":
    unittest.main()
