#!/usr/bin/env python3
"""Plan own-labelled issues for Renovate Dependency Dashboard problems.

Standard library only; read-only (design section 9, phase F1). It finds the
dashboard by its author `renovate[bot]` and Renovate's canonical
introduction, never by its title, and reads:

- "Repository Problems" warnings and errors, and "Errored" branches;
- an open "Action Required" configuration issue by `renovate[bot]`;
- the dashboard's age: no update for 24 hours is an outage.

Classes are fixed rules here (an AI suggestion step comes later): the
releaseTimestamp warnings under timestamp-optional are `informational` and
never file; every other warning names no reliable cause without the run log,
so it is `needs-log`; the outage signals are `renovate-outage`.

Each problem gets a fingerprint of the repository, section, normalised
message (versions, digests and counts stripped) and dependency. The plan is a
list of issue_sync.py requests keyed by that fingerprint:

- a new problem opens one issue (at most caps.new_issues_per_day a day);
- a known problem updates its issue in place, with a comment only when the
  class changes; an own issue closed less than 30 days ago is reopened;
- an issue whose problem is gone closes only after 6 consecutive absent
  runs AND at least 3 edits of the dashboard by `renovate[bot]` since it was
  last seen, so owner edits or a stalled Renovate never look like a fix
  (RAS-12).

Titles are built from the class, section and fingerprint only, never from
dashboard text. Dashboard text goes through sanitize.py.

Usage: renovate_health.py CONFIG_JSON PLAN_OUT SUMMARY_OUT
Environment: GITHUB_TOKEN, GITHUB_API_URL, REPO, NOW_EPOCH (tests).
"""

import calendar
import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from issue_sync import REPO, GitHub, PaginationLimit  # noqa: E402
from sanitize import sanitize  # noqa: E402

RENOVATE = "renovate[bot]"
RENOVATE_GRAPHQL = "renovate"
AUTHOR = "github-actions[bot]"
LABEL = "renovate-health"
INTRO = "This issue lists Renovate updates and detected dependencies."
KEY_PREFIX = "renovate-health fp="
STATE = re.compile(r"<!-- renovate-health:class=([a-z-]+) first=(\d+) last=(\d+) absent=(\d+) -->")
PROBLEM = re.compile(r"^\s*[-*]\s*(?:⚠️\s*)?(?:❌\s*)?(WARN|ERROR):\s*(.+?)\s*$")
BRANCH = re.compile(r"<!--\s*[a-z-]*branch=([^\s>]+)\s*-->")
STALE_SECONDS = 24 * 3600
REOPEN_DAYS = 30
ABSENT_RUNS = 6
RENOVATE_EDITS = 3
EDITS_QUERY = """
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    issue(number: $number) { userContentEdits(first: 100) { nodes { editedAt editor { login } } } }
  }
}
"""
ADVICE = {
    "needs-log": "The warning names no dependency. Open the Renovate run log (the dashboard's Mend portal link "
    "needs the owner's login) and find the log line for this warning; then fix it in a reviewed PR.",
    "renovate-outage": "Check the Renovate App installation and repository configuration, and read Renovate's "
    "own issue if there is one. Until Renovate runs again, no update reaches this repository.",
}


def iso(epoch):
    return time.strftime("%Y-%m-%d %H:%MZ", time.gmtime(epoch))


def parse_time(value):
    try:
        return calendar.timegm(time.strptime(value, "%Y-%m-%dT%H:%M:%SZ"))
    except (TypeError, ValueError):
        return None


def sections(body):
    """Dashboard sections by `## ` heading, ignoring headings inside fences."""
    found, current, fence = {}, None, None
    for line in body.splitlines():
        delimiter = re.match(r"^\s*(`{3,}|~{3,})", line)
        if delimiter:
            token = delimiter.group(1)
            if fence is None:
                fence = token
            elif token[0] == fence[0] and len(token) >= len(fence):
                fence = None
        heading = re.fullmatch(r"##[ \t]+(.+?)\s*", line) if fence is None else None
        if heading:
            current = found.setdefault(heading.group(1), [])
        elif current is not None and fence is None:
            current.append(line)
    return found


def normalise(text):
    text = text.lower()
    text = re.sub(r"sha256:[0-9a-f]+|\b[0-9a-f]{7,64}\b", "<digest>", text)
    text = re.sub(r"\bv?\d+(?:\.\d+)+[\w.+-]*", "<version>", text)
    text = re.sub(r"\d+", "<n>", text)
    return re.sub(r"\s+", " ", text).strip()


def fingerprint(repo, section, message, dependency):
    raw = "\n".join((repo, section, normalise(message), dependency or ""))
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()[:16]


