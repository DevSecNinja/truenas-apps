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

# Prints "<file>\t<network>\t<identity>\t<subnet>" for every IPAM subnet a
# compose file under $1/services claims. A network with name: is that one
# network wherever it is declared. An override that omits name: inherits it
# from the app's compose.yaml. Without any name:, Compose scopes the network
# to its project, so its identity is <app>/<key>.
subnet_claims() {
    local root="$1" file app key name subnet
    local -A declared=()
    for file in "${root}"/services/*/compose.yaml; do
        app="${file%/*}"
        app="${app##*/}"
        while IFS=$'\t' read -r key name; do
            [ -n "${key}" ] && declared["${app}/${key}"]="${name}"
        done < <(yq -r '(.networks // {}) | to_entries[] |
            select((.value // {}).name != null) | [.key, .value.name] | @tsv' "${file}")
    done
    for file in "${root}"/services/*/compose*.yaml; do
        app="${file%/*}"
        app="${app##*/}"
        # "|" keeps an empty name field, which a tab would collapse.
        while IFS='|' read -r key name subnet; do
            [ -n "${key}" ] || continue
            name="${name:-${declared["${app}/${key}"]:-}}"
            printf '%s\t%s\t%s\t%s\n' "${file#"${root}"/}" "${name:-${key}}" "${name:-${app}/${key}}" "${subnet}"
        done < <(yq -r '(.networks // {}) | to_entries[] | .key as $key |
            (.value // {}) as $value | ($value.ipam.config // [])[] | select(.subnet != null) |
            [$key, ($value.name // ""), .subnet] | join("|")' "${file}")
    done
}

# Prints "<first> <last>" as integers for an IPv4 CIDR, or fails.
ipv4_range() {
    local cidr="$1" a b c d len size start
    [[ "${cidr}" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})/([0-9]{1,2})$ ]] || return 1
    a=$((10#${BASH_REMATCH[1]})) b=$((10#${BASH_REMATCH[2]})) c=$((10#${BASH_REMATCH[3]})) d=$((10#${BASH_REMATCH[4]}))
    len=$((10#${BASH_REMATCH[5]}))
    [ "${a}" -le 255 ] && [ "${b}" -le 255 ] && [ "${c}" -le 255 ] && [ "${d}" -le 255 ] &&
        [ "${len}" -le 32 ] || return 1
    size=$((1 << (32 - len)))
    start=$((((a << 24) | (b << 16) | (c << 8) | d) & ~(size - 1) & 0xFFFFFFFF))
    printf '%d %d\n' "${start}" "$((start + size - 1))"
}

# Prints one line per pair of networks whose subnets overlap, and per subnet
# that is not an IPv4 CIDR. Subnets from ${VARIABLES} (the arr-egress macvlan
# reads its LAN subnet from secrets) are skipped. The same network declared
# twice with the same subnet (a base file and a server override) is one
# network, not a collision. Servers are not told apart: a subnet is kept
# unique repository-wide so an app can move between svlnas and svlazext.
subnet_overlaps() {
    local root="$1" file name identity subnet range i j
    local -a files=() names=() identities=() subnets=() firsts=() lasts=()
    while IFS=$'\t' read -r file name identity subnet; do
        [[ "${subnet}" == *'$'* ]] && continue
        if ! range="$(ipv4_range "${subnet}")"; then
            printf '%s: %s claims %s, not an IPv4 CIDR\n' "${file}" "${name}" "${subnet}"
            continue
        fi
        files+=("${file}") names+=("${name}") identities+=("${identity}") subnets+=("${subnet}")
        firsts+=("${range% *}") lasts+=("${range#* }")
    done < <(subnet_claims "${root}")
    for ((i = 0; i < ${#subnets[@]}; i++)); do
        for ((j = i + 1; j < ${#subnets[@]}; j++)); do
            [ "${identities[i]}" = "${identities[j]}" ] && [ "${subnets[i]}" = "${subnets[j]}" ] && continue
            if [ "${firsts[i]}" -le "${lasts[j]}" ] && [ "${firsts[j]}" -le "${lasts[i]}" ]; then
                printf '%s: %s (%s) overlaps %s: %s (%s)\n' \
                    "${files[i]}" "${names[i]}" "${subnets[i]}" "${files[j]}" "${names[j]}" "${subnets[j]}"
            fi
        done
    done
}

# Writes services/<app>/<file> under $1 with one network per
# "<key>[@<name>]=<subnet>".
write_compose() {
    local root="$1" path="$2" pair key
    shift 2
    mkdir -p "${root}/services/${path%/*}"
    {
        printf -- '---\nnetworks:\n'
        for pair in "$@"; do
            key="${pair%%=*}"
            printf '  %s:\n' "${key%%@*}"
            if [[ "${key}" == *@* ]]; then
                printf '    name: %s\n' "${key#*@}"
            fi
            printf '    enable_ipv6: false\n    ipam:\n      config:\n        - subnet: %s\n' "${pair#*=}"
        done
    } >"${root}/services/${path}"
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

@test "no two compose networks claim overlapping IPv4 subnets" {
    run subnet_claims "${REPO_ROOT}"
    assert_success
    # Non-vacuous: gatus, vmagent, changedetection, openclaw, AdGuard and the
    # api-* consumer networks pin their subnets.
    [ "$(grep -c . <<<"${output}")" -ge 10 ] || fail "only found:${output:+$'\n'}${output}"
    run subnet_overlaps "${REPO_ROOT}"
    assert_success
    assert_output ''
}

@test "#1563: two networks claiming the same subnet in different stacks fail" {
    # #1349 (warehouse-frontend) and #1526 (a Signal consumer) both claimed
    # 172.30.100.64/29.
    local root="${BATS_TEST_TMPDIR}/repo"
    write_compose "${root}" _bootstrap/compose.yaml warehouse-frontend=172.30.100.64/29
    write_compose "${root}" signal/compose.yaml api-signal-gatus=172.30.100.64/29
    run subnet_overlaps "${root}"
    assert_success
    assert_output 'services/_bootstrap/compose.yaml: warehouse-frontend (172.30.100.64/29) overlaps services/signal/compose.yaml: api-signal-gatus (172.30.100.64/29)'
}

@test "#1563: a subnet inside another network's larger subnet fails, adjacent blocks pass" {
    local root="${BATS_TEST_TMPDIR}/repo"
    write_compose "${root}" a/compose.yaml wide=172.30.100.64/26 next=172.30.100.128/29
    write_compose "${root}" b/compose.svlazext.yaml narrow=172.30.100.120/29 below=172.30.100.56/29
    run subnet_overlaps "${root}"
    assert_success
    assert_output 'services/a/compose.yaml: wide (172.30.100.64/26) overlaps services/b/compose.svlazext.yaml: narrow (172.30.100.120/29)'
}

@test "#1563: an override repeating its network, secret subnets and malformed CIDRs" {
    local root="${BATS_TEST_TMPDIR}/repo"
    # shellcheck disable=SC2016 # a literal ${VARIABLE}, as in _bootstrap's arr-egress
    write_compose "${root}" app/compose.yaml app-frontend=172.30.100.0/29 egress='${EGRESS_SUBNET}'
    write_compose "${root}" app/compose.svlazext.yaml app-frontend=172.30.100.0/29
    write_compose "${root}" other/compose.yaml typo=172.30.100.300/29
    run subnet_overlaps "${root}"
    assert_success
    assert_output 'services/other/compose.yaml: typo claims 172.30.100.300/29, not an IPv4 CIDR'
}

@test "#1563: unnamed networks belong to their stack, and an override inherits the base name" {
    # Two stacks' unnamed default networks are distinct networks. An override
    # that repeats backend without name: is still app-backend, but one that
    # renames it (c) declares a different network.
    local root="${BATS_TEST_TMPDIR}/repo"
    write_compose "${root}" a/compose.yaml default=172.30.100.64/29 backend@app-backend=172.30.100.72/29
    write_compose "${root}" a/compose.svlazext.yaml backend=172.30.100.72/29
    write_compose "${root}" b/compose.yaml default=172.30.100.64/29
    write_compose "${root}" c/compose.yaml backend@nas-backend=172.30.100.80/29
    write_compose "${root}" c/compose.svlazext.yaml backend@azure-backend=172.30.100.80/29
    run subnet_overlaps "${root}"
    assert_success
    assert_output - <<'EOF'
services/a/compose.yaml: default (172.30.100.64/29) overlaps services/b/compose.yaml: default (172.30.100.64/29)
services/c/compose.svlazext.yaml: azure-backend (172.30.100.80/29) overlaps services/c/compose.yaml: nas-backend (172.30.100.80/29)
EOF
}

@test "changedetection trusts X-Forwarded-* only from Traefik's static frontend address" {
    local app="${REPO_ROOT}/services/changedetection/compose.yaml"
    local traefik="${REPO_ROOT}/services/traefik/compose.yaml"
    local ip subnet ip_range addr first last
    ip="$(yq -r '.services.traefik.networks."changedetection-frontend".ipv4_address' "${traefik}")"
    subnet="$(yq -r '.networks."changedetection-frontend".ipam.config[0].subnet' "${app}")"
    ip_range="$(yq -r '.networks."changedetection-frontend".ipam.config[0].ip_range' "${app}")"
    assert_equal "$(yq -r '.services.changedetection.environment.USE_X_SETTINGS_TRUSTED_PROXIES' "${app}")" "${ip}"
    # Inside the pinned subnet, outside Docker's dynamic range.
    run ipv4_range "${ip}/32"
    assert_success
    addr="${output% *}"
    read -r first last < <(ipv4_range "${subnet}")
    [ "${addr}" -gt "${first}" ] && [ "${addr}" -lt "${last}" ]
    read -r first last < <(ipv4_range "${ip_range}")
    [ "${addr}" -gt "${last}" ]
}
