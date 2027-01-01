#!/usr/bin/env bats
# Offline checks of services/jwt-gate: hardening, the internal network with
# Traefik's Pocket ID alias, and that every route in config/jwt-gate.json has
# its ForwardAuth middleware, metadata router and upstream token secret.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/jwt-gate/compose.yaml"
    CONFIG="${REPO_ROOT}/services/jwt-gate/config/jwt-gate.json"
    SECRETS="${REPO_ROOT}/services/jwt-gate/secret.sops.env"
    export REPO_ROOT COMPOSE CONFIG SECRETS
    command -v yq >/dev/null
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    load '../repo/helpers/compose_networks'
}

q() {
    yq -r "$1" "${COMPOSE}"
}

cfg() {
    yq -p json -r "$1" "${CONFIG}"
}

# Prints the value of one jwt-gate label.
label() {
    q '.services."jwt-gate".labels[]' | awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

@test "the gate is pinned, non-root and hardened" {
    [[ "$(q '.services."jwt-gate".image')" =~ ^ghcr\.io/devsecninja/jwt-gate:[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}$ ]]
    [ "$(q '.services."jwt-gate".read_only')" = "true" ]
    [ "$(q '.services."jwt-gate".cap_drop | join(",")')" = "ALL" ]
    [ "$(q '.services."jwt-gate".cap_add')" = "null" ]
    [ "$(q '.services."jwt-gate".security_opt | join(",")')" = "no-new-privileges=true" ]
    [ "$(q '.services."jwt-gate".pids_limit')" = "100" ]
    [ "$(q '.services."jwt-gate".ports')" = "null" ]
    [ "$(q '.services."jwt-gate".user')" = "null" ] # the image's 65532
    [ "$(q '.services."jwt-gate".volumes | join(",")')" = "./config/jwt-gate.json:/config/jwt-gate.json:ro" ]
    [ "$(q '.services."jwt-gate".healthcheck.test | join(" ")')" = "CMD /jwt-gate healthcheck" ]
}

@test "the gate sits only on an internal network where Traefik carries the Pocket ID alias" {
    [ "$(q '.services."jwt-gate".networks | join(",")')" = "jwt-gate-frontend" ]
    [ "$(q '.networks."jwt-gate-frontend".internal')" = "true" ]
    [ "$(q '.networks."jwt-gate-frontend".enable_ipv6')" = "false" ]
    local traefik="${REPO_ROOT}/services/traefik/compose.yaml"
    [ "$(yq -r '.services.traefik.networks."jwt-gate-frontend".aliases | join(",")' "${traefik}")" = 'id.${DOMAINNAME}' ]
    [ "$(yq -r '.networks."jwt-gate-frontend".external' "${traefik}")" = "true" ]
}

# Defence in depth: the gate hands the static upstream token to any caller
# that presents a valid route token, so only Traefik may reach its listener.
@test "only the gate and Traefik join jwt-gate-frontend, in any compose file" {
    [ "$(q '.services | keys | join(",")')" = "jwt-gate" ]
    assert_equal "$(network_members "${REPO_ROOT}" jwt-gate-frontend)" "jwt-gate/jwt-gate,traefik/traefik"
}

@test "network_members resolves aliased network keys, implicit default networks and each service's stack" {
    local root="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${root}/services/gate" "${root}/services/other" "${root}/services/proxy"
    cat >"${root}/services/gate/compose.yaml" <<'YAML'
services:
  gate:
    networks: [gate-net]
networks:
  gate-net:
    name: shared-net
YAML
    # Another stack reuses the gate's service name and joins through an alias.
    cat >"${root}/services/other/compose.yaml" <<'YAML'
services:
  gate:
    networks:
      sneaky: {}
  bystander:
    networks: [shared-net-lookalike]
networks:
  sneaky:
    name: shared-net
    external: true
YAML
    # The base file names the key; the override only attaches to it.
    cat >"${root}/services/proxy/compose.yaml" <<'YAML'
services:
  proxy:
    image: x
networks:
  gate-net:
    name: shared-net
    external: true
YAML
    cat >"${root}/services/proxy/compose.override-host.yaml" <<'YAML'
services:
  proxy:
    networks:
      gate-net: {}
YAML
    # A stack that renames its implicit default network: services without
    # networks join it. network_mode keeps "isolated" out on every host;
    # "elsewhere" joins it on hosts without the override that adds networks.
    mkdir -p "${root}/services/implicit"
    cat >"${root}/services/implicit/compose.yaml" <<'YAML'
services:
  joiner:
    image: x
  isolated:
    network_mode: none
  elsewhere:
    image: x
networks:
  default:
    name: shared-net
    external: true
YAML
    cat >"${root}/services/implicit/compose.override-host.yaml" <<'YAML'
services:
  elsewhere:
    networks: [other-net]
YAML
    # A host override that renames a key to the protected network: the base
    # name must not hide it, and the override reads in either file order.
    mkdir -p "${root}/services/hosted"
    cat >"${root}/services/hosted/compose.yaml" <<'YAML'
services:
  edge:
    networks: [edge]
networks:
  edge:
    name: ordinary-net
YAML
    cat >"${root}/services/hosted/compose.anotherhost.yaml" <<'YAML'
networks:
  edge:
    name: shared-net
    external: true
YAML
    # Compose's !override tag on a service's networks.
    mkdir -p "${root}/services/tagged"
    cat >"${root}/services/tagged/compose.yaml" <<'YAML'
services:
  listed:
    networks: !override [shared-net]
  mapped:
    networks: !override
      shared-net: {}
networks:
  shared-net:
    external: true
YAML
    # Services that share a member's network namespace: a sidecar of the
    # proxy (same stack) and a container in another stack, chained through a
    # second sidecar. A service sharing a non-member's namespace is not one.
    yq -i '.services.proxy.container_name = "proxy" | .services.sidecar.network_mode = "service:proxy" | .services.chained.network_mode = "service:sidecar" | .services.bystander.network_mode = "service:unrelated" | .services.unrelated.networks = ["other-net"]' "${root}/services/proxy/compose.yaml"
    mkdir -p "${root}/services/borrower"
    cat >"${root}/services/borrower/compose.yaml" <<'YAML'
services:
  borrower:
    network_mode: container:proxy
  stranger:
    network_mode: container:nobody
YAML
    assert_equal "$(network_members "${root}" shared-net)" \
        "borrower/borrower,gate/gate,hosted/edge,implicit/elsewhere,implicit/joiner,other/gate,proxy/chained,proxy/proxy,proxy/sidecar,tagged/listed,tagged/mapped"
}

@test "the configuration trusts only Pocket ID with RS256" {
    [ "$(cfg '.issuer')" = 'https://id.${DOMAINNAME}' ]
    [ "$(cfg '.algorithms | join(",")')" = "RS256" ]
    [ "$(cfg '.jwks_url')" = "null" ]
    [ "$(cfg '.allow_http_issuer')" = "null" ]
}

@test "every route has its ForwardAuth middleware, metadata router and upstream secret" {
    local route resource host path token
    for route in $(cfg '.routes | keys | .[]'); do
        resource="$(cfg ".routes.\"${route}\".resource")"
        host="${resource#https://}"
        path="${host#*/}"
        host="${host%%/*}"
        [ "$(label "traefik.http.middlewares.jwt-gate-${route}.forwardauth.address")" = "http://jwt-gate:8080/verify/${route}" ]
        # Unset, Traefik warns on every reload and passes X-Forwarded-Prefix
        # from the client while dropping the other X-Forwarded headers.
        [ "$(label "traefik.http.middlewares.jwt-gate-${route}.forwardauth.trustForwardHeader")" = "false" ]
        [[ "$(label "traefik.http.middlewares.jwt-gate-${route}.forwardauth.maxResponseBodySize")" =~ ^[1-9][0-9]*$ ]]
        token="$(cfg ".routes.\"${route}\".upstream_token_env")"
        if [ "${token}" != "null" ]; then
            [ "$(label "traefik.http.middlewares.jwt-gate-${route}.forwardauth.authResponseHeaders")" = "Authorization" ]
            grep -Eq "^${token}=ENC\[AES256_GCM,data:[^]]+\]$" "${SECRETS}"
        fi
        [ "$(label "traefik.http.routers.jwt-gate-${route}-metadata.rule")" = \
            "Host(\`${host}\`) && Path(\`/.well-known/oauth-protected-resource/${path}\`) && Method(\`GET\`)" ]
        [ "$(label "traefik.http.routers.jwt-gate-${route}-metadata.entrypoints")" = "https" ]
        [ "$(label "traefik.http.routers.jwt-gate-${route}-metadata.middlewares")" = "chain-no-auth-mobile@file" ]
        [ "$(label "traefik.http.routers.jwt-gate-${route}-metadata.service")" = "jwt-gate-svc" ]
    done
}

