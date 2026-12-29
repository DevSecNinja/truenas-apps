#!/usr/bin/env python3
"""Render the triage job summary and the PR status-comment requests.

Standard library only. Deterministic: no AI text (the judge comes later).

Usage: report.py BUNDLE_JSON CONFIG_JSON SUMMARY_OUT REQUESTS_OUT
       report.py --flags CONFIG_JSON   (prints phase=true|false lines)

- CONFIG_JSON is .github/renovate-agent.yaml converted to JSON.
- RENOVATE_AGENT_MODE (env, the repository variable) can only lower the
  file's mode; an unknown value means "off" (fail safe).
- SUMMARY_OUT receives Markdown for $GITHUB_STEP_SUMMARY.
- REQUESTS_OUT receives one pr_status_comment.py request per line, only
  when the effective mode is at least "report" and phases.pr_comments is
  on. The comment job caps the writes (pr_status_comment.py --batch), so
  unchanged comments never use up caps.comments_per_day.
- --flags prints which optional phases this run may perform; the workflow
  skips every job of a phase that is off.

Every value that came from GitHub passes through sanitize.py, because job
summaries and comments are public and PR data is attacker-influenceable.
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sanitize import sanitize  # noqa: E402

MODES = ("off", "report", "propose", "act")
AUTHOR = "github-actions[bot]"


def effective_mode(config_mode, override):
    configured = config_mode if config_mode in MODES else "off"
    if override is None or override == "":
        return configured
    lowered = override if override in MODES else "off"
    return min(configured, lowered, key=MODES.index)


def phase_flags(config, override):
    """The phases this run may perform: switched on and allowed by the mode."""
    mode = effective_mode(config.get("mode"), override)
    phases = config.get("phases") or {}
    reporting = MODES.index(mode) >= MODES.index("report")
    return {"triage": reporting and phases.get("triage") is True}


def cell(value, limit=120):
    """One table cell: single line, sanitized, never empty."""
    if value is None or value == "" or value == []:
        return "-"
    if isinstance(value, list):
        value = ", ".join(str(item) for item in value)
    text = sanitize(str(value).replace("\n", " ").replace("\r", " "), allowed_urls=(), max_len=limit)
    return text or "-"


def image_changes(pr):
    changes = []
    for change in pr.get("images") or []:
        old, new = change.get("old"), change.get("new")
        changes.append(f"{old or 'none'} to {new or 'none'}")
    return changes


def decision(pr, mode):
    if mode == "off":
        return "disabled"
    if pr.get("draft"):
        return "draft: no action"
    return "report only"


def summary(bundle, mode, config):
    phases = config.get("phases") or {}
    lines = [
        "## Renovate agent triage",
        "",
        f"Effective mode: **{mode}**. PR comments: **{'on' if phases.get('pr_comments') else 'off'}**. "
        "This phase only reports; it never merges, holds or reverts.",
        "",
    ]
    prs = bundle.get("prs") or []
    if prs:
        lines += [
            "| PR | Update | Manager | Automerge | Age (days) | Soak | Checks | Apps | Images | Decision |",
            "| - | - | - | - | - | - | - | - | - | - |",
        ]
        for pr in prs:
            gate = pr.get("gate") or {}
            checks = gate.get("state", "-")
            if gate.get("failing"):
                checks += ": " + ", ".join(gate["failing"])
            lines.append(
                "| #{pr} | {u} | {m} | {a} | {age} | {soak} | {checks} | {apps} | {img} | {d} |".format(
                    pr=int(pr["pr"]),
                    u=cell(pr.get("update_type")),
                    m=cell(pr.get("manager")),
                    a=cell(pr.get("automerge")),
                    age=cell(pr.get("age_days")),
                    soak=cell(gate.get("soak")),
                    checks=cell(checks, 200),
                    apps=cell(pr.get("apps")),
                    img=cell(image_changes(pr), 300),
                    d=decision(pr, mode),
                )
            )
    else:
        lines.append("No open Renovate pull requests.")
    skipped = bundle.get("skipped") or []
    if skipped:
        lines += ["", "Skipped:", ""]
        for item in skipped:
            pr = item.get("pr")
            lines.append(f"- {'#' + str(int(pr)) if isinstance(pr, int) else 'other'}: {cell(item.get('reason'))}")
    return "\n".join(lines) + "\n"


def comment_body(pr, mode):
    gate = pr.get("gate") or {}
    rows = [
        ("Update", pr.get("update_type")),
        ("Manager", pr.get("manager")),
        ("Automerge label", pr.get("automerge")),
        ("Soak", gate.get("soak")),
        ("Checks", gate.get("state")),
        ("Failing checks", gate.get("failing")),
        ("Apps", pr.get("apps")),
        ("Images", image_changes(pr)),
        ("Decision", decision(pr, mode)),
    ]
    lines = [
        "**Renovate agent status** (deterministic; no AI text)",
        "",
        "| Field | Value |",
        "| - | - |",
    ]
    lines += [f"| {name} | {cell(value, 300)} |" for name, value in rows]
    lines += ["", f"Head `{cell(pr.get('head_sha'), 40)}`. This phase only reports; nothing is merged, held or reverted."]
    return "\n".join(lines)


def comment_requests(bundle, mode, config, repo):
    phases = config.get("phases") or {}
    if MODES.index(mode) < MODES.index("report") or not phases.get("pr_comments"):
        return []
    requests = []
    for pr in bundle.get("prs") or []:
        gate = pr.get("gate") or {}
        summary_line = f"{decision(pr, mode)}; soak {gate.get('soak', '-')}; checks {gate.get('state', '-')}"
        requests.append(
            {"repo": repo, "pr": int(pr["pr"]), "author": AUTHOR, "body": comment_body(pr, mode), "summary": cell(summary_line, 150)}
        )
    return requests


def main(argv):
    if len(argv) == 3 and argv[1] == "--flags":
        try:
            with open(argv[2], encoding="utf-8") as handle:
                config = json.load(handle)
        except (OSError, ValueError) as error:
            print(f"report: cannot read config: {error}", file=sys.stderr)
            return 2
        flags = phase_flags(config if isinstance(config, dict) else {}, os.environ.get("RENOVATE_AGENT_MODE"))
        for name, value in flags.items():
            print(f"{name}={str(value).lower()}")
        return 0
    if len(argv) != 5:
        print("usage: report.py BUNDLE_JSON CONFIG_JSON SUMMARY_OUT REQUESTS_OUT", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as handle:
            bundle = json.load(handle)
        with open(argv[2], encoding="utf-8") as handle:
            config = json.load(handle)
    except (OSError, ValueError) as error:
        print(f"report: cannot read input: {error}", file=sys.stderr)
        return 2
    if not isinstance(bundle, dict) or not isinstance(config, dict):
        print("report: bundle and config must be JSON objects", file=sys.stderr)
        return 2
    mode = effective_mode(config.get("mode"), os.environ.get("RENOVATE_AGENT_MODE"))
    with open(argv[3], "w", encoding="utf-8") as handle:
        handle.write(summary(bundle, mode, config))
    with open(argv[4], "w", encoding="utf-8") as handle:
        for request in comment_requests(bundle, mode, config, bundle.get("repo")):
            handle.write(json.dumps(request) + "\n")
    print(f"report: mode {mode}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
