#!/usr/bin/env bats
# Static checks for Outline's MCP router in services/outline/compose.yaml.
# On /mcp, Traefik's header secret is the outer gate and Outline's API key in
# Authorization is the inner gate. Everything else stays behind Forward Auth.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/outline/compose.yaml"
    SECRETS="${REPO_ROOT}/services/outline/secret.sops.env"
}

# Prints the outline service labels, read without interpolation.
labels() {
    yq -r '.services.outline.labels[]' "${COMPOSE}"
}

# Prints the value of one outline service label.
label() {
    labels | awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

# Prints the names of every Traefik router defined on the outline service.
routers() {
    labels | sed -n 's/^traefik\.http\.routers\.\([^.]*\)\..*/\1/p' | sort -u
}

@test "the MCP router requires the exact path, the SOPS header secret and the length guard" {
    rule="$(label traefik.http.routers.outline-mcp-rtr.rule)"
    [[ "${rule}" == *'Host(`docs.${DOMAINNAME}`)'* ]]
    [[ "${rule}" == *'Path(`/mcp`)'* ]]
    [[ "${rule}" != *PathPrefix* && "${rule}" != *PathRegexp* ]]
    [[ "${rule}" == *'Header(`X-Outline-Mcp-Token`, `${OUTLINE_MCP_PROXY_TOKEN}`)'* ]]
    [[ "${rule}" == *'HeaderRegexp(`X-Outline-Mcp-Token`, `^[0-9a-f]{128}$`)'* ]]
    # Only the method group may use ||; anything else could bypass the token.
    methods='(Method(`POST`) || Method(`GET`))'
    [[ "${rule}" == *"${methods}"* ]]
    [[ "${rule//"${methods}"/}" != *'||'* ]]
}

@test "the MCP router is https-only, LAN/VPN-gated, observable and strips the token" {
    [ "$(label traefik.http.routers.outline-mcp-rtr.entrypoints)" = "https" ]
    [ "$(label traefik.http.routers.outline-mcp-rtr.priority)" = "110" ]
    [ "$(label traefik.http.routers.outline-mcp-rtr.middlewares)" = "chain-no-auth-mobile@file,outline-mcp-strip" ]
    [ "$(label traefik.http.routers.outline-mcp-rtr.service)" = "outline-svc" ]
    [ "$(label traefik.http.routers.outline-mcp-rtr.observability.accesslogs)" = "true" ]
    [ "$(label traefik.http.routers.outline-mcp-rtr.observability.metrics)" = "true" ]
    labels | grep -qx 'traefik.http.middlewares.outline-mcp-strip.headers.customrequestheaders.X-Outline-Mcp-Token='
}

@test "the MCP router passes the API key through to Outline" {
    # Only the outer header secret is removed; Outline must see Authorization.
    [ "$(labels | grep -c '^traefik\.http\.middlewares\.')" -eq 1 ]
    ! labels | grep -qi 'authorization'
}

@test "the UI router keeps Forward Auth" {
    [ "$(label traefik.http.routers.outline-rtr.middlewares)" = "chain-auth@file" ]
    [ "$(label traefik.http.routers.outline-rtr.rule)" = 'Host(`docs.${DOMAINNAME}`)' ]
}

@test "only the MCP and health check paths are routed without Forward Auth" {
    [ "$(routers | tr '\n' ' ')" = "outline-mcp-rtr outline-monitor outline-rtr " ]
    for router in $(routers); do
        middlewares="$(label "traefik.http.routers.${router}.middlewares")"
        [[ ",${middlewares}," == *",chain-auth@file,"* ]] && continue
        rule="$(label "traefik.http.routers.${router}.rule")"
        [[ "${rule}" != *PathPrefix* && "${rule}" != *PathRegexp* ]]
        [[ "${rule}" == *'Path(`/mcp`)'* || "${rule}" == *'Path(`/_health`)'* ]]
        # Outline's OAuth server and discovery stay behind Forward Auth.
        [[ "${rule}" != *oauth* && "${rule}" != *well-known* ]]
    done
}

@test "the MCP header secret is SOPS-encrypted" {
    grep -Eq '^OUTLINE_MCP_PROXY_TOKEN=ENC\[AES256_GCM,data:[^]]+\]$' "${SECRETS}"
}
