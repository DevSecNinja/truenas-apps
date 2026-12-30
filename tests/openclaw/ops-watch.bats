#!/usr/bin/env bats
# ops-watch collector (issue #1856, piece P1b): isolation of the collector in
# the OpenClaw compose project, its Victoria routers on the Internal API
# gateway, and the collector's redaction and thresholds. Tracked files only.
# shellcheck disable=SC2016

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"
  BOOTSTRAP="${REPO_ROOT}/services/_bootstrap/compose.yaml"
  TRAEFIK="${REPO_ROOT}/services/traefik/compose.yaml"
  OPENCLAW="${REPO_ROOT}/services/openclaw/compose.yaml"
  VICTORIA="${REPO_ROOT}/services/victoria/compose.yaml"
  RULES="${REPO_ROOT}/services/traefik/config/rules"
  COLLECTOR_DIR="${REPO_ROOT}/services/openclaw/ops-watch/collector"
}

# Runs Python against the collector module with the given environment.
collector_py() {
  PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="${COLLECTOR_DIR}" python3 -c "$1"
}

@test "api-ops-watch is an internal /29 consumer network created by _bootstrap" {
  run yq -o=json -I=0 '.networks."api-ops-watch"' "${BOOTSTRAP}"
  assert_success
  assert_output '{"name":"api-ops-watch","driver":"bridge","internal":true,"enable_ipv6":false,"ipam":{"config":[{"subnet":"172.30.100.192/29","ip_range":"172.30.100.192/30"}]}}'
  run yq -r '.services."arr-egress-init".networks | has("api-ops-watch")' "${BOOTSTRAP}"
  assert_output true
}

@test "only the collector and Traefik join api-ops-watch, never the gateway" {
  run yq -o=json -I=0 '.services.traefik.networks."api-ops-watch"' "${TRAEFIK}"
  assert_output '{"ipv4_address":"172.30.100.198","aliases":["victoria-logs.internal-api","victoria-metrics.internal-api"]}'
  run yq -r '.services."ops-watch-collector".networks | join(",")' "${OPENCLAW}"
  assert_output 'api-ops-watch'
  run yq -r '[.services | to_entries[] | select(.value.networks // [] | tostring | test("api-ops-watch")) | .key] | join(",")' "${OPENCLAW}"
  assert_output 'ops-watch-collector'
  run grep -rlE '^[[:space:]]+- api-ops-watch([[:space:]]|$)|^[[:space:]]+api-ops-watch:[[:space:]]*$' \
    --include='compose*.yaml' "${REPO_ROOT}/services"
  assert_success
  run sort <<<"${output}"
  assert_output "${REPO_ROOT}/services/_bootstrap/compose.yaml
${REPO_ROOT}/services/openclaw/compose.yaml
${REPO_ROOT}/services/traefik/compose.yaml"
}

@test "the collector runs as svc-app-ops-watch without OpenClaw's state, secrets or a Docker socket" {
  local service='.services."ops-watch-collector"'
  run yq -r "${service} | [.user, .read_only, (.cap_drop | join(\",\")), (.cap_add // [] | length), .restart] | join(\"|\")" "${OPENCLAW}"
  assert_output '3153:3153|true|ALL|0|unless-stopped'
  run yq -r "${service}.volumes | join(\",\")" "${OPENCLAW}"
  assert_output './ops-watch/collector:/app:ro,./ops-watch/data/report:/report,./ops-watch/data/state:/state'
  run yq -r "${service}.env_file[].path" "${OPENCLAW}"
  assert_output '../shared/env/tz.env'
  run yq -r "${service}.environment | keys | sort | join(\",\")" "${OPENCLAW}"
  assert_output 'OPS_WATCH_VICTORIA_TOKEN,PYTHONDONTWRITEBYTECODE,REPORT_DIR,RUN_AT,STATE_DIR,VICTORIA_LOGS_URL,VICTORIA_METRICS_URL'
  run yq -r "${service}.security_opt | join(\",\")" "${OPENCLAW}"
  assert_output 'no-new-privileges=true'
  # The gateway never mounts the collector's state; P1c adds only report/ (:ro).
  run yq -r '.services.openclaw.volumes | join(",")' "${OPENCLAW}"
  refute_output --partial 'ops-watch'
}

