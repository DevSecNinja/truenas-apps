#!/usr/bin/env bats
# Opt-in E2E: each Docker socket proxy, started from its own Compose
# definition (image, environment and entrypoint) against a real Docker socket,
# allows what its consumer calls and refuses the rest with 403. The allowed
# lists come from the consumers' proxy logs and source (see
# docs/ARCHITECTURE.md#docker-socket-proxy). Runs in the E2E job on GitHub
# Actions, or locally with SOCKET_PROXY_E2E=1 and docker or podman.

setup_file() {
    [[ "${GITHUB_ACTIONS:-}" == "true" || "${SOCKET_PROXY_E2E:-}" == "1" ]] ||
        skip "set SOCKET_PROXY_E2E=1 to run (CI runs it)"
    command -v yq >/dev/null || {
        printf 'Required tool missing: yq\n' >&2
        return 1
    }

    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../../.." && pwd)"
    CLI="$(command -v docker || command -v podman || true)"
    [[ -n "${CLI}" ]] || {
        printf 'docker or podman is required\n' >&2
        return 1
    }
    SOCKET=/var/run/docker.sock
    if [[ "${CLI}" == */podman ]]; then
        SOCKET="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/podman/podman.sock"
    fi
    PREFIX="socket-proxy-e2e-$$"
    export REPO_ROOT CLI SOCKET PREFIX

    local app
    for app in homepage dozzle gatus traefik vector; do
        start_proxy "${app}" "${PREFIX}-${app}"
    done
    for app in homepage dozzle gatus traefik vector; do
        wait_ready "${PREFIX}-${app}"
    done
}

teardown_file() {
    [[ -n "${PREFIX:-}" ]] || return 0
    local app
    for app in homepage dozzle gatus traefik vector homepage-broken; do
        "${CLI}" rm -f "${PREFIX}-${app}" >/dev/null 2>&1 || true
    done
}

setup() {
    load '../../libs/bats-support/load'
    load '../../libs/bats-assert/load'
}

# Runs <app>-docker-proxy as Compose defines it. Extra arguments go to the
# runtime before the image. Compose writes a literal $ as $$.
start_proxy() {
    local app="$1" name="$2"
    shift 2
    local compose="${REPO_ROOT}/services/${app}/compose.yaml" service="${app}-docker-proxy"
    local image count i part env
    local -a args=(run -d --name "${name}" --read-only --tmpfs /run -v "${SOCKET}:/var/run/docker.sock:ro" "$@")
    local -a entry=()
    image="$(yq -r ".services.\"${service}\".image" "${compose}")"
    while IFS= read -r env; do
        args+=(-e "${env}")
    done < <(yq -r ".services.\"${service}\".environment[]" "${compose}")
    count="$(yq -r ".services.\"${service}\".entrypoint // [] | length" "${compose}")"
    for ((i = 0; i < count; i++)); do
        part="$(yq -r ".services.\"${service}\".entrypoint[${i}]" "${compose}")"
        entry+=("${part//\$\$/\$}")
    done
    if ((count > 0)); then
        args+=(--entrypoint "${entry[0]}" "${image}" "${entry[@]:1}")
    else
        args+=("${image}")
    fi
    "${CLI}" "${args[@]}" >/dev/null
}

wait_ready() {
    local deadline=$((SECONDS + 30))
    while ((SECONDS < deadline)); do
        "${CLI}" exec "$1" wget -q --spider http://127.0.0.1:2375/_ping 2>/dev/null && return 0
        sleep 1
    done
    "${CLI}" logs "$1" >&2 || true
    return 1
}

# HTTP status of a request made from inside the proxy container.
status() {
    local app="$1" method="$2" path="$3"
    local -a post=()
    [[ "${method}" == POST ]] && post=(--post-data '')
    "${CLI}" exec "${PREFIX}-${app}" wget -S -T 10 -O /dev/null "${post[@]}" "http://127.0.0.1:2375${path}" 2>&1 |
        grep -oE 'HTTP/1\.[01] [0-9]{3}' | tail -n 1 | cut -d ' ' -f 2
}

# check <app> allow|deny <path>...: allow means any status but 403, deny
# means 403. A "POST " prefix sends a POST; {id} is the proxy's own container.
check() {
    local app="$1" expect="$2" id path method code
    shift 2
    id="$("${CLI}" inspect -f '{{.Id}}' "${PREFIX}-${app}")"
    for path in "$@"; do
        method=GET
        if [[ "${path}" == "POST "* ]]; then
            method=POST
            path="${path#POST }"
        fi
        path="${path//\{id\}/${id}}"
        code="$(status "${app}" "${method}" "${path}")"
        if [[ "${expect}" == allow && (-z "${code}" || "${code}" == 403) ]] ||
            [[ "${expect}" == deny && "${code}" != 403 ]]; then
            printf '%s-docker-proxy: %s %s returned %s, expected %s\n' \
                "${app}" "${method}" "${path}" "${code:-nothing}" "${expect}" >&2
            return 1
        fi
    done
}

@test "homepage: lists containers and reads stats, but cannot inspect" {
    check homepage allow /_ping '/containers/json?all=true' '/v1.51/containers/json?all=true' \
        '/containers/{id}/stats?stream=false'
    check homepage deny '/containers/{id}/json' '/v1.51/containers/{id}/json' \
        '/containers/{id}/logs?stdout=1&tail=1' '/events?since=0&until=1' /version /info /images/json \
        /system/df 'POST /containers/{id}/stop'
}

@test "homepage: the proxy does not start if the template changes shape" {
    "${CLI}" cp "${PREFIX}-homepage:/templates/haproxy.cfg" "${BATS_TEST_TMPDIR}/haproxy.cfg"
    sed -i 's/^    bind @@BIND_PROTO@@$/    bind @@BIND_PROTO@@ # moved/' "${BATS_TEST_TMPDIR}/haproxy.cfg"
    start_proxy homepage "${PREFIX}-homepage-broken" \
        -v "${BATS_TEST_TMPDIR}/haproxy.cfg:/templates/haproxy.cfg:ro,z"
    run timeout 60 "${CLI}" wait "${PREFIX}-homepage-broken"
    assert_success
    refute_output 0
}

@test "dozzle: reads containers, logs, stats, events, networks and disk usage" {
    check dozzle allow '/containers/json?all=true' '/containers/{id}/json' \
        '/containers/{id}/logs?stdout=1&tail=1' '/containers/{id}/stats?stream=false' \
        '/events?since=0&until=1' /info /networks/bridge \
        '/v1.51/system/df?type=image&type=volume&type=build-cache&verbose=1'
    check dozzle deny /images/json /volumes '/containers/{id}/top' 'POST /containers/{id}/restart' \
        'POST /system/prune'
}

@test "gatus: lists, inspects and follows events only" {
    check gatus allow /containers/json '/containers/{id}/json' '/events?since=0&until=1'
    check gatus deny '/containers/{id}/logs?stdout=1&tail=1' /info /system/df /networks/bridge
}

@test "traefik: lists, inspects and follows events only" {
    check traefik allow /containers/json '/containers/{id}/json' '/events?since=0&until=1' /version
    check traefik deny '/containers/{id}/logs?stdout=1&tail=1' /info /system/df /networks/bridge
}

@test "vector: lists, inspects, reads logs and events" {
    check vector allow /containers/json '/containers/{id}/json' '/containers/{id}/logs?stdout=1&tail=1' \
        '/events?since=0&until=1' /info /version
    check vector deny /system/df /networks/bridge /images/json
}
