#!/usr/bin/env bats
# Tests for scripts/dns-diagnostics.sh. docker, sudo and ip are mocked; nothing
# here queries a real resolver or daemon.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    [ -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ] || bash "${REPO_ROOT}/tests/setup_libs.sh"
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"

    SCRIPT="${REPO_ROOT}/scripts/dns-diagnostics.sh"
    FAKE="${BATS_TEST_TMPDIR}/apps"
    local src="${REPO_ROOT}/services/adguard" conf="services/adguard/config/unbound/conf.d"
    mkdir -p "${FAKE}/${conf}" "${FAKE}/services/adguard/config/conf" "${BATS_TEST_TMPDIR}/bin" "${BATS_TEST_TMPDIR}/mock"
    cp "${src}/compose.yaml" "${FAKE}/services/adguard/compose.yaml"
    cp "${src}/config/conf/AdGuardHome.yaml" "${FAKE}/services/adguard/config/conf/AdGuardHome.yaml"
    cp "${src}/config/unbound/conf.d/a-records.conf" "${src}/config/unbound/conf.d/server-overrides.conf" "${FAKE}/${conf}/"

    export MOCK_DIR="${BATS_TEST_TMPDIR}/mock" MOCK_CALLS="${BATS_TEST_TMPDIR}/calls"
    export MOCK_DOMAIN="example.test" MOCK_REDIS_PW='s3cr"et\pw'
    : >"${MOCK_CALLS}"
    {
        echo "DOMAINNAME=example.test"
        echo "ADGUARD_REDIS_PASSWORD=${MOCK_REDIS_PW}"
        awk 'match($0, /\$\{IP_[A-Z0-9_]+\}/) { v = substr($0, RSTART + 2, RLENGTH - 3); if (!seen[v]++) print v "=192.168.1.30" }' \
            "${FAKE}/${conf}/a-records.conf"
    } >"${FAKE}/services/adguard/.env"

    # Expected values come from the copied repo config, as on the host.
    (
        # shellcheck source=../../scripts/dns-diagnostics.sh disable=SC1091
        source "${SCRIPT}"
        APPS_DIR="${FAKE}"
        for name in "${LONG_RUNNING[@]}" "${ONE_SHOT[@]}"; do
            compose_image "${name}" >"${MOCK_DIR}/image-${name}"
        done
        for opt in "${UNBOUND_OPTIONS[@]}"; do
            echo "${opt} $(to_bytes "$(overrides_opt "${opt}")" unbound)"
        done >"${MOCK_DIR}/unbound-options"
        to_bytes "$(compose_redis_arg --maxmemory)" redis >"${MOCK_DIR}/redis-maxmemory"
    )

    cp "${BATS_TEST_DIRNAME}/helpers/docker.bash" "${BATS_TEST_TMPDIR}/bin/docker"
    printf '#!/usr/bin/env bash\nexec "$@"\n' >"${BATS_TEST_TMPDIR}/bin/sudo"
    chmod +x "${BATS_TEST_TMPDIR}/bin/docker" "${BATS_TEST_TMPDIR}/bin/sudo"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
    unset DOMAINNAME
}

load_script() {
    # shellcheck source=../../scripts/dns-diagnostics.sh disable=SC1091
    source "${SCRIPT}"
    set +uo pipefail
    APPS_DIR="${FAKE}"
}

@test "dns-diagnostics: -h prints usage and bad arguments exit 2" {
    run bash "${SCRIPT}" -h
    assert_success
    assert_output --partial "Usage: dns-diagnostics.sh"

    run bash "${SCRIPT}" -x
    assert_failure 2
    run bash "${SCRIPT}" -d "${FAKE}" -i 192.168.1.300
    assert_failure 2
    assert_output --partial "-i needs an IPv4 address"
    run bash "${SCRIPT}" -d "${FAKE}" -p resolver
    assert_failure 2
    run bash "${SCRIPT}" -d "${BATS_TEST_TMPDIR}/missing"
    assert_failure 2
    assert_output --partial "pass -d"
}

@test "dns-diagnostics: to_bytes follows Unbound and Redis unit rules" {
    load_script
    [ "$(to_bytes 32m unbound)" = 33554432 ]
    [ "$(to_bytes 16K unbound)" = 16384 ]
    [ "$(to_bytes 96mb redis)" = 100663296 ]
    [ "$(to_bytes 96m redis)" = 96000000 ]
    [ "$(to_bytes 1gb redis)" = 1073741824 ]
    [ "$(to_bytes yes unbound)" = yes ]
    [ "$(to_bytes 86400 unbound)" = 86400 ]
}

@test "dns-diagnostics: classify_ip separates private, public and blocked answers" {
    load_script
    [ "$(classify_ip 192.168.1.30)" = private ]
    [ "$(classify_ip 10.0.0.1)" = private ]
    [ "$(classify_ip 172.31.0.1)" = private ]
    [ "$(classify_ip 172.32.0.1)" = public ]
    [ "$(classify_ip 100.64.0.1)" = private ]
    [ "$(classify_ip 127.0.0.1)" = loopback ]
    [ "$(classify_ip 0.0.0.0)" = zero ]
    [ "$(classify_ip 93.184.215.14)" = public ]
    [ "$(classify_ip "")" = none ]
}

