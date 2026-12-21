#!/usr/bin/env bats
# Opt-in E2E (see helpers.bash): runs Vector's own unit tests
# (tests/vector/*.vector-test.yaml) against services/vector/config/vector.yaml
# with `vector test`.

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
    [[ "$(grep -c ' \.\.\. passed$' <<<"${output}")" -eq 14 ]] || fail "expected 14 passed cases: ${output}"
}