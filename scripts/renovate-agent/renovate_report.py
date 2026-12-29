#!/usr/bin/env python3
"""Compute the weekly Renovate report (design section 7, phase G1).

Standard library only; read-only. Input is collect.py's bundle of open
Renovate PRs (gate state, soak, age, automerge class). It also reads the
Renovate PRs closed in the last 30 days and the open renovate-health and
stale-dependency issues, then renders one report:

- open PRs, those waiting on the owner for more than 14 days first;
- findings: owner waits, failing checks, PRs still soaking after 21 days (the
  14-day soak plus a week), automerge overdue (eligible, soak done, checks
  green and still open after 21 days; urgent after 35), and an automerge
  success rate below thresholds.automerge_success_rate;
- merges of the last 7 days and the median days from open to merge;
- open renovate-health issues by class and stale-dependency issues by age.

Every number is computed here; nothing comes from AI. The report is one
issue per ISO week, "Renovate report YYYY-Www", updated in place on every run;
last week's issue is closed with a pointer to the new one. Every value from
GitHub goes through sanitize.py.

Usage: renovate_report.py BUNDLE_JSON CONFIG_JSON REQUESTS_OUT SUMMARY_OUT
Environment: GITHUB_TOKEN, GITHUB_API_URL, REPO, NOW_EPOCH (tests).
"""

import calendar
import json
import os
import statistics
import sys
import time
import urllib.error
import urllib.parse
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from classify import RENOVATE_LOGIN  # noqa: E402
from issue_sync import REPO, GitHub, PaginationLimit  # noqa: E402
from report import cell  # noqa: E402

AUTHOR = "github-actions[bot]"
DAY = 86400
OWNER_WAIT_DAYS = 14
OVERDUE_DAYS = 21
OVERDUE_URGENT_DAYS = 35
MAX_PAGES = 10


def parse_time(value):
    try:
        return calendar.timegm(time.strptime(value, "%Y-%m-%dT%H:%M:%SZ"))
    except (TypeError, ValueError):
        return None


def week_of(epoch):
    year, week, _ = datetime.fromtimestamp(epoch, tz=timezone.utc).isocalendar()
    return f"{year}-W{week:02d}"


def labels_of(item):
    return {x.get("name") for x in item.get("labels") or [] if isinstance(x, dict)}


def closed_prs(gh, repo, since):
    """Renovate PRs closed since `since`, newest first, plus a truncation flag."""
    found = []
    for page in range(1, MAX_PAGES + 1):
        query = urllib.parse.urlencode({"state": "closed", "sort": "updated", "direction": "desc", "per_page": 100, "page": page})
        batch, _ = gh.request("GET", f"/repos/{repo}/pulls?{query}")
        batch = batch or []
        for pr in batch:
            closed = parse_time(pr.get("closed_at"))
            if (pr.get("user") or {}).get("login") == RENOVATE_LOGIN and closed is not None and closed >= since:
                found.append(pr)
        if len(batch) < 100 or (parse_time(batch[-1].get("updated_at")) or 0) < since:
            return found, False
    return found, True


def waiting_on_owner(pr):
    gate = pr.get("gate") or {}
    return (pr.get("automerge") == "manual" and not pr.get("draft") and gate.get("state") == "success"
            and gate.get("soak") in ("done", "none"))


def overdue(pr):
    gate = pr.get("gate") or {}
    return (pr.get("automerge") == "auto" and not pr.get("draft") and gate.get("state") == "success"
            and gate.get("soak") in ("done", "none") and (pr.get("age_days") or 0) > OVERDUE_DAYS)


