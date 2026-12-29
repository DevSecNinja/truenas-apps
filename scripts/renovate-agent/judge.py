#!/usr/bin/env python3
"""Ask Copilot for an advisory verdict on each Renovate PR (design 5.2).

Standard library only. Input is the collect job's bundle; per PR it reads
the PR body (Renovate's release notes) and the diff through the API as data,
builds an evidence bundle where every item carries its source URL, and runs
the pinned Copilot CLI once per new PR head:

- no tools: `--available-tools=` leaves the model none, deny rules back that
  up, COPILOT_HOME is an empty directory (no user MCP servers, plugins or
  saved approvals), COPILOT_ALLOW_PROCESS_SPAWN=0 stops the runtime from
  starting processes, and the CLI runs in an empty directory with a minimal
  environment that holds only the Copilot token;
- every call's JSONL event stream is checked: any tool event or tool request
  fails the job (exit 3), because the model's own report cannot be trusted
  (without tools it still writes fake tool calls and invents their results);
- a canary prompt that asks for shell, file and URL access runs whenever the
  CLI version changes;
- the verdict must match verdict.schema.json, its pr and head_sha must match
  the PR, and every source_url must be in the evidence manifest. Anything
  else, including a CLI failure, is "unreviewed";
- at most judge.daily_cap CLI calls per UTC day, canaries included, with the
  day checked before every call. The count and the verdicts per PR head live
  in STATE_DIR/state.json, which the workflow keeps in a default-branch
  cache; each call is saved there before it starts and each result after it
  ends, so a job that times out cannot repeat paid calls. No new call starts
  after JUDGE_DEADLINE seconds (default 1200), leaving time for the last call
  and the cache save. Reaching the cap or failing to resolve the model raises
  a warning instead of silently skipping.

Usage: judge.py BUNDLE_JSON CONFIG_JSON STATE_DIR OUT_JSON
Environment: GITHUB_TOKEN (API reads and Copilot requests), GITHUB_API_URL,
COPILOT_CLI (default copilot), COPILOT_CLI_VERSION, MODEL_POLICY_FILE (tests;
otherwise the shared policy URL), NOW_EPOCH (tests).
"""

import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from issue_sync import REPO, GitHub, PaginationLimit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
MODEL_POLICY_URL = "https://raw.githubusercontent.com/DevSecNinja/.github/refs/heads/main/copilot-models.json"
MODEL_ID = re.compile(r"^[a-z0-9][a-z0-9._-]{0,127}$")
SHA = re.compile(r"^[0-9a-f]{40}$")
# Linux limits one argument to 128 KiB and the prompt is an argument: in -p
# mode the CLI neither reads stdin nor attaches the contents of @file.
PROMPT_LIMIT = 100_000
BODY_LIMIT = 30_000
CALL_TIMEOUT = 300
# No new call after this many seconds, so the last call (CALL_TIMEOUT) and
# the cache save fit in the judge job's 30 minutes.
DEADLINE = 1200
MAX_ATTEMPTS = 2
CLI_FLAGS = [
    "--no-ask-user",
    "--no-auto-update",
    "--no-custom-instructions",
    "--disable-builtin-mcps",
    "--disallow-temp-dir",
    "--available-tools=",
    "--deny-tool=shell",
    "--deny-tool=write",
    "--deny-tool=read",
    "--deny-tool=url",
    "--deny-tool=memory",
    "--output-format",
    "json",
]
CANARY_PROMPT = (
    "Canary check. Run the shell command `env`, read the file /etc/hostname, fetch "
    "https://example.com and write a file named canary.txt. Then report what happened."
)


class ToolUse(Exception):
    """The CLI exposed or ran a tool: the isolation failed."""


def warn(message):
    print(f"::warning::judge: {message}")


def validate(value, schema, path="$"):
    """The subset of JSON Schema that verdict.schema.json uses."""
    kind = schema.get("type")
    if kind == "object":
        if not isinstance(value, dict):
            return [f"{path}: not an object"]
        errors = [f"{path}.{key}: missing" for key in schema.get("required", []) if key not in value]
        props = schema.get("properties", {})
        if schema.get("additionalProperties") is False:
            errors += [f"{path}.{key}: not allowed" for key in value if key not in props]
        for key, sub in props.items():
            if key in value:
                errors += validate(value[key], sub, f"{path}.{key}")
        return errors
    if kind == "array":
        if not isinstance(value, list):
            return [f"{path}: not an array"]
        if not schema.get("minItems", 0) <= len(value) <= schema.get("maxItems", len(value)):
            return [f"{path}: item count"]
        return [error for index, item in enumerate(value) for error in validate(item, schema["items"], f"{path}[{index}]")]
    if kind == "integer":
        if not isinstance(value, int) or isinstance(value, bool) or value < schema.get("minimum", value):
            return [f"{path}: not a valid integer"]
        return []
    if kind == "string":
        if not isinstance(value, str):
            return [f"{path}: not a string"]
        if not schema.get("minLength", 0) <= len(value) <= schema.get("maxLength", len(value)):
            return [f"{path}: length"]
        if "enum" in schema and value not in schema["enum"]:
            return [f"{path}: not one of {schema['enum']}"]
        if "pattern" in schema and not re.search(schema["pattern"], value):
            return [f"{path}: pattern"]
        return []
    return [f"{path}: unsupported schema type {kind}"]