@test "ops-watch-init has no network and touches only ./ops-watch/data" {
  local service='.services."ops-watch-init"'
  run yq -r "${service} | [.network_mode, .read_only, (.volumes | join(\",\")), (.cap_add | join(\",\"))] | join(\"|\")" "${OPENCLAW}"
  assert_output 'none|true|./ops-watch/data:/ops|CHOWN,FOWNER,DAC_OVERRIDE'
  run yq -r "${service}.command[2]" "${OPENCLAW}"
  assert_line 'chown 3153:3153 /ops /ops/state'
  assert_line 'chmod 0700 /ops /ops/state'
  assert_line 'chown -R 3153:3127 /ops/report'
  assert_line 'chmod 2750 /ops/report'
}

@test "the Victoria routers are GET-only on exact read paths, pinned to api-ops-watch and token-gated" {
  local guard='Header(`X-Ops-Watch-Token`, `${OPS_WATCH_VICTORIA_TOKEN:-}`) && HeaderRegexp(`X-Ops-Watch-Token`, `^[0-9a-f]{64}$`)'
  local logs='traefik.http.routers.victoria-logs-api-ops-watch.'
  local metrics='traefik.http.routers.victoria-metrics-api-ops-watch.'
  run yq -r ".services.\"victoria-logs\".labels[] | select(test(\"^${logs}\"))" "${VICTORIA}"
  assert_output "${logs}rule=Host(\`victoria-logs.internal-api\`) && ClientIP(\`172.30.100.192/29\`) && Method(\`GET\`) && (Path(\`/select/logsql/stats_query\`) || Path(\`/select/logsql/query\`)) && ${guard}
${logs}entrypoints=internal-api
${logs}middlewares=chain-internal-api-victoria@file,victoria-ops-watch-strip
${logs}service=victoria-logs-svc
${logs}observability.accesslogs=true
${logs}observability.metrics=true"
  run yq -r ".services.\"victoria-metrics\".labels[] | select(test(\"^${metrics}\"))" "${VICTORIA}"
  assert_output "${metrics}rule=Host(\`victoria-metrics.internal-api\`) && ClientIP(\`172.30.100.192/29\`) && Method(\`GET\`) && Path(\`/api/v1/query\`) && ${guard}
${metrics}entrypoints=internal-api
${metrics}middlewares=chain-internal-api-victoria@file,victoria-ops-watch-strip@docker
${metrics}service=victoria-metrics-svc
${metrics}observability.accesslogs=true
${metrics}observability.metrics=true"
  run yq -r '.services."victoria-logs".labels[] | select(test("victoria-ops-watch-strip\\.headers"))' "${VICTORIA}"
  assert_output 'traefik.http.middlewares.victoria-ops-watch-strip.headers.customrequestheaders.X-Ops-Watch-Token='
  run yq -r '.http.middlewares."chain-internal-api-victoria".chain.middlewares | join(",")' \
    "${RULES}/middlewares-chains.yml"
  assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit,middlewares-secure-headers'
}

