#!/usr/bin/env python3
"""Deploy verifier reader: check what DCCD last deployed.

Standard library only. Reads DCCD's deploy-state.json, compares it with the
previous snapshot, counts error lines in VictoriaLogs and reads Gatus
endpoint statuses through Traefik's internal-api entrypoint. It writes a
report of enums, reason codes, counts and image references only: no log
text, container IDs, hostnames or addresses (security review RAS-06).

Outcomes per app, and overall as the worst of them:
- pass: every check passed;
- fail: a host-local check failed (deploy failed, no containers, unhealthy,
  restart count rose). Only these may ever justify an automatic revert;
- soft-fail: host-local checks passed, but an internet-influenceable signal
  (error count, Gatus) failed;
- inconclusive: a signal was unavailable;
- noop: DCCD ran but deployed nothing (heartbeat).
"""

import json
import math
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone

SCHEMA = 1
APP_NAME = re.compile(r"^[a-z0-9][a-z0-9_-]{0,62}$")
IMAGE_REF = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/:@+-]{0,254}$")
SHA = re.compile(r"^[0-9a-f]{40}$")

HARD = ("deploy-failed", "missing", "unhealthy", "restarts-rising")
SOFT = ("errors-5x", "gatus-red")
INCONCLUSIVE = ("logs-unreachable", "gatus-unreachable", "health-starting")
RANK = {"noop": 0, "pass": 1, "inconclusive": 2, "soft-fail": 3, "fail": 4}

# Docker health and status values that count as healthy. One-shot containers
# (init, db-backup) exit by design; DCCD's `up --wait` already failed the
# deploy if one of them exited non-zero.
RUNNING_OK = {"healthy", "none"}
DONE_STATES = {"exited", "created"}
BAD_STATES = {"restarting", "dead", "removing", "paused"}


def env(name, default):
    return os.environ.get(name, default)


def env_int(name, default):
    try:
        return int(os.environ.get(name, default))
    except ValueError:
        return int(default)


def iso(epoch):
    return datetime.fromtimestamp(epoch, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_created(value):
    """Docker's RFC 3339 timestamp with nanoseconds, as epoch seconds."""
    if not isinstance(value, str):
        return None
    match = re.match(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})$", value)
    if not match:
        return None
    fraction = (match.group(2) or "0")[:6].ljust(6, "0")
    zone = "+00:00" if match.group(3) == "Z" else match.group(3)
    try:
        return datetime.fromisoformat(f"{match.group(1)}.{fraction}{zone}").timestamp()
    except ValueError:
        return None


