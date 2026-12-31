#!/usr/bin/env bats
# Offline checks of services/yourownweigh: the scale and bridge exceptions stay
# as narrow as the README states, the dashboard keeps Forward Auth, the scale
# host gets its own ECDSA certificate and TLS option, and the init container
# fails closed on bad values. Reads tracked files only; no daemon or secrets.
# shellcheck disable=SC2016

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/yourownweigh/compose.yaml"
    export REPO_ROOT COMPOSE
    command -v yq >/dev/null
    command -v jq >/dev/null
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    load '../repo/helpers/compose_networks'
}

# Prints the value of the app container's label named exactly $1.
label() {
    KEY="$1" yq -r '.services.yourownweigh.labels[] | select(startswith(strenv(KEY) + "=")) | sub("^[^=]+="; "")' "${COMPOSE}"
}

# Runs the init container's script with the given environment, after undoing
# Compose's $$ escaping. Every case here fails before the script touches a path.
run_init() {
    local script
    script="$(yq -r '.services."yourownweigh-init".command[2]' "${COMPOSE}" | sed 's/\$\$/$/g')"
    run env -i PATH="${PATH}" "$@" sh -ec "${script}"
}

@test "the app runs as svc-app-yourownweigh, read-only, on its internal network only" {
    run yq -o=json -I=0 '.services.yourownweigh | {"user": .user, "read_only": .read_only, "cap_drop": .cap_drop, "cap_add": .cap_add, "ports": .ports, "networks": .networks}' "${COMPOSE}"
    assert_output '{"user":"3155:3155","read_only":true,"cap_drop":["ALL"],"cap_add":null,"ports":null,"networks":["yourownweigh-frontend"]}'

    run yq -r '.networks."yourownweigh-frontend".internal' "${COMPOSE}"
    assert_output 'true'
    # A blocked candidate adds no network dependency to shared Traefik; the
    # activation change adds Traefik here.
    run network_members "${REPO_ROOT}" yourownweigh-frontend
    assert_output 'yourownweigh/yourownweigh'
    run jq -r '.apps.yourownweigh.account_id' "${REPO_ROOT}/truenas-apps.json"
    assert_output '3155'
}

@test "the scale-only listener accepts only the scale host" {
    run yq -o=json -I=0 '.services.yourownweigh.environment | {"port": .YOW_SCALE_PORT, "host": .YOW_SCALE_HOST, "proxy_host": .YOW_SCALE_PROXY_HOST}' "${COMPOSE}"
    assert_output '{"port":"8081","host":"0.0.0.0","proxy_host":"wbs.${DOMAINNAME}"}'
    run label 'traefik.http.services.yourownweigh-scale.loadbalancer.server.port'
    assert_output '8081'
}

@test "only four routers exist, and only the dashboard and monitor have no source pin" {
    run yq -r '.services.yourownweigh.labels[] | select(test("^traefik\\.http\\.routers\\.[^.]+\\.middlewares=")) | sub("^traefik\\.http\\.routers\\."; "")' "${COMPOSE}"
    assert_output "$(printf '%s\n' \
        'yourownweigh-rtr.middlewares=chain-auth@file' \
        'yourownweigh-scale-rtr.middlewares=chain-no-auth@file' \
        'yourownweigh-bridge-rtr.middlewares=chain-no-auth@file' \
        'yourownweigh-monitor.middlewares=chain-no-auth@file')"
    run yq -r '.services.yourownweigh.labels[] | select(test("^traefik\\.http\\.routers\\.[^.]+\\.entrypoints=")) | sub("^[^=]+="; "")' "${COMPOSE}"
    assert_output "$(printf '%s\n' https https https monitoring)"
}

@test "the scale router is pinned to the scale IP, POST and YOW's scale paths" {
    run label 'traefik.http.routers.yourownweigh-scale-rtr.rule'
    assert_output 'Host(`wbs.${DOMAINNAME}`) && ClientIP(`${YOW_SCALE_CLIENT_IP:-192.0.2.1}/32`) && Method(`POST`) && (Path(`/once`) || Path(`/session`) || Path(`/measure`) || Path(`/cgi-bin/once`) || Path(`/cgi-bin/session`) || Path(`/cgi-bin/measure`) || Path(`/v2/screen`) || Path(`/v2/summary`) || Path(`/v2/weather`) || Path(`/v2/event`) || Path(`/v2/measure`) || Path(`/v2/feature`))'
    run label 'traefik.http.routers.yourownweigh-scale-rtr.service'
    assert_output 'yourownweigh-scale'
}

@test "the bridge router is pinned to one IP and the two bridge paths" {
    run label 'traefik.http.routers.yourownweigh-bridge-rtr.rule'
    assert_output 'Host(`yow.${DOMAINNAME}`) && ClientIP(`${YOW_BRIDGE_CLIENT_IP:-192.0.2.1}/32`) && (Path(`/api/bridge/exchange`) || Path(`/api/bridge/socket`))'
}

