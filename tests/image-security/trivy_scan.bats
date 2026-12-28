#!/usr/bin/env bats
# Tests for scripts/gha-trivy-image-scan.sh with a fake mise standing in for
# Trivy: registry rate-limit retries, fail-closed SARIF output and the scope of
# the DHI VEX GitHub token. The images live only in a temporary services/
# tree, so Renovate never looks them up.

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPT="${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
    WORK="$(mktemp -d "${BATS_TMPDIR}/scan.XXXXXX")"
    mkdir -p "${WORK}/bin" "${WORK}/services/app"
    cp "${BATS_TEST_DIRNAME}/fixtures/scan/fake-mise.bash" "${WORK}/bin/mise"
    printf '#!/bin/bash\ncat >/dev/null\n' >"${WORK}/bin/docker"
    chmod +x "${WORK}/bin/mise" "${WORK}/bin/docker"
    printf -- '---\nservices:\n  app:\n    image: ghcr.io/example/app:1\n' >"${WORK}/services/app/compose.yaml"
    export PATH="${WORK}/bin:${PATH}"
    export FAKE_MISE_LOG="${WORK}/mise.log" TRIVY_CACHE_DIR="${WORK}/cache"
    export TRIVY_RATE_LIMIT_BACKOFF=0 GITHUB_STEP_SUMMARY="${WORK}/summary.md"
    unset FAKE_TRIVY_ERROR FAKE_TRIVY_RATE_LIMITS TRIVY_RATE_LIMIT_RETRIES GITHUB_TOKEN \
        DHI_VEX_GITHUB_TOKEN DOCKERHUB_USERNAME DOCKERHUB_TOKEN IMAGE_RISK_REPORT
    cd "${WORK}"
}

teardown() {
    rm -rf "${WORK}"
}

scan_calls() {
    grep -c ' image ' "${FAKE_MISE_LOG}"
}

@test "a rate-limited scan is retried and then succeeds" {
    export FAKE_TRIVY_RATE_LIMITS=2
    run bash "${SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "$(scan_calls)" -eq 3 ]
    [[ "${output}" == *"retry 2 of 3"* ]]
    [ -f sarif-output/trivy-images.sarif ]
}

@test "a rate limit that outlasts the retries fails closed" {
    export FAKE_TRIVY_RATE_LIMITS=10 TRIVY_RATE_LIMIT_RETRIES=2
    run bash "${SCRIPT}"
    [ "${status}" -eq 1 ]
    [ "$(scan_calls)" -eq 3 ]
    [[ "${output}" == *"1 image scan(s) failed"* ]]
    [ ! -f sarif-output/trivy-images.sarif ]
}

@test "other scan errors are not retried" {
    export FAKE_TRIVY_ERROR="unable to find the specified image"
    run bash "${SCRIPT}"
    [ "${status}" -eq 1 ]
    [ "$(scan_calls)" -eq 1 ]
    [ ! -f sarif-output/trivy-images.sarif ]
}

@test "only the DHI VEX download gets the GitHub token" {
    printf '    image: dhi.io/redis:8\n' >>"${WORK}/services/app/compose.yaml"
    export DOCKERHUB_USERNAME=user DOCKERHUB_TOKEN=hub DHI_VEX_GITHUB_TOKEN=gh-token
    run bash "${SCRIPT}"
    # The fake download writes no index.json, so the dhi.io scan fails closed.
    [ "${status}" -eq 1 ]
    grep -qx 'gh-token | exec -- env XDG_DATA_HOME=.* trivy vex repo download' "${FAKE_MISE_LOG}"
    [ "$(grep -c '^gh-token ' "${FAKE_MISE_LOG}")" -eq 1 ]
    grep -q '^none | exec -- trivy image .* ghcr.io/example/app:1$' "${FAKE_MISE_LOG}"
}