def problems_of(repo, dashboard, action_required, now):
    found = []
    if dashboard is None:
        found.append(("renovate-outage", "Dashboard", "No Dependency Dashboard by renovate[bot] was found.", None))
    else:
        updated = parse_time(dashboard.get("updated_at"))
        if updated is not None and now - updated > STALE_SECONDS:
            found.append(("renovate-outage", "Dashboard", "The dashboard was not updated for more than 24 hours.", None))
        parsed = sections(dashboard.get("body") or "")
        for line in parsed.get("Repository Problems", []):
            match = PROBLEM.match(line)
            if match:
                message = f"{match.group(1)}: {match.group(2)}"
                informational = "releasetimestamp" in message.lower() and "timestamp-optional" in message.lower()
                found.append(("informational" if informational else "needs-log", "Repository Problems", message, None))
        for line in parsed.get("Errored", []):
            match = BRANCH.search(line)
            if match:
                text = re.sub(r"^\s*[-*]\s*(?:\[[ xX]\]\s*)?", "", BRANCH.sub("", line)).strip()
                found.append(("needs-log", "Errored", "A branch errored: " + text, match.group(1)))
    if action_required is not None:
        found.append(("renovate-outage", "Action Required", "Renovate opened an Action Required issue about its configuration.", None))
    problems = {}
    for cls, section, message, dependency in found:
        fp = fingerprint(repo, section, message, dependency)
        problems.setdefault(fp, {"fp": fp, "class": cls, "section": section, "message": message, "dependency": dependency})
    return problems


def own(issue, fp_prefix="<!-- renovate-agent:" + KEY_PREFIX):
    names = {item.get("name") for item in issue.get("labels") or [] if isinstance(item, dict)}
    return (issue.get("pull_request") is None and (issue.get("user") or {}).get("login") == AUTHOR
            and LABEL in names and (issue.get("body") or "").startswith(fp_prefix))


def fp_of(issue):
    match = re.match(r"<!-- renovate-agent:renovate-health fp=([0-9a-f]{16}) -->", issue.get("body") or "")
    return match.group(1) if match else None


def renovate_edits_since(gh, repo, number, since):
    owner, name = repo.split("/")
    data, _ = gh.request("POST", "/graphql", {"query": EDITS_QUERY, "variables": {"owner": owner, "name": name, "number": number}})
    nodes = (((((data or {}).get("data") or {}).get("repository") or {}).get("issue") or {}).get("userContentEdits") or {}).get("nodes") or []
    count = 0
    for node in nodes:
        edited = parse_time((node or {}).get("editedAt"))
        if ((node or {}).get("editor") or {}).get("login") == RENOVATE_GRAPHQL and edited is not None and edited > since:
            count += 1
    return count


def body_for(problem, first, last, absent, dashboard):
    state = f"<!-- renovate-health:class={problem['class']} first={first} last={last} absent={absent} -->"
    where = f"#{dashboard['number']}" if dashboard else "none found"
    rows = [
        ("Class", problem["class"]),
        ("Section", problem["section"]),
        ("Dependency", sanitize(problem["dependency"], max_len=120) if problem["dependency"] else "-"),
        ("Dashboard", where),
        ("First seen", iso(first)),
        ("Last seen", iso(last)),
        ("Runs without it", str(absent)),
    ]
    lines = [state, "**Renovate Dependency Dashboard problem**, tracked by the Renovate agent.", "",
             "| Field | Value |", "| - | - |"]
    lines += [f"| {name} | {value} |" for name, value in rows]
    lines += ["", "Dashboard text (untrusted, escaped):", "",
              "> " + sanitize(problem["message"], max_len=600).replace("\n", " "), "",
              ADVICE.get(problem["class"], ""), "",
              f"This issue closes itself after {ABSENT_RUNS} runs without the problem and at least "
              f"{RENOVATE_EDITS} dashboard edits by Renovate in that time."]
    return "\n".join(lines)


def title_for(problem):
    return f"Renovate: {problem['class']}: {problem['section']} ({problem['fp'][:8]})"


