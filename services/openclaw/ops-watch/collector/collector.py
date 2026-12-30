#!/usr/bin/env python3
"""ops-watch collector (design: issue #1856).

Runs fixed, read-only queries against VictoriaLogs and VictoriaMetrics once a
day, compares the last 24 hours with a 7-day baseline, redacts, and writes a
small report.json for the OpenClaw ops-watch agent. No model ever sees raw
logs: only counts and a few redacted, normalised patterns leave this process.

`collector.py` runs the scheduler loop; it starts `collector.py --once` as a
subprocess for every run, so a code change applies on the next run without
recreating the container (and without touching the OpenClaw gateway).
Standard library only.
"""

import datetime as dt
import hashlib
import json
import os
import re
import statistics
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

SCHEMA_VERSION = 1


def env_int(name, default):
    try:
        return int(os.environ.get(name, default))
    except ValueError:
        return default


TOKEN = os.environ.get("OPS_WATCH_VICTORIA_TOKEN", "")
LOGS_URL = os.environ.get("VICTORIA_LOGS_URL", "http://victoria-logs.internal-api:8446")
METRICS_URL = os.environ.get("VICTORIA_METRICS_URL", "http://victoria-metrics.internal-api:8446")
REPORT_DIR = os.environ.get("REPORT_DIR", "/report")
STATE_DIR = os.environ.get("STATE_DIR", "/state")
RUN_AT = os.environ.get("RUN_AT", "07:00")
HISTORY_DAYS = env_int("HISTORY_DAYS", 8)
ERROR_MIN = env_int("ERROR_MIN", 20)
ERROR_FACTOR = env_int("ERROR_FACTOR", 3)
FIVEXX_MIN = env_int("FIVEXX_MIN", 10)
SILENCE_HOURS = env_int("SILENCE_HOURS", 6)
SILENCE_MIN_EXPECTED = env_int("SILENCE_MIN_EXPECTED", 20)
INGEST_DROP_PERCENT = env_int("INGEST_DROP_PERCENT", 10)
MAX_PATTERNS = env_int("MAX_PATTERNS", 3)
PATTERN_CHARS = env_int("PATTERN_CHARS", 160)
REPORT_MAX_BYTES = env_int("REPORT_MAX_BYTES", 65536)
REQUEST_INTERVAL = float(os.environ.get("REQUEST_INTERVAL_SECONDS", "0.5"))
# Projects whose logs can carry secrets or personal data: counts only, never
# sample lines. Matched with and without TrueNAS's "ix-" project prefix.
COUNTS_ONLY = {p for p in os.environ.get("COUNTS_ONLY_PROJECTS", "trek,pocket-id,traefik").split(",") if p}

TOKEN_RE = re.compile(r"^[0-9a-f]{64}$")
TOKEN_HEADER = "X-Ops-Watch-Token"

# VictoriaLogs word filters are case-sensitive, so the usual spellings are
# listed instead of a slow case-insensitive regex over every line.
ERROR_WORDS = ("error", "ERROR", "Error", "ERR", "fatal", "FATAL", "Fatal", "FTL", "panic",
               "PANIC", "critical", "CRITICAL", "CRIT", "exception", "Exception", "Traceback")
WARN_WORDS = ("warn", "WARN", "Warn", "warning", "WARNING", "Warning", "WRN")
ERROR_FILTER = "(" + " OR ".join(ERROR_WORDS) + ")"
WARN_FILTER = "(" + " OR ".join(WARN_WORDS) + ")"
STREAM = '{job="docker"}'

