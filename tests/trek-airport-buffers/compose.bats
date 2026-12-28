#!/usr/bin/env bats
# Offline tracked-configuration checks for the TREK airport buffers stack; no
# daemon, network or secrets are used.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    command -v yq >/dev/null || skip "yq is not installed"
    COMPOSE="${REPO_ROOT}/services/trek-airport-buffers/compose.yaml"
}

@test "trek_airport_buffers_compose: the job is a hardened non-root service on its consumer network only" {
    # Renovate owns the Python minor version and the digest.
    run yq -r '.services."trek-airport-buffers".image' "${COMPOSE}"
    assert_success
    assert_regex "${output}" '^dhi\.io/python:3\.[0-9]+-debian13(@sha256:[0-9a-f]{64})?$'
    run yq -o=json -I=0 '.services."trek-airport-buffers" | {"user": .user, "read_only": .read_only, "cap_drop": .cap_drop, "cap_add": .cap_add, "security_opt": .security_opt, "mem_limit": .mem_limit, "pids_limit": .pids_limit, "restart": .restart, "ports": .ports, "networks": .networks, "volumes": .volumes, "tmpfs": .tmpfs}' "${COMPOSE}"
    assert_success
    assert_output '{"user":"3147:3147","read_only":true,"cap_drop":["ALL"],"cap_add":null,"security_opt":["no-new-privileges=true"],"mem_limit":"128m","pids_limit":100,"restart":"unless-stopped","ports":null,"networks":["api-trek-airport-buffers"],"volumes":["./config:/app:ro"],"tmpfs":["/tmp:noexec,nosuid,size=1m"]}'
    run yq -r '.services | keys | join(",")' "${COMPOSE}"
    assert_output 'trek-airport-buffers'
    run yq -o=json -I=0 '.networks."api-trek-airport-buffers"' "${COMPOSE}"
    assert_output '{"name":"api-trek-airport-buffers","external":true}'
}

@test "trek_airport_buffers_compose: dry run is on and the job talks only to the gateway" {
    run yq -r '.services."trek-airport-buffers".environment | [.DRY_RUN, .TREK_URL, .HEARTBEAT_FILE] | join(",")' "${COMPOSE}"
    assert_success
    assert_output 'true,http://trek.internal-api:8446,/tmp/trek-airport-buffers.heartbeat'
    # The healthcheck reads the same heartbeat file the job writes.
    run yq -r '.services."trek-airport-buffers".healthcheck.test[3]' "${COMPOSE}"
    assert_output --partial "'/tmp/trek-airport-buffers.heartbeat'"
}

@test "trek_airport_buffers_compose: the healthcheck follows the heartbeat age" {
    local check
    check="$(yq -r '.services."trek-airport-buffers".healthcheck.test[3]' "${COMPOSE}")"
    local beat="${BATS_TEST_TMPDIR}/beat"
    check="${check//\/tmp\/trek-airport-buffers.heartbeat/${beat}}"
    run python3 -c "${check}"
    assert_failure
    touch "${beat}"
    run python3 -c "${check}"
    assert_success
    touch -d '-3 hours' "${beat}"
    run python3 -c "${check}"
    assert_failure
}

@test "trek_airport_buffers_compose: TrueNAS registry reserves 3147 for the job only" {
    run yq -o=json -I=0 '.apps."trek-airport-buffers"' "${REPO_ROOT}/truenas-apps.json"
    assert_output '{"account_name":"svc-app-trek-airport-buffers","account_id":3147,"admin_group_member":false}'
    run yq -r '[.apps[] | select(.account_id == 3147)] | length' "${REPO_ROOT}/truenas-apps.json"
    assert_output 1
    run grep -rhoE '\b3147:3147\b' "${REPO_ROOT}/services" --include='compose*.yaml'
    assert_output '3147:3147'
}
