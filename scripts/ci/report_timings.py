"""Write small Actions summaries. Never upload result bundles, screenshots or raw logs."""
import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def label(value):
    return re.sub(r"[^a-zA-Z0-9 ._()/-]", "_", str(value))[:120]


def elapsed(item, start="started_at", end="completed_at"):
    if not item.get(start) or not item.get(end):
        return None
    def date(key):
        return datetime.datetime.fromisoformat(item[key].replace("Z", "+00:00"))
    seconds = (date(end) - date(start)).total_seconds()
    return int(seconds) if seconds >= 0 else None


def job_table(jobs, attempt=1):
    yield f"### Job times in seconds · attempt {attempt}"
    yield "|Job|Result|Queue|Execution|Build|Boot|Tests|Other|"
    yield "|---|---|---:|---:|---:|---:|---:|---:|"
    for job in jobs:
        outcome = job.get("conclusion")
        if not outcome or outcome == "skipped":
            continue
        queue = elapsed(job, "created_at", "started_at")
        # A partial rerun can include earlier results with the new creation
        # time but the original start time. Never charge their execution twice.
        if job.get("run_attempt", attempt) != attempt or (
                attempt > 1 and job.get("created_at") and job.get("started_at") and queue is None):
            continue
        if not job.get("runner_id") and not job.get("steps") and outcome in ("cancelled", "abandoned", "failure"):
            queue = elapsed(job, "created_at")
            total = 0
        else:
            total = elapsed(job)
        buckets = [0, 0, 0]
        for step in job.get("steps") or []:
            name = step["name"].lower()
            if "boot " in name:
                index = 1
            elif "build" in name:
                index = 0
            elif name.startswith(("test", "compare", "require executed", "watch screen", "design-system", "dayline package")):
                index = 2
            else:
                continue
            buckets[index] += elapsed(step) or 0
        other = max(0, total - sum(buckets)) if total is not None else None
        values = [label(job["name"]), label(outcome), queue, total, *buckets, other]
        yield "|" + "|".join(str(v) if v is not None else "—" for v in values) + "|"


def cases(node):
    if node.get("nodeType") in ("Test Case", "Test Case Run", "Arguments"):
        yield float(node.get("durationInSeconds") or 0), label(node.get("name", "case"))
    for child in node.get("children", []):
        yield from cases(child)


def result(bundle, kind):
    raw = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", str(bundle)])
    return json.loads(raw)


def results(root):
    for bundle in sorted(root.rglob("*.xcresult")):
        if not bundle.name.startswith(("test-", "focused.")):
            continue
        print("###", label(bundle.stem))
        try:
            stats = result(bundle, "summary")
            print("Passed", stats.get("passedTests", 0), "· Failed", stats.get("failedTests", 0),
                  "· Skipped", stats.get("skippedTests", 0))
            for failure in stats.get("testFailures", [])[:10]:
                print("\n- Failed:", label(failure.get("testName") or failure.get("testIdentifierString")))
            nodes = result(bundle, "tests")["testNodes"]
            slow = sorted((case for node in nodes for case in cases(node)), reverse=True)[:5]
            for seconds, name in slow:
                print(f"\n- {seconds:.1f} s · {name}")
        except (OSError, ValueError, KeyError, subprocess.CalledProcessError):
            print("Result incomplete. See the failed step.")


if __name__ == "__main__":
    if sys.argv[1] == "jobs":
        print("\n".join(job_table(json.load(sys.stdin)["jobs"], int(os.environ["GITHUB_RUN_ATTEMPT"]))))
    else:
        import contextlib
        import io
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            results(Path(os.environ["RESULTS"]))
        print(output.getvalue(), end="")
        # Keep the summary before the Mac UI cleanup deletes the recording.
        if os.environ.get("RUNNER_TEMP") and output.getvalue():
            Path(os.environ["RUNNER_TEMP"], "dayline-summary.md").write_text(output.getvalue())
