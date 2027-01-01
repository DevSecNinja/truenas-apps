#!/usr/bin/env bats
# Every Squid egress proxy (the squid-gnutls entrypoint) gets at least 256m.
# At 128m TrueNAS Docker OOM-kills Squid right after it loads its config, and
# the app behind it never becomes healthy (AirTrail, #1439). Rootless Podman
# did not reproduce this, so the limit is checked statically. Offline.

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

# Prints the MiB value of a Compose memory size such as 256m, 1g or
# ${VAR:-256m} (the default is what applies when the variable is unset).
mem_mib() {
    local raw="$1" number unit
    if [[ "${raw}" =~ ^\$\{[A-Za-z_][A-Za-z0-9_]*:-([^}]+)\}$ ]]; then
        raw="${BASH_REMATCH[1]}"
    fi
    [[ "${raw}" =~ ^([0-9]+)([kKmMgG])[bB]?$ ]] || return 1
    number="${BASH_REMATCH[1]}"
    unit="${BASH_REMATCH[2],,}"
    case "${unit}" in
        k) printf '%s\n' "$((number / 1024))" ;;
        m) printf '%s\n' "${number}" ;;
        g) printf '%s\n' "$((number * 1024))" ;;
        *) return 1 ;;
    esac
}

@test "mem_mib reads literal sizes and variable defaults" {
    # shellcheck disable=SC2016 # literal Compose interpolation, not shell
    run mem_mib '${PROXY_MEM_LIMIT:-128m}'
    assert_output "128"
    run mem_mib '1g'
    assert_output "1024"
    run mem_mib '${PROXY_MEM_LIMIT}'
    assert_failure
}

@test "every squid-gnutls service has a mem_limit default of at least 256m" {
    local file name limit mib checked=0
    local -a offenders=()
    for file in "${REPO_ROOT}"/services/*/compose*.yaml; do
        while IFS=$'\t' read -r name limit; do
            [ -n "${name}" ] || continue
            checked=$((checked + 1))
            if ! mib="$(mem_mib "${limit}")"; then
                offenders+=("${file#"${REPO_ROOT}"/}: ${name} (mem_limit '${limit}' has no size default)")
            elif [ "${mib}" -lt 256 ]; then
                offenders+=("${file#"${REPO_ROOT}"/}: ${name} (mem_limit ${limit} = ${mib}m)")
            fi
        done < <(yq -r '(.services // {}) | to_entries[] |
            select([.value.entrypoint // []] | flatten | map(tostring) | join(" ") | test("squid-gnutls")) |
            [.key, (.value.mem_limit // "" | tostring)] | @tsv' "${file}")
    done
    if [ "${#offenders[@]}" -gt 0 ]; then
        fail "Squid proxies below 256m:$(printf '\n  %s' "${offenders[@]}")"
    fi
    # Non-vacuous: AirTrail, Immich (2), Karakeep and Changedetection.
    [ "${checked}" -ge 5 ] || fail "only ${checked} squid-gnutls services checked"
}

@test "every squid-gnutls service has a writable netdb directory owned by its user" {
    # The root filesystem is read-only; without this tmpfs Squid logs
    # "netdbSaveState ... (30) Read-only file system" an hour after start.
    local file name user tmpfs uid gid checked=0
    local -a offenders=()
    for file in "${REPO_ROOT}"/services/*/compose*.yaml; do
        while IFS=$'\t' read -r name user tmpfs; do
            [ -n "${name}" ] || continue
            checked=$((checked + 1))
            uid="${user%%:*}" gid="${user##*:}"
            if [[ ! "${tmpfs}" =~ (^|\|)/var/spool/squid:([^|]*)(\||$) ]]; then
                offenders+=("${file#"${REPO_ROOT}"/}: ${name} (no /var/spool/squid tmpfs)")
            elif [[ ",${BASH_REMATCH[2]}," != *",uid=${uid},"* || ",${BASH_REMATCH[2]}," != *",gid=${gid},"* ]]; then
                offenders+=("${file#"${REPO_ROOT}"/}: ${name} (/var/spool/squid not owned by ${user})")
            fi
        done < <(yq -r '(.services // {}) | to_entries[] |
            select([.value.entrypoint // []] | flatten | map(tostring) | join(" ") | test("squid-gnutls")) |
            [.key, (.value.user // ""), ((.value.tmpfs // []) | map(tostring) | join("|"))] | @tsv' "${file}")
    done
    if [ "${#offenders[@]}" -gt 0 ]; then
        fail "Squid proxies without a writable netdb directory:$(printf '\n  %s' "${offenders[@]}")"
    fi
    [ "${checked}" -ge 5 ] || fail "only ${checked} squid-gnutls services checked"
}
