#!/usr/bin/env bats
# Tests for tests/host/run.sh, the by-hand host test runner. docker and zfs are
# mocked; nothing here touches a real daemon or pool.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    [ -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ] || bash "${REPO_ROOT}/tests/setup_libs.sh"
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"

    # A minimal clean checkout: the runner plus scenarios written per test.
    FAKE="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${FAKE}/tests/host/ok" "${FAKE}/bin" "${BATS_TEST_TMPDIR}/tmp"
    cp "${REPO_ROOT}/tests/host/run.sh" "${FAKE}/tests/host/run.sh"
    RUN="${FAKE}/tests/host/run.sh"
    cat >"${FAKE}/tests/host/ok/scenario.sh" <<'SH'
#!/bin/bash
echo "hosttest-image docker.io/library/example:1.0"
echo "foreign env: $(env | grep -cvE '^(PATH|HOME|PWD|SHLVL|_|HOSTTEST_[A-Z_]+)=' || true)"
echo "hosttest-step only PASS"
SH

    export MOCK_CALLS="${BATS_TEST_TMPDIR}/calls"
    export HOSTTEST_TMP="${BATS_TEST_TMPDIR}/tmp"
    : >"${MOCK_CALLS}"
    cat >"${FAKE}/bin/docker" <<'MOCK'
#!/bin/bash
echo "docker $*" >>"${MOCK_CALLS}"
case "$1 ${2:-}" in
"ps "*)
    [ ! -e "${MOCK_DOCKER_FAIL_FLAG:-/nonexistent}" ] || exit 1
    [ -z "${MOCK_DOCKER_IDS:-}" ] || echo "${MOCK_DOCKER_IDS}"
    ;;
"network ls") [ -z "${MOCK_DOCKER_IDS:-}" ] || echo "${MOCK_DOCKER_IDS}" ;;
"version "*) echo 27.0.0 ;;
"context show") echo default ;;
*) ;;
esac
MOCK
    chmod +x "${FAKE}/bin/docker"
    export PATH="${FAKE}/bin:${PATH}"
}

add_zfs_mock() {
    cat >"${FAKE}/bin/zfs" <<'MOCK'
#!/bin/bash
echo "zfs $*" >>"${MOCK_CALLS}"
[ "$1" != get ] || echo "${MOCK_ZFS_VALUE:--}"
MOCK
    chmod +x "${FAKE}/bin/zfs"
}

@test "run.sh check: the committed scenarios pass the isolation check" {
    run bash "${REPO_ROOT}/tests/host/run.sh" check
    assert_success
    assert_output --partial "isolation check passed"
}

@test "run.sh check: rejects published ports, Traefik labels and the Docker socket" {
    mkdir -p "${FAKE}/tests/host/bad"
    cat >"${FAKE}/tests/host/bad/compose.yaml" <<'YAML'
services:
  web:
    ports:
      - "8080:80"
    labels:
      - traefik.enable=true
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
YAML
    run bash "${RUN}" check
    assert_failure 1
    assert_output --partial "ports:"
    assert_output --partial "traefik.enable=true"
    assert_output --partial "docker.sock"
}

@test "run.sh check: rejects mapping-form Traefik and dccd labels" {
    mkdir -p "${FAKE}/tests/host/bad"
    cat >"${FAKE}/tests/host/bad/compose.yaml" <<'YAML'
services:
  web:
    labels:
      traefik.enable: true
      "dccd.backup-jobs": "01"
YAML
    run bash "${RUN}" check
    assert_failure 1
    assert_output --partial "traefik.enable: true"
    assert_output --partial "dccd.backup-jobs"
}

@test "run.sh run: refuses a non-default Docker endpoint" {
    DOCKER_HOST=tcp://192.0.2.1:2375 run bash "${RUN}" run ok --yes
    assert_failure 2
    assert_output --partial "local default Docker daemon"
}

@test "run.sh run: without --yes is a dry run that creates nothing" {
    run bash "${RUN}" run ok
    assert_success
    assert_output --partial "dry run; add --yes"
    refute_output --partial "=== hosttest"
    run grep -E 'docker (run|create|network create)' "${MOCK_CALLS}"
    assert_failure
    run find "${HOSTTEST_TMP}" -mindepth 1
    assert_output ""
}

@test "run.sh run: refuses a checkout with decrypted secrets" {
    mkdir -p "${FAKE}/services/app"
    touch "${FAKE}/services/app/.env"
    run bash "${RUN}" run ok --yes
    assert_failure 2
    assert_output --partial "decrypted secrets"
}

