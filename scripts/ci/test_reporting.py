import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from report_timings import cases, job_table, label


class ReportingTests(unittest.TestCase):
    def test_artifacts_exclude_desktop_and_raw_logs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            results = root / "results"
            snapshots = results / "snapshot-artifacts"
            snapshots.mkdir(parents=True)
            (snapshots / "fixture.png").touch()
            (snapshots / "raw.log").touch()
            (results / "desktop.png").touch()
            (root / "dayline-summary.md").write_text("1 failed")
            subprocess.run(["bash", "scripts/ci/failure-report.sh"], check=True,
                           env=dict(os.environ, PHONE="false", RESULTS=str(results), RUNNER_TEMP=tmp))
            out = root / "dayline-failures"
            self.assertEqual({p.name for p in out.rglob("*") if p.is_file()}, {"summary.md", "fixture.png"})
            self.assertEqual((out / "summary.md").read_text(), "1 failed")

    def test_queue_excludes_execution(self):
        times = ["2026-12-14T10:0%d:00Z" % minute for minute in range(6)]
        job = dict(name="iPhone", conclusion="success", created_at=times[0], started_at=times[1],
                   completed_at=times[5], steps=[
                       dict(name=name, started_at=times[i], completed_at=times[i + 1])
                       for i, name in enumerate(["Build app", "Boot simulator", "Test app"], 1)])
        self.assertEqual(list(job_table([job]))[-1], "|iPhone|success|60|240|60|60|60|60|")

    def test_cases_and_summary_safety(self):
        self.assertEqual(list(cases({"children": [{"nodeType": "Test Case", "name": "search",
                                                    "durationInSeconds": 12}]})), [(12, "search")])
        self.assertNotIn("\n", label("a\nb"))
        self.assertNotIn("<", label("<img>"))


if __name__ == "__main__":
    unittest.main()
