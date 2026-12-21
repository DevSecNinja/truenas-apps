#!/usr/bin/env bats
# Cross-file invariants for the AdGuard/Unbound/Redis resolver tuning.

setup() {
    load '../helpers/common'
    ADGUARD_DIR="${REPO_ROOT}/services/adguard"
    OVERRIDES="${ADGUARD_DIR}/config/unbound/conf.d/server-overrides.conf"
    COMPOSE="${ADGUARD_DIR}/compose.yaml"
}

# Prints the ipv4_address of a service on adguard-frontend.
_frontend_ip() {
    awk -v svc="  $1:" '
        $0 == svc { in_svc = 1; next }
        in_svc && /^  [A-Za-z0-9_-]+:/ { exit }
        in_svc && /adguard-frontend:/ { in_net = 1; next }
        in_svc && in_net && /ipv4_address:/ { print $2; exit }
    ' "${COMPOSE}"
}

# Prints the value of an Unbound option from server-overrides.conf.
_unbound_opt() {
    awk -v key="$1:" '$1 == key { print $2; exit }' "${OVERRIDES}"
}

# Converts an Unbound/Redis size (e.g. 64m, 96mb, 128m) to MiB.
_to_mib() {
    local value="${1,,}"
    value="${value%b}"
    case "${value}" in
        *g) echo $((${value%g} * 1024)) ;;
        *m) echo "${value%m}" ;;
        *k) echo $((${value%k} / 1024)) ;;
        *) echo $((value / 1048576)) ;;
    esac
}

@test "adguard: Unbound answers only AdGuard and localhost" {
    local adguard_ip unbound_ip
    adguard_ip="$(_frontend_ip adguard)"
    unbound_ip="$(_frontend_ip adguard-unbound)"
    [ -n "${adguard_ip}" ]
    [ -n "${unbound_ip}" ]

    # The image allows 0.0.0.0/0; both /1 halves must override it.
    run grep -Ec '^\s*access-control: (0\.0\.0\.0|128\.0\.0\.0)/1 refuse$' "${OVERRIDES}"
    assert_output 2

    run awk '$1 == "access-control:" && $3 == "allow" { print $2 }' "${OVERRIDES}"
    assert_success
    assert_output "$(printf '127.0.0.0/8\n%s/32' "${adguard_ip}")"

    # AdGuard must still reach Unbound at the address the ACL is built around.
    run grep -Fx "    - udp://${unbound_ip}:5335" "${ADGUARD_DIR}/config/conf/AdGuardHome.yaml"
    assert_success
}

@test "adguard: Redis cache is capped below its container limit and evicts" {
    local block maxmemory limit
    block="$(awk '/^  adguard-redis:/ { on = 1; next } on && /^  [A-Za-z0-9_-]+:/ { exit } on' "${COMPOSE}")"

    maxmemory="$(grep -A1 -- '- "--maxmemory"$' <<<"${block}" | tail -1 | tr -d ' "-')"
    limit="$(sed -nE 's/^\s*mem_limit: \$\{REDIS_MEM_LIMIT:-([0-9]+[kmg])\}$/\1/p' <<<"${block}")"
    [ -n "${maxmemory}" ]
    [ -n "${limit}" ]
    # Leave room for Redis' own overhead and fragmentation.
    [ "$(_to_mib "${maxmemory}")" -le $(($(_to_mib "${limit}") * 80 / 100)) ]

    run grep -A1 -- '- "--maxmemory-policy"$' <<<"${block}"
    assert_output --regexp '"(allkeys|volatile)-(lru|lfu|random|ttl)"'
}

@test "adguard: Unbound caches fit its container limit and keep Redis expiry on" {
    local limit total=0 opt size
    limit="$(awk '/^  adguard-unbound:/ { on = 1; next } on && /^  [A-Za-z0-9_-]+:/ { exit }
        on && /mem_limit:/ { print }' "${COMPOSE}" | sed -nE 's/.*:-([0-9]+[kmg])\}.*/\1/p')"
    [ -n "${limit}" ]

    for opt in msg-cache-size rrset-cache-size key-cache-size neg-cache-size; do
        size="$(_unbound_opt "${opt}")"
        [ -n "${size}" ]
        total=$((total + $(_to_mib "${size}")))
    done
    # Unbound's real usage is about 2.5x the configured cache sizes.
    [ $((total * 5 / 2)) -le $(($(_to_mib "${limit}") * 75 / 100)) ]

    # serve-expired-ttl 0 would silently disable redis-expire-records.
    run grep -Ex '\s*redis-expire-records: yes' "${ADGUARD_DIR}/config/unbound/conf.d/cachedb.conf"
    assert_success
    [ "$(_unbound_opt serve-expired)" = "yes" ]
    [ "$(_unbound_opt serve-expired-ttl)" -gt 0 ]
}
