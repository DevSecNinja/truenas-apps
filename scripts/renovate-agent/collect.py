#!/usr/bin/env python3
"""Collect the open Renovate pull requests and their gate state as data.

Standard library only. Reads PRs through the REST API and never checks out
a PR branch. It keeps only PRs authored by the Renovate App from this
repository (classify.py checks author node ID, head and base repositories,
base branch and branch name; RAS-11), and for each adds the files' image
changes, the check and status state of the head commit and the soak signal.

Environment: GITHUB_TOKEN, GITHUB_API_URL (default https://api.github.com),
REPO (owner/name), DEFAULT_BRANCH (default main), NOW_EPOCH (tests).
Writes the evidence bundle as JSON on stdout.
"""

import json
import os
import re
import sys
import time
import urllib.error
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from classify import RENOVATE_LOGIN, classify  # noqa: E402
from issue_sync import REPO, GitHub, PaginationLimit  # noqa: E402

MAX_PRS = 100
# Signals of the 14-day supply-chain soak: Renovate's own minimum release
# age status and the docker-gated PR cooldown workflow.
SOAK = re.compile(r"(stability-days|minimum-release-age|cooldown)", re.IGNORECASE)
CHECK_OK = {"success", "neutral", "skipped"}
CHECK_BAD = {"failure", "timed_out", "cancelled", "action_required", "startup_failure", "stale"}


def parse_time(value):
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except (AttributeError, ValueError):
        return None


def all_pages(gh, path, field, max_pages=5):
    """Every item of a `{total_count, <field>: [...]}` list; fails rather than
    return a partial one, because a missing failing check would read as green."""
    items = []
    for page in range(1, max_pages + 1):
        data, _ = gh.request("GET", f"{path}?per_page=100&page={page}")
        batch = (data or {}).get(field) or []
        items.extend(batch)
        total = (data or {}).get("total_count")
        if not isinstance(total, int) or len(items) >= total:
            return items
        if not batch:
            raise PaginationLimit(f"{path} returned {len(items)} of {total} {field}")
    raise PaginationLimit(f"more than {max_pages} pages for {path}")


def gate_state(gh, repo, sha):
    """Checks and statuses of one commit, reduced to names and states."""
    runs = all_pages(gh, f"/repos/{repo}/commits/{sha}/check-runs", "check_runs")
    statuses = all_pages(gh, f"/repos/{repo}/commits/{sha}/status", "statuses")
    items = []
    for run in runs:
        name = run.get("name")
        if not isinstance(name, str):
            continue
        if run.get("status") != "completed":
            items.append((name, "pending"))
        else:
            conclusion = run.get("conclusion")
            items.append((name, "success" if conclusion in CHECK_OK else "failure" if conclusion in CHECK_BAD else "pending"))
    for status in statuses:
        name = status.get("context")
        if not isinstance(name, str):
            continue
        state = status.get("state")
        items.append((name, "success" if state == "success" else "pending" if state == "pending" else "failure"))

    failing = sorted({n for n, s in items if s == "failure"})
    pending = sorted({n for n, s in items if s == "pending"})
    soak_items = [(n, s) for n, s in items if SOAK.search(n)]
    if not soak_items:
        soak = "none"
    elif any(s != "success" for _, s in soak_items):
        soak = "soaking"
    else:
        soak = "done"
    state = "failure" if failing else "pending" if pending or not items else "success"
    return {"state": state, "failing": failing, "pending": pending, "soak": soak, "count": len(items)}


def collect(gh, repo, default_branch, now):
    pulls = gh.paginate(f"/repos/{repo}/pulls?state=open&per_page=100")
    bundle = {"repo": repo, "generated_at": int(now), "prs": [], "skipped": []}
    candidates = [p for p in pulls if (p.get("user") or {}).get("login") == RENOVATE_LOGIN]
    for pr in sorted(candidates, key=lambda p: p.get("number") or 0)[:MAX_PRS]:
        files = gh.paginate(f"/repos/{repo}/pulls/{pr['number']}/files?per_page=100")
        result = classify({"repository": repo, "default_branch": default_branch, "pr": pr, "files": files})
        if not result["eligible"]:
            bundle["skipped"].append({"pr": result["pr"], "reason": result["skip_reason"]})
            continue
        created = parse_time(pr.get("created_at"))
        result["age_days"] = int((now - created) // 86400) if created else None
        result["draft"] = bool(pr.get("draft"))
        result["gate"] = gate_state(gh, repo, result["head_sha"])
        bundle["prs"].append(result)
    if len(candidates) > MAX_PRS:
        bundle["skipped"].append({"pr": None, "reason": f"over-limit:{len(candidates) - MAX_PRS}"})
    return bundle


def main():
    repo = os.environ.get("REPO", "")
    if not REPO.match(repo):
        print("collect: REPO must be owner/name", file=sys.stderr)
        return 2
    gh = GitHub(os.environ.get("GITHUB_TOKEN", ""), os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    now = int(os.environ.get("NOW_EPOCH") or time.time())
    try:
        bundle = collect(gh, repo, os.environ.get("DEFAULT_BRANCH") or "main", now)
    except urllib.error.HTTPError as error:
        print(f"collect: GitHub API returned {error.code} for {error.url}", file=sys.stderr)
        return 1
    except urllib.error.URLError as error:
        print(f"collect: GitHub API unreachable: {error.reason}", file=sys.stderr)
        return 1
    except PaginationLimit as error:
        print(f"collect: {error}; nothing was changed", file=sys.stderr)
        return 1
    json.dump(bundle, sys.stdout, indent=2, sort_keys=True)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
