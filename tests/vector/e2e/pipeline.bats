#!/usr/bin/env bats
# Opt-in E2E: runs Vector's own unit tests (tests/vector/*.vector-test.yaml)
# against services/vector/config/vector.yaml with `vector test`. Needs a
# container runtime and pulls a public image, so it runs in the E2E job on
# GitHub Actions, or locally with VECTOR_E2E=1. Never pulls DHI: the upstream
# image is the same Vector release as the deployed dhi.io/vector.

VECTOR_TEST_IMAGE="docker.io/timberio/vector:0.64.0-distroless-libc@sha256:f75f686abdee401e65ea3c09f8d7cb404ee26b06716ff205b83c2835ceba1ad3"

vector_e2e_enabled() {
    [[ "${GITHUB_ACTIONS:-}" == "true" || "${VECTOR_E2E:-}" == "1" ]]
}

setup() {
    load '../../libs/bats-support/load'
    load '../../libs/bats-assert/load'

    vector_e2e_enabled || skip "set VECTOR_E2E=1 to run (CI runs it)"
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../../.." && pwd)"
    CLI="$(command -v docker || command -v podman || true)"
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
    [[ "$(grep -c ' \.\.\. passed$' <<<"${output}")" -eq 11 ]] || fail "expected 11 passed cases: ${output}"
}