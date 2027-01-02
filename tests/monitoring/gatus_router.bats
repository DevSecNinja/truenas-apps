#!/usr/bin/env bats
# gatus-rtr is the unauthenticated status.${DOMAINNAME} router. It may serve
# the status page and read API, never Prometheus /metrics (vmagent scrapes
# that over gatus-metrics), and its only write is the bearer-token external
# endpoint push that scripts/dccd.sh sends.
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    RULE="$(yq -r '.services.gatus.labels[] | select(test("^traefik.http.routers.gatus-rtr.rule=")) | sub("^[^=]+=";"")' \
        "${REPO_ROOT}/services/gatus/compose.yaml")"
}

@test "gatus-rtr keeps /metrics off the public status host in any letter case" {
    # Gatus (fiber) matches paths case-insensitively, so the exclusion must too.
    [[ "${RULE}" == *'(Method(`GET`) || Method(`HEAD`)) && !PathRegexp(`(?i)^/metrics`)'* ]]
}

@test "gatus-rtr allows POST only to the external endpoint push that dccd sends" {
    run grep -o 'Method(`[A-Z]*`)' <<<"${RULE}"
    assert_output "$(printf 'Method(`%s`)\n' GET HEAD POST)"
    [[ "${RULE}" == *'(Method(`POST`) && PathRegexp(`^/api/v1/endpoints/[^/]+/external$`))'* ]]
    # The push path dccd builds must match the allowed pattern.
    grep -q '"${GATUS_URL%/}/api/v1/endpoints/${key}/external?${query}"' "${REPO_ROOT}/scripts/dccd.sh"
}
