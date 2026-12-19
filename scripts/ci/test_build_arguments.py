import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class BuildArguments(unittest.TestCase):
    def invoke(self, *args, ci=True, code=0):
        with tempfile.TemporaryDirectory() as directory:
            for name, body in (("xcodebuild", 'printf "%s\\n" "$@"\nexit "$CODE"'), ("xcbeautify", "cat")):
                script = Path(directory, name)
                script.write_text("#!/bin/sh\n" + body + "\n")
                script.chmod(0o755)
            env = dict(os.environ, GITHUB_ACTIONS=str(ci).lower(), CODE=str(code),
                       PATH=directory + os.pathsep + os.environ["PATH"])
            proc = subprocess.run(["bash", "scripts/ci/xcodebuild.sh", *args], env=env,
                                  capture_output=True, text=True)
            self.assertEqual(proc.returncode, code, proc.stderr)
            return proc.stdout.splitlines()[2:]

    def test_skip_editor_index_only_on_ci_builds(self):
        for command in ("build", "build-for-testing"):
            args = [command, "-destination", "generic/platform=iOS Simulator"]
            self.assertEqual(self.invoke(*args), args + ["COMPILER_INDEX_STORE_ENABLE=NO"])
            self.assertEqual(self.invoke(*args, ci=False), args)
            override = args + ["COMPILER_INDEX_STORE_ENABLE=YES"]
            self.assertEqual(self.invoke(*override), override)
        for command in ("archive", "test-without-building", "test"):
            self.assertEqual(self.invoke(command), [command])

    def test_failure_is_visible_through_formatter(self):
        self.invoke("build-for-testing", code=65)
