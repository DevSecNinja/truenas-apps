#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPT="${REPO_ROOT}/scripts/lefthook-bats.sh"
    FULL_SUITE="$("${SCRIPT}" --print some/unknown/path)"
}

# Each path must be selected. A .bats file also counts as selected when its own
# directory is (bats runs every file in a directory it is given, but does not
# recurse without --recursive, so higher ancestors don't count). Other selected
# paths are allowed.
assert_selects() {
    local path
    for path in "$@"; do
        grep -Fxq -- "${path}" <<<"${output}" && continue
        [[ "${path}" == *.bats ]] && grep -Fxq -- "${path%/*}" <<<"${output}" && continue
        printf 'expected %s in the selection:\n%s\n' "${path}" "${output}"
        return 1
    done
}

assert_skips() {
    local path
    for path in "$@"; do
        if grep -Fxq -- "${path}" <<<"${output}"; then
            printf 'did not expect %s in the selection:\n%s\n' "${path}" "${output}"
            return 1
        fi
    done
}

@test "a single service change selects only its test directory" {
    run "${SCRIPT}" --print services/pocket-id/config/verify-backup.sh
    [ "${status}" -eq 0 ]
    [ "${output}" = "tests/pocket-id" ]
}

@test "several areas select each directory once" {
    run "${SCRIPT}" --print tests/immich/a.bats services/immich/config/x.yaml scripts/dccd.sh
    [ "${status}" -eq 0 ]
    [ "${output}" = $'tests/dccd/unit\ntests/immich' ]
}

@test "shared scripts fall back to the full suite" {
    run "${SCRIPT}" --print scripts/sops-common.sh tests/immich/a.bats
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FULL_SUITE}" ]
}

@test "unknown paths fall back to the full suite" {
    [ "$(printf '%s\n' "${FULL_SUITE}" | wc -l)" -eq 10 ]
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

@test "#1317: Compose-only changes select the tests that check every Compose file" {
    local every_compose=(
        tests/dccd/unit/compose_image_discovery.bats
        tests/traefik/config.bats
        tests/traefik/egress_proxy.bats
        tests/traefik/networks.bats
    )
    local test_file
    for test_file in "${every_compose[@]}"; do
        [ -f "${REPO_ROOT}/${test_file}" ]
    done

    run "${SCRIPT}" --print services/pocket-id/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects "${every_compose[@]}" tests/pocket-id
    assert_skips tests/dccd/unit tests/immich

    run "${SCRIPT}" --print services/gatus/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects "${every_compose[@]}"
    # grep --include='compose*.yaml' scans for exclusive network membership.
    assert_selects tests/openclaw/karakeep-gateway.bats tests/dawarich/compose.bats
    assert_skips tests/pocket-id tests/traefik

    run "${SCRIPT}" --print services/karakeep/compose.yaml services/immich/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/dccd/unit tests/immich tests/openclaw
}

@test "Compose changes select the tests that read that Compose file" {
    run "${SCRIPT}" --print services/traefik/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/immich tests/pocket-id tests/traefik tests/dozzle tests/dawarich tests/airtrail/integration

    run "${SCRIPT}" --print services/adguard/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/dccd/unit tests/pocket-id tests/airtrail/integration
    assert_skips tests/immich
}

@test "a service's other files select the tests that read them" {
    # tests/traefik/config.bats checks the Forward Auth portal config.
    run "${SCRIPT}" --print services/traefik-forward-auth/config/config.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/traefik-forward-auth tests/traefik
    assert_skips tests/pocket-id
}

@test "shared DNS records and the Alloy config select only the tests that read them" {
    run "${SCRIPT}" --print services/adguard/config/unbound/conf.d/a-records.conf
    [ "${status}" -eq 0 ]
    assert_selects tests/pocket-id tests/airtrail/integration
    [ "${output}" != "${FULL_SUITE}" ]

    run "${SCRIPT}" --print services/alloy/config/config.alloy
    [ "${status}" -eq 0 ]
    assert_selects tests/airtrail/integration
    [ "${output}" != "${FULL_SUITE}" ]
}

@test "server compose overrides also select the dccd unit suite" {
    run "${SCRIPT}" --print services/traefik-forward-auth/compose.svlazext.yaml services/alloy/compose.svlazext.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/dccd/unit tests/traefik-forward-auth
}

@test "renamed and new test directories select themselves" {
    local path expected
    while read -r path expected; do
        [ -f "${REPO_ROOT}/${path}" ] || {
            echo "${path} is missing; update this case"
            return 1
        }
        run "${SCRIPT}" --print "${path}"
        [ "${output}" = "${expected}" ] || {
            echo "${path} selected '${output}', expected '${expected}'"
            return 1
        }
    done <<'EOF'
tests/pocket-id/config.bats tests/pocket-id
tests/airtrail/integration/compose.bats tests/airtrail/integration
tests/dozzle/mcp.bats tests/dozzle
tests/dawarich/compose.bats tests/dawarich
tests/traefik/egress_proxy.bats tests/traefik
EOF

    run "${SCRIPT}" --print services/airtrail/config/squid/squid.conf
    [ "${output}" = "tests/airtrail/integration" ]
}

@test "tool pins select the full suite" {
    local pin
    for pin in .mise.toml mise.lock; do
        run "${SCRIPT}" --print "${pin}"
        [ "${output}" = "${FULL_SUITE}" ] || {
            echo "${pin} does not select the full suite"
            return 1
        }
    done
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
        tests/alloy
        tests/trek-export
        tests/image-security
        tests/truenas-prep-app/integration
        tests/host-init
        tests/monitoring
        tests/warehouse
        tests/dns-diagnostics
        tests/repo
        # Integration, e2e and host tests that only CI runs.
        tests/dccd/integration
        tests/dccd/e2e
        tests/warehouse/e2e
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

@test "the bats hook glob covers every service Compose file, shared helper and tool pin" {
    local globs
    globs="$(yq -p toml -o yaml '.["pre-commit"].commands.bats.glob[]' "${REPO_ROOT}/.lefthook.toml")"
    grep -Fxq 'services/*/compose*.yaml' <<<"${globs}"
    grep -Fxq 'tests/*/helpers/**' <<<"${globs}"
    grep -Fxq 'tests/setup_libs.sh' <<<"${globs}"
    grep -Fxq '.mise.toml' <<<"${globs}"
    grep -Fxq 'mise.lock' <<<"${globs}"
    grep -Fxq 'services/airtrail/**' <<<"${globs}"
    grep -Fxq 'tests/airtrail/**' <<<"${globs}"
    grep -Fxq 'services/adguard/config/unbound/**' <<<"${globs}"
    grep -Fxq 'services/alloy/config/config.alloy' <<<"${globs}"
}