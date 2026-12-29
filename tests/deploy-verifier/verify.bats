#!/usr/bin/env bats
# services/deploy-verifier/config/verify.py checks what DCCD last deployed
# and writes a report of enums, reason codes and counts only (RAS-06). A stub
# serves VictoriaLogs stats_query and Gatus statuses on localhost.

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    VERIFY="${REPO_ROOT}/services/deploy-verifier/config/verify.py"
    COMPOSE="${REPO_ROOT}/services/deploy-verifier/compose.yaml"
    WORK="$(mktemp -d "${BATS_TMPDIR}/deploy-verifier.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1
    NOW=1767000000
    STARTED=$((NOW - 600))
    BASELINE_MARKER="$(date -u -d "@$((STARTED - 86400))" +%Y-%m-%dT%H:%M:%SZ)"
    # A healthy, recreated app; the init container exited by design.
    write_state ''
    stub_config '{}'
    python3 "${BATS_TEST_DIRNAME}/fixtures/stub_server.py" "${WORK}/stub.json" "${WORK}/port" "${WORK}/requests.log" &
    STUB_PID=$!
    for _ in $(seq 50); do [[ -s "${WORK}/port" ]] && break; sleep 0.1; done
    PORT="$(cat "${WORK}/port")"
}

teardown() {
    kill "${STUB_PID}" 2>/dev/null || true
    rm -rf "${WORK}"
}