# Applied in order to every sample pattern before it is written.
_CONTROL = re.compile("[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]")
_REDACTIONS = (
    (re.compile(r"eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]*"), "<jwt>"),
    (re.compile(r"(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]{6,}"), r"\1 <secret>"),
    (re.compile(r"(?i)([\w.-]*(?:token|secret|passw(?:or)?d|pwd|api[_-]?key|apikey|auth\w*|session\w*|"
                r"cookie|code|sig(?:nature)?|credential\w*|private[_-]?key)[\w.-]*"
                r"[\"']?\s*[=:]\s*[\"']?)[^\s\"'&,;}]+"), r"\1<redacted>"),
    (re.compile(r"(?i)\bMozilla/\d[^\"]*"), "<user-agent>"),
    (re.compile(r"\?[^\s\"']*"), "?<query>"),
    (re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+"), "<email>"),
    (re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b"), "<ip>"),
    (re.compile(r"(?i)(?<![\w:])(?=[0-9a-f:]*[0-9a-f])[0-9a-f]{0,4}(?::[0-9a-f]{0,4}){2,7}(?![\w:])"), "<ip>"),
    (re.compile(r"(?i)\b[0-9a-f]{24,}\b"), "<hex>"),
    (re.compile(r"[A-Za-z0-9+/_-]{32,}={0,2}"), "<b64>"),
)


def redact(text):
    """Returns a single-line, redacted and truncated copy of a log pattern."""
    text = _CONTROL.sub(" ", str(text))
    for pattern, replacement in _REDACTIONS:
        text = pattern.sub(replacement, text)
    text = " ".join(text.split())
    if len(text) > PATTERN_CHARS:
        text = text[: PATTERN_CHARS - 1] + "\u2026"
    return text


def project_name(project):
    project = project or "unknown"
    return project[3:] if project.startswith("ix-") else project


def counts_only(project):
    return project_name(project) in COUNTS_ONLY


def log(event, **fields):
    print(json.dumps({"event": event, **fields}, sort_keys=True), flush=True)


def get_json(base, path, params, lines=False):
    url = base + path + "?" + urllib.parse.urlencode(params)
    request = urllib.request.Request(url, headers={TOKEN_HEADER: TOKEN, "User-Agent": "ops-watch"})
    time.sleep(REQUEST_INTERVAL)
    with urllib.request.urlopen(request, timeout=60) as response:
        body = response.read().decode("utf-8", "replace")
    if lines:
        return [json.loads(line) for line in body.splitlines() if line.strip()]
    return json.loads(body)


def vector_rows(payload):
    if payload.get("status") != "success":
        raise ValueError("query status " + str(payload.get("status")))
    return payload["data"]["result"]


def logs_stats(query, at):
    return vector_rows(get_json(LOGS_URL, "/select/logsql/stats_query", {"query": query, "time": at}))


def logs_query(query, limit):
    return get_json(LOGS_URL, "/select/logsql/query", {"query": query, "limit": limit}, lines=True)


def metrics_query(query, at):
    return vector_rows(get_json(METRICS_URL, "/api/v1/query", {"query": query, "time": at}))


def iso(moment):
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def stream_key(fields):
    return (fields.get("compose_project", ""), fields.get("container", ""))


def collect_log_counts(end):
    """{(project, container): [{lines, errors, warns} per 24 h window, newest first]}"""
    counts = {}
    for day in range(HISTORY_DAYS):
        start, stop = end - dt.timedelta(days=day + 1), end - dt.timedelta(days=day)
        query = (f"{STREAM} _time:[{iso(start)}, {iso(stop)}) | stats by (compose_project, container) "
                 f"count() lines, count() if ({ERROR_FILTER}) errors, count() if ({WARN_FILTER}) warns")
        for row in logs_stats(query, iso(stop)):
            series = counts.setdefault(stream_key(row["metric"]),
                                       [{"lines": 0, "errors": 0, "warns": 0} for _ in range(HISTORY_DAYS)])
            series[day][row["metric"]["__name__"]] = int(float(row["value"][1]))
    return counts


def collect_recent_lines(end):
    query = f"{STREAM} _time:{SILENCE_HOURS}h | stats by (compose_project, container) count() lines"
    return {stream_key(row["metric"]): int(float(row["value"][1])) for row in logs_stats(query, iso(end))}


def collect_patterns(end):
    """Error patterns of the last 24 h with hits, and the set seen in the baseline days."""
    def query(start, stop, tail):
        return (f"{STREAM} _time:[{iso(start)}, {iso(stop)}) {ERROR_FILTER} | collapse_nums prettify "
                f"| stats by (compose_project, container, _msg) count() hits {tail}")

    day = end - dt.timedelta(days=1)
    recent, baseline = {}, {}
    for row in logs_query(query(day, end, "| sort by (hits desc) | limit 300"), 300):
        if not counts_only(row.get("compose_project", "")):
            recent.setdefault(stream_key(row), {})[row.get("_msg", "")] = int(row.get("hits", 0))
    for row in logs_query(query(end - dt.timedelta(days=HISTORY_DAYS), day, "| limit 20000"), 20000):
        baseline.setdefault(stream_key(row), set()).add(row.get("_msg", ""))
    return recent, baseline


def daily_increase(template, end):
    """{labels: [increase per 24 h window, newest first]} for a PromQL template with {offset}."""
    result = {}
    for day in range(HISTORY_DAYS):
        offset = f" offset {day}d" if day else ""
        for row in metrics_query(template.format(offset=offset), iso(end)):
            labels = tuple(sorted((k, v) for k, v in row["metric"].items() if k != "__name__"))
            result.setdefault(labels, [0.0] * HISTORY_DAYS)[day] = float(row["value"][1])
    return result


def median(values):
    return statistics.median(values) if values else 0


def find_log_findings(counts, recent_lines, recent_patterns, baseline_patterns):
    findings = []
    total_today = sum(series[0]["lines"] for series in counts.values())
    total_baseline = median([sum(series[d]["lines"] for series in counts.values())
                             for d in range(1, HISTORY_DAYS)])
    for key, series in sorted(counts.items()):
        subject = {"project": project_name(key[0]), "container": key[1]}
        errors = series[0]["errors"]
        baseline_errors = [series[d]["errors"] for d in range(1, HISTORY_DAYS)]
        typical = median(baseline_errors)
        if errors >= max(ERROR_MIN, ERROR_FACTOR * typical) and errors > typical:
            findings.append({"kind": "errors_spike", **subject, "value": errors, "baseline_median": typical})
        elif errors and not any(baseline_errors):
            findings.append({"kind": "errors_after_quiet_week", **subject, "value": errors})

        expected = median([series[d]["lines"] for d in range(1, HISTORY_DAYS)]) * SILENCE_HOURS / 24
        if expected >= SILENCE_MIN_EXPECTED and recent_lines.get(key, 0) == 0:
            findings.append({"kind": "log_silence", **subject, "hours": SILENCE_HOURS,
                             "expected_lines": round(expected)})

        new = {}
        for pattern, hits in recent_patterns.get(key, {}).items():
            if pattern not in baseline_patterns.get(key, set()):
                # Redaction can merge patterns that differ only in a secret.
                redacted = redact(pattern)
                new[redacted] = new.get(redacted, 0) + hits
        if new:
            top = sorted(new.items(), key=lambda item: (-item[1], item[0]))[:MAX_PATTERNS]
            findings.append({"kind": "new_error_patterns", **subject, "value": len(new),
                             "untrusted_samples": [{"pattern": p, "hits": h} for p, h in top]})

    if total_baseline and total_today * 100 < total_baseline * INGEST_DROP_PERCENT:
        findings.append({"kind": "ingest_drop", "value": total_today, "baseline_median": total_baseline})
    return findings, total_today


def find_metric_findings(gatus_failures, router_5xx):
    findings = []
    for labels, values in sorted(gatus_failures.items()):
        if values[0] >= 1:
            meta = dict(labels)
            findings.append({"kind": "endpoint_failures", "group": meta.get("group", ""),
                             "endpoint": meta.get("name", ""), "value": round(values[0])})
    for labels, values in sorted(router_5xx.items()):
        typical = median(values[1:])
        if values[0] >= max(FIVEXX_MIN, ERROR_FACTOR * typical) and values[0] > typical:
            findings.append({"kind": "http_5xx", "router": dict(labels).get("router", ""),
                             "value": round(values[0]), "baseline_median": round(typical)})
    return findings


SEVERITY = {"ingest_drop": 0, "log_silence": 1, "endpoint_failures": 2, "errors_spike": 3,
            "http_5xx": 4, "errors_after_quiet_week": 5, "new_error_patterns": 6}


def finish_report(report):
    """Sorts the findings, sets digest_id and trims the report to REPORT_MAX_BYTES."""
    report["findings"].sort(key=lambda f: (SEVERITY.get(f["kind"], 9), -f.get("value", 0)))
    report["digest_id"] = hashlib.sha256(json.dumps(report["findings"], sort_keys=True).encode()).hexdigest()[:16]

    def size():
        return len((json.dumps(report, indent=1, sort_keys=True) + "\n").encode())

    for finding in reversed(report["findings"]):
        if size() <= REPORT_MAX_BYTES:
            break
        finding.pop("untrusted_samples", None)
    while size() > REPORT_MAX_BYTES and report["findings"]:
        report["findings"].pop()
        report["truncated"] = True
    return report


def write_report(report, now):
    data = json.dumps(report, indent=1, sort_keys=True) + "\n"
    for name in (f"report-{now:%Y-%m-%d}.json", "report.json"):
        path = os.path.join(REPORT_DIR, name)
        with open(path + ".tmp", "w", encoding="utf-8") as handle:
            handle.write(data)
        os.replace(path + ".tmp", path)
    dated = sorted(n for n in os.listdir(REPORT_DIR) if re.fullmatch(r"report-\d{4}-\d{2}-\d{2}\.json", n))
    for name in dated[:-HISTORY_DAYS]:
        os.remove(os.path.join(REPORT_DIR, name))


def run_once():
    now = dt.datetime.now(dt.timezone.utc).replace(second=0, microsecond=0)
    report = {"schema": SCHEMA_VERSION, "generated_at": iso(now), "status": "ok", "findings": [],
              "errors": [], "window_hours": 24, "baseline_days": HISTORY_DAYS - 1}
    if not TOKEN_RE.fullmatch(TOKEN):
        report["status"] = "disabled"
        report["errors"].append("OPS_WATCH_VICTORIA_TOKEN is missing or not 64 hex digits")
        write_report(finish_report(report), now)
        log("disabled", reason="token missing or invalid")
        return 0

    steps = (
        ("logs", lambda: collect_log_counts(now)),
        ("silence", lambda: collect_recent_lines(now)),
        ("patterns", lambda: collect_patterns(now)),
        ("gatus", lambda: daily_increase(
            'sum by (group, name) (increase(gatus_results_total{{success="false"}}[1d]{offset}))', now)),
        ("http_5xx", lambda: daily_increase(
            'sum by (router) (increase(traefik_router_requests_total{{code=~"5.."}}[1d]{offset}))', now)),
    )
    results = {}
    for name, step in steps:
        try:
            results[name] = step()
        except (OSError, ValueError, KeyError, TypeError) as error:
            report["status"] = "partial"
            # The class name only: a message can quote a query or a response.
            report["errors"].append(f"{name}: {type(error).__name__}")
            log("step_failed", step=name, error=type(error).__name__)

    if "logs" in results:
        recent, baseline = results.get("patterns", ({}, {}))
        findings, total = find_log_findings(results["logs"], results.get("silence", {}), recent, baseline)
        report["findings"].extend(findings)
        report["lines_24h"] = total
        report["containers_seen"] = len(results["logs"])
    report["findings"].extend(find_metric_findings(results.get("gatus", {}), results.get("http_5xx", {})))
    write_report(finish_report(report), now)
    log("report_written", status=report["status"], findings=len(report["findings"]),
        digest_id=report["digest_id"])
    return 1 if report["status"] == "partial" else 0


def due(now_local, last_run):
    """True once RUN_AT has passed today and today has no completed run yet.

    A run that only wrote a "disabled" report (no token) does not count once
    the token is present, so adding the secret takes effect the same day.
    """
    hour, minute = (int(part) for part in RUN_AT.split(":"))
    scheduled = now_local.replace(hour=hour, minute=minute, second=0, microsecond=0)
    date, _, marker = last_run.partition(":")
    done_today = date == now_local.date().isoformat() and not (marker == "disabled" and TOKEN_RE.fullmatch(TOKEN))
    return now_local >= scheduled and not done_today


def loop():
    heartbeat = os.path.join(STATE_DIR, "heartbeat")
    last_run_file = os.path.join(STATE_DIR, "last_run")
    next_attempt = 0.0
    log("started", run_at=RUN_AT)
    while True:
        with open(heartbeat, "w", encoding="utf-8") as handle:
            handle.write(str(int(time.time())))
        now_local = dt.datetime.now()
        try:
            with open(last_run_file, encoding="utf-8") as handle:
                last_run = handle.read().strip()
        except OSError:
            last_run = ""
        if due(now_local, last_run) and time.time() >= next_attempt:
            try:
                code = subprocess.run([sys.executable, os.path.abspath(__file__), "--once"],
                                      timeout=900, check=False).returncode
            except subprocess.TimeoutExpired:
                code = -1
            log("run_finished", exit_code=code)
            if code == 0:
                marker = "" if TOKEN_RE.fullmatch(TOKEN) else ":disabled"
                with open(last_run_file, "w", encoding="utf-8") as handle:
                    handle.write(now_local.date().isoformat() + marker)
            else:
                # A partial or failed run is retried hourly until one completes.
                next_attempt = time.time() + 3600
        time.sleep(60)


if __name__ == "__main__":
    if "--once" in sys.argv[1:]:
        sys.exit(run_once())
    loop()
