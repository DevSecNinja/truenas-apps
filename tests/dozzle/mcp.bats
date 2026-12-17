#!/usr/bin/env bats
# Static checks for Dozzle's MCP router in services/dozzle/compose.yaml.
# Dozzle has no auth provider, so it ignores DOZZLE_MCP_TOKEN and leaves
# /api/mcp open; Traefik must enforce the header secret instead.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/dozzle/compose.yaml"
}

# Prints the dozzle service labels, read without interpolation.
labels() {
    yq -r '.services.dozzle.labels[]' "${COMPOSE}"
}

# Prints the value of one dozzle service label.
label() {
    labels | awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

@test "MCP is enabled on the dozzle service" {
    run yq -r '.services.dozzle.environment[]' "${COMPOSE}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"DOZZLE_ENABLE_MCP=true"* ]]
}

@test "the MCP router requires the exact path, the SOPS header secret and the length guard" {
    rule="$(label traefik.http.routers.dozzle-mcp-rtr.rule)"
    [[ "${rule}" == *'Host(`logs.${DOMAINNAME}`)'* ]]
    [[ "${rule}" == *'Path(`/api/mcp`)'* ]]
    [[ "${rule}" != *PathPrefix* && "${rule}" != *PathRegexp* ]]
    [[ "${rule}" == *'Header(`X-Dozzle-Mcp-Token`, `${DOZZLE_MCP_PROXY_TOKEN}`)'* ]]
    [[ "${rule}" == *'HeaderRegexp(`X-Dozzle-Mcp-Token`, `^[0-9a-f]{128}$`)'* ]]
    # Only the method group may use ||; anything else could bypass the token.
    methods='(Method(`POST`) || Method(`GET`))'
    [[ "${rule}" == *"${methods}"* ]]
    [[ "${rule//"${methods}"/}" != *'||'* ]]
}

@test "the MCP router is https-only, LAN/VPN-gated and strips the token" {
    [ "$(label traefik.http.routers.dozzle-mcp-rtr.entrypoints)" = "https" ]
    [ "$(label traefik.http.routers.dozzle-mcp-rtr.middlewares)" = "chain-no-auth-mobile@file,dozzle-mcp-strip" ]
    [ "$(label traefik.http.routers.dozzle-mcp-rtr.service)" = "dozzle-svc" ]
    labels | grep -qx 'traefik.http.middlewares.dozzle-mcp-strip.headers.customrequestheaders.X-Dozzle-Mcp-Token='
}

@test "the monitoring router only serves the Gatus health check" {
    [ "$(label traefik.http.routers.dozzle-monitor.rule)" = 'Host(`logs.${DOMAINNAME}`) && Path(`/healthcheck`) && Method(`GET`)' ]
    [ "$(label traefik.http.routers.dozzle-monitor.entrypoints)" = "monitoring" ]
    [ "$(label gatus.url)" = "http://172.30.100.6:8444/healthcheck" ]
}

@test "the UI router keeps Forward Auth" {
    [ "$(label traefik.http.routers.dozzle-rtr.middlewares)" = "chain-auth@file" ]
}

@test "the MCP token is SOPS-encrypted" {
    grep -Eq '^DOZZLE_MCP_PROXY_TOKEN=ENC\[AES256_GCM,data:[^]]+\]$' \
        "${REPO_ROOT}/services/dozzle/secret.sops.env"
}
