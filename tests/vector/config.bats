#!/usr/bin/env bats
# Vector stack (issue #1523): hardening, the read-only Docker proxy, networks,
# and the Docker log pipeline's behaviour. The behaviour tests run Vector's own
# unit tests (tests/vector/*.vector-test.yaml) against the real config with
# `vector test` in a container. They need docker or podman, so they run in CI
# and skip on a workstation without either.

# Same Vector release as the deployed DHI image; upstream because the test
# runner needs no dhi.io login.
VECTOR_TEST_IMAGE="docker.io/timberio/vector:0.64.0-distroless-libc@sha256:f75f686abdee401e65ea3c09f8d7cb404ee26b06716ff205b83c2835ceba1ad3"

setup_file() {
    command -v yq >/dev/null || {
        printf 'Required tool missing: yq\n' >&2
        return 1
    }
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'

    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/vector/compose.yaml"
    CONFIG="${REPO_ROOT}/services/vector/config/vector.yaml"
}

q() { yq -r "$1" "${COMPOSE}"; }

@test "every container is hardened" {
    local service
    for service in $(q '.services | keys | .[]'); do
        [ "$(q ".services.\"${service}\".security_opt[0]")" = "no-new-privileges=true" ]
        [ "$(q ".services.\"${service}\".read_only")" = "true" ]
        [ "$(q ".services.\"${service}\".mem_limit")" != "null" ]
        [ "$(q ".services.\"${service}\".pids_limit")" = "100" ]
    done
    [ "$(q '[.services[] | select(.ports != null)] | length')" = "0" ]
    [ "$(q '.services.vector.cap_drop | join(",")')" = "ALL" ]
    [ "$(q '.services."vector-init".cap_drop | join(",")')" = "ALL" ]
    [ "$(q '.services."vector-init".cap_add | join(",")')" = "CHOWN" ]
    [ "$(q '.services.vector.cap_add')" = "null" ]
}

@test "every image has a registry prefix and a digest, and Vector is the DHI image" {
    local image
    while IFS= read -r image; do
        [[ "${image}" =~ ^[a-z0-9.-]+\.[a-z]+/[^@]+:[^@]+@sha256:[0-9a-f]{64}$ ]] || fail "unpinned image: ${image}"
    done < <(q '.services[].image')
    [[ "$(q '.services.vector.image')" == dhi.io/vector:*@sha256:* ]]
}

@test "Vector runs as the registered service account with only ./data writable" {
    local id
    id="$(yq -r '.apps.vector.account_id' "${REPO_ROOT}/truenas-apps.json")"
    [ "$(yq -r '.apps.vector.account_name' "${REPO_ROOT}/truenas-apps.json")" = "svc-app-vector" ]
    [ "$(q '.services.vector.user')" = "${id}:${id}" ]
    run q '.services.vector.volumes[]'
    assert_line './config:/etc/vector:ro'
    assert_line './data/vector:/var/lib/vector'
    [ "${#lines[@]}" -eq 2 ]
    [ "$(q '.services."vector-init".network_mode')" = "none" ]
    [ "$(q '.services."vector-init".volumes | join(",")')" = "./data:/data" ]
    run q '.services."vector-init".command[2]'
    assert_output --partial "chown ${id}:${id} /data/vector"
    assert_output --partial '""|GENERATE|CHANGE_ME)'
}

@test "only the proxy sees the Docker socket, read-only and without POST" {
    run yq -r '.services[] | select(.volumes != null) | .volumes[] | select(test("docker.sock"))' "${COMPOSE}"
    assert_output '/var/run/docker.sock:/var/run/docker.sock:ro'
    [ "$(q '[.services[] | select((.volumes // []) | map(test("docker.sock")) | any)] | length')" = "1" ]
    run q '.services."vector-docker-proxy".environment[]'
    assert_line --regexp '^POST=0'
    assert_line --regexp '^ALLOW_LOGS=1'
    refute_line --regexp '^(EXEC|BUILD|COMMIT|SECRETS|SERVICES|SWARM|SYSTEM|VOLUMES|IMAGES|AUTH|PLUGINS|NODES|TASKS|CONFIGS|DISTRIBUTION|SESSION|ALLOW_START|ALLOW_STOP|ALLOW_RESTARTS)=1'
    run yq -r '.sources.docker.docker_host' "${CONFIG}"
    assert_output 'http://vector-docker-proxy:2375'
}

@test "networks: the proxy is internal-only and Vector pushes over victoria-backend" {
    [ "$(q '.services."vector-docker-proxy".networks | join(",")')" = "vector-backend" ]
    [ "$(q '.networks."vector-backend".internal')" = "true" ]
    [ "$(q '.networks."victoria-backend".external')" = "true" ]
    run q '.services.vector.networks[]'
    assert_line 'victoria-backend'
    run yq -r '.services."victoria-logs".networks[]' "${REPO_ROOT}/services/victoria/compose.yaml"
    assert_line 'victoria-backend'
    run yq -r '.sinks.victorialogs.endpoints[]' "${CONFIG}"
    assert_output 'http://victoria-logs:9428/insert/elasticsearch/'
    run yq -r '.services.traefik.networks | keys | .[]' "${REPO_ROOT}/services/traefik/compose.yaml"
    assert_line 'vector-frontend'
}

@test "Gatus monitors Vector's /health through the monitoring entrypoint" {
    run q '.services.vector.labels[]'
    assert_line 'traefik.http.routers.vector-monitor.rule=Host(`vector.${DOMAINNAME}`) && Path(`/health`) && Method(`GET`)'
    assert_line 'traefik.http.routers.vector-monitor.entrypoints=monitoring'
    assert_line 'gatus.url=http://172.30.100.6:8444/health'
    assert_line --partial 'gatus.alerts='
    refute_line --regexp 'entrypoints=https'
}

@test "Vector unit tests pass against the real config" {
    local cli
    cli="$(command -v docker || command -v podman || true)"
    [[ -n "${cli}" ]] || skip "docker or podman is required to run vector test"
    run "${cli}" run --rm -e HOSTNAME_OVERRIDE=svlnas \
        -v "${REPO_ROOT}/services/vector/config:/config:ro" \
        -v "${REPO_ROOT}/tests/vector:/tests:ro" \
        "${VECTOR_TEST_IMAGE}" test /config/vector.yaml /tests/docker.vector-test.yaml
    assert_success
    refute_output --partial 'failed'
    assert_output --partial 'warehouse containers on TrueNAS never reach the store ... passed'
}