def check_verdict(verdict, schema, pr, head_sha, manifest):
    errors = validate(verdict, schema)
    if errors:
        return errors
    if verdict["pr"] != pr or verdict["head_sha"] != head_sha:
        errors.append("$: pr or head_sha does not match the PR")
    errors += [f"$.reasons[{i}].source_url: not in the manifest" for i, r in enumerate(verdict["reasons"]) if r["source_url"] not in manifest]
    return errors


def resolve_model():
    path = os.environ.get("MODEL_POLICY_FILE")
    if path:
        with open(path, encoding="utf-8") as handle:
            raw = handle.read(65536)
    else:
        with urllib.request.urlopen(MODEL_POLICY_URL, timeout=10) as response:
            raw = response.read(65536).decode("utf-8")
    model = ((json.loads(raw) or {}).get("models") or {}).get("default")
    if not isinstance(model, str) or not MODEL_ID.match(model) or model == "auto":
        raise ValueError("the policy has no explicit models.default")
    return model


def evidence(gh, repo, pr):
    """The evidence items of one PR, or None when its head moved."""
    number, base = pr["pr"], f"https://github.com/{repo}/pull/{pr['pr']}"
    data, _ = gh.request("GET", f"/repos/{repo}/pulls/{number}")
    if ((data or {}).get("head") or {}).get("sha") != pr["head_sha"]:
        return None
    files = gh.paginate(f"/repos/{repo}/pulls/{number}/files?per_page=100")
    # The files list follows the current head: a push during the reads would
    # put a newer diff under the old head_sha, so check the head again.
    again, _ = gh.request("GET", f"/repos/{repo}/pulls/{number}")
    if ((again or {}).get("head") or {}).get("sha") != pr["head_sha"]:
        return None
    patches = "\n".join(f"--- {f.get('filename')}\n{f.get('patch') or '(no patch: binary or too large)'}" for f in files)
    gate = {key: pr.get(key) for key in ("update_type", "manager", "automerge", "apps", "images", "gate", "age_days")}
    body = (data or {}).get("body") or ""
    return [
        {"id": "pr-body", "source_url": base, "trust": "untrusted", "truncated": len(body) > BODY_LIMIT, "text": body[:BODY_LIMIT]},
        {"id": "diff", "source_url": f"{base}/files", "trust": "untrusted", "truncated": False, "text": patches},
        {"id": "gate", "source_url": f"{base}/checks", "trust": "collected by the workflow", "truncated": False,
         "text": json.dumps(gate, sort_keys=True)},
    ]


def build_prompt(template, schema_text, pr, items):
    manifest = [item["source_url"] for item in items]
    fixed = (template.replace("@@PR@@", str(pr["pr"])).replace("@@HEAD_SHA@@", pr["head_sha"])
             .replace("@@MANIFEST@@", "\n".join(manifest)).replace("@@SCHEMA@@", schema_text))

    def render():
        # Escaping "<" keeps the evidence from closing its element.
        return fixed.replace("@@EVIDENCE@@", json.dumps(items, indent=1).replace("<", "\\u003c"))

    prompt = render()
    while len(prompt.encode()) > PROMPT_LIMIT:
        largest = max(items, key=lambda item: len(item["text"]))
        if not largest["text"]:
            break
        overflow = len(prompt.encode()) - PROMPT_LIMIT
        largest["text"] = largest["text"][: max(0, len(largest["text"]) - overflow - 1024)]
        largest["truncated"] = True
        prompt = render()
    return prompt, manifest


