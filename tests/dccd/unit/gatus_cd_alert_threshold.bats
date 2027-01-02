#!/usr/bin/env bats
# Guard: one failed CD run, or one missed heartbeat, alerts.
#
# dccd.sh reports every run to the Gatus docker-compose-cd external endpoint,
# and dccd.sh -B turns a failed backup check into a failed run. Gatus fills an
# unset alert failure-threshold from the provider default-alert, or 3 without
# one. The next scheduled run succeeds and resets the failure count, so any
# threshold above 1 hides a single failure.

setup_file() {
    command -v yq >/dev/null || {
        printf 'Required tool missing: yq\n' >&2
        return 1
    }
}

setup() {
    load '../../libs/bats-support/load'
    load '../../libs/bats-assert/load'

    GATUS_CONFIG="$(cd "${BATS_TEST_DIRNAME}/../../.." && pwd)/services/gatus/config/config.yaml"
}

@test "every docker-compose-cd alert triggers on the first failure" {
    run yq -r '
        .alerting as $providers
        | .["external-endpoints"][]
        | select(.name == "docker-compose-cd")
        | .alerts[]
        | select(.enabled != false)
        | .type + " failure-threshold="
            + ((.["failure-threshold"] // $providers[.type]["default-alert"]["failure-threshold"] // 3) | tostring)
    ' "${GATUS_CONFIG}"
    assert_success
    [[ ${#lines[@]} -gt 0 ]] || fail "docker-compose-cd has no enabled alerts"
    local line
    for line in "${lines[@]}"; do
        [[ "${line}" == *" failure-threshold=1" ]] ||
            fail "a single failed CD run would not alert: ${line}"
    done
}

@test "docker-compose-cd heartbeat is 2 to 3 hours and matches the alert description" {
    run yq -r '.["external-endpoints"][] | select(.name == "docker-compose-cd") | .heartbeat.interval' "${GATUS_CONFIG}"
    assert_success
    [[ "${output}" =~ ^([0-9]+)h$ ]] || fail "expected a whole-hour heartbeat, got: ${output}"
    local hours="${BASH_REMATCH[1]}"
    # The hourly run reports every hour, but it exits without a report while
    # the 00:30 nightly run holds the deployment lock. Longer than 3h delays
    # the alert for a stopped DCCD without need.
    ((hours >= 2 && hours <= 3)) || fail "heartbeat ${hours}h is outside 2h to 3h"

    run yq -r '.["external-endpoints"][] | select(.name == "docker-compose-cd") | .alerts[].description' "${GATUS_CONFIG}"
    assert_success
    local description
    for description in "${lines[@]}"; do
        [[ "${description}" == *"in ${hours} hours"* ]] ||
            fail "alert description does not match the ${hours}h heartbeat: ${description}"
    done
}
