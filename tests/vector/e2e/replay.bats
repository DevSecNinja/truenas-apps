#!/usr/bin/env bats
# Opt-in E2E (see helpers.bash). After any Docker log stream error, Vector
# 0.64's docker_logs re-reads the container from Vector's own start time, not
# from the last line it shipped. This runs the real pipeline against the real
# socket proxy, restarts the proxy and lets HAProxy's idle timeout (1 minute
# here, 10 by default) cut a quiet container's stream. Every line must still
# be shipped exactly once and none may be lost.

setup_file() {
    load 'helpers'
    vector_e2e_enabled || skip "set VECTOR_E2E=1 to run (CI runs it)"

    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../../.." && pwd)"
    CLI="$(vector_e2e_cli)"
    [[ -n "${CLI}" ]] || {
        printf 'docker or podman is required\n' >&2
        return 1
    }
    local compose="${REPO_ROOT}/services/vector/compose.yaml" proxy_image busybox_image socket
    proxy_image="$(grep -oE 'docker\.io/linuxserver/socket-proxy:[^[:space:]]+' "${compose}")"
    busybox_image="$(grep -oE 'docker\.io/library/busybox:[^[:space:]]+' "${compose}")"
    socket=/var/run/docker.sock
    if [[ "${CLI}" == */podman ]]; then
        socket="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/podman/podman.sock"
    fi

    PREFIX="vector-e2e-$$"
    export CLI PREFIX
    mkdir -p "${BATS_FILE_TMPDIR}/config"
    # The real pipeline with a short retry, only this test's containers, and
    # stdout instead of VictoriaLogs.
    sed -e 's/^    retry_backoff_secs: 60$/    retry_backoff_secs: 2\n    include_labels:\n      - vector-e2e='"${PREFIX}"'/' \
        -e '/^sinks:$/,$d' "${REPO_ROOT}/services/vector/config/vector.yaml" >"${BATS_FILE_TMPDIR}/config/vector.yaml"
    printf 'sinks:\n  out:\n    type: console\n    inputs:\n      - docker_out\n    encoding:\n      codec: json\n' \
        >>"${BATS_FILE_TMPDIR}/config/vector.yaml"
    grep -q "vector-e2e=${PREFIX}" "${BATS_FILE_TMPDIR}/config/vector.yaml"

    "${CLI}" network create "${PREFIX}" >/dev/null
    "${CLI}" run -d --name "${PREFIX}-proxy" --network "${PREFIX}" --network-alias vector-docker-proxy \
        -e TIMEOUT_CLIENT=1 -e TIMEOUT_SERVER=1 -e CONTAINERS=1 -e EVENTS=1 -e INFO=1 -e PING=1 \
        -e VERSION=1 -e ALLOW_LOGS=1 -e POST=0 --tmpfs /run \
        -v "${socket}:/var/run/docker.sock:ro" "${proxy_image}" >/dev/null
    sleep 3
    "${CLI}" run -d --name "${PREFIX}-vector" --network "${PREFIX}" --hostname vector \
        -e HOSTNAME_OVERRIDE=svlnas -v "${BATS_FILE_TMPDIR}/config:/etc/vector:ro,z" \
        --tmpfs /var/lib/vector "${VECTOR_TEST_IMAGE}" --config /etc/vector/vector.yaml >/dev/null
    sleep 5
    "${CLI}" run -d --name "${PREFIX}-chatter" --label "vector-e2e=${PREFIX}" "${busybox_image}" \
        sh -c 'i=0; while :; do i=$((i + 1)); echo "chatter-$i"; sleep 0.5; done' >/dev/null
    "${CLI}" run -d --name "${PREFIX}-quiet" --label "vector-e2e=${PREFIX}" "${busybox_image}" \
        sh -c 'sleep 5; echo quiet-1; echo quiet-2; echo quiet-3; exec sleep 100000' \
        >"${BATS_FILE_TMPDIR}/quiet_id"

    sleep 20
    "${CLI}" restart -t 1 "${PREFIX}-proxy" >/dev/null
    date -u +%s >"${BATS_FILE_TMPDIR}/restarted_at"
    # Vector re-watches the quiet container a few seconds after the restart.
    # That stream then stays idle, so HAProxy cuts it about a minute later and
    # Vector re-reads the container a second time. Wait up to 150 seconds for
    # that second re-watch, then 10 more for its replay to pass the pipeline.
    local quiet_id restarted_at deadline=$((SECONDS + 150))
    quiet_id="$(head -c 12 "${BATS_FILE_TMPDIR}/quiet_id")"
    restarted_at="$(cat "${BATS_FILE_TMPDIR}/restarted_at")"
    while ((SECONDS < deadline)); do
        "${CLI}" logs --since "$((restarted_at + 45))" "${PREFIX}-vector" 2>&1 >/dev/null |
            grep 'Started watching for container logs' | grep -qF "${quiet_id}" && break
        sleep 5
    done
    sleep 10

    "${CLI}" logs "${PREFIX}-vector" >"${BATS_FILE_TMPDIR}/shipped.json" 2>"${BATS_FILE_TMPDIR}/vector.log"
}

