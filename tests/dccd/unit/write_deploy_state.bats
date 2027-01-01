#!/usr/bin/env bats
# Unit tests for write_deploy_state(): the per-run record the deploy verifier
# reads (renovate-agent design, sections 6.1 and RAS-06). It must hold no
# secrets, be valid JSON, be written atomically and never fail a run.

NOW=2000000100
START=2000000000

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
    create_default_mocks
    export DCCD_DEPLOY_STATE_FILE="${BASE_DIR}/.dccd/deploy-state.json"
    STATE="${DCCD_DEPLOY_STATE_FILE}"
    _CD_START_TIME="${START}"
    _DEPLOY_STATE_ACTIVE=1
    _DEPLOY_RAN=1
    _DEPLOY_APPS=()
    _DEPLOY_DONE_APPS=()
    _DEPLOY_PREV_COMMIT=""
    : >"${MOCK_LOG}/containers"

    printf '%s\n' '#!/bin/bash' "[ \"\$1\" = +%s ] && { echo ${NOW}; exit 0; }" \
        'echo "2026-01-01 00:00:00"' >"${MOCK_BIN}/date"
    chmod +x "${MOCK_BIN}/date"

    # Docker mock: MOCK_LOG/containers holds one inspect output line per
    # container; ps prints one ID per line, inspect prints the lines.
    cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"${MOCK_LOG}/docker.calls"
case "$1" in
ps)
    [ -f "${MOCK_LOG}/ps_fails" ] && exit 1
    n=0
    while IFS= read -r _; do n=$((n + 1)); echo "id${n}"; done <"${MOCK_LOG}/containers"
    ;;
inspect)
    [ -f "${MOCK_LOG}/inspect_fails" ] && { head -1 "${MOCK_LOG}/containers"; exit 1; }
    cat "${MOCK_LOG}/containers"
    ;;
esac
exit 0
MOCK
    chmod +x "${MOCK_BIN}/docker"
    # common_setup disables errexit; every assertion below must count.
    set -e
}

teardown() {
    common_teardown
}

container() {
    printf '{"project":"ix-%s","service":"%s","name":"/%s","image":"docker.io/library/redis:8@sha256:%064d","image_id":"sha256:%064d","created":"2026-01-01T00:00:00Z","status":"running","health":"%s","restarts":%s,"exit_code":0,"restart_policy":"unless-stopped"}\n' \
        "$1" "$2" "$2" 1 2 "${3:-healthy}" "${4:-0}" >>"${MOCK_LOG}/containers"
}

# Prints the value of a top-level key of the state file as JSON.
state() {
    python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1]))[sys.argv[2]], sort_keys=True))' "${STATE}" "$1"
}

@test "write_deploy_state: a deploy run records commits, result, apps and containers as valid JSON" {
    container immich immich-server
    container immich immich-redis
    _DEPLOY_APPS=(immich gatus)
    _DEPLOY_DONE_APPS=(immich gatus)
    run write_deploy_state 0
    assert_success
    assert_output --partial "Deploy state recorded (success)"
    run python3 -m json.tool "${STATE}"
    assert_success
    assert_equal "$(state schema)" "1"
    assert_equal "$(state result)" '"success"'
    assert_equal "$(state started_at)" "${START}"
    assert_equal "$(state finished_at)" "${NOW}"
    assert_equal "$(state apps)" '{"gatus": "deployed", "immich": "deployed"}'
    run state containers
    assert_output --partial '"service": "immich-redis"'
    assert_output --partial '"health": "healthy"'
}

@test "write_deploy_state: the file is world-readable and replaced atomically" {
    run write_deploy_state 0
    assert_success
    assert_equal "$(stat -c '%a' "${STATE}")" "644"
    run find "${BASE_DIR}/.dccd" -name 'deploy-state.json.*'
    assert_output ""
}

@test "write_deploy_state: the inspect template reads no environment, mounts or other labels" {
    container immich immich-server
    run write_deploy_state 0
    assert_success
    run grep -F 'inspect --format' "${MOCK_LOG}/docker.calls"
    assert_success
    refute_output --partial '.Config.Env'
    refute_output --partial 'Mounts'
    # Only the restart policy name (a plain string) is read from HostConfig.
    run bash -c "grep -o '\.HostConfig[.A-Za-z]*' <<<'${DEPLOY_STATE_TEMPLATE}' | sort -u"
    assert_output '.HostConfig.RestartPolicy.Name'
    run grep -F 'inspect --format' "${MOCK_LOG}/docker.calls"
    refute_output --partial '{{json .Config.Labels'
    run bash -c "grep -o 'index .Config.Labels \"[^\"]*\"' <<<'${DEPLOY_STATE_TEMPLATE}' | sort -u"
    assert_output $'index .Config.Labels "com.docker.compose.project"\nindex .Config.Labels "com.docker.compose.service"'
}

@test "write_deploy_state: a failed app marks the app and the run as failed" {
    _DEPLOY_APPS=(immich gatus)
    _DEPLOY_DONE_APPS=(immich gatus)
    _DEPLOY_FAILED_APPS=(gatus)
    _DEPLOY_ERRORS=1
    run write_deploy_state 0
    assert_success
    assert_equal "$(state result)" '"failure"'
    assert_equal "$(state apps)" '{"gatus": "failed", "immich": "deployed"}'
}

