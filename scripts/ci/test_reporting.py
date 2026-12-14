import unittest
from report_timings import cases, job_table, label


class ReportingTests(unittest.TestCase):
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
