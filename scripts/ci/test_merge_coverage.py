import subprocess
import unittest

from merge_coverage import covered, PUBLIC, REQUIRED, OWNER, REPO


class MergeCoverage(unittest.TestCase):
    def setUp(self):
        self.pr = dict(number=50, merged_at="today", merge_commit_sha="m", base=dict(ref="main", sha="b"),
                       head=dict(sha="h", repo=dict(full_name=REPO)), user=dict(id=OWNER))
        self.run = dict(id=1, event="pull_request", head_repository=dict(full_name=REPO),
                        head_sha="h", conclusion="success")
        self.jobs = [dict(name=k, conclusion="success") for k in PUBLIC | REQUIRED]
        self.data = {"commits/m/pulls": [self.pr], "git/commits/m": dict(parents=[dict(sha="b")], tree=dict(sha="t")),
                     "git/commits/h": dict(tree=dict(sha="t")), "compare/b...h": dict(merge_base_commit=dict(sha="b")),
                     "actions/workflows/ci.yml/runs?event=pull_request&head_sha=h&per_page=1": dict(workflow_runs=[self.run]),
                     "actions/runs/1/jobs?filter=latest&per_page=100": dict(total_count=len(self.jobs), jobs=self.jobs)}

    def check(self):
        return covered("b", "m", self.data.__getitem__)

    def test_exact_merge_only(self):
        self.assertTrue(self.check())
        for obj, key, wrong in [(self.pr, "merged_at", None), (self.pr, "merge_commit_sha", "other"),
                                (self.pr["base"], "sha", "old"), (self.pr["head"], "repo", None),
                                (self.data["git/commits/m"]["parents"][0], "sha", "old"),
                                (self.data["git/commits/h"]["tree"], "sha", "changed"),
                                (self.data["compare/b...h"]["merge_base_commit"], "sha", "old"),
                                (self.run, "head_sha", "other"), (self.run, "event", "push"),
                                (self.run, "conclusion", "failure")]:
            old, obj[key] = obj[key], wrong
            self.assertFalse(self.check(), key)
            obj[key] = old
        for job in self.jobs:
            job["conclusion"] = "skipped"
            self.assertFalse(self.check(), job["name"])
            job["conclusion"] = "success"
        self.data["commits/m/pulls"].append(dict(self.pr))
        self.assertFalse(self.check())

    def test_private_requires_verified_matrix(self):
        for job in self.jobs:
            if job["name"] in PUBLIC:
                job["conclusion"] = "skipped"
        status = dict(context="Dayline Private / PR 50 / apple-matrix", creator=dict(id=OWNER),
                      description="Clawmac apple-matrix on h (private run 42)", state="success")
        self.data["commits/h/statuses?per_page=100"] = [status]
        self.assertTrue(self.check())
        self.jobs.append(dict(name="Focused Mac tests", conclusion="success"))
        self.data["actions/runs/1/jobs?filter=latest&per_page=100"]["total_count"] += 1
        self.assertFalse(self.check())
        self.jobs[-1]["conclusion"] = "skipped"
        status["state"] = "pending"
        self.assertFalse(self.check())
        status.update(state="success", creator=dict(id=1))
        self.assertFalse(self.check())

    def test_missing_evidence(self):
        def unavailable(_):
            raise subprocess.CalledProcessError(1, "gh")
        self.assertFalse(covered("b", "m", unavailable))
        self.data["commits/m/pulls"] = []
        self.assertFalse(self.check())