@test "only the metadata and monitor routers point at the gate" {
    run bash -c "yq -r '.services.\"jwt-gate\".labels[]' '${COMPOSE}' | sed -n 's/^traefik\.http\.routers\.\([^.]*\)\..*/\1/p' | sort -u"
    assert_success
    local expected
    expected="$( (cfg '.routes | keys | .[]' | sed 's/$/-metadata/' | sed 's/^/jwt-gate-/'; echo jwt-gate-monitor) | sort)"
    [ "${output}" = "${expected}" ]
    [ "$(label traefik.http.routers.jwt-gate-monitor.rule)" = 'Host(`jwt-gate.${DOMAINNAME}`) && Path(`/readyz`) && Method(`GET`)' ]
    [ "$(label traefik.http.routers.jwt-gate-monitor.entrypoints)" = "monitoring" ]
    [ "$(label gatus.url)" = "http://172.30.100.6:8444/readyz" ]
}

@test "the gate trusts only Traefik's static address, which Docker never hands out" {
    local traefik="${REPO_ROOT}/services/traefik/compose.yaml" ip
    ip="$(yq -r '.services.traefik.networks."jwt-gate-frontend".ipv4_address' "${traefik}")"
    [ "$(cfg '.trusted_proxies | join(",")')" = "${ip}" ]
    [ "$(q '.networks."jwt-gate-frontend".ipam.config[0].subnet')" = "172.30.100.152/29" ]
    [ "$(q '.networks."jwt-gate-frontend".ipam.config[0].ip_range')" = "172.30.100.152/30" ]
    # Inside the subnet, outside the dynamic range.
    [ "${ip}" = "172.30.100.158" ]
}

@test "every route is limited to the Copilot app client from SOPS" {
    [ "$(cfg '[.routes[] | .allowed_clients | join(",")] | unique | join(";")')" = '${JWT_GATE_COPILOT_CLIENT_ID}' ]
    grep -Eq '^JWT_GATE_COPILOT_CLIENT_ID=ENC\[AES256_GCM,data:[^]]+\]$' "${SECRETS}"
}

@test "DOMAINNAME is SOPS-encrypted" {
    grep -Eq '^DOMAINNAME=ENC\[AES256_GCM,data:[^]]+\]$' "${SECRETS}"
}
