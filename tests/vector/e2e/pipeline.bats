#!/usr/bin/env bats
# Opt-in E2E (see helpers.bash): runs Vector's own unit tests
# (tests/vector/*.vector-test.yaml) against the Docker log and journal
# pipelines in services/vector/config with `vector test`.

setup() {
    load '../../libs/bats-support/load'
    load '../../libs/bats-assert/load'
    load 'helpers'

    vector_e2e_enabled || skip "set VECTOR_E2E=1 to run (CI runs it)"
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../../.." && pwd)"
    CLI="$(vector_e2e_cli)"
    [[ -n "${CLI}" ]] || fail "docker or podman is required"
}

@test "Vector unit tests pass against the real Docker log pipeline" {
    run "${CLI}" run --rm -e HOSTNAME_OVERRIDE=svlnas \
        -v "${REPO_ROOT}/services/vector/config:/config:ro" \
        -v "${REPO_ROOT}/tests/vector:/tests:ro" \
        "${VECTOR_TEST_IMAGE}" test /config/vector.yaml /tests/docker.vector-test.yaml
    assert_success
    refute_output --partial 'failed'
    assert_output --partial 'warehouse containers on TrueNAS never reach the store ... passed'
    assert_output --partial 'a socket-proxy 403 denial is kept ... passed'
    [[ "$(grep -c ' \.\.\. passed$' <<<"${output}")" -eq 21 ]] || fail "expected 21 passed cases: ${output}"
}

@test "Vector unit tests pass against the real per-container metrics pipeline" {
    run "${CLI}" run --rm -e HOSTNAME_OVERRIDE=svlnas \
        -v "${REPO_ROOT}/services/vector/config:/config:ro" \
        -v "${REPO_ROOT}/tests/vector:/tests:ro" \
        "${VECTOR_TEST_IMAGE}" test /config/vector.yaml /tests/containers.vector-test.yaml
    assert_success
    refute_output --partial 'failed'
    assert_output --partial 'the docker parent cgroup is dropped ... passed'
    assert_output --partial 'a listed container becomes an info metric with its name and Compose labels ... passed'
    [[ "$(grep -c ' \.\.\. passed$' <<<"${output}")" -eq 8 ]] || fail "expected 8 passed cases: ${output}"
}

@test "Vector unit tests pass against the real journal pipeline" {
    run "${CLI}" run --rm -e HOSTNAME_OVERRIDE=svlnas \
        -v "${REPO_ROOT}/services/vector/config:/config:ro" \
        -v "${REPO_ROOT}/tests/vector:/tests:ro" \
        "${VECTOR_TEST_IMAGE}" test /config/journal.yaml /tests/journal.vector-test.yaml
    assert_success
    refute_output --partial 'failed'
    assert_output --partial 'a truncated runenv array fails closed ... passed'
    assert_output --partial 'kernel veth and bridge-port churn is dropped ... passed'
    assert_output --partial 'a veth line with extra text is kept ... passed'
    assert_output --partial 'a storage-report summary line about the Docker dataset is kept ... passed'
    [[ "$(grep -c ' \.\.\. passed$' <<<"${output}")" -eq 16 ]] || fail "expected 16 passed cases: ${output}"
}

@test "Vector unit tests pass against the real TrueNAS syslog pipeline" {
    run "${CLI}" run --rm -e HOSTNAME_OVERRIDE=svlnas \
        -v "${REPO_ROOT}/services/vector/config:/config:ro" \
        -v "${REPO_ROOT}/tests/vector:/tests:ro" \
        "${VECTOR_TEST_IMAGE}" test /config/syslog.yaml /tests/syslog.vector-test.yaml
    assert_success
    refute_output --partial 'failed'
    assert_output --partial 'sudo and Linux audit records are dropped ... passed'
    assert_output --partial 'an Invalid API key AUTHENTICATION event keeps no part of the key ... passed'
    [[ "$(grep -c ' \.\.\. passed$' <<<"${output}")" -eq 45 ]] || fail "expected 45 passed cases: ${output}"
}
