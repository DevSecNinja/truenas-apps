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
# The app keys DCCD writes (scripts/dccd.sh, json_name_array), lower case.
APP_NAME = re.compile(r"^[a-z0-9_][a-z0-9._-]{0,62}$")
IMAGE_REF = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/:@+-]{0,254}$")
SHA = re.compile(r"^[0-9a-f]{40}$")

HARD = ("deploy-failed", "missing", "unhealthy", "restarts-rising")
SOFT = ("errors-5x", "gatus-red")
INCONCLUSIVE = ("logs-unreachable", "gatus-unreachable", "health-starting")
RANK = {"noop": 0, "pass": 1, "inconclusive": 2, "soft-fail": 3, "fail": 4}

# Docker health values that count as healthy for a running container. Only a
# completed one-shot (restart policy "no", exit code 0) may be stopped; any
# other stopped container is unhealthy, including a service that passed
# `up --wait` and then exited.
RUNNING_OK = {"healthy", "none"}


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
        projects = ",".join(f'"{p}"' for p in projects_of(app))
        query = (
            f"_time:[{iso(start)}, {iso(end)}) compose_project:in({projects}) "
            f"{self.ERROR_FILTER} | stats count() errors"
        )
        url = self.base_url + "/select/logsql/stats_query?" + urllib.parse.urlencode({"query": query, "time": iso(end)})
        data = http_json(url, self.timeout)
        # Anything but a successful vector is unusable, never zero errors.
        body = data.get("data") if isinstance(data, dict) and data.get("status") == "success" else None
        if not isinstance(body, dict) or body.get("resultType") != "vector" or not isinstance(body.get("result"), list):
            raise ValueError("unexpected stats_query response")
        total = 0
        for item in body["result"]:
            value = item.get("value") if isinstance(item, dict) else None
            if not isinstance(value, list) or len(value) != 2:
                raise ValueError("unexpected stats_query sample")
            total += int(float(value[1]))
        return total


def gatus_states(base_url, timeout):
    """Map Gatus endpoint name to the success flags of its last results."""
    url = base_url.rstrip("/") + "/api/v1/endpoints/statuses?" + urllib.parse.urlencode({"pageSize": 3})
    data = http_json(url, timeout)
    if not isinstance(data, list):
        raise ValueError("unexpected Gatus statuses response")
    states = {}
    for endpoint in data:
        if not isinstance(endpoint, dict) or not isinstance(endpoint.get("name"), str):
            raise ValueError("unexpected Gatus endpoint")
        results = endpoint.get("results")
        if not isinstance(results, list) or not all(
            isinstance(r, dict) and isinstance(r.get("success"), bool) for r in results
        ):
            raise ValueError("unexpected Gatus results")
        states.setdefault(endpoint["name"], []).extend(r["success"] for r in results[-3:])
    return states


def projects_of(app):
    """Compose project names for an app; mirrors deploy_truenas_app in dccd.sh."""
    return [app, f"ix-{app.lstrip('_')}"]


def container_name(container):
    """Docker's .Name has a leading slash; Gatus endpoints use the bare name."""
    name = container.get("name")
    return name.lstrip("/") if isinstance(name, str) else None


def app_containers(state, app):
    projects = set(projects_of(app))
    return [c for c in state.get("containers") or [] if isinstance(c, dict) and c.get("project") in projects]


def completed_one_shot(container):
    return (
        container.get("status") == "exited"
        and container.get("exit_code") == 0
        and container.get("restart_policy") in ("no", "")
    )


def check_app(app, value, state, previous, logs, gatus, now, cfg):
    reasons = []
    containers = app_containers(state, app)
    started = state.get("started_at") or now
    prev_by_name = {container_name(c): c for c in (previous or {}).get("containers") or [] if isinstance(c, dict)}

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
        if status == "running" and health in RUNNING_OK:
            pass
        elif status == "running" and health == "starting":
            starting += 1
        elif not completed_one_shot(container):
            unhealthy += 1
        before = prev_by_name.get(container_name(container))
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
            results = gatus.get(container_name(container))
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
    apps, result = state.get("apps"), state.get("result")
    if (
        state.get("schema") != 1
        or not isinstance(state.get("finished_at"), int)
        or not isinstance(state.get("started_at"), int)
        or state["finished_at"] > now + 300
        or not isinstance(apps, dict)
        or any(value not in ("deployed", "failed") for value in apps.values())
        or result not in ("success", "failure", "noop")
        or not isinstance(state.get("containers"), list)
    ):
        report["reasons"] = ["state-invalid"]
        return report
    for key in ("commit", "previous_commit"):
        value = state.get(key)
        report[key] = value if isinstance(value, str) and SHA.match(value) else None
    report["deploy_result"] = result
    if now - state["finished_at"] > cfg["max_state_age"]:
        report["reasons"] = ["state-stale"]
        return report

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


def usable_snapshot(value):
    """A cached snapshot is usable only with an integer finish time and a container list."""
    return (
        isinstance(value, dict)
        and isinstance(value.get("finished_at"), int)
        and isinstance(value.get("containers"), list)
    )


def restart_baseline(store, state):
    """The snapshot to compare restart counts with, and the store to keep.

    The store holds the newest verified snapshot ("current") and the one it
    was compared with ("baseline"). Re-running the reader on the same
    deploy state reuses that baseline, so a retry cannot turn a rising
    restart count into a pass. An unusable store counts as absent.
    """
    store = store if isinstance(store, dict) else {}
    current = store.get("current") if usable_snapshot(store.get("current")) else None
    baseline = store.get("baseline") if usable_snapshot(store.get("baseline")) else None
    if not usable_snapshot(state):
        return None, None
    if current is None:
        return None, {"current": state, "baseline": None}
    if state["finished_at"] == current["finished_at"]:
        return baseline, None
    if state["finished_at"] > current["finished_at"]:
        return current, {"current": state, "baseline": current}
    return None, None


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
    baseline, new_store = restart_baseline(load_json(previous_file), state)
    logs = Logs(env("LOGS_URL", "http://victoria-logs.internal-api:8446"), cfg["timeout"])
    report = verify(state, baseline, logs, env("GATUS_URL", "http://gatus.internal-api:8446"), now, cfg)

    try:
        write_atomic(report_file, report)
        # Never promote a snapshot that failed validation.
        promotable = not any(r in ("state-missing", "state-invalid") for r in report["reasons"])
        if promotable and new_store is not None:
            write_atomic(previous_file, new_store)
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
