#!/usr/bin/env bats

setup() {
    SCRIPT="${BATS_TEST_DIRNAME}/../../scripts/lefthook-bats.sh"
}

@test "a single service change selects only its test directory" {
    run "${SCRIPT}" --print services/pocket-id/compose.yaml
    [ "${status}" -eq 0 ]
    [ "${output}" = "tests/pocket-id" ]
}

@test "several areas select each directory once" {
    run "${SCRIPT}" --print tests/immich/a.bats services/immich/compose.yaml scripts/dccd.sh
    [ "${status}" -eq 0 ]
    [ "${output}" = $'tests/dccd/unit\ntests/immich' ]
}

@test "shared scripts fall back to the full suite" {
    run "${SCRIPT}" --print scripts/sops-common.sh tests/immich/a.bats
    [ "${status}" -eq 0 ]
    [ "$(printf '%s\n' "${output}" | wc -l)" -eq 9 ]
}

@test "unknown paths fall back to the full suite" {
    run "${SCRIPT}" --print tests/setup_libs.sh
    [ "${status}" -eq 0 ]
    [ "$(printf '%s\n' "${output}" | wc -l)" -eq 9 ]
}

@test "changes covered by other hooks select nothing" {
    run "${SCRIPT}" --print scripts/lefthook-bats.sh
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "server compose overrides also select the dccd unit suite" {
    run "${SCRIPT}" --print services/traefik-forward-auth/compose.svlazext.yaml services/alloy/compose.svlazext.yaml
    [ "${status}" -eq 0 ]
    [ "${output}" = $'tests/dccd/unit\ntests/traefik-forward-auth' ]
}

@test "the Outline compose file selects the OpenClaw gateway tests" {
    run "${SCRIPT}" --print services/outline/compose.yaml
    [ "${status}" -eq 0 ]
    [ "${output}" = "tests/openclaw" ]
}
