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
    [ "$(printf '%s\n' "${output}" | wc -l)" -eq 7 ]
}

@test "unknown paths fall back to the full suite" {
    run "${SCRIPT}" --print tests/setup_libs.sh
    [ "${status}" -eq 0 ]
    [ "$(printf '%s\n' "${output}" | wc -l)" -eq 7 ]
}

@test "changes covered by other hooks select nothing" {
    run "${SCRIPT}" --print scripts/lefthook-bats.sh
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "shared dccd helpers fall back to the full suite" {
    run "${SCRIPT}" --print tests/dccd/helpers/diagnostics.bash
    [ "${status}" -eq 0 ]
    [ "$(printf '%s\n' "${output}" | wc -l)" -eq 7 ]
}