@test "dns-diagnostics: parse_drill reads real drill output and errors" {
    load_script
    run parse_drill <<'EOF'
@@@ ok
;; ->>HEADER<<- opcode: QUERY, rcode: NOERROR, id: 50510
;; flags: qr rd ra ad ; QUERY: 1, ANSWER: 2, AUTHORITY: 0, ADDITIONAL: 0 
;; QUESTION SECTION:
;; example.com.	IN	A

;; ANSWER SECTION:
example.com.	72	IN	A	172.66.147.243
example.com.	72	IN	A	104.20.23.154

;; AUTHORITY SECTION:

;; ADDITIONAL SECTION:

;; Query time: 23 msec
;; SERVER: 1.1.1.1
@@@rc 0
@@@ down
Error: error sending query: Could not send or receive, because of network error
@@@rc 1
@@@ cut
EOF
    assert_success
    assert_line --index 0 "ok|NOERROR|qr rd ra ad|23|172.66.147.243 104.20.23.154|"
    assert_line --index 1 "down|||||Error: error sending query: Could not send or receive, because of network error"
    assert_line --index 2 "cut|||||"
}

@test "dns-diagnostics: mask_output hides the domain unless -S" {
    load_script
    DOMAINNAME="Example.Test"
    run mask_output <<<"plex.example.test. and SVLNAS.EXAMPLE.TEST"
    assert_output "plex.<DOMAINNAME>. and SVLNAS.<DOMAINNAME>"
    SHOW_DOMAIN=1
    run mask_output <<<"plex.example.test"
    assert_output "plex.example.test"
}

