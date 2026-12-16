"""Reuse a complete PR run only for its identical, up-to-date merge tree."""
import subprocess

from internal_apple import result
from private_result import OWNER, REPO, read

PUBLIC = {"Mac and Watch", "iOS builds and snapshots", "iPhone (navigation)",
          "iPhone (editing)", "iPhone (remaining)"}
REQUIRED = {"Change scope", "Linux (swift test + lint)", "Swift package tests and lint", "macOS (Xcode 27)"}


def covered(base, head, get=read):
    try:
        prs = [p for p in get(f"commits/{head}/pulls") if p["merged_at"] and p["merge_commit_sha"] == head]
        if len(prs) != 1:
            return False
        pr = prs[0]
        if (pr["base"]["ref"] != "main" or pr["base"]["sha"] != base
                or pr["head"]["repo"]["full_name"] != REPO):
            return False
        sha = pr["head"]["sha"]
        merged = get(f"git/commits/{head}")
        if (merged["parents"][0]["sha"] != base or
                merged["tree"]["sha"] != get(f"git/commits/{sha}")["tree"]["sha"] or
                get(f"compare/{base}...{sha}")["merge_base_commit"]["sha"] != base):
            return False
        runs = get(f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={sha}&per_page=1")
        run = runs["workflow_runs"][0]
        if (run["head_sha"] != sha or run["conclusion"] != "success"
                or run["head_repository"]["full_name"] != REPO or run["event"] != "pull_request"):
            return False
        data = get(f"actions/runs/{run['id']}/jobs?filter=latest&per_page=100")
        jobs = {j["name"]: j["conclusion"] for j in data["jobs"]}
        if len(jobs) != data["total_count"] or not all(jobs.get(k) == "success" for k in REQUIRED):
            return False
        if all(jobs.get(k) == "success" for k in PUBLIC):
            return True
        if (pr["user"]["id"] != OWNER or jobs.get("Mac and Watch") != "skipped"
                or jobs.get("iOS builds and snapshots") != "skipped"
                or any(v != "skipped" for k, v in jobs.items() if k.startswith(("iPhone (", "Focused ")))):
            return False
        return bool(result(get(f"commits/{sha}/statuses?per_page=100"), pr["number"], sha))
    except (KeyError, IndexError, TypeError, ValueError, subprocess.SubprocessError, OSError):
        print("No conclusive PR coverage evidence. Running Full.")
        return False