@test "the scale host gets an ECDSA P-256 certificate and its own TLS option" {
    run label 'traefik.http.routers.yourownweigh-scale-rtr.tls.certresolver'
    assert_output 'dns-cloudflare-ec256'
    run label 'traefik.http.routers.yourownweigh-scale-rtr.tls.domains[0].main'
    assert_output 'wbs.${DOMAINNAME}'
    run label 'traefik.http.routers.yourownweigh-scale-rtr.tls.options'
    assert_output 'yourownweigh-scale@file'

    local traefik="${REPO_ROOT}/services/traefik/config/traefik.yml"
    local options="${REPO_ROOT}/services/traefik/config/rules/tls-options.yml"
    run yq -o=json -I=0 '.certificatesResolvers."dns-cloudflare-ec256".acme | {"keyType": .keyType, "storage": .storage}' "${traefik}"
    assert_output '{"keyType":"EC256","storage":"/acme/acme-ec256.json"}'
    run yq -r '.certificatesResolvers."dns-cloudflare".acme | [.storage, .keyType] | join(" ")' "${traefik}"
    assert_output '/acme/acme.json '

    run yq -o=json -I=0 '.tls.options."yourownweigh-scale" | {"min": .minVersion, "curves": .curvePreferences, "sni": .sniStrict}' "${options}"
    assert_output '{"min":"VersionTLS12","curves":["X25519MLKEM768","X25519","CurveP256"],"sni":true}'
    run yq -r '.tls.options.default.minVersion' "${options}"
    assert_output 'VersionTLS13'

    # No other router may borrow the relaxed option or the EC256 resolver.
    run grep -rlE 'yourownweigh-scale@file|dns-cloudflare-ec256' "${REPO_ROOT}/services" --include='compose*.yaml'
    assert_output "${COMPOSE}"
}

@test "init refuses empty or sentinel secrets and malformed client IPs" {
    run_init DOMAINNAME= DB_ENC_PASSPHRASE=abc
    assert_failure
    assert_output --partial 'requires a populated DOMAINNAME'
    run_init DOMAINNAME=example.invalid DB_ENC_PASSPHRASE=GENERATE
    assert_failure
    assert_output --partial 'requires a populated DB_ENC_PASSPHRASE'

    local ip
    for ip in 192.168.1.20/32 192.168.1 any '10.0.0.1 ' 999.1.1.1 256.0.0.1 192.168.01.1; do
        run_init DOMAINNAME=example.invalid DB_ENC_PASSPHRASE=abc YOW_SCALE_CLIENT_IP="${ip}"
        assert_failure
        assert_output --partial 'YOW_SCALE_CLIENT_IP must be one IPv4 address'
    done
    for ip in 0.0.0.0/0 300.1.1.1 10.0.0.00; do
        run_init DOMAINNAME=example.invalid DB_ENC_PASSPHRASE=abc YOW_BRIDGE_CLIENT_IP="${ip}"
        assert_failure
        assert_output --partial 'YOW_BRIDGE_CLIENT_IP must be one IPv4 address'
    done
}

@test "init accepts every valid dotted IPv4 address" {
    local octet ip
    octet="$(yq -r '.services."yourownweigh-init".command[2]' "${COMPOSE}" | sed -n "s/^octet='\(.*\)'$/\1/p")"
    [ -n "${octet}" ]
    for ip in 0.0.0.0 10.0.0.1 192.168.1.20 172.16.254.99 255.255.255.255 100.64.9.250; do
        echo "${ip}" | grep -Eqx "${octet}\.${octet}\.${octet}\.${octet}" || fail "valid ${ip} rejected"
    done
}

@test "the backup sidecar writes encrypted dumps under ./backups for the dccd check" {
    run yq -o=json -I=0 '.services."yourownweigh-db-backup" | {"name": .container_name, "net": .network_mode, "encrypt": .environment.DEFAULT_ENCRYPT, "compression": .environment.DEFAULT_COMPRESSION, "checksum": .environment.DEFAULT_CHECKSUM, "cleanup": .environment.DEFAULT_CLEANUP_TIME, "path": .environment.DEFAULT_FILESYSTEM_PATH, "db": .environment.DB01_HOST, "volumes": .volumes}' "${COMPOSE}"
    assert_output '{"name":"yourownweigh-db-backup","net":"none","encrypt":"TRUE","compression":"ZSTD","checksum":"SHA1","cleanup":"2880","path":"/backup-data/db-backup","db":"/yow-data/yow.sqlite3","volumes":["./data:/yow-data:ro","./backups:/backup-data"]}'
}
