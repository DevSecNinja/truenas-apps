#!/usr/bin/env bats
# Static checks for Memos' MCP router in services/memos/compose.yaml.
# On /mcp, Traefik's header secret is the outer gate and Memos' personal access
# token in Authorization is the inner gate. Everything else stays behind
# Forward Auth.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/memos/compose.yaml"
    SECRETS="${REPO_ROOT}/services/memos/secret.sops.env"
}

# Prints the memos service labels, read without interpolation.
labels() {
    yq -r '.services.memos.labels[]' "${COMPOSE}"
}

# Prints the value of one memos service label.
label() {
    labels | awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

# Prints the names of every Traefik router defined on the memos service.
routers() {
    labels | sed -n 's/^traefik\.http\.routers\.\([^.]*\)\..*/\1/p' | sort -u
}

@test "the MCP router requires the exact path, the SOPS header secret and the length guard" {
    rule="$(label traefik.http.routers.memos-mcp-rtr.rule)"
    [[ "${rule}" == *'Host(`memos.${DOMAINNAME}`)'* ]]
    [[ "${rule}" == *'Path(`/mcp`)'* ]]
    [[ "${rule}" != *PathPrefix* && "${rule}" != *PathRegexp* ]]
    [[ "${rule}" == *'Header(`X-Memos-Mcp-Token`, `${MEMOS_MCP_PROXY_TOKEN}`)'* ]]
    [[ "${rule}" == *'HeaderRegexp(`X-Memos-Mcp-Token`, `^[0-9a-f]{128}$`)'* ]]
    # Only the method group may use ||; anything else could bypass the token.
    methods='(Method(`POST`) || Method(`GET`))'
    [[ "${rule}" == *"${methods}"* ]]
    [[ "${rule//"${methods}"/}" != *'||'* ]]
}

@test "the MCP router is https-only, LAN/VPN-gated, observable and strips the token" {
    [ "$(label traefik.http.routers.memos-mcp-rtr.entrypoints)" = "https" ]
    [ "$(label traefik.http.routers.memos-mcp-rtr.priority)" = "110" ]
    [ "$(label traefik.http.routers.memos-mcp-rtr.middlewares)" = "chain-no-auth-mobile@file,memos-mcp-strip" ]
    [ "$(label traefik.http.routers.memos-mcp-rtr.service)" = "memos" ]
    [ "$(label traefik.http.routers.memos-mcp-rtr.observability.accesslogs)" = "true" ]
    [ "$(label traefik.http.routers.memos-mcp-rtr.observability.metrics)" = "true" ]
    labels | grep -qx 'traefik.http.middlewares.memos-mcp-strip.headers.customrequestheaders.X-Memos-Mcp-Token='
}

@test "the MCP router passes the access token through to Memos" {
    # Only the outer header secret is removed; Memos must see Authorization.
    [ "$(labels | grep -c '^traefik\.http\.middlewares\.')" -eq 1 ]
    ! labels | grep -qi 'authorization'
}

@test "the UI router keeps Forward Auth" {
    [ "$(label traefik.http.routers.memos-rtr.middlewares)" = "chain-auth-memos@file" ]
    [ "$(label traefik.http.routers.memos-rtr.rule)" = 'Host(`memos.${DOMAINNAME}`)' ]
}

@test "only the MCP and health check paths are routed without Forward Auth" {
    [ "$(routers | tr '\n' ' ')" = "memos-mcp-rtr memos-monitor memos-rtr " ]
    for router in $(routers); do
        middlewares="$(label "traefik.http.routers.${router}.middlewares")"
        [[ ",${middlewares}," == *",chain-auth-memos@file,"* ]] && continue
        rule="$(label "traefik.http.routers.${router}.rule")"
        [[ "${rule}" != *PathPrefix* && "${rule}" != *PathRegexp* ]]
        [[ "${rule}" == *'Path(`/mcp`)'* || "${rule}" == *'Path(`/healthz`)'* ]]
        # The REST API stays behind Forward Auth; MCP reaches it in-process.
        [[ "${rule}" != *'/api/'* && "${rule}" != *well-known* ]]
    done
}

@test "the MCP header secret is SOPS-encrypted" {
    grep -Eq '^MEMOS_MCP_PROXY_TOKEN=ENC\[AES256_GCM,data:[^]]+\]$' "${SECRETS}"
}
