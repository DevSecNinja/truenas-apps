#!/usr/bin/env python3
"""Open, update or close one marker-keyed issue the Renovate agent owns.

Standard library only. A generic, marker-keyed version of the central
ci-failure-issue sync.sh (DevSecNinja/.github). Reads one JSON request on
stdin:

    {
      "repo": "owner/name",
      "key": "deploy-verification app=immich",
      "labels": ["renovate-agent", "deploy-verification"],
      "author": "github-actions[bot]",
      "action": "open" | "close",
      "title": "...",          # open: title of a new issue
      "body": "...",           # open: body (the marker is prepended)
      "comment": "...",        # optional comment on an existing issue or on close
      "reopen_days": 30,       # optional, open only: reopen the key's own issue
                               # when it was closed less than this many days ago
      "sync_title": true,      # optional, open only: also update the title
      "managed_label_prefix": "renovate-health:"
                               # optional, open only: labels with this prefix
                               # are replaced by the request's; others stay
    }

and writes {"result": ..., "number": ...} on stdout.

An issue is this key's own issue only when its author, its first label and
its hidden marker all match (security review RAS-12): an issue that carries
the marker but was filed by anyone else is ignored and never closed. The
REST issue list is used, not search, because search lags behind new issues.
The caller renders and sanitizes every text field; this script only places
them. GITHUB_TOKEN authenticates; GITHUB_API_URL overrides the API base.
"""

import calendar
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

KEY = re.compile(r"^[a-z0-9][a-z0-9 ._:=/-]{0,119}$")
LABEL = re.compile(r"^[a-z0-9][a-z0-9/_.:-]{0,49}$")
REPO = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
AUTHOR = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,38}(\[bot\])?$")
MAX_TEXT = 60000


def marker_for(key):
    return f"<!-- renovate-agent:{key} -->"


class PaginationLimit(Exception):
    """A list was longer than the page limit; acting on part of it is unsafe."""


class GitHub:
    def __init__(self, token, base):
        self.token = token
        self.base = base.rstrip("/")

    def request(self, method, path, payload=None):
        url = path if path.startswith("http") else self.base + path
        data = json.dumps(payload).encode() if payload is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Accept", "application/vnd.github+json")
        req.add_header("X-GitHub-Api-Version", "2022-11-28")
        if self.token:
            req.add_header("Authorization", f"Bearer {self.token}")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        with urllib.request.urlopen(req, timeout=30) as response:
            body = response.read()
            link = response.headers.get("Link", "")
        return (json.loads(body) if body else None), link

    def paginate(self, path, max_pages=20):
        """Every item of a list; fails rather than return a partial list."""
        items, url = [], path
        for _ in range(max_pages):
            page, link = self.request("GET", url)
            items.extend(page or [])
            match = re.search(r'<([^>]+)>;\s*rel="next"', link)
            if not match:
                return items
            url = match.group(1)
        raise PaginationLimit(f"more than {max_pages} pages for {path}")


def validate(request):
    errors = []
    if not isinstance(request.get("repo"), str) or not REPO.match(request["repo"]):
        errors.append("repo")
    if not isinstance(request.get("key"), str) or not KEY.match(request["key"]):
        errors.append("key")
    labels = request.get("labels")
    if not isinstance(labels, list) or not labels or not all(isinstance(x, str) and LABEL.match(x) for x in labels):
        errors.append("labels")
    if not isinstance(request.get("author"), str) or not AUTHOR.match(request["author"]):
        errors.append("author")
    if request.get("action") not in ("open", "close"):
        errors.append("action")
    for field in ("title", "body", "comment"):
        value = request.get(field)
        if value is not None and (not isinstance(value, str) or len(value) > MAX_TEXT):
            errors.append(field)
    if request.get("action") == "open" and not (request.get("title") and request.get("body")):
        errors.append("title/body")
    if request.get("sync_title") not in (None, True, False):
        errors.append("sync_title")
    prefix = request.get("managed_label_prefix")
    if prefix is not None and (not isinstance(prefix, str) or not LABEL.match(prefix)):
        errors.append("managed_label_prefix")
    days = request.get("reopen_days")
    if days is not None and (not isinstance(days, int) or isinstance(days, bool) or not 0 < days <= 365):
        errors.append("reopen_days")
    return errors