def load_json(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return None


# No proxies: the reader reaches only Traefik on its internal network.
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def http_json(url, timeout):
    request = urllib.request.Request(url, headers={"Accept": "application/json"})
    with OPENER.open(request, timeout=timeout) as response:
        return json.loads(response.read(8 * 1024 * 1024).decode("utf-8"))


class Logs:
    """Error-line counts per Compose project from VictoriaLogs stats_query."""

    # Case-insensitive word filters; LogsQL words match whole words only.
    ERROR_FILTER = "(i(error) OR i(fatal) OR i(panic))"

    def __init__(self, base_url, timeout):
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout

    def count(self, app, start, end):
        projects = f'"{app}","ix-{app}"'
        query = (
            f"_time:[{iso(start)}, {iso(end)}) compose_project:in({projects}) "
            f"{self.ERROR_FILTER} | stats count() errors"
        )
        url = self.base_url + "/select/logsql/stats_query?" + urllib.parse.urlencode({"query": query, "time": iso(end)})
        data = http_json(url, self.timeout)
        results = (data.get("data") or {}).get("result") or []
        total = 0
        for item in results:
            value = (item.get("value") or [None, "0"])[1]
            total += int(float(value))
        return total


def gatus_states(base_url, timeout):
    """Map Gatus endpoint name to the success flags of its last results."""
    url = base_url.rstrip("/") + "/api/v1/endpoints/statuses?" + urllib.parse.urlencode({"pageSize": 3})
    states = {}
    for endpoint in http_json(url, timeout) or []:
        name = endpoint.get("name")
        if not isinstance(name, str):
            continue
        results = [r.get("success") is True for r in (endpoint.get("results") or [])][-3:]
        states.setdefault(name, []).extend(results)
    return states


def app_containers(state, app):
    projects = {app, f"ix-{app}"}
    return [c for c in state.get("containers") or [] if isinstance(c, dict) and c.get("project") in projects]


def check_app(app, value, state, previous, logs, gatus, now, cfg):
    reasons = []
    containers = app_containers(state, app)
    started = state.get("started_at") or now
    prev_by_name = {c.get("name"): c for c in (previous or {}).get("containers") or [] if isinstance(c, dict)}

    if value != "deployed":
        reasons.append("deploy-failed")
    if not containers:
        reasons.append("missing")

    recreated = unhealthy = starting = rose = 0
    images = set()
    for container in containers:
        created = parse_created(container.get("created"))
        if created is not None and created >= started:
            recreated += 1
        status, health = container.get("status"), container.get("health")
        if status in BAD_STATES or health == "unhealthy":
            unhealthy += 1
        elif status == "running" and health == "starting":
            starting += 1
        elif status == "running" and health not in RUNNING_OK:
            unhealthy += 1
        elif status not in DONE_STATES and status != "running":
            unhealthy += 1
        before = prev_by_name.get(container.get("name"))
        restarts = container.get("restarts") if isinstance(container.get("restarts"), int) else 0
        if before and before.get("created") == container.get("created"):
            delta = restarts - (before.get("restarts") if isinstance(before.get("restarts"), int) else 0)
        else:
            delta = restarts
        if delta > 0:
            rose += 1
        image = container.get("image")
        if isinstance(image, str) and IMAGE_REF.match(image):
            images.add(image)
    if unhealthy:
        reasons.append("unhealthy")
    if starting:
        reasons.append("health-starting")
    if rose:
        reasons.append("restarts-rising")

    errors = threshold = None
    try:
        errors = logs.count(app, started, now)
        baseline = logs.count(app, started - 86400, started)
        expected = baseline / 24 * max(1 / 60, (now - started) / 3600)
        threshold = max(cfg["error_floor"], math.ceil(cfg["error_factor"] * expected))
        if errors > threshold:
            reasons.append("errors-5x")
    except Exception:  # noqa: BLE001 - any transport or format error is inconclusive
        errors = threshold = None
        reasons.append("logs-unreachable")

    endpoints = red = 0
    if gatus is None:
        reasons.append("gatus-unreachable")
    else:
        for container in containers:
            results = gatus.get(container.get("name"))
            if results:
                endpoints += 1
                if not all(results[-3:]):
                    red += 1
        if red:
            reasons.append("gatus-red")

    return {
        "outcome": outcome_of(reasons),
        "reasons": reasons,
        "containers": len(containers),
        "recreated": recreated,
        "unhealthy": unhealthy,
        "restarts_rose": rose,
        "errors": errors,
        "error_threshold": threshold,
        "gatus_endpoints": endpoints,
        "gatus_red": red,
        "images": sorted(images),
    }


def outcome_of(reasons):
    if any(r in HARD for r in reasons):
        return "fail"
    if any(r in SOFT for r in reasons):
        return "soft-fail"
    if any(r in INCONCLUSIVE for r in reasons):
        return "inconclusive"
    return "pass"


def verify(state, previous, logs, gatus_url, now, cfg):
    """Build the report for one deploy-state snapshot."""
    report = {
        "schema": SCHEMA,
        "generated_at": int(now),
        "commit": None,
        "previous_commit": None,
        "deploy_result": None,
        "outcome": "inconclusive",
        "reasons": [],
        "apps": {},
    }
    if not isinstance(state, dict):
        report["reasons"] = ["state-missing"]
        return report
    if state.get("schema") != 1 or not isinstance(state.get("finished_at"), int):
        report["reasons"] = ["state-invalid"]
        return report
    for key in ("commit", "previous_commit"):
        value = state.get(key)
        report[key] = value if isinstance(value, str) and SHA.match(value) else None
    result = state.get("result")
    report["deploy_result"] = result if result in ("success", "failure", "noop") else None
    if now - state["finished_at"] > cfg["max_state_age"]:
        report["reasons"] = ["state-stale"]
        return report

    apps = state.get("apps") if isinstance(state.get("apps"), dict) else {}
    invalid = [name for name in apps if not isinstance(name, str) or not APP_NAME.match(name)]
    if invalid:
        report["reasons"] = ["state-invalid"]
        return report

    gatus = None
    if apps:
        try:
            gatus = gatus_states(gatus_url, cfg["timeout"])
        except Exception:  # noqa: BLE001 - any transport or format error is inconclusive
            gatus = None
    for name in sorted(apps):
        report["apps"][name] = check_app(name, apps[name], state, previous, logs, gatus, now, cfg)

    reasons = []
    if result == "failure":
        reasons.append("deploy-run-failed")
    outcomes = [entry["outcome"] for entry in report["apps"].values()]
    if outcomes:
        overall = max(outcomes, key=RANK.get)
    else:
        overall = "noop"
    if "deploy-run-failed" in reasons:
        overall = "fail"
    report["outcome"] = overall
    report["reasons"] = reasons
    return report


def write_atomic(path, data):
    tmp = f"{path}.tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2, sort_keys=True)
        handle.write("\n")
    os.replace(tmp, path)


def main():
    started = time.monotonic()
    cfg = {
        "timeout": env_int("HTTP_TIMEOUT_SECONDS", "10"),
        "max_state_age": env_int("MAX_STATE_AGE_SECONDS", "7200"),
        "error_floor": env_int("ERROR_FLOOR", "20"),
        "error_factor": env_int("ERROR_FACTOR", "5"),
    }
    state_file = env("STATE_FILE", "/dccd/deploy-state.json")
    previous_file = env("PREVIOUS_FILE", "/state/previous.json")
    report_file = env("REPORT_FILE", "/report/result.json")
    now = env_int("NOW_EPOCH", str(int(time.time())))

    state = load_json(state_file)
    previous = load_json(previous_file)
    logs = Logs(env("LOGS_URL", "http://victoria-logs.internal-api:8446"), cfg["timeout"])
    report = verify(state, previous, logs, env("GATUS_URL", "http://gatus.internal-api:8446"), now, cfg)

    try:
        write_atomic(report_file, report)
        # Keep the snapshot for the next run's restart comparison, but never
        # replace a newer one with an older or invalid state.
        if isinstance(state, dict) and isinstance(state.get("finished_at"), int):
            prev_finished = (previous or {}).get("finished_at") if isinstance(previous, dict) else None
            if not isinstance(prev_finished, int) or state["finished_at"] > prev_finished:
                write_atomic(previous_file, state)
    except OSError as error:
        print(f"deploy-verifier: cannot write the report: {error.strerror}", file=sys.stderr)
        return 1

    summary = ", ".join(f"{name}={entry['outcome']}" for name, entry in report["apps"].items()) or "no apps"
    print(f"deploy-verifier: {report['outcome']} ({summary}); reasons: {', '.join(report['reasons']) or 'none'}")
    remaining = env_int("MIN_RUNTIME_SECONDS", "0") - (time.monotonic() - started)
    if remaining > 0:
        time.sleep(remaining)
    return 0


if __name__ == "__main__":
    sys.exit(main())
