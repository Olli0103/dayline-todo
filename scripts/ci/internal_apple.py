"""Owner-only routing. This workflow never dispatches anything to a private Mac."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

from private_result import OWNER, REPO, read, require


def eligible(event):
    pr = event["pull_request"]
    return (event["repository"]["full_name"] == REPO and event["sender"]["id"] == OWNER
            and pr["user"]["id"] == OWNER and not pr["draft"] and pr["base"]["ref"] == "main"
            and pr["head"]["repo"]["full_name"] == REPO)


def selected(event, git=subprocess.check_output):
    if not eligible(event):
        return False
    pr = event["pull_request"]
    sha, base = pr["head"]["sha"], pr["base"]["sha"]
    marker = git(["git", "log", "-1", "--format=%(trailers:key=Dayline-CI,valueonly)", sha], text=True)
    if marker.strip() == "public":
        return False
    if marker.strip() not in ("", "private") or git(["git", "merge-base", base, sha], text=True).strip() != base:
        raise ValueError("Update main and use a single Dayline-CI trailer before dispatch")
    return True


def result(statuses, number, sha, *, base="", focus=""):
    suite = "apple-matrix"
    if focus:
        require(base and re.fullmatch(r"[A-Za-z0-9_]+(?: [A-Za-z0-9_]+){0,2}", focus))
        digest = hashlib.sha256(f"{base}:{focus}".encode()).hexdigest()[:20]
        suite = f"apple-focused-{digest}"
    key = f"Dayline Private / PR {number} / {suite}"
    status = next((s for s in statuses if s["context"].casefold() == key.casefold()), None)
    if status is None:
        return None
    require(status["creator"]["id"] == OWNER and status["context"] == key)
    require(re.fullmatch(rf"Clawmac {suite} on {sha[:12]} \(private run [1-9][0-9]*\)",
                         status["description"] or ""))
    if status["state"] == "pending":
        return None
    require(status["state"] == "success")
    return status["description"]


def verify(event, get=read, pause=time.sleep, attempts=390, focus=""):
    require(eligible(event))
    pr = event["pull_request"]
    sha, base, number = pr["head"]["sha"], pr["base"]["sha"], pr["number"]
    for attempt in range(attempts):
        proof = result(get(f"commits/{sha}/statuses?per_page=100"), number, sha, base=base, focus=focus)
        if proof:
            current = get(f"pulls/{number}")
            require(current["state"] == "open" and not current["draft"] and current["user"]["id"] == OWNER)
            require(current["head"]["sha"] == sha and current["head"]["repo"]["full_name"] == REPO)
            require(current["base"]["sha"] == base and current["base"]["ref"] == "main")
            require(get(f"compare/{base}...{sha}")["merge_base_commit"]["sha"] == base)
            print(f"Verified Apple coverage for PR {number}, {sha}: {proof}")
            return
        if attempt + 1 < attempts:
            pause(45)
    raise ValueError("No complete private Apple result. Check the owner dispatch or use public CI.")


if __name__ == "__main__":
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    if sys.argv[1:] == ["select"]:
        route = selected(event)
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("private=" + str(route).lower(), file=out)
        if route:
            print("Private Apple tests selected. The owner must start the reviewed commit on Clawmac.")
    else:
        focus = os.environ["FOCUS"]
        require((os.environ["FULL"], bool(focus)) in (("true", False), ("false", True)))
        verify(event, focus=focus)
