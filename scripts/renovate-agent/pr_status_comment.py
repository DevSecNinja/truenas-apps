#!/usr/bin/env python3
"""Create or edit the Renovate agent's one status comment on a pull request.

Standard library only. Reads one JSON request on stdin:

    {
      "repo": "owner/name",
      "pr": 123,
      "author": "github-actions[bot]",
      "body": "...",      # the rendered status, already sanitized by the caller
      "summary": "..."    # one line for the history, already sanitized
    }

and writes {"result": "created" | "updated" | "unchanged", "comment": id}.

There is one comment per PR, found by its marker and edited in place, so
the agent never adds a second one (design section 5.8). A comment counts as
its own only when the author also matches (RAS-12). The comment is edited
only when the content hash changes; an edit sends no notification. The
history keeps the last five summaries.
"""

import hashlib
import json
import os
import re
import sys
import urllib.error
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from issue_sync import AUTHOR, REPO, GitHub, PaginationLimit  # noqa: E402

MARKER = "<!-- renovate-agent:pr-status -->"
HASH = re.compile(r"<!-- renovate-agent:hash=([0-9a-f]{16}) -->")
HISTORY_START = "<!-- renovate-agent:history -->"
HISTORY_ITEM = re.compile(r"^- `(\d{4}-\d{2}-\d{2} \d{2}:\d{2}Z)` (.+)$")
HISTORY_SIZE = 5
MAX_BODY = 50000
MAX_SUMMARY = 200


def content_hash(body):
    return hashlib.sha256(body.encode("utf-8")).hexdigest()[:16]


def history_of(comment_body):
    """The history items of an earlier comment, newest first."""
    if HISTORY_START not in comment_body:
        return []
    items = []
    for line in comment_body.split(HISTORY_START, 1)[1].splitlines():
        match = HISTORY_ITEM.match(line)
        if match:
            items.append((match.group(1), match.group(2)))
    return items[:HISTORY_SIZE]


def render(body, summary, history, now):
    items = [(now.strftime("%Y-%m-%d %H:%MZ"), summary)] + history
    lines = [MARKER, f"<!-- renovate-agent:hash={content_hash(body)} -->", body.rstrip(), "", HISTORY_START]
    lines.append("<details><summary>History</summary>")
    lines.append("")
    lines.extend(f"- `{stamp}` {text}" for stamp, text in items[:HISTORY_SIZE])
    lines.append("")
    lines.append("</details>")
    return "\n".join(lines) + "\n"


def validate(request):
    errors = []
    if not isinstance(request.get("repo"), str) or not REPO.match(request["repo"]):
        errors.append("repo")
    if not isinstance(request.get("pr"), int) or isinstance(request.get("pr"), bool) or request["pr"] < 1:
        errors.append("pr")
    if not isinstance(request.get("author"), str) or not AUTHOR.match(request["author"]):
        errors.append("author")
    body = request.get("body")
    if not isinstance(body, str) or not body.strip() or len(body) > MAX_BODY or MARKER in body or HISTORY_START in body:
        errors.append("body")
    summary = request.get("summary")
    if not isinstance(summary, str) or not summary.strip() or len(summary) > MAX_SUMMARY or "\n" in summary:
        errors.append("summary")
    return errors


def upsert(gh, request, now):
    repo, pr = request["repo"], request["pr"]
    own = [
        c
        for c in gh.paginate(f"/repos/{repo}/issues/{pr}/comments?per_page=100")
        if (c.get("body") or "").startswith(MARKER) and (c.get("user") or {}).get("login") == request["author"]
    ]
    existing = min(own, key=lambda c: c["id"]) if own else None
    if existing is None:
        created, _ = gh.request(
            "POST", f"/repos/{repo}/issues/{pr}/comments", {"body": render(request["body"], request["summary"], [], now)}
        )
        return {"result": "created", "comment": created["id"]}
    match = HASH.search(existing.get("body") or "")
    if match and match.group(1) == content_hash(request["body"]):
        return {"result": "unchanged", "comment": existing["id"]}
    body = render(request["body"], request["summary"], history_of(existing.get("body") or ""), now)
    gh.request("PATCH", f"/repos/{repo}/issues/comments/{existing['id']}", {"body": body})
    return {"result": "updated", "comment": existing["id"]}


def main():
    try:
        request = json.load(sys.stdin)
    except json.JSONDecodeError as error:
        print(f"pr-status-comment: invalid JSON on stdin: {error}", file=sys.stderr)
        return 2
    if not isinstance(request, dict):
        print("pr-status-comment: expected a JSON object on stdin", file=sys.stderr)
        return 2
    errors = validate(request)
    if errors:
        print(f"pr-status-comment: invalid fields: {', '.join(errors)}", file=sys.stderr)
        return 2
    gh = GitHub(os.environ.get("GITHUB_TOKEN", ""), os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    epoch = os.environ.get("NOW_EPOCH")
    now = datetime.fromtimestamp(int(epoch), tz=timezone.utc) if epoch else datetime.now(tz=timezone.utc)
    try:
        result = upsert(gh, request, now)
    except urllib.error.HTTPError as error:
        print(f"pr-status-comment: GitHub API returned {error.code} for {error.url}", file=sys.stderr)
        return 1
    except urllib.error.URLError as error:
        print(f"pr-status-comment: GitHub API unreachable: {error.reason}", file=sys.stderr)
        return 1
    except PaginationLimit as error:
        print(f"pr-status-comment: {error}; nothing was changed", file=sys.stderr)
        return 1
    json.dump(result, sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
