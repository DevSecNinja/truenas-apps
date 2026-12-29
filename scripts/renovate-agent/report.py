#!/usr/bin/env python3
"""Render the triage job summary and the PR status-comment requests.

Standard library only. Everything is deterministic except the optional
Copilot verdicts, which are rendered only through sanitize.render_block
under its fixed "AI-written, unverified" heading.

Usage: report.py BUNDLE_JSON CONFIG_JSON SUMMARY_OUT REQUESTS_OUT [VERDICTS_JSON]
       report.py --flags CONFIG_JSON   (prints phase=true|false lines)

- CONFIG_JSON is .github/renovate-agent.yaml converted to JSON.
- RENOVATE_AGENT_MODE (env, the repository variable) can only lower the
  file's mode; an unknown value means "off" (fail safe).
- SUMMARY_OUT receives Markdown for $GITHUB_STEP_SUMMARY.
- VERDICTS_JSON is judge.py's output; a verdict counts only for the PR head
  it was given for.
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
from sanitize import render_block, sanitize  # noqa: E402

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
    triage = reporting and phases.get("triage") is True
    # The judge needs the triage bundle.
    return {
        "triage": triage,
        "judge": triage and phases.get("judge") is True,
        "dashboard_health": reporting and phases.get("dashboard_health") is True,
        "effectiveness": reporting and phases.get("effectiveness") is True,
    }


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


def ai_result(pr, verdicts):
    """The judge result for this PR head: a verdict, an unreviewed reason or None."""
    result = ((verdicts or {}).get("results") or {}).get(str(pr.get("pr")))
    if not isinstance(result, dict) or result.get("head_sha") != pr.get("head_sha"):
        return None
    return result


def ai_cell(result):
    if result is None:
        return "-"
    verdict = result.get("verdict")
    if isinstance(verdict, dict):
        return cell(f"{verdict.get('risk')} risk, {verdict.get('recommendation')}, breaking {verdict.get('breaking')}")
    return cell(f"unreviewed: {result.get('unreviewed')}")


def ai_block(result):
    """The verdict as an escaped quote block, or None without a verdict."""
    verdict = (result or {}).get("verdict")
    if not isinstance(verdict, dict):
        return None
    lines = [str(verdict.get("summary", ""))]
    for label, key in (("Migrations", "migrations"), ("New configuration", "new_config")):
        if verdict.get(key):
            lines.append(f"{label}: " + "; ".join(str(item) for item in verdict[key]))
    lines.append(f"Risk {verdict.get('risk')}, recommendation {verdict.get('recommendation')}, breaking {verdict.get('breaking')}.")
    lines += [f"Reason: {r.get('text')} ({r.get('source_url')})" for r in verdict.get("reasons") or [] if isinstance(r, dict)]
    return render_block("\n".join(lines), allowed_urls=result.get("manifest") or (), max_len=2000)


def decision(pr, mode):
    if mode == "off":
        return "disabled"
    if pr.get("draft"):
        return "draft: no action"
    return "report only"


def summary(bundle, mode, config, verdicts=None):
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
            "| PR | Update | Manager | Automerge | Age (days) | Soak | Checks | Apps | Images | AI review | Decision |",
            "| - | - | - | - | - | - | - | - | - | - | - |",
        ]
        for pr in prs:
            gate = pr.get("gate") or {}
            checks = gate.get("state", "-")
            if gate.get("failing"):
                checks += ": " + ", ".join(gate["failing"])
            lines.append(
                "| #{pr} | {u} | {m} | {a} | {age} | {soak} | {checks} | {apps} | {img} | {ai} | {d} |".format(
                    pr=int(pr["pr"]),
                    u=cell(pr.get("update_type")),
                    m=cell(pr.get("manager")),
                    a=cell(pr.get("automerge")),
                    age=cell(pr.get("age_days")),
                    soak=cell(gate.get("soak")),
                    checks=cell(checks, 200),
                    apps=cell(pr.get("apps")),
                    img=cell(image_changes(pr), 300),
                    ai=ai_cell(ai_result(pr, verdicts)),
                    d=decision(pr, mode),
                )
            )
    else:
        lines.append("No open Renovate pull requests.")
    if verdicts:
        lines += ["", "### AI review", "",
                  f"Advisory only. Copilot calls today: {cell(verdicts.get('calls_today'))} of {cell(verdicts.get('daily_cap'))}"
                  f"{' (daily cap reached)' if verdicts.get('cap_reached') else ''}. Model: {cell(verdicts.get('model'))}."]
        for pr in prs:
            block = ai_block(ai_result(pr, verdicts))
            if block:
                lines += ["", f"#{int(pr['pr'])}:", "", block]
    skipped = bundle.get("skipped") or []
    if skipped:
        lines += ["", "Skipped:", ""]
        for item in skipped:
            pr = item.get("pr")
            lines.append(f"- {'#' + str(int(pr)) if isinstance(pr, int) else 'other'}: {cell(item.get('reason'))}")
    return "\n".join(lines) + "\n"


def comment_body(pr, mode, result=None):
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
    block = ai_block(result)
    lines = [
        "**Renovate agent status**" + ("" if block else " (deterministic; no AI text)"),
        "",
        "| Field | Value |",
        "| - | - |",
    ]
    lines += [f"| {name} | {cell(value, 300)} |" for name, value in rows]
    lines.append(f"| AI review | {ai_cell(result)} |")
    if block:
        lines += ["", block]
    lines += ["", f"Head `{cell(pr.get('head_sha'), 40)}`. This phase only reports; nothing is merged, held or reverted."]
    return "\n".join(lines)


def comment_requests(bundle, mode, config, repo, verdicts=None):
    phases = config.get("phases") or {}
    if MODES.index(mode) < MODES.index("report") or not phases.get("pr_comments"):
        return []
    requests = []
    for pr in bundle.get("prs") or []:
        gate = pr.get("gate") or {}
        summary_line = f"{decision(pr, mode)}; soak {gate.get('soak', '-')}; checks {gate.get('state', '-')}"
        requests.append(
            {"repo": repo, "pr": int(pr["pr"]), "author": AUTHOR, "body": comment_body(pr, mode, ai_result(pr, verdicts)),
             "summary": cell(summary_line, 150)}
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
    if len(argv) not in (5, 6):
        print("usage: report.py BUNDLE_JSON CONFIG_JSON SUMMARY_OUT REQUESTS_OUT [VERDICTS_JSON]", file=sys.stderr)
        return 2
    verdicts = None
    if len(argv) == 6:
        try:
            with open(argv[5], encoding="utf-8") as handle:
                verdicts = json.load(handle)
        except (OSError, ValueError) as error:
            print(f"report: verdicts unreadable, reporting without AI review: {error}", file=sys.stderr)
        verdicts = verdicts if isinstance(verdicts, dict) else None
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
        handle.write(summary(bundle, mode, config, verdicts))
    with open(argv[4], "w", encoding="utf-8") as handle:
        for request in comment_requests(bundle, mode, config, bundle.get("repo"), verdicts):
            handle.write(json.dumps(request) + "\n")
    print(f"report: mode {mode}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