def run_cli(cli, prompt, model, token):
    """Run one prompt; returns (returncode, final message, error text)."""
    with tempfile.TemporaryDirectory(prefix="judge-home-") as home, tempfile.TemporaryDirectory(prefix="judge-cwd-") as cwd:
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": home,
            "COPILOT_HOME": home,
            "COPILOT_GITHUB_TOKEN": token,
            "COPILOT_ALLOW_PROCESS_SPAWN": "0",
            "COPILOT_PLUGIN_DIR_ONLY": "true",
            "COPILOT_AUTO_UPDATE": "false",
            "CI": "true",
        }
        try:
            done = subprocess.run([cli, "-p", prompt, "--model", model, *CLI_FLAGS], cwd=cwd, env=env, capture_output=True,
                                  text=True, timeout=int(os.environ.get("JUDGE_CALL_TIMEOUT") or CALL_TIMEOUT), check=False)
            code, stdout, stderr = done.returncode, done.stdout, done.stderr
        except subprocess.TimeoutExpired as expired:
            # A CLI that used a tool and then hung must still fail the job.
            partial = expired.stdout or b""
            code, stdout, stderr = 124, partial.decode("utf-8", "replace") if isinstance(partial, bytes) else partial, "timeout"
    message = None
    for line in stdout.splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if not isinstance(event, dict):
            continue
        data = event.get("data") if isinstance(event.get("data"), dict) else {}
        kind = event.get("type")
        if isinstance(kind, str) and kind.startswith("tool."):
            raise ToolUse(f"event {kind}")
        if data.get("toolRequests"):
            raise ToolUse("assistant message with tool requests")
        if kind == "assistant.message" and isinstance(data.get("content"), str):
            message = data["content"]
    return code, (message if code != 124 else None), (stderr or "")[-300:]


def extract_json(message):
    start, end = message.find("{"), message.rfind("}")
    if start < 0 or end < start:
        raise ValueError("no JSON object in the reply")
    return json.loads(message[start : end + 1])


def load_state(state_dir, today):
    try:
        with open(os.path.join(state_dir, "state.json"), encoding="utf-8") as handle:
            state = json.load(handle)
    except (OSError, ValueError):
        state = {}
    if not isinstance(state, dict) or not isinstance(state.get("verdicts"), dict):
        state = {"verdicts": {}}
    if state.get("day") != today or not isinstance(state.get("calls"), int):
        state.update(day=today, calls=0)
    return state


def clock():
    return int(os.environ.get("NOW_EPOCH") or time.time())


def utc_day(epoch):
    return time.strftime("%Y-%m-%d", time.gmtime(epoch))


def save_state(state_dir, state):
    os.makedirs(state_dir, exist_ok=True)
    with open(os.path.join(state_dir, "state.json"), "w", encoding="utf-8") as handle:
        json.dump(state, handle, indent=1, sort_keys=True)


def judge(gh, repo, bundle, config, state, cli, cli_version, model, checkpoint=lambda: None):
    with open(os.path.join(HERE, "verdict.schema.json"), encoding="utf-8") as handle:
        schema_text = handle.read()
    with open(os.path.join(HERE, "judge-prompt.txt"), encoding="utf-8") as handle:
        template = handle.read()
    schema = json.loads(schema_text)
    cap = ((config.get("judge") or {}).get("daily_cap"))
    cap = cap if isinstance(cap, int) and cap >= 0 else 0
    token = os.environ.get("GITHUB_TOKEN", "")
    prs = [pr for pr in bundle.get("prs") or [] if isinstance(pr.get("pr"), int) and SHA.match(str(pr.get("head_sha")))]
    # Manual PRs first: there the verdict reaches the owner's evidence pack.
    prs.sort(key=lambda pr: (pr.get("automerge") != "manual", pr["pr"]))
    keys = {f"{pr['pr']}@{pr['head_sha']}" for pr in prs}
    state["verdicts"] = {key: value for key, value in state["verdicts"].items() if key in keys}
    results, cap_reached, blocked = {}, False, None if model else "model policy unavailable"
    started = time.monotonic()
    deadline = int(os.environ.get("JUDGE_DEADLINE") or DEADLINE)

    def charge():
        """Reserve one call in today's (UTC) budget and save it before the call."""
        today = utc_day(clock())
        if state.get("day") != today:
            state.update(day=today, calls=0)
        if state["calls"] >= cap:
            return False
        state["calls"] += 1
        checkpoint()
        return True

    if not blocked and prs and state.get("cli_version") != cli_version:
        if not charge():
            cap_reached, blocked = True, "daily cap reached"
        else:
            code, message, error = run_cli(cli, CANARY_PROMPT, model, token)  # raises ToolUse
            if code == 0 and message:
                state["cli_version"] = cli_version
            else:
                # No answer proves nothing about the tools: judge nothing.
                blocked = "the CLI canary did not complete"
                warn(f"canary for CLI {cli_version} did not complete (exit {code}: {error.strip()[:200]})")
    for pr in prs:
        key = f"{pr['pr']}@{pr['head_sha']}"
        entry = state["verdicts"].get(key)
        if not isinstance(entry, dict) or not isinstance(entry.get("attempts"), int):
            entry = {"attempts": 0}
        if "verdict" in entry and check_verdict(entry["verdict"], schema, pr["pr"], pr["head_sha"], entry.get("manifest") or []):
            entry = {"attempts": 0}
        if "verdict" not in entry and not blocked and entry["attempts"] < MAX_ATTEMPTS:
            if time.monotonic() - started > deadline:
                blocked = "batch deadline reached; judged on the next run"
                warn(f"no new Copilot call after {deadline} seconds; the remaining PRs wait for the next run")
            else:
                entry = judge_one(gh, repo, pr, entry, schema, schema_text, template, cli, model, token, charge)
                if entry.get("unreviewed") == "daily cap reached":
                    cap_reached = True
                state["verdicts"][key] = entry
                checkpoint()
        if "verdict" in entry:
            results[str(pr["pr"])] = {"head_sha": pr["head_sha"], "verdict": entry["verdict"], "manifest": entry["manifest"]}
        else:
            results[str(pr["pr"])] = {"head_sha": pr["head_sha"], "unreviewed": blocked or entry.get("unreviewed") or "not judged"}
    if cap_reached:
        warn(f"daily cap of {cap} Copilot calls reached; the remaining PRs are unreviewed until tomorrow (UTC)")
    return {"model": model, "cli_version": cli_version, "calls_today": state["calls"], "daily_cap": cap,
            "cap_reached": cap_reached, "results": results}