@test "write_deploy_state: a non-zero exit is a failure even without app errors" {
    run write_deploy_state 1
    assert_success
    assert_equal "$(state result)" '"failure"'
    assert_equal "$(state exit_code)" "1"
}

@test "write_deploy_state: an up-to-date run is a noop that still records containers" {
    _DEPLOY_RAN=0
    container gatus gatus
    run write_deploy_state 0
    assert_success
    assert_equal "$(state result)" '"noop"'
    assert_equal "$(state apps)" '{}'
    run state containers
    assert_output --partial '"service": "gatus"'
}

@test "write_deploy_state: decrypt-only and remove runs are not recorded" {
    _DEPLOY_STATE_ACTIVE=0
    run write_deploy_state 0
    assert_success
    assert_file_not_exists "${STATE}"
}

@test "write_deploy_state: repeated and unsafe app names are dropped" {
    _DEPLOY_APPS=(immich immich 'bad"name' 'a b' _bootstrap)
    _DEPLOY_DONE_APPS=(immich _bootstrap)
    APP_FILTER='immich,x"y'
    run write_deploy_state 0
    assert_success
    assert_equal "$(state apps)" '{"_bootstrap": "deployed", "immich": "deployed"}'
    assert_equal "$(state app_filter)" '["immich"]'
}

@test "write_deploy_state: records the checked-out commit and the previous one" {
    rm -f "${MOCK_BIN}/git"
    git -C "${BASE_DIR}" init -q
    git -C "${BASE_DIR}" -c user.email=t@example.test -c user.name=t commit -q --allow-empty -m one
    head=$(git -C "${BASE_DIR}" rev-parse HEAD)
    _DEPLOY_PREV_COMMIT="${head}"
    run write_deploy_state 0
    assert_success
    assert_equal "$(state commit)" "\"${head}\""
    assert_equal "$(state previous_commit)" "\"${head}\""
}

@test "write_deploy_state: no commit outside a git checkout is recorded as null" {
    _DEPLOY_PREV_COMMIT="not-a-sha"
    run write_deploy_state 0
    assert_success
    assert_equal "$(state commit)" "null"
    assert_equal "$(state previous_commit)" "null"
}

@test "write_deploy_state: a container listing failure still records the run" {
    touch "${MOCK_LOG}/ps_fails"
    run write_deploy_state 0
    assert_success
    assert_output --partial "unable to list containers"
    assert_equal "$(state containers)" "null"
}

@test "write_deploy_state: an unwritable location only warns" {
    export DCCD_DEPLOY_STATE_FILE="/dev/null/deploy-state.json"
    run write_deploy_state 0
    assert_success
    assert_output --partial "Deploy state not written"
}

@test "write_deploy_state: the EXIT handler records the run" {
    run _handle_gatus_exit 0
    assert_success
    assert_file_exists "${STATE}"
}

@test "write_deploy_state: an attempted app that never completed is recorded as failed" {
    # set -e can exit between the attempt and Compose (for example when the
    # CONFIG_HASH write fails); that app was not deployed.
    _DEPLOY_APPS=(immich gatus)
    _DEPLOY_DONE_APPS=(immich)
    run write_deploy_state 1
    assert_success
    assert_equal "$(state apps)" '{"gatus": "failed", "immich": "deployed"}'
}

@test "write_deploy_state: a self-update re-exec keeps the pre-pull commit" {
    local before="1111111111111111111111111111111111111111"
    DCCD_PREV_COMMIT="${before}" DCCD_TESTING=1 source "${REPO_ROOT}/scripts/dccd.sh"
    assert_equal "${_DEPLOY_PREV_COMMIT}" "${before}"
    assert_equal "${DCCD_PREV_COMMIT:-unset}" "unset"
    # An invalid value is ignored rather than recorded.
    DCCD_PREV_COMMIT="not-a-sha" DCCD_TESTING=1 source "${REPO_ROOT}/scripts/dccd.sh"
    assert_equal "${_DEPLOY_PREV_COMMIT}" ""
    run grep -c 'DCCD_PREV_COMMIT="${_DEPLOY_PREV_COMMIT}" exec bash' "${REPO_ROOT}/scripts/dccd.sh"
    assert_output 1
    run grep -c '\[ -n "${_DEPLOY_PREV_COMMIT}" \] || _DEPLOY_PREV_COMMIT="${local_hash}"' "${REPO_ROOT}/scripts/dccd.sh"
    assert_output 1
}

@test "write_deploy_state: a run that failed before deploying is recorded without calling Docker" {
    _DEPLOY_RAN=0
    container gatus gatus
    run write_deploy_state 1
    assert_success
    assert_equal "$(state result)" '"failure"'
    assert_equal "$(state containers)" "[]"
    assert_file_not_exists "${MOCK_LOG}/docker.calls"
}

@test "write_deploy_state: a failed inspect records no partial container list" {
    container immich immich-server
    container immich immich-redis
    touch "${MOCK_LOG}/inspect_fails"
    run write_deploy_state 0
    assert_success
    assert_output --partial "unable to inspect every container"
    assert_equal "$(state containers)" "null"
}