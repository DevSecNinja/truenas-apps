#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPT="${REPO_ROOT}/scripts/lefthook-bats.sh"
    FULL_SUITE="$("${SCRIPT}" --print some/unknown/path)"
}

@test "a single service change selects only its test directory" {
    run "${SCRIPT}" --print services/pocket-id/config/verify-backup.sh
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
    [ "$(printf '%s\n' "${output}" | wc -l)" -eq 6 ]
}

@test "unknown paths fall back to the full suite" {
    [ "$(printf '%s\n' "${FULL_SUITE}" | wc -l)" -eq 6 ]
}

@test "changes covered by other hooks select nothing" {
    run "${SCRIPT}" --print scripts/lefthook-bats.sh
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "#1317: the DCCD diagnostics helper also selects the Pocket ID tests" {
    run "${SCRIPT}" --print tests/dccd/helpers/diagnostics.bash
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FULL_SUITE}" ]
}

@test "#1317: Compose-only changes select the Compose image discovery test" {
    [ -f "${REPO_ROOT}/tests/dccd/unit/compose_image_discovery.bats" ]

    run "${SCRIPT}" --print services/pocket-id/compose.yaml
    [ "${status}" -eq 0 ]
    [ "${output}" = $'tests/dccd/unit/compose_image_discovery.bats\ntests/pocket-id' ]

    run "${SCRIPT}" --print services/gatus/compose.yaml
    [ "${status}" -eq 0 ]
    [ "${output}" = "tests/dccd/unit/compose_image_discovery.bats" ]

    run "${SCRIPT}" --print services/karakeep/compose.yaml services/immich/compose.yaml
    [ "${status}" -eq 0 ]
    [ "${output}" = $'tests/dccd/unit\ntests/immich' ]
}

@test "Compose changes select the tests that read that Compose file" {
    run "${SCRIPT}" --print services/traefik/compose.yaml
    [ "${status}" -eq 0 ]
    [ "${output}" = $'tests/dccd/unit/compose_image_discovery.bats\ntests/immich\ntests/pocket-id' ]

    run "${SCRIPT}" --print services/adguard/compose.yaml
    [ "${status}" -eq 0 ]
    [ "${output}" = $'tests/dccd/unit\ntests/pocket-id' ]
}

@test "every shared test helper and setup script selects the full suite" {
    local helper helpers
    helpers="$(cd "${REPO_ROOT}" && find tests -path tests/libs -prune -o -path '*/helpers/*' -type f -print)"
    [ -n "${helpers}" ]
    while IFS= read -r helper; do
        run "${SCRIPT}" --print "${helper}"
        [ "${output}" = "${FULL_SUITE}" ] || {
            echo "${helper} does not select the full suite"
            return 1
        }
    done <<<"${helpers}"

    run "${SCRIPT}" --print tests/setup_libs.sh
    [ "${output}" = "${FULL_SUITE}" ]
}

@test "every bats directory is in the full suite or allowlisted" {
    local allowlist=(
        # Covered by other pre-commit hooks.
        tests/workflows
        tests/homepage
        tests/truenas-prep-app/integration
        # Integration, e2e and host tests that only CI runs.
        tests/dccd/integration
        tests/dccd/e2e
        tests/sops-secrets/integration
        tests/trek/integration
        tests/truenas-destroy-app/integration
        tests/host
    )
    local dir dirs known missing=()
    known="$(printf '%s\n' "${FULL_SUITE}" "${allowlist[@]}")"
    while IFS= read -r dir; do
        [ -d "${REPO_ROOT}/${dir}" ] || missing+=("${dir} (listed but missing)")
    done <<<"${known}"

    dirs="$(cd "${REPO_ROOT}" && find tests -path tests/libs -prune -o -name '*.bats' -print | sed 's|/[^/]*$||' | sort -u)"
    [ -n "${dirs}" ]
    while IFS= read -r dir; do
        grep -Fxq -- "${dir}" <<<"${known}" || missing+=("${dir}")
    done <<<"${dirs}"

    [ "${#missing[@]}" -eq 0 ] || {
        printf 'Add to full_suite in scripts/lefthook-bats.sh or to this allowlist: %s\n' "${missing[@]}"
        return 1
    }
}

@test "the bats hook glob covers every service Compose file and shared helper" {
    local globs
    globs="$(yq -p toml -o yaml '.["pre-commit"].commands.bats.glob[]' "${REPO_ROOT}/.lefthook.toml")"
    grep -Fxq 'services/*/compose*.yaml' <<<"${globs}"
    grep -Fxq 'tests/*/helpers/**' <<<"${globs}"
    grep -Fxq 'tests/setup_libs.sh' <<<"${globs}"
}
