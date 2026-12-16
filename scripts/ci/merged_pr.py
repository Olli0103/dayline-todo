"""Verify full owner PR results for a byte-identical squash merge on main."""
import json
import re
import subprocess
import sys

REPO = "OpenTodoApp/dayline-todo"
OWNER = 51629451
GROUPS = ("matrix", "mac", "snapshots", "navigation", "editing", "drag", "remaining")


def read(path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"]))


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def verify(sha, get=read):
    require(re.fullmatch("[0-9a-f]{40}", sha), "Invalid release revision")
    main = get("commits/main")
    require(main["sha"] == sha and len(main["parents"]) == 1, "Expected current squash merge")
    prs = [p for p in get(f"commits/{sha}/pulls") if p["merge_commit_sha"] == sha and p["merged_at"]]
    require(len(prs) == 1, "Expected a unique merged PR")
    pr = prs[0]
    head, number = pr["head"]["sha"], pr["number"]
    require(pr["user"]["id"] == OWNER and pr["base"]["ref"] == "main"
            and pr["head"]["repo"]["full_name"] == pr["base"]["repo"]["full_name"] == REPO,
            "Expected an internal owner PR to main")
    base = main["parents"][0]["sha"]
    require(pr["base"]["sha"] == base and get(f"compare/{base}...{head}")["merge_base_commit"]["sha"] == base,
            "Base changed")
    tree = main["commit"]["tree"]["sha"]
    require(get(f"commits/{head}")["commit"]["tree"]["sha"] == tree, "Different Git trees")
    runs = get(f"actions/workflows/ci.yml/runs?head_sha={head}&event=pull_request&per_page=1")["workflow_runs"]
    require(runs, "Missing PR CI")
    run = runs[0]
    require(run["head_sha"] == head and run["head_branch"] == pr["head"]["ref"]
            and run["head_repository"]["full_name"] == REPO and run["event"] == "pull_request"
            and run["path"] == ".github/workflows/ci.yml" and run["actor"]["id"] == OWNER
            and run["status"] == "completed" and run["conclusion"] == "success"
            and run["updated_at"] <= pr["merged_at"], "Missing successful pre-merge CI")
    jobs = get(f"actions/runs/{run['id']}/jobs?filter=latest&per_page=100")
    passed = {j["name"] for j in jobs["jobs"] if j["conclusion"] == "success"}
    require(jobs["total_count"] == len(jobs["jobs"]) and
            {"Swift package tests and lint", "Linux (swift test + lint)", "macOS (Xcode 27)"} <= passed
            and all(j["conclusion"] in ("success", "skipped") for j in jobs["jobs"]), "Incomplete CI")
    statuses = get(f"commits/{head}/statuses?per_page=100")
    for group in GROUPS:
        key = f"Dayline Private / PR {number} / apple-{group}"
        s = next((s for s in statuses if s["context"].casefold() == key.casefold()), None)
        direct = f"Clawmac apple-{group} on {head[:12]}"
        source = direct if group == "matrix" else f"(?:{direct}|Reused apple-{group} from [0-9a-f]{{12}})"
        require(s and s["context"] == key and s["creator"]["id"] == OWNER and s["state"] == "success"
                and s["created_at"] <= run["updated_at"]
                and re.fullmatch(source + r" \(private run [1-9][0-9]*\)", s["description"] or ""),
                f"Missing full owner result for {group}")
    print(f"Verified PR #{number} at {head}, CI {run['id']}, tree {tree}, main {sha}")


if __name__ == "__main__":
    try:
        verify(sys.argv[1])
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Full Release CI needed ({error})")