@test "run.sh run: refuses an invalid scenario name" {
    run bash "${RUN}" run ../ok --yes
    assert_failure 2
    assert_output --partial "invalid scenario name"
}

@test "run.sh run: refuses while leftovers from an earlier run exist" {
    MOCK_DOCKER_IDS=abc123 run bash "${RUN}" run ok --yes
    assert_failure 2
    assert_output --partial "leftovers from an earlier run"
}

@test "run.sh run: refuses a ZFS parent the owner has not marked" {
    add_zfs_mock
    run bash "${RUN}" run ok --yes --zfs tank/scratch
    assert_failure 2
    assert_output --partial "zfs set org.devsecninja:hosttest-parent=on tank/scratch"
    run grep 'zfs create' "${MOCK_CALLS}"
    assert_failure
}

@test "run.sh run: a passing scenario inherits no environment and is cleaned up" {
    SOPS_AGE_KEY_FILE=/root/age.key GH_TOKEN=x run bash "${RUN}" run ok --yes
    assert_success
    assert_output --partial "foreign env: 0"
    assert_output --partial "images:   docker.io/library/example:1.0"
    assert_output --partial "steps:    only PASS"
    assert_output --regexp "result:   PASS \([0-9]+s\)"
    assert_output --partial "cleanup:  ok, 0 leftovers"
    run find "${HOSTTEST_TMP}" -mindepth 1
    assert_output ""
}

@test "run.sh run: TERM stops the scenario itself before cleaning up" {
    local marker="${BATS_TEST_TMPDIR}/scenario-got-term" out="${BATS_TEST_TMPDIR}/out" pid rc=0 attempts=0
    cat >"${FAKE}/tests/host/ok/scenario.sh" <<SH
#!/bin/bash
trap 'touch "${marker}"; exit 143' TERM
echo started
sleep 30 &
wait
SH
    bash "${RUN}" run ok --yes >"${out}" 2>&1 &
    pid=$!
    until grep -qs started "${HOSTTEST_TMP}"/hosttest-*/run.log; do
        attempts=$((attempts + 1))
        [ "${attempts}" -lt 50 ] || fail "the scenario never started"
        sleep 0.2
    done
    kill -TERM "${pid}"
    wait "${pid}" || rc=$?
    [ "${rc}" -eq 1 ]
    [ -f "${marker}" ] || fail "the scenario did not receive TERM"
    run cat "${out}"
    assert_output --partial "result:   FAIL (interrupted)"
    assert_output --partial "cleanup:  ok, 0 leftovers"
}

@test "run.sh run: a failing scenario reports FAIL with the log tail" {
    printf '#!/bin/bash\necho "hosttest-step only FAIL"\necho "boom"\nexit 3\n' >"${FAKE}/tests/host/ok/scenario.sh"
    run bash "${RUN}" run ok --yes
    assert_failure 1
    assert_output --partial "result:   FAIL"
    assert_output --partial "last 30 log lines:"
    assert_output --partial "boom"
    assert_output --partial "cleanup:  ok, 0 leftovers"
}

@test "run.sh clean: never removes directories the runner did not create" {
    mkdir -p "${HOSTTEST_TMP}/hosttest-1TrashTZ-not-a-run" "${HOSTTEST_TMP}/hosttest-20261201T120000Z-abcd"
    run bash "${RUN}" clean --yes
    assert_success
    assert_output "hosttest: no leftovers"
    [ -d "${HOSTTEST_TMP}/hosttest-1TrashTZ-not-a-run" ]
    [ -d "${HOSTTEST_TMP}/hosttest-20261201T120000Z-abcd" ]
}

@test "run.sh run: a failed leftover query is reported as FAILED, never as clean" {
    export MOCK_DOCKER_FAIL_FLAG="${BATS_TEST_TMPDIR}/docker-down"
    printf '#!/bin/bash\necho "hosttest-step only PASS"\ntouch "%s"\n' "${MOCK_DOCKER_FAIL_FLAG}" \
        >"${FAKE}/tests/host/ok/scenario.sh"
    run bash "${RUN}" run ok --yes
    assert_failure 1
    assert_output --regexp "result:   PASS \([0-9]+s\)"
    assert_output --partial "cleanup:  FAILED, unknown leftovers"
}

@test "run.sh clean: without --yes only lists leftovers" {
    MOCK_DOCKER_IDS=abc123 run bash "${RUN}" clean
    assert_success
    assert_output --partial "container	abc123"
    assert_output --partial "dry run; add --yes"
    run grep -E 'docker (rm|network rm)' "${MOCK_CALLS}"
    assert_failure
}