# write_state PYTHON: builds ${WORK}/deploy-state.json; PYTHON edits `d`.
write_state() {
    python3 - "${WORK}/deploy-state.json" "${NOW}" "$1" <<'EOF'
import json, sys
from datetime import datetime, timezone
now = int(sys.argv[2])
def ts(epoch):
    return datetime.fromtimestamp(epoch, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.123456789Z")
d = {
    "schema": 1, "started_at": now - 600, "finished_at": now - 300, "exit_code": 0,
    "result": "success", "previous_commit": "a" * 40, "commit": "b" * 40, "app_filter": [],
    "apps": {"echo-server": "deployed"},
    "containers": [
        {"project": "ix-echo-server", "service": "echo-server", "name": "/echo-server",
         "image": "docker.io/mendhak/http-https-echo:39@sha256:" + "c" * 64, "image_id": "sha256:" + "d" * 64,
         "created": ts(now - 500), "status": "running", "health": "healthy", "restarts": 0,
         "exit_code": 0, "restart_policy": "unless-stopped"},
        {"project": "ix-echo-server", "service": "echo-server-init", "name": "/echo-server-init",
         "image": "docker.io/library/busybox:1.38.0", "image_id": "sha256:" + "e" * 64,
         "created": ts(now - 520), "status": "exited", "health": "none", "restarts": 0,
         "exit_code": 0, "restart_policy": "no"},
        {"project": "ix-other", "service": "other", "name": "/other",
         "image": "docker.io/library/nginx:1", "image_id": "sha256:" + "f" * 64,
         "created": ts(now - 90000), "status": "running", "health": "unhealthy", "restarts": 9,
         "exit_code": 0, "restart_policy": "always"},
    ],
}
exec(sys.argv[3])
json.dump(d, open(sys.argv[1], "w"))
EOF
}

# stub_config PYTHON: writes the stub's config; PYTHON edits `c`.
stub_config() {
    python3 - "${WORK}/stub.json" "${BASELINE_MARKER}" "$1" <<'EOF'
import json, sys
c = {"errors": 2, "baseline": 48, "baseline_marker": sys.argv[2], "logs_status": 200,
     "gatus": [{"name": "echo-server", "group": "Apps", "key": "apps_echo-server",
                "results": [{"success": True}, {"success": True}, {"success": True}]}]}
exec(sys.argv[3]) if sys.argv[3].strip() not in ("", "{}") else None
json.dump(c, open(sys.argv[1], "w"))
EOF
}

run_verify() {
    STATE_FILE="${WORK}/deploy-state.json" PREVIOUS_FILE="${WORK}/previous.json" \
        REPORT_FILE="${WORK}/result.json" NOW_EPOCH="${NOW}" MIN_RUNTIME_SECONDS=0 \
        LOGS_URL="${LOGS_URL:-http://127.0.0.1:${PORT}}" GATUS_URL="${GATUS_URL:-http://127.0.0.1:${PORT}}" \
        HTTP_TIMEOUT_SECONDS=2 run python3 "${VERIFY}"
}

# report EXPR: prints a jq-style Python expression over the report as JSON.
report() {
    python3 -c 'import json, sys; r = json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2]), sort_keys=True))' \
        "${WORK}/result.json" "$1"
}

@test "a recreated, healthy app with quiet logs and green Gatus passes" {
    run_verify
    assert_success
    assert_output --partial "deploy-verifier: pass (echo-server=pass)"
    run report 'r["outcome"], r["commit"], r["deploy_result"]'
    assert_output '["pass", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "success"]'
    run report 'r["apps"]["echo-server"]'
    assert_output '{"containers": 2, "error_threshold": 20, "errors": 2, "gatus_endpoints": 1, "gatus_red": 0, "images": ["docker.io/library/busybox:1.38.0", "docker.io/mendhak/http-https-echo:39@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"], "outcome": "pass", "reasons": [], "recreated": 2, "restarts_rose": 0, "unhealthy": 0}'
}

@test "only the two allowed read paths are called, with GET and a fixed LogsQL template" {
    run_verify
    assert_success
    run python3 -c 'import json, sys; print("\n".join(sorted({json.loads(l)["method"] + " " + json.loads(l)["path"] for l in open(sys.argv[1])})))' "${WORK}/requests.log"
    assert_output 'GET /api/v1/endpoints/statuses
GET /select/logsql/stats_query'
    run grep -c 'compose_project:in(\\"echo-server\\",\\"ix-echo-server\\") (i(error) OR i(fatal) OR i(panic)) | stats count() errors' "${WORK}/requests.log"
    assert_output 2
}

@test "the report carries no log text, container IDs or addresses" {
    run_verify
    run grep -E 'sha256:[d-f]{64}|127\.0\.0\.1|internal-api|"message"' "${WORK}/result.json"
    assert_failure
}

@test "an unhealthy or restarting container is a hard failure" {
    write_state 'd["containers"][0]["health"] = "unhealthy"'
    run_verify
    assert_success
    run report 'r["outcome"], r["apps"]["echo-server"]["reasons"]'
    assert_output '["fail", ["unhealthy"]]'
    write_state 'd["containers"][0]["status"] = "restarting"'
    run_verify
    run report 'r["apps"]["echo-server"]["outcome"]'
    assert_output '"fail"'
}

@test "a restart count that rose since the previous snapshot is a hard failure" {
    run_verify
    write_state 'd["finished_at"] = now - 60; d["containers"][0]["restarts"] = 3'
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"], r["apps"]["echo-server"]["restarts_rose"]'
    assert_output '[["restarts-rising"], 1]'
    # A retry on the same deploy state compares with the same baseline, so it
    # cannot turn the failure into a pass.
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"]'
    assert_output '["restarts-rising"]'
}

@test "an unusable cached snapshot is treated as absent" {
    for cache in '[1]' '{"current": {"finished_at": 1, "containers": 1}}' 'not json'; do
        printf '%s' "${cache}" >"${WORK}/previous.json"
        run_verify
        assert_success
        run report 'r["outcome"]'
        assert_output '"pass"'
    done
}

@test "a failed app deploy or missing containers are hard failures" {
    write_state 'd["apps"]["echo-server"] = "failed"'
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"]'
    assert_output '["deploy-failed"]'
    write_state 'd["apps"] = {"ghost": "deployed"}'
    run_verify
    run report 'r["outcome"], r["apps"]["ghost"]["reasons"]'
    assert_output '["fail", ["missing"]]'
}

@test "errors above max(20, 5x the hourly baseline) are a soft failure" {
    # Baseline 48 a day is 2 an hour; the 10-minute window allows 20 (the floor).
    stub_config 'c["errors"] = 21'
    run_verify
    run report 'r["outcome"], r["apps"]["echo-server"]["reasons"], r["apps"]["echo-server"]["error_threshold"]'
    assert_output '["soft-fail", ["errors-5x"], 20]'
    # A noisy baseline raises the threshold: 2880 a day is 120 an hour, 5x for 10 minutes is 100.
    stub_config 'c["errors"] = 99; c["baseline"] = 2880'
    run_verify
    run report 'r["apps"]["echo-server"]["outcome"], r["apps"]["echo-server"]["error_threshold"]'
    assert_output '["pass", 100]'
}

@test "a red Gatus endpoint is a soft failure" {
    stub_config 'c["gatus"][0]["results"][-1]["success"] = False'
    run_verify
    run report 'r["outcome"], r["apps"]["echo-server"]["reasons"], r["apps"]["echo-server"]["gatus_red"]'
    assert_output '["soft-fail", ["gatus-red"], 1]'
}

@test "unreachable VictoriaLogs or Gatus make the result inconclusive, never a pass" {
    stub_config 'c["logs_status"] = 503'
    run_verify
    run report 'r["outcome"], r["apps"]["echo-server"]["reasons"], r["apps"]["echo-server"]["errors"]'
    assert_output '["inconclusive", ["logs-unreachable"], null]'
    stub_config '{}'
    GATUS_URL="http://127.0.0.1:9" run_verify
    run report 'r["outcome"], r["apps"]["echo-server"]["reasons"]'
    assert_output '["inconclusive", ["gatus-unreachable"]]'
}

@test "a run that deployed nothing is a heartbeat, and a failed run is a failure" {
    write_state 'd["apps"] = {}; d["result"] = "noop"'
    run_verify
    run report 'r["outcome"], r["reasons"], r["apps"]'
    assert_output '["noop", [], {}]'
    write_state 'd["apps"] = {}; d["result"] = "failure"; d["exit_code"] = 1'
    run_verify
    run report 'r["outcome"], r["reasons"]'
    assert_output '["fail", ["deploy-run-failed"]]'
}

@test "a missing, stale or invalid deploy state is inconclusive" {
    rm "${WORK}/deploy-state.json"
    run_verify
    assert_success
    run report 'r["outcome"], r["reasons"]'
    assert_output '["inconclusive", ["state-missing"]]'
    write_state 'd["finished_at"] = d["finished_at"] - 7200'
    run_verify
    run report 'r["reasons"]'
    assert_output '["state-stale"]'
    # An app name cannot smuggle LogsQL into the query.
    write_state 'd["apps"] = {"x\") OR *": "deployed"}'
    run_verify
    run report 'r["reasons"]'
    assert_output '["state-invalid"]'
    run cat "${WORK}/requests.log"
    refute_output --partial 'OR *'
}

@test "the previous snapshot only moves forward" {
    run_verify
    run report 'r["outcome"]'
    assert_output '"pass"'
    run python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["current"]["finished_at"])' "${WORK}/previous.json"
    assert_output "$((NOW - 300))"
    write_state 'd["finished_at"] -= 60'
    run_verify
    run python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["current"]["finished_at"])' "${WORK}/previous.json"
    assert_output "$((NOW - 300))"
}