@test "dns-diagnostics: config parsers still match the tracked AdGuard files" {
    load_script
    APPS_DIR="${REPO_ROOT}"
    run a_records
    assert_success
    assert_line "adguard|IP_SVLNAS"
    refute_line --regexp '^healthcheck'
    [[ "$(compose_image adguard-unbound)" == docker.io/*@sha256:* ]]
    [ -n "$(compose_redis_arg --maxmemory)" ]
    [ -n "$(compose_redis_arg --maxmemory-policy)" ]
    [ -n "$(overrides_opt msg-cache-size)" ]
}

@test "dns-diagnostics: load_adguard_env keeps only DOMAINNAME and IP_* values" {
    load_script
    DOMAINNAME=""
    load_adguard_env
    [ "${DOMAINNAME}" = example.test ]
    [ "${ENV_IPS[IP_SVLNAS]}" = 192.168.1.30 ]
    [ -z "${ADGUARD_REDIS_PASSWORD:-}" ]
    run declare -p ENV_IPS
    refute_output --partial "${MOCK_REDIS_PW}"

    DOMAINNAME="override.test"
    load_adguard_env
    [ "${DOMAINNAME}" = override.test ]
}

@test "dns-diagnostics: detect_nas_ip prefers -i, then the default route, skipping bridges" {
    cat >"${BATS_TEST_TMPDIR}/bin/ip" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
"-4 route get 1.1.1.1") [ -z "${MOCK_ROUTE:-}" ] || echo "1.1.1.1 via 192.168.1.1 dev eno2 src ${MOCK_ROUTE} uid 950" ;;
"-4 -o addr show scope global")
    echo "4: br-0123abcd    inet 172.30.53.1/24 brd 172.30.53.255 scope global br-0123abcd"
    echo "2: eno2    inet 192.168.1.31/24 brd 192.168.1.255 scope global eno2"
    ;;
*) exit 1 ;;
esac
MOCK
    chmod +x "${BATS_TEST_TMPDIR}/bin/ip"
    load_script

    MOCK_ROUTE=192.168.1.30 detect_nas_ip
    [ "${NAS_IP}" = 192.168.1.30 ]
    [ "${NAS_IP_SOURCE}" = "default route" ]

    NAS_IP=""
    MOCK_ROUTE="" detect_nas_ip
    [ "${NAS_IP}" = 192.168.1.31 ]

    NAS_IP=10.0.0.5
    detect_nas_ip
    [ "${NAS_IP_SOURCE}" = "-i" ]
}

@test "dns-diagnostics: healthy stack passes without leaking the password or domain" {
    # Exported REDIS_PW or escaped from the caller must not carry the password to docker.
    REDIS_PW=decoy escaped=decoy run bash "${SCRIPT}" -d "${FAKE}" -i 192.168.1.30
    assert_success
    assert_output --partial "PASS  adguard-unbound healthy"
    assert_output --partial "PASS  Unbound 172.30.53.2:5335 refuses clients other than AdGuard"
    assert_output --partial "PASS  plex.direct returns the private address 192.168.1.30"
    assert_output --partial "PASS  live tuning matches server-overrides.conf"
    assert_output --partial "PASS  DNSSEC: example.com validates (ad flag)"
    assert_output --partial "PASS  cache hits increase (10 -> 12)"
    assert_output --partial "PASS  maxmemory-policy allkeys-lru"
    assert_output --regexp "PASS  IP_SVLNAS=192\.168\.1\.30: [0-9]+/[0-9]+ names via Unbound"
    assert_output --partial "PASS  unknown names under <DOMAINNAME> return NXDOMAIN"
    assert_output --partial "NXDOMAIN, 0 without an A record, 0 with a public address"
    assert_output --regexp "Result: [0-9]+ passed, 0 failed"
    refute_output --partial "example.test"
    refute_output --partial "plex.exam"
    assert_output --partial "plex.<DOM"
    refute_output --partial "s3cr"
    run grep -F "s3cr" "${MOCK_CALLS}"
    assert_failure
    run grep -F "example.test" "${MOCK_CALLS}"
    assert_failure
    if command -v jq >/dev/null 2>&1; then
        run bash "${SCRIPT}" -d "${FAKE}" -i 192.168.1.30
        assert_output --partial "WARN  AdGuard used fallback https://9.9.9.9:443/dns-query for 2 answers"
        assert_output --partial "upstream 192.168.1.1:53: 5 answers"
        refute_output --partial "fallback 192.168.1.1"
        assert_output --partial "SERVFAIL x1 broken.example.org"
        assert_output --partial "recently blocked: doubleclick.net"
    fi
}

@test "dns-diagnostics: xtrace and allexport from the caller never expose the Redis password" {
    run env SHELLOPTS=allexport bash -x "${SCRIPT}" -d "${FAKE}" -i 192.168.1.30
    assert_success
    refute_output --partial "s3cr"
    run grep -F "s3cr" "${MOCK_CALLS}"
    assert_failure
}

@test "dns-diagnostics: failures are reported and exit 1" {
    MOCK_UNHEALTHY=adguard-unbound MOCK_CACHE_STUCK=1 MOCK_REDIS_POLICY=noeviction \
        MOCK_WRONG_NAME=photos.example.test MOCK_NO_DNSSEC=1 MOCK_LEAK_NAME=plex.example.test MOCK_OLD_DIGEST=adguard \
        run bash "${SCRIPT}" -d "${FAKE}" -i 192.168.1.30
    assert_failure 1
    assert_output --partial "FAIL  adguard-unbound is unhealthy"
    assert_output --partial "last health check: mock health check failed"
    assert_output --partial "FAIL  dnssec-failed.org resolved via AdGuard"
    assert_output --partial "FAIL  cache hits did not increase (10 -> 10)"
    assert_output --partial "FAIL  maxmemory-policy is 'noeviction'"
    assert_output --partial "FAIL  photos.<DOMAINNAME> via Unbound: NOERROR 10.9.9.9"
    assert_output --partial "WARN  plex.<DOMAINNAME> has a private address in public DNS (203.0.113.5 10.1.2.3)"
    assert_output --regexp "WARN  adguard runs adguardhome:[^ ]+, compose.yaml has adguardhome:[^ ]+ \(deploy pending\?\)"

    MOCK_STATS1_FAIL=1 run bash "${SCRIPT}" -d "${FAKE}" -i 192.168.1.30
    assert_output --partial "FAIL  cache hits could not be read (? -> 12)"
    refute_output --partial "PASS  cache hits increase"
}

@test "dns-diagnostics: docker errors are reported instead of hidden" {
    MOCK_PROBE_FAIL=1 MOCK_LOGS_FAIL=1 run bash "${SCRIPT}" -d "${FAKE}" -i 192.168.1.30
    assert_failure 1
    assert_output --partial "FAIL  example.com via AdGuard: no reply: docker exit 125: Error: unable to find image"
    assert_output --partial "FAIL  AdGuard did not answer in section 2"
    assert_line --regexp '^PASS  IP_SVLNAS=192\.168\.1\.30: [0-9]+/[0-9]+ names via Unbound$'
    refute_output --partial "via AdGuard ("
    assert_output --partial "WARN  adguard-unbound: could not read logs (exit 1): Error response from daemon: mock timeout"
}

@test "dns-diagnostics: query names and log lines stay hidden when the domain is unknown" {
    sed -i '/^DOMAINNAME=/d' "${FAKE}/services/adguard/.env"
    run bash "${SCRIPT}" -d "${FAKE}" -i 192.168.1.30
    assert_output --partial "WARN  DOMAINNAME unknown"
    assert_output --regexp "INFO  adguard-unbound: [0-9]+ line\(s\), hidden because the domain is unknown"
    refute_output --partial "mock upstream timeout"
    refute_output --partial "unbound variable"
    if command -v jq >/dev/null 2>&1; then
        assert_output --partial "INFO  query names hidden"
        refute_output --partial "broken.example.org"
    fi
}

@test "dns-diagnostics: lookups cover every resolver and -S shows the domain" {
    run bash "${SCRIPT}" -d "${FAKE}" -i 192.168.1.30 -S plex example.com
    assert_success
    assert_output --partial "== 8. Lookups"
    assert_output --partial "plex.example.test"
    assert_output --partial "  Unbound A     NOERROR 192.168.1.30"
    assert_output --partial "  1.1.1.1 A NXDOMAIN"
}