def plan(gh, repo, config, now):
    issues = gh.paginate(f"/repos/{repo}/issues?" + urllib.parse.urlencode({"creator": RENOVATE, "state": "open", "per_page": 100}))
    candidates = [i for i in issues if i.get("pull_request") is None and (i.get("user") or {}).get("login") == RENOVATE]
    dashboards = sorted((i for i in candidates if (i.get("body") or "").startswith(INTRO)), key=lambda i: i["number"])
    dashboard = dashboards[0] if dashboards else None
    action = next((i for i in candidates if (i.get("title") or "").startswith("Action Required")), None)
    problems = problems_of(repo, dashboard, action, now)

    query = urllib.parse.urlencode({"labels": LABEL, "state": "all", "per_page": 100})
    mine = [i for i in gh.paginate(f"/repos/{repo}/issues?{query}") if own(i)]
    open_by_fp = {fp_of(i): i for i in sorted(mine, key=lambda i: i["number"], reverse=True) if i.get("state") == "open"}
    # Closed less than REOPEN_DAYS ago: issue_sync.py reopens these, so they
    # never use the new-issue budget.
    reopenable = {fp_of(i) for i in mine if i.get("state") == "closed"
                  and (parse_time(i.get("closed_at")) or 0) >= now - REOPEN_DAYS * 86400}
    created_today = sum(1 for i in mine if (parse_time(i.get("created_at")) or 0) >= now - now % 86400)
    cap = (config.get("caps") or {}).get("new_issues_per_day")
    budget = max(0, (cap if isinstance(cap, int) else 0) - created_today)

    requests, notes = [], []
    base = {"repo": repo, "labels": [LABEL], "author": AUTHOR}
    for fp, problem in sorted(problems.items()):
        if problem["class"] == "informational":
            notes.append(f"informational: {sanitize(problem['message'], max_len=160)}")
            continue
        existing = open_by_fp.get(fp)
        state = STATE.search((existing or {}).get("body") or "")
        first = int(state.group(2)) if state else now
        request = dict(base, key=KEY_PREFIX + fp, action="open", title=title_for(problem),
                       labels=[LABEL, f"{LABEL}:{problem['class']}"], body=body_for(problem, first, now, 0, dashboard),
                       reopen_days=REOPEN_DAYS, sync_title=True, managed_label_prefix=f"{LABEL}:")
        if existing is None and fp not in reopenable:
            if budget <= 0:
                notes.append(f"deferred by caps.new_issues_per_day: {problem['class']} {fp[:8]}")
                continue
            budget -= 1
        elif state and state.group(1) != problem["class"]:
            request["comment"] = f"The class changed from {state.group(1)} to {problem['class']}."
        requests.append(request)

    for fp, issue in sorted(open_by_fp.items()):
        if fp in problems or fp is None:
            continue
        state = STATE.search(issue.get("body") or "")
        if not state:
            continue
        cls, first, last, absent = state.group(1), int(state.group(2)), int(state.group(3)), int(state.group(4)) + 1
        edits = renovate_edits_since(gh, repo, dashboard["number"], last) if dashboard else 0
        if absent >= ABSENT_RUNS and edits >= RENOVATE_EDITS:
            requests.append(dict(base, key=KEY_PREFIX + fp, action="close", comment=(
                f"The problem has been absent for {absent} runs, and Renovate edited the dashboard {edits} times "
                f"since it was last seen ({iso(last)}). Closing; it reopens if the problem returns within {REOPEN_DAYS} days.")))
        else:
            old = re.sub(r"^<!-- renovate-agent:[^>]*-->\n", "", issue.get("body") or "")
            body = STATE.sub(f"<!-- renovate-health:class={cls} first={first} last={last} absent={absent} -->", old, count=1)
            body = re.sub(r"\| Runs without it \| \d+ \|", f"| Runs without it | {absent} |", body, count=1)
            requests.append(dict(base, key=KEY_PREFIX + fp, action="open", title=issue.get("title") or "Renovate",
                                 labels=[LABEL, f"{LABEL}:{cls}"], body=body))
    return {"dashboard": dashboard["number"] if dashboard else None, "problems": len(problems),
            "requests": requests, "notes": notes}


def summary(result):
    lines = ["## Renovate dashboard health", "",
             f"Dashboard: {'#' + str(result['dashboard']) if result['dashboard'] else 'not found'}. "
             f"Problems: {result['problems']}. Issue requests: {len(result['requests'])}.", ""]
    lines += [f"- {request['action']} {request['key'][len(KEY_PREFIX):][:8]}" for request in result["requests"]]
    lines += [f"- {note}" for note in result["notes"]]
    return "\n".join(lines) + "\n"


def main(argv):
    if len(argv) != 4:
        print("usage: renovate_health.py CONFIG_JSON PLAN_OUT SUMMARY_OUT", file=sys.stderr)
        return 2
    repo = os.environ.get("REPO", "")
    if not REPO.match(repo):
        print("renovate-health: REPO must be owner/name", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as handle:
            config = json.load(handle)
    except (OSError, ValueError) as error:
        print(f"renovate-health: cannot read config: {error}", file=sys.stderr)
        return 2
    gh = GitHub(os.environ.get("GITHUB_TOKEN", ""), os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    now = int(os.environ.get("NOW_EPOCH") or time.time())
    try:
        result = plan(gh, repo, config if isinstance(config, dict) else {}, now)
    except urllib.error.HTTPError as error:
        print(f"renovate-health: GitHub API returned {error.code} for {error.url}", file=sys.stderr)
        return 1
    except urllib.error.URLError as error:
        print(f"renovate-health: GitHub API unreachable: {error.reason}", file=sys.stderr)
        return 1
    except PaginationLimit as error:
        print(f"renovate-health: {error}; nothing was planned", file=sys.stderr)
        return 1
    with open(argv[2], "w", encoding="utf-8") as handle:
        for request in result["requests"]:
            handle.write(json.dumps(request) + "\n")
    with open(argv[3], "w", encoding="utf-8") as handle:
        handle.write(summary(result))
    print(f"renovate-health: {result['problems']} problems, {len(result['requests'])} requests")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
