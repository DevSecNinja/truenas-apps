#!/usr/bin/env bats
# Every Docker network this repository defines is IPv4-only. The TrueNAS
# daemon otherwise adds an IPv6 subnet, a client that prefers the AAAA answer
# arrives from an fdd0:: address, and IPv4 ClientIP or allowlist rules stop
# matching (Dawarich -> TREK returned 404 this way). Offline: no daemon.

setup_file() {
    command -v yq >/dev/null || {
        printf 'Required tool missing: yq\n' >&2
        return 1
    }
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'

    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
}

@test "every network a compose file defines sets enable_ipv6: false" {
    local file name value checked=0
    local -a offenders=()
    for file in "${REPO_ROOT}"/services/*/compose*.yaml; do
        while IFS=$'\t' read -r name value; do
            [ -n "${name}" ] || continue
            checked=$((checked + 1))
            if [ "${value}" != "false" ]; then
                offenders+=("${file#"${REPO_ROOT}"/}: ${name} (enable_ipv6=${value})")
            fi
        done < <(yq -r '(.networks // {}) | to_entries[] |
            select((.value.external // false) != true) |
            [.key, ((.value // {}) | .enable_ipv6 | tostring)] | @tsv' "${file}")
    done
    if [ "${#offenders[@]}" -gt 0 ]; then
        fail "not IPv4-only:$(printf '\n  %s' "${offenders[@]}")"
    fi
    # Non-vacuous: the repository defines dozens of networks.
    [ "${checked}" -ge 50 ] || fail "only ${checked} networks checked"
}

@test "every stack that uses the implicit default network declares it IPv4-only" {
    local file
    local -a offenders=()
    for file in "${REPO_ROOT}"/services/*/compose.yaml; do
        run yq -r '[.services[] | select(.networks == null and .network_mode == null)] | length' "${file}"
        assert_success
        [ "${output}" -gt 0 ] || continue
        run yq -r '.networks.default.enable_ipv6 | tostring' "${file}"
        [ "${output}" = "false" ] || offenders+=("${file#"${REPO_ROOT}"/}")
    done
    if [ "${#offenders[@]}" -gt 0 ]; then
        fail "default network not IPv4-only:$(printf '\n  %s' "${offenders[@]}")"
    fi
}