def compute(gh, repo, bundle, config, now):
    open_prs = bundle.get("prs") or []
    closed, truncated = closed_prs(gh, repo, now - 30 * DAY)
    merged = [pr for pr in closed if pr.get("merged_at")]
    auto_closed = [pr for pr in closed if "merge: auto" in labels_of(pr) and "merge: manual" not in labels_of(pr)]
    auto_ok = 0
    for pr in auto_closed:
        if pr.get("merged_at"):
            detail, _ = gh.request("GET", f"/repos/{repo}/pulls/{int(pr['number'])}")
            auto_ok += ((detail or {}).get("merged_by") or {}).get("login") == RENOVATE_LOGIN
    late = [pr for pr in open_prs if overdue(pr)]
    denominator = len(auto_closed) + len(late)
    rate = auto_ok / denominator if denominator else None
    durations = [(parse_time(pr["merged_at"]) - parse_time(pr["created_at"])) / DAY
                 for pr in merged if parse_time(pr.get("merged_at")) and parse_time(pr.get("created_at"))]

    findings = []
    for pr in sorted(open_prs, key=lambda p: -(p.get("age_days") or 0)):
        age = pr.get("age_days") or 0
        if waiting_on_owner(pr) and age > OWNER_WAIT_DAYS:
            findings.append((0, f"#{int(pr['pr'])} waits on the owner for {age} days ({cell(pr.get('update_type'))})"))
    for pr in open_prs:
        gate = pr.get("gate") or {}
        if gate.get("state") == "failure":
            findings.append((1, f"#{int(pr['pr'])} has failing checks: {cell(gate.get('failing'), 200)}"))
        if gate.get("soak") == "soaking" and (pr.get("age_days") or 0) > OVERDUE_DAYS:
            findings.append((1, f"#{int(pr['pr'])} still soaking after {pr.get('age_days')} days: "
                             f"{cell(gate.get('pending'), 200)} pending"))
        if overdue(pr):
            urgent = (pr.get("age_days") or 0) > OVERDUE_URGENT_DAYS
            findings.append((1, f"#{int(pr['pr'])} automerge overdue: open {pr.get('age_days')} days with soak done and checks green"
                             + (" (**urgent**)" if urgent else "")))
    threshold = (config.get("thresholds") or {}).get("automerge_success_rate")
    if rate is not None and isinstance(threshold, (int, float)) and rate < threshold:
        findings.append((2, f"Automerge success rate {rate:.0%} is below the threshold {threshold:.0%} (30 days)"))

    query = urllib.parse.urlencode({"labels": "renovate-health", "state": "open", "per_page": 100})
    health = [i for i in gh.paginate(f"/repos/{repo}/issues?{query}") if (i.get("user") or {}).get("login") == AUTHOR]
    query = urllib.parse.urlencode({"labels": "stale-dependency", "state": "open", "per_page": 100})
    stale = [i for i in gh.paginate(f"/repos/{repo}/issues?{query}") if i.get("pull_request") is None]
    return {
        "open": open_prs, "merged7": [pr for pr in merged if parse_time(pr["merged_at"]) >= now - 7 * DAY],
        "median_days": statistics.median(durations) if durations else None, "rate": rate, "auto_ok": auto_ok,
        "auto_total": denominator, "findings": [text for _, text in sorted(findings, key=lambda f: f[0])],
        "health": health, "stale": stale, "truncated": truncated,
    }