def own_issues(gh, request, state="open", since=None):
    """Issues this key owns: author, first label and marker all match."""
    repo, label, marker = request["repo"], request["labels"][0], marker_for(request["key"])
    params = {"labels": label, "state": state, "per_page": 100}
    if since:
        params.update(since=since, sort="updated", direction="desc")
    query = urllib.parse.urlencode(params)
    owned, foreign = [], 0
    for issue in gh.paginate(f"/repos/{repo}/issues?{query}"):
        if issue.get("pull_request") is not None or marker not in (issue.get("body") or ""):
            continue
        names = {item.get("name") for item in issue.get("labels") or [] if isinstance(item, dict)}
        if (issue.get("user") or {}).get("login") == request["author"] and label in names:
            owned.append(issue)
        else:
            foreign += 1
    if foreign:
        print(f"issue-sync: ignored {foreign} issue(s) with the marker but another author", file=sys.stderr)
    return sorted(owned, key=lambda issue: issue["number"])


def reconcile(issue, request):
    """Title and managed labels to patch on an existing issue, if they differ."""
    patch = {}
    if request.get("sync_title") and request.get("title") and issue.get("title") != request["title"]:
        patch["title"] = request["title"]
    prefix = request.get("managed_label_prefix")
    if prefix:
        current = [x.get("name") for x in issue.get("labels") or [] if isinstance(x, dict)]
        wanted = [name for name in current if not name.startswith(prefix)]
        wanted += [name for name in request["labels"] if name not in wanted]
        if sorted(wanted) != sorted(current):
            patch["labels"] = wanted
    return patch


def sync(gh, request):
    repo = request["repo"]
    issues = own_issues(gh, request)
    issue = issues[0] if issues else None
    body = None
    if request.get("body") is not None:
        body = marker_for(request["key"]) + "\n" + request["body"]

    if request["action"] == "close":
        if issue is None:
            return {"result": "noop", "number": None}
        if request.get("comment"):
            gh.request("POST", f"/repos/{repo}/issues/{issue['number']}/comments", {"body": request["comment"]})
        gh.request("PATCH", f"/repos/{repo}/issues/{issue['number']}", {"state": "closed", "state_reason": "completed"})
        return {"result": "closed", "number": issue["number"]}

    if issue is None and request.get("reopen_days"):
        now = int(os.environ.get("NOW_EPOCH") or time.time())
        cutoff = now - request["reopen_days"] * 86400
        since = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(cutoff))
        for closed in sorted(own_issues(gh, request, "closed", since), key=lambda i: i["number"], reverse=True):
            try:
                closed_at = calendar.timegm(time.strptime(closed.get("closed_at") or "", "%Y-%m-%dT%H:%M:%SZ"))
            except ValueError:
                continue
            if closed_at >= cutoff:
                patch = dict(reconcile(closed, request), state="open", body=body)
                gh.request("PATCH", f"/repos/{repo}/issues/{closed['number']}", patch)
                comment = "Reopened: the problem is back." + (f"\n\n{request['comment']}" if request.get("comment") else "")
                gh.request("POST", f"/repos/{repo}/issues/{closed['number']}/comments", {"body": comment})
                return {"result": "reopened", "number": closed["number"]}

    if issue is None:
        created, _ = gh.request(
            "POST", f"/repos/{repo}/issues", {"title": request["title"], "body": body, "labels": request["labels"]}
        )
        return {"result": "created", "number": created["number"]}

    result = "noop"
    patch = reconcile(issue, request) if request["action"] == "open" else {}
    if body is not None and (issue.get("body") or "") != body:
        patch["body"] = body
    if patch:
        gh.request("PATCH", f"/repos/{repo}/issues/{issue['number']}", patch)
        result = "updated"
    if request.get("comment"):
        gh.request("POST", f"/repos/{repo}/issues/{issue['number']}/comments", {"body": request["comment"]})
        result = "commented" if result == "noop" else "updated"
    return {"result": result, "number": issue["number"]}


def main():
    try:
        request = json.load(sys.stdin)
    except json.JSONDecodeError as error:
        print(f"issue-sync: invalid JSON on stdin: {error}", file=sys.stderr)
        return 2
    if not isinstance(request, dict):
        print("issue-sync: expected a JSON object on stdin", file=sys.stderr)
        return 2
    errors = validate(request)
    if errors:
        print(f"issue-sync: invalid fields: {', '.join(errors)}", file=sys.stderr)
        return 2
    gh = GitHub(os.environ.get("GITHUB_TOKEN", ""), os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    try:
        result = sync(gh, request)
    except urllib.error.HTTPError as error:
        print(f"issue-sync: GitHub API returned {error.code} for {error.url}", file=sys.stderr)
        return 1
    except urllib.error.URLError as error:
        print(f"issue-sync: GitHub API unreachable: {error.reason}", file=sys.stderr)
        return 1
    except PaginationLimit as error:
        print(f"issue-sync: {error}; nothing was changed", file=sys.stderr)
        return 1
    json.dump(result, sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
