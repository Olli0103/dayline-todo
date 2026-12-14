import unittest
from unittest.mock import Mock, patch

import retry_apple_runner as retry


class RunnerRetryTests(unittest.TestCase):
    def setUp(self):
        self.mac = dict(id=11, name="Mac, Watch and snapshots", conclusion="cancelled",
                        steps=[], runner_id=None)
        self.phone = dict(self.mac, id=12, name="iPhone (remaining)")
        self.summary = dict(name="macOS (Xcode 27)", conclusion="failure")
        self.notes = Mock(return_value=[{"message": retry.NO_RUNNER + "."}])

    def test_select_unassigned_job_only(self):
        failed = dict(self.phone, conclusion="failure", runner_id=23)
        self.assertEqual(retry.retry_path(7, [failed, self.mac, self.summary], self.notes),
                         "actions/jobs/11/rerun")
        self.notes.assert_called_once_with(self.mac)

    def test_batch_only_if_all_failed_suites_were_unassigned(self):
        jobs = [self.mac, self.phone, self.summary, dict(name="Linux", conclusion="success")]
        self.assertEqual(retry.retry_path(7, jobs, self.notes), "actions/runs/7/rerun-failed-jobs")
        jobs.append(dict(name="iPhone (navigation)", conclusion="failure", steps=[{}]))
        self.assertIsNone(retry.retry_path(7, jobs, self.notes))

    def test_do_not_retry_an_ordinary_cancellation_or_test_failure(self):
        self.notes.return_value = [{"message": "The operation was canceled."}]
        self.assertIsNone(retry.retry_path(7, [self.phone, self.summary], self.notes))
        self.notes.reset_mock()
        for job in (dict(self.mac, steps=[{}]), dict(self.mac, runner_id=23),
                    dict(self.mac, name="Linux"), dict(self.mac, conclusion="timed_out")):
            self.assertIsNone(retry.retry_path(7, [job], self.notes))
        self.notes.assert_not_called()

    @patch.dict("os.environ", GITHUB_EVENT_PATH="event.json")
    @patch("retry_apple_runner.api")
    def test_skip_outdated_pr_or_existing_retry(self, api):
        event = '{"workflow_run":{"id":7,"html_url":"run","pull_requests":[{"number":9}],"head_sha":"abc"}}'
        pr = dict(state="open", head={"sha": "abc"}, draft=False)
        page = dict(total_count=1, jobs=[dict(self.mac, check_run_url="checks/123")])
        with patch("builtins.open", unittest.mock.mock_open(read_data=event)):
            api.return_value = dict(pr, head={"sha": "new"})
            retry.main()
            api.assert_called_once_with("pulls/9")
        with patch("builtins.open", unittest.mock.mock_open(read_data=event)):
            api.reset_mock()
            api.side_effect = [pr, page, self.notes.return_value, dict(status="completed", run_attempt=2)]
            retry.main()
            self.assertEqual(api.call_count, 4)
            self.assertTrue(all(len(call.args) == 1 for call in api.call_args_list))


if __name__ == "__main__":
    unittest.main()
