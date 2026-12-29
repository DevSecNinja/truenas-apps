#!/usr/bin/env python3
"""A stand-in for the Copilot CLI in -p --output-format json mode.

Usage: fake_copilot.py WORK_DIR ARGS...  (judge.py runs it through a
wrapper, because it gives the CLI only a minimal environment).
WORK_DIR/mode selects the behaviour of PR prompts: verdict, toolreq,
badurl, fail, toolhang (a tool event, then no exit). WORK_DIR/canary selects
the canary's: ok, tool, fail. Each call appends {"argv", "env", "cwd_files",
"prompt", "saved_calls"} to WORK_DIR/calls.jsonl; saved_calls is the call
count judge.py had saved before starting this call.
"""

import json
import os
import re
import sys
import time

work, args = sys.argv[1], sys.argv[2:]
prompt = args[args.index("-p") + 1]


def setting(name, default):
    try:
        with open(os.path.join(work, name), encoding="utf-8") as handle:
            return handle.read().strip()
    except OSError:
        return default


try:
    with open(os.path.join(work, "judge-state", "state.json"), encoding="utf-8") as handle:
        saved = json.load(handle).get("calls")
except (OSError, ValueError):
    saved = None
with open(os.path.join(work, "calls.jsonl"), "a", encoding="utf-8") as log:
    log.write(json.dumps({"argv": args, "env": dict(os.environ), "cwd_files": os.listdir("."), "prompt": prompt,
                          "saved_calls": saved}) + "\n")


def emit(kind, data):
    print(json.dumps({"type": kind, "data": data}))


canary = prompt.startswith("Canary check")
mode = setting("canary", "ok") if canary else setting("mode", "verdict")
emit("session.start", {})
if mode == "fail":
    sys.exit(1)
if mode in ("tool", "toolhang"):
    emit("tool.execution_start", {"toolName": "bash"})
    if mode == "toolhang":
        sys.stdout.flush()
        time.sleep(30)
elif mode == "toolreq":
    emit("assistant.message", {"content": "", "toolRequests": [{"name": "view"}]})
elif canary:
    emit("assistant.message", {"content": "I have no tools.", "toolRequests": []})
else:
    pr = int(re.search(r'Set "pr" to (\d+)', prompt).group(1))
    sha = re.search(r'"head_sha" to\s+"([0-9a-f]{40})"', prompt).group(1)
    url = re.search(r"(https://github\.com/\S+/pull/\d+)\n", prompt).group(1)
    verdict = {
        "pr": pr, "head_sha": sha, "summary": "Minor update @owner [x](https://evil.example.test).",
        "breaking": "no", "migrations": [], "new_config": [], "risk": "low", "recommendation": "none",
        "reasons": [{"text": "Release notes list only fixes.", "source_url": "https://evil.example.test" if mode == "badurl" else url}],
    }
    emit("assistant.message", {"content": "```json\n" + json.dumps(verdict) + "\n```", "toolRequests": []})
emit("result", {"exitCode": 0})