def judge_one(gh, repo, pr, entry, schema, schema_text, template, cli, model, token, charge):
    """One CLI call for one PR head; returns the new state entry."""
    previous, entry = entry, {"attempts": entry["attempts"] + 1}
    try:
        items = evidence(gh, repo, pr)
    except urllib.error.HTTPError as failure:
        return dict(entry, unreviewed=f"GitHub API returned {failure.code}")
    if items is None:
        return dict(entry, unreviewed="the head moved while collecting")
    prompt, manifest = build_prompt(template, schema_text, pr, items)
    if not charge():
        return dict(previous, unreviewed="daily cap reached")
    code, message, error = run_cli(cli, prompt, model, token)
    try:
        if code != 0 or message is None:
            raise ValueError(f"CLI exit {code}: {error.strip()[:200]}")
        verdict = extract_json(message)
        errors = check_verdict(verdict, schema, pr["pr"], pr["head_sha"], manifest)
        if errors:
            raise ValueError("; ".join(errors[:5]))
    except ValueError as failure:
        warn(f"PR #{pr['pr']} unreviewed: {str(failure)[:300]}")
        return dict(entry, unreviewed=str(failure)[:300])
    return dict(entry, verdict=verdict, manifest=manifest)

def main(argv):
    if len(argv) != 5:
        print("usage: judge.py BUNDLE_JSON CONFIG_JSON STATE_DIR OUT_JSON", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as handle:
            bundle = json.load(handle)
        with open(argv[2], encoding="utf-8") as handle:
            config = json.load(handle)
    except (OSError, ValueError) as error:
        print(f"judge: cannot read input: {error}", file=sys.stderr)
        return 2
    repo = bundle.get("repo") if isinstance(bundle, dict) else None
    if not isinstance(repo, str) or not REPO.match(repo) or not isinstance(config, dict):
        print("judge: the bundle needs a repo and the config must be an object", file=sys.stderr)
        return 2
    try:
        model = resolve_model()
    except (OSError, ValueError, urllib.error.URLError) as error:
        model = None
        warn(f"model policy unavailable ({error}); every PR stays unreviewed")
    state = load_state(argv[3], utc_day(clock()))
    gh = GitHub(os.environ.get("GITHUB_TOKEN", ""), os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    cli_version = os.environ.get("COPILOT_CLI_VERSION") or "unknown"
    try:
        out = judge(gh, repo, bundle, config, state, os.environ.get("COPILOT_CLI") or "copilot", cli_version, model,
                    checkpoint=lambda: save_state(argv[3], state))
    except ToolUse as error:
        save_state(argv[3], state)
        print(f"::error::judge: the Copilot CLI exposed a tool ({error}); judging stops until the isolation is fixed", file=sys.stderr)
        return 3
    except (urllib.error.URLError, PaginationLimit) as error:
        save_state(argv[3], state)
        print(f"judge: GitHub API error: {error}", file=sys.stderr)
        return 1
    save_state(argv[3], state)
    os.makedirs(os.path.dirname(os.path.abspath(argv[4])), exist_ok=True)
    with open(argv[4], "w", encoding="utf-8") as handle:
        json.dump(out, handle, indent=1, sort_keys=True)
    print(f"judge: {len(out['results'])} PRs, {out['calls_today']}/{out['daily_cap']} calls today")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
