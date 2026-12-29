#!/usr/bin/env python3
"""Classify a Renovate pull request from structured fields only.

Standard library only. Reads one JSON document on stdin:

    {
      "repository": "owner/name",
      "default_branch": "main",
      "pr": <GitHub REST pull request object>,
      "files": [<GitHub REST pull request file objects>]
    }

and writes the classification as JSON on stdout.

The PR title and body are never read (RAS-08). Renovate embeds upstream
release notes in the body, so an upstream author could otherwise make a major
or one-way update look like a harmless patch. Every field below comes from
the author identity, the head and base repositories, the branch name, the
labels Renovate sets from configuration, and the changed files.
"""

import json
import re
import sys

# The hosted Renovate GitHub App. A login is not an identity: the node ID is
# what GitHub binds to the App's bot account.
RENOVATE_LOGIN = "renovate[bot]"
RENOVATE_NODE_ID = "MDM6Qm90MjkxMzk2MTQ="

UPDATE_TYPES = ("major", "minor", "patch", "digest", "pin", "pindigest", "lockfilemaintenance")
# Ordered from strictest to least strict: the strictest signal wins.
STRICTNESS = ("major", "unknown", "minor", "lockfilemaintenance", "patch", "pin", "pindigest", "digest")
MANAGERS = ("container", "github-action", "github-release", "mise")

IMAGE_LINE = re.compile(r"^([+-])\s*(?:-\s*)?image:\s*['\"]?([^'\"\s#]+)['\"]?\s*(?:#.*)?$")
COMPOSE_PATH = re.compile(r"^services/[^/]+/compose[^/]*\.ya?ml$")
APP_PATH = re.compile(r"^services/([^/]+)/")
GATED_PREFIX = "renovate/docker-gated-"


def _labels(pr):
    names = set()
    for label in pr.get("labels") or []:
        name = label.get("name") if isinstance(label, dict) else None
        if isinstance(name, str):
            names.add(name)
    return sorted(names)


def _update_type(labels, branch):
    candidates = set()
    for name in labels:
        if name.startswith("type/"):
            value = name[len("type/"):].lower()
            candidates.add(value if value in UPDATE_TYPES else "unknown")
    # Renovate names major branches "renovate/major-<dep>" by default. A branch
    # that says major wins over a label that says otherwise.
    if branch.startswith("renovate/major-"):
        candidates.add("major")
    if not candidates:
        return "unknown"
    return min(candidates, key=STRICTNESS.index)


def _manager(labels):
    found = sorted(name[len("renovate/"):] for name in labels if name.startswith("renovate/"))
    found = [name for name in found if name in MANAGERS]
    if not found:
        return "unknown"
    return found[0] if len(found) == 1 else "mixed"


def _automerge(labels):
    # The shared presets add "merge: auto" even where a rule turns automerge
    # off, so "merge: manual" always wins.
    if "merge: manual" in labels:
        return "manual"
    if "merge: auto" in labels:
        return "auto"
    return "none"


def _images(files):
    changes = []
    for item in files:
        path = item.get("filename")
        patch = item.get("patch")
        if not isinstance(path, str) or not isinstance(patch, str) or not COMPOSE_PATH.match(path):
            continue
        # Pair removed and added image lines only within one contiguous change
        # block, so an image from one service is never paired with another's.
        removed, added = [], []

        def flush():
            for index in range(max(len(removed), len(added))):
                changes.append(
                    {
                        "file": path,
                        "old": removed[index] if index < len(removed) else None,
                        "new": added[index] if index < len(added) else None,
                    }
                )
            removed.clear()
            added.clear()

        for line in patch.splitlines():
            if not line.startswith(("+", "-")):
                flush()
                continue
            match = IMAGE_LINE.match(line)
            if match:
                (removed if match.group(1) == "-" else added).append(match.group(2))
        flush()
    return changes


def classify(document):
    repository = document.get("repository")
    default_branch = document.get("default_branch") or "main"
    pr = document.get("pr") or {}
    files = document.get("files") or []

    user = pr.get("user") or {}
    head = pr.get("head") or {}
    base = pr.get("base") or {}
    head_repo = (head.get("repo") or {}).get("full_name")
    base_repo = (base.get("repo") or {}).get("full_name")
    branch = head.get("ref") or ""
    labels = _labels(pr)

    skip_reason = None
    if user.get("node_id") != RENOVATE_NODE_ID or user.get("login") != RENOVATE_LOGIN:
        skip_reason = "not-renovate"
    elif not head_repo or head_repo != base_repo or base_repo != repository:
        skip_reason = "fork"
    elif base.get("ref") != default_branch:
        skip_reason = "wrong-base"
    elif not branch.startswith("renovate/"):
        skip_reason = "not-renovate-branch"

    paths = sorted({item.get("filename") for item in files if isinstance(item.get("filename"), str)})
    apps = sorted({match.group(1) for match in map(APP_PATH.match, paths) if match})

    return {
        "pr": pr.get("number"),
        "head_sha": head.get("sha"),
        "eligible": skip_reason is None,
        "skip_reason": skip_reason,
        "branch": branch,
        "soak_route": "docker-gated" if branch.startswith(GATED_PREFIX) else "native",
        "update_type": _update_type(labels, branch),
        "manager": _manager(labels),
        "automerge": _automerge(labels),
        # Informational only. Advisory data is attacker-influenceable, so the
        # security label never shortens a soak or widens delegation.
        "security_label": "security" in labels,
        "labels": labels,
        "apps": apps,
        "images": _images(files),
        "files": paths,
    }


def main():
    try:
        document = json.load(sys.stdin)
    except json.JSONDecodeError as error:
        print(f"classify: invalid JSON on stdin: {error}", file=sys.stderr)
        return 2
    if not isinstance(document, dict):
        print("classify: expected a JSON object on stdin", file=sys.stderr)
        return 2
    json.dump(classify(document), sys.stdout, indent=2, sort_keys=True)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
