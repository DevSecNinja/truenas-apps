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

With `--batch MAX` it reads one request per line instead and makes at most
MAX writes (created or updated) per UTC day: the writes already made today
are counted from the history timestamps of the agent's own comments on these
PRs, and only the rest of the budget is spent. Unchanged comments do not
count, so a cap smaller than the number of PRs still reaches every PR whose
status changed over successive runs. Every request is validated before the
first API call.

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


def own_comment(gh, request):
    """The agent's status comment on this PR (marker and author), or None."""
    repo, pr = request["repo"], request["pr"]
    own = [
        c
        for c in gh.paginate(f"/repos/{repo}/issues/{pr}/comments?per_page=100")
        if (c.get("body") or "").startswith(MARKER) and (c.get("user") or {}).get("login") == request["author"]
    ]
    return min(own, key=lambda c: c["id"]) if own else None


def upsert(gh, request, now, existing=False):
    repo, pr = request["repo"], request["pr"]
    if existing is False:
        existing = own_comment(gh, request)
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


def parse(text):
    """One request object, or an error message."""
    try:
        request = json.loads(text)
    except json.JSONDecodeError as error:
        return None, f"invalid JSON on stdin: {error}"
    if not isinstance(request, dict):
        return None, "expected a JSON object on stdin"
    errors = validate(request)
    if errors:
        return None, f"invalid fields: {', '.join(errors)}"
    return request, None


def upsert_all(gh, requests, max_writes, now):
    """Upsert in order, within max_writes created or updated comments a UTC day."""
    if max_writes is None:
        return [upsert(gh, request, now) for request in requests]
    existing = [own_comment(gh, request) for request in requests]
    today = now.strftime("%Y-%m-%d")
    written = sum(1 for c in existing if c for stamp, _ in history_of(c.get("body") or "") if stamp.startswith(today))
    results = []
    for index, request in enumerate(requests):
        if written >= max_writes:
            print(f"::warning::pr-status-comment: {max_writes} writes a day reached; {len(requests) - index} PRs wait for tomorrow")
            break
        result = upsert(gh, request, now, existing[index])
        results.append(dict(result, pr=request["pr"]))
        written += result["result"] != "unchanged"
    return results


def main(argv):
    max_writes = None
    if len(argv) == 3 and argv[1] == "--batch" and argv[2].isdigit():
        max_writes = int(argv[2])
    elif len(argv) != 1:
        print("usage: pr_status_comment.py [--batch MAX_WRITES]", file=sys.stderr)
        return 2
    text = sys.stdin.read()
    requests = []
    for chunk in (text.splitlines() if max_writes is not None else [text]):
        if max_writes is not None and not chunk.strip():
            continue
        request, error = parse(chunk)
        if error:
            print(f"pr-status-comment: {error}", file=sys.stderr)
            return 2
        requests.append(request)
    gh = GitHub(os.environ.get("GITHUB_TOKEN", ""), os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    epoch = os.environ.get("NOW_EPOCH")
    now = datetime.fromtimestamp(int(epoch), tz=timezone.utc) if epoch else datetime.now(tz=timezone.utc)
    try:
        results = upsert_all(gh, requests, max_writes, now)
    except urllib.error.HTTPError as error:
        print(f"pr-status-comment: GitHub API returned {error.code} for {error.url}", file=sys.stderr)
        return 1
    except urllib.error.URLError as error:
        print(f"pr-status-comment: GitHub API unreachable: {error.reason}", file=sys.stderr)
        return 1
    except PaginationLimit as error:
        print(f"pr-status-comment: {error}; nothing was changed", file=sys.stderr)
        return 1
    for result in results:
        json.dump(result, sys.stdout)
        sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