@test "only the two Victoria routers are pinned to the api-ops-watch subnet" {
  local file routers=""
  for file in "${REPO_ROOT}"/services/*/compose*.yaml; do
    routers+="$(yq -r '.services[].labels // [] | .[] | select(test("ClientIP\\(`172\\.30\\.100\\.192/29`\\)")) | sub("^traefik\\.http\\.routers\\.([a-z0-9-]+)\\.rule=.*", "${1}")' "${file}")"$'\n'
  done
  run bash -c 'sed "/^$/d" | sort' <<<"${routers}"
  assert_output 'victoria-logs-api-ops-watch
victoria-metrics-api-ops-watch'
}

@test "redaction removes secrets, identities and control characters from sample patterns" {
  run collector_py '
import collector
cases = [
    "auth failed for Bearer abcdefghijklmnop",
    "GET /api/items?token=s3cr3t&page=2 from 192.168.2.4",
    "login user@example.com session_id=abc123def",
    "jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl rejected",
    "key 0123456789abcdef0123456789abcdef mismatch",
    "ua Mozilla/5.0 (X11; Linux) Firefox/1",
    "bidi \u202eevil\u202c and\nnewline",
    "password: hunter2 from fe80::1:2:3",
]
for case in cases:
    print(collector.redact(case))
print(len(collector.redact("x " * 300)))
'
  assert_success
  assert_output 'auth failed for Bearer <secret>
GET /api/items?<query> from <ip>
login <email> session_id=<redacted>
jwt <jwt> rejected
key <hex> mismatch
ua <user-agent>
bidi evil and newline
password: <redacted> from <ip>
160'
}

@test "findings follow the thresholds and counts-only projects never carry samples" {
  run collector_py '
import collector, json
def series(errors, lines=1000):
    return [{"lines": lines, "errors": e, "warns": 0} for e in errors]
counts = {
    ("ix-memos", "memos"): series([90, 10, 12, 8, 10, 11, 9, 10]),
    ("ix-memos", "memos-init"): series([19, 0, 0, 0, 0, 0, 0, 0], lines=10),
    ("ix-dozzle", "dozzle"): series([5, 4, 6, 5, 4, 5, 6, 5]),
    ("ix-karakeep", "karakeep"): series([0] * 8, lines=4000),
}
recent_lines = {("ix-memos", "memos"): 50, ("ix-memos", "memos-init"): 1, ("ix-dozzle", "dozzle"): 9}
recent = {("ix-memos", "memos"): {"db timeout <N> ms": 40, "old <N>": 5}}
baseline = {("ix-memos", "memos"): {"old <N>"}}
findings, total = collector.find_log_findings(counts, recent_lines, recent, baseline)
for f in findings:
    print(json.dumps(f, sort_keys=True))
print(collector.counts_only("ix-trek"), collector.counts_only("pocket-id"), collector.counts_only("ix-memos"))
'
  assert_success
  assert_output '{"container": "karakeep", "expected_lines": 1000, "hours": 6, "kind": "log_silence", "project": "karakeep"}
{"baseline_median": 10, "container": "memos", "kind": "errors_spike", "project": "memos", "value": 90}
{"container": "memos", "kind": "new_error_patterns", "project": "memos", "untrusted_samples": [{"hits": 40, "pattern": "db timeout <N> ms"}], "value": 1}
{"container": "memos-init", "kind": "errors_after_quiet_week", "project": "memos", "value": 19}
True True False'
}

@test "a missing token writes a disabled report and no query is made" {
  local dir="${BATS_TEST_TMPDIR}/report"
  mkdir -p "${dir}"
  unset OPS_WATCH_VICTORIA_TOKEN
  REPORT_DIR="${dir}" VICTORIA_LOGS_URL="http://127.0.0.1:9" \
    run collector_py 'import collector, sys; sys.exit(collector.run_once())'
  assert_success
  assert_output --partial '"event": "disabled"'
  run python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r["status"], r["findings"], r["schema"])' "${dir}/report.json"
  assert_output 'disabled [] 1'
  run bash -c "ls '${dir}' | grep -c '^report-[0-9-]*\.json$'"
  assert_output 1
}

@test "the report is trimmed to its size cap, samples first" {
  run collector_py '
import collector, json
collector.REPORT_MAX_BYTES = 2000
samples = [{"pattern": "p" * 150, "hits": 1}] * 3
report = {"schema": 1, "findings": [{"kind": "new_error_patterns", "project": "a", "container": str(i),
          "value": 1, "untrusted_samples": list(samples)} for i in range(20)], "errors": []}
report = collector.finish_report(report)
size = len((json.dumps(report, indent=1, sort_keys=True) + "\n").encode())
print(size <= 2000, report.get("truncated", False), any("untrusted_samples" in f for f in report["findings"]))
'
  assert_success
  assert_output 'True True False'
}

@test "a disabled run is repeated the same day once the token exists" {
  OPS_WATCH_VICTORIA_TOKEN="$(printf '%064d' 0)" run collector_py '
import collector, datetime as dt
now = dt.datetime(2026, 12, 30, 8, 0)
print(collector.due(now, ""), collector.due(now, "2026-12-30"), collector.due(now, "2026-12-30:disabled"),
      collector.due(now, "2026-12-29"), collector.due(now.replace(hour=6), ""))
'
  assert_success
  assert_output 'True False True True False'
  unset OPS_WATCH_VICTORIA_TOKEN
  run collector_py '
import collector, datetime as dt
print(collector.due(dt.datetime(2026, 12, 30, 8, 0), "2026-12-30:disabled"))
'
  assert_output 'False'
}