def age_days(item, now):
    created = parse_time(item.get("created_at"))
    return int((now - created) // DAY) if created else None


def render(data, week, now):
    lines = [f"## Renovate report {week}", "",
             f"Generated {time.strftime('%Y-%m-%d %H:%MZ', time.gmtime(now))} by the Renovate agent. "
             "Every number is computed from GitHub data; nothing here was written by AI.", "", "### Findings", ""]
    lines += [f"- {text}" for text in data["findings"]] or ["- None."]
    lines += ["", "### Open Renovate PRs", ""]
    if data["open"]:
        lines += ["| PR | Update | Automerge | Age (days) | Soak | Checks | Waiting on the owner |", "| - | - | - | - | - | - | - |"]
        ordered = sorted(data["open"], key=lambda p: (not waiting_on_owner(p), -(p.get("age_days") or 0)))
        for pr in ordered:
            gate = pr.get("gate") or {}
            lines.append(f"| #{int(pr['pr'])} | {cell(pr.get('update_type'))} | {cell(pr.get('automerge'))} | "
                         f"{cell(pr.get('age_days'))} | {cell(gate.get('soak'))} | {cell(gate.get('state'))} | "
                         f"{'yes' if waiting_on_owner(pr) else 'no'} |")
    else:
        lines.append("None.")
    lines += ["", "### Merged in the last 7 days", ""]
    lines += [f"- #{int(pr['number'])} {cell(pr.get('title'), 120)}" for pr in data["merged7"]] or ["- None."]
    median = data["median_days"]
    if median is None:
        median = "n/a"
    elif median < 2:
        median = f"{median * 24:.0f} hours"
    else:
        median = f"{median:.1f} days"
    rate = f"{data['rate']:.0%} ({data['auto_ok']} of {data['auto_total']})" if data["rate"] is not None else "n/a"
    lines += ["", "### Trend (30 days)", "", f"- Median open to merge: {median}.", f"- Automerge success rate: {rate}."]
    if data["truncated"]:
        lines.append(f"- Only the newest {MAX_PAGES * 100} closed PRs were read.")
    lines += ["", "### Dashboard health and stale images", ""]
    classes = {}
    for issue in data["health"]:
        for name in labels_of(issue):
            if name.startswith("renovate-health:"):
                classes[name.split(":", 1)[1]] = classes.get(name.split(":", 1)[1], 0) + 1
    oldest = max((age_days(i, now) or 0 for i in data["health"]), default=0)
    lines.append(f"- Open renovate-health issues: {len(data['health'])}"
                 + (f" ({', '.join(f'{k} {v}' for k, v in sorted(classes.items()))}; oldest {oldest} days)." if data["health"] else "."))
    oldest = max((age_days(i, now) or 0 for i in data["stale"]), default=0)
    lines.append(f"- Open stale-dependency issues: {len(data['stale'])}" + (f" (oldest {oldest} days)." if data["stale"] else "."))
    return "\n".join(lines) + "\n"


def requests_for(repo, body, now):
    week, previous = week_of(now), week_of(now - 7 * DAY)
    base = {"repo": repo, "labels": ["renovate-agent"], "author": AUTHOR}
    return [
        dict(base, key=f"renovate-report {week.lower()}", action="open", title=f"Renovate report {week}", body=body),
        dict(base, key=f"renovate-report {previous.lower()}", action="close", comment=f"Superseded by Renovate report {week}."),
    ]


def main(argv):
    if len(argv) != 5:
        print("usage: renovate_report.py BUNDLE_JSON CONFIG_JSON REQUESTS_OUT SUMMARY_OUT", file=sys.stderr)
        return 2
    repo = os.environ.get("REPO", "")
    if not REPO.match(repo):
        print("renovate-report: REPO must be owner/name", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as handle:
            bundle = json.load(handle)
        with open(argv[2], encoding="utf-8") as handle:
            config = json.load(handle)
    except (OSError, ValueError) as error:
        print(f"renovate-report: cannot read input: {error}", file=sys.stderr)
        return 2
    gh = GitHub(os.environ.get("GITHUB_TOKEN", ""), os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    now = int(os.environ.get("NOW_EPOCH") or time.time())
    try:
        data = compute(gh, repo, bundle if isinstance(bundle, dict) else {}, config if isinstance(config, dict) else {}, now)
    except urllib.error.HTTPError as error:
        print(f"renovate-report: GitHub API returned {error.code} for {error.url}", file=sys.stderr)
        return 1
    except urllib.error.URLError as error:
        print(f"renovate-report: GitHub API unreachable: {error.reason}", file=sys.stderr)
        return 1
    except PaginationLimit as error:
        print(f"renovate-report: {error}; nothing was reported", file=sys.stderr)
        return 1
    body = render(data, week_of(now), now)
    with open(argv[3], "w", encoding="utf-8") as handle:
        for request in requests_for(repo, body, now):
            handle.write(json.dumps(request) + "\n")
    with open(argv[4], "w", encoding="utf-8") as handle:
        handle.write(body)
    print(f"renovate-report: {week_of(now)}, {len(data['findings'])} findings")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