@test "compose: the reader holds no secrets, has no egress and mounts DCCD state read-only" {
    run yq -r '.services."deploy-verifier-reader".networks | join(",")' "${COMPOSE}"
    assert_output 'api-deploy-verifier'
    run yq -r '.networks."api-deploy-verifier" | [.name, .external] | join(",")' "${COMPOSE}"
    assert_output 'api-deploy-verifier,true'
    run yq -r '[.services[].env_file[]?.path] | unique | join(",")' "${COMPOSE}"
    assert_output '../shared/env/tz.env'
    run yq -o=json -I=0 '.services."deploy-verifier-reader".volumes' "${COMPOSE}"
    assert_output '["./config:/app:ro",{"type":"bind","source":"../../.dccd","target":"/dccd","read_only":true,"bind":{"create_host_path":false}},"./data/state:/state","./data/report:/report"]'
    run yq -r '.services."deploy-verifier-reader".user' "${COMPOSE}"
    assert_output '3148:3148'
    run yq -r '.services."deploy-verifier-init".network_mode' "${COMPOSE}"
    assert_output 'none'
}

@test "a full run with _bootstrap maps it to the ix-bootstrap project" {
    write_state 'd["apps"]["_bootstrap"] = "deployed"; d["containers"].append({"project": "ix-bootstrap", "service": "arr-egress-init", "name": "/arr-egress-init", "image": "docker.io/library/busybox:1.38.0", "image_id": "sha256:" + "a" * 64, "created": d["containers"][0]["created"], "status": "exited", "health": "none", "restarts": 0, "exit_code": 0, "restart_policy": "no"})'
    run_verify
    run report 'r["outcome"], r["apps"]["_bootstrap"]["outcome"], r["apps"]["_bootstrap"]["containers"]'
    assert_output '["pass", "pass", 1]'
    run grep -c 'compose_project:in(\\"_bootstrap\\",\\"ix-bootstrap\\")' "${WORK}/requests.log"
    assert_output 2
}

@test "only a completed one-shot may be stopped" {
    # A service that passed up --wait and then exited, even with code 0.
    write_state 'd["containers"][0].update(status="exited", exit_code=0)'
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"]'
    assert_output '["unhealthy"]'
    # A one-shot that exited non-zero.
    write_state 'd["containers"][1]["exit_code"] = 1'
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"]'
    assert_output '["unhealthy"]'
}

@test "incomplete or malformed deploy states are invalid and never become the baseline" {
    python3 -c 'import json, sys; json.dump({"schema": 1, "finished_at": int(sys.argv[2]) - 60}, open(sys.argv[1], "w"))' \
        "${WORK}/deploy-state.json" "${NOW}"
    run_verify
    run report 'r["outcome"], r["reasons"]'
    assert_output '["inconclusive", ["state-invalid"]]'
    run test -e "${WORK}/previous.json"
    assert_failure
    write_state 'd["result"] = "maybe"'
    run_verify
    run report 'r["reasons"]'
    assert_output '["state-invalid"]'
    # A future timestamp is invalid too, so it cannot block later snapshots.
    write_state 'd["finished_at"] = now + 86400'
    run_verify
    run report 'r["reasons"]'
    assert_output '["state-invalid"]'
    run test -e "${WORK}/previous.json"
    assert_failure
}

@test "malformed VictoriaLogs or Gatus answers are inconclusive, never zero" {
    stub_config 'c["logs_body"] = {}'
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"]'
    assert_output '["logs-unreachable"]'
    stub_config 'c["logs_body"] = {"status": "success", "data": {"resultType": "vector", "result": [{"metric": {}}]}}'
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"]'
    assert_output '["logs-unreachable"]'
    stub_config 'c["gatus"] = {}'
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"]'
    assert_output '["gatus-unreachable"]'
    stub_config 'c["gatus"] = [{"name": "echo-server"}]'
    run_verify
    run report 'r["apps"]["echo-server"]["reasons"]'
    assert_output '["gatus-unreachable"]'
}