teardown_file() {
    [[ -n "${PREFIX:-}" ]] || return 0
    "${CLI}" rm -f "${PREFIX}-chatter" "${PREFIX}-quiet" "${PREFIX}-vector" "${PREFIX}-proxy" >/dev/null 2>&1 || true
    "${CLI}" network rm "${PREFIX}" >/dev/null 2>&1 || true
}

setup() {
    load '../../libs/bats-support/load'
    load '../../libs/bats-assert/load'
}

shipped() {
    grep -oE '"message":"'"$1"'-[0-9]+"' "${BATS_FILE_TMPDIR}/shipped.json" | sed -E 's/.*-([0-9]+)"$/\1/'
}

# Times (epoch seconds) at which Vector started watching a log stream, for
# the container ID prefix given as $1 (default: any container). Vector logs
# this line at most once per 10 seconds, so watches of several containers at
# the same moment show up as one.
watches() {
    local line
    grep 'Started watching for container logs' "${BATS_FILE_TMPDIR}/vector.log" | grep -F "${1:-}" |
        while IFS= read -r line; do
            date -u -d "${line%% *}" +%s
        done
}

quiet_watches() {
    watches "$(head -c 12 "${BATS_FILE_TMPDIR}/quiet_id")"
}

@test "the proxy restart broke the log streams" {
    local restarted_at
    restarted_at="$(cat "${BATS_FILE_TMPDIR}/restarted_at")"
    run watches
    assert_success
    [[ "$(awk -v r="${restarted_at}" '$1 >= r - 5 && $1 < r + 30' <<<"${output}" | wc -l)" -ge 1 ]] ||
        fail "no re-watch after the proxy restart at ${restarted_at}: ${output}"
}

@test "the idle timeout later broke the quiet container's stream again" {
    local restarted_at
    restarted_at="$(cat "${BATS_FILE_TMPDIR}/restarted_at")"
    run quiet_watches
    assert_success
    # Only HAProxy's 1-minute idle timeout re-watches it 45 seconds or more
    # after the restart: the container logs nothing after its first 3 lines.
    [[ "$(awk -v r="${restarted_at}" '$1 >= r + 45' <<<"${output}" | wc -l)" -ge 1 ]] ||
        fail "no idle-timeout re-watch after ${restarted_at}: ${output} $(cat "${BATS_FILE_TMPDIR}/vector.log")"
}

@test "no line is shipped twice" {
    run bash -c "grep -oE '\"message\":\"(chatter|quiet)-[0-9]+\"' '${BATS_FILE_TMPDIR}/shipped.json' | sort | uniq -d"
    assert_success
    assert_output ''
}

@test "no line is lost: the chatter sequence has no gaps and the quiet lines arrive once" {
    local count last
    count="$(shipped chatter | wc -l)"
    last="$(shipped chatter | sort -n | tail -n 1)"
    ((count >= 150)) || fail "only ${count} chatter lines shipped"
    [[ "$(shipped chatter | sort -n | head -n 1)" -eq 1 ]]
    [[ "${count}" -eq "${last}" ]] || fail "${count} lines shipped but the last is chatter-${last}"
    run shipped quiet
    assert_output $'1\n2\n3'
}
