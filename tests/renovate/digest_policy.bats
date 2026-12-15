#!/usr/bin/env bats
# Runs the Node source-policy test for digest-only Renovate updates (#1270)
# through the BATS jobs. Offline: no Docker daemon, network or secrets.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    command -v node >/dev/null
}

@test "renovate: digest updates are enabled only for allowlisted publishers" {
    run node --test --test-reporter=tap "${REPO_ROOT}/tests/renovate/digest-policy.test.mjs"
    printf '%s\n' "${output}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"# fail 0"* ]]
    [[ "${output}" == *"# skipped 0"* ]]
}
