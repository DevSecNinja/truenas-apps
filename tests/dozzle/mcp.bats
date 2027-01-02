#!/usr/bin/env bats
# Static checks for Dozzle's auth provider and MCP router in
# services/dozzle/compose.yaml. Pocket ID (oidc) owns UI sign-in behind
# Forward Auth. On /api/mcp, Traefik's header secret is the outer gate and
# Dozzle's DOZZLE_MCP_TOKEN bearer is the inner gate. Dozzle's own OAuth
# endpoints must never be routed without Forward Auth.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/dozzle/compose.yaml"
    SECRETS="${REPO_ROOT}/services/dozzle/secret.sops.env"
}

# Prints the dozzle service labels, read without interpolation.
labels() {
    yq -r '.services.dozzle.labels[]' "${COMPOSE}"
}

# Prints the value of one dozzle service label.
label() {
    labels | awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

# Prints the environment list of one service.
env_of() {
    yq -r ".services.\"$1\".environment[]" "${COMPOSE}"
}

# Prints the names of every Traefik router defined on the dozzle service.
routers() {
    labels | sed -n 's/^traefik\.http\.routers\.\([^.]*\)\..*/\1/p' | sort -u
}

@test "MCP is enabled on the dozzle service" {
    run env_of dozzle
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"DOZZLE_ENABLE_MCP=true"* ]]
}

@test "Dozzle uses the oidc auth provider with Pocket ID" {
    run env_of dozzle
    [ "${status}" -eq 0 ]
    grep -qx 'DOZZLE_AUTH_PROVIDER=oidc' <<<"${output}"
    [ "$(grep -c '^DOZZLE_AUTH_PROVIDER=' <<<"${output}")" -eq 1 ]
    [[ "${output}" == *'DOZZLE_AUTH_OIDC_ISSUER=https://id.${DOMAINNAME}'* ]]
    [[ "${output}" == *"DOZZLE_AUTH_TTL=8h"* ]]
    # forward-proxy trusts Remote-User and grants every role without a roles header.
    [[ "${output}" != *"forward-proxy"* ]]
}

@test "the init container validates secrets for the same auth provider" {
    dozzle="$(env_of dozzle | grep '^DOZZLE_AUTH_PROVIDER=')"
    init="$(env_of dozzle-init | grep '^DOZZLE_AUTH_PROVIDER=')"
    [ "${dozzle}" = "${init}" ]
    script="$(yq -r '.services."dozzle-init".command[2]' "${COMPOSE}")"
    for name in DOMAINNAME DOZZLE_AUTH_OIDC_CLIENT_ID DOZZLE_AUTH_OIDC_CLIENT_SECRET DOZZLE_MCP_TOKEN; do
        [[ "${script}" == *"\"\$\${${name}:-}\""* ]]
    done
    [[ "${script}" == *"grep -Eqx '[A-Za-z0-9]{32,}'"* ]]
    [ "$(yq -r '.services.dozzle.depends_on."dozzle-init".condition' "${COMPOSE}")" = "service_completed_successfully" ]
}

@test "OIDC and MCP credentials are not set inline in compose" {
    local service name
    for service in dozzle dozzle-init; do
        for name in DOZZLE_AUTH_OIDC_CLIENT_ID DOZZLE_AUTH_OIDC_CLIENT_SECRET DOZZLE_MCP_TOKEN; do
            # Each secret arrives only by interpolation from the stack's .env.
            [ "$(env_of "${service}" | grep "^${name}=")" = "${name}=\${${name}:-}" ]
        done
    done
}

@test "the header secret stays out of both container environments" {
    # Dozzle logs "Unexpected environment variable" for unknown DOZZLE_* names.
    # Traefik reads the secret only from the interpolated router label.
    [ "$(yq -r '.services.dozzle.env_file[].path' "${COMPOSE}")" = "../shared/env/tz.env" ]
    [ "$(yq -r '.services."dozzle-init".env_file' "${COMPOSE}")" = "null" ]
    local service
    for service in dozzle dozzle-init; do
        run env_of "${service}"
        [ "${status}" -eq 0 ]
        [[ "${output}" != *DOZZLE_MCP_PROXY_TOKEN* ]]
    done
}

@test "shell and actions stay disabled" {
    run env_of dozzle
    [[ "${output}" != *"DOZZLE_ENABLE_SHELL"* ]]
    [[ "${output}" != *"DOZZLE_ENABLE_ACTIONS"* ]]
    [ "$(yq -r '.services."dozzle-docker-proxy".environment[]' "${COMPOSE}" | grep -c '^POST=0')" -eq 1 ]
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
    [ "$(label traefik.http.routers.dozzle-rtr.rule)" = 'Host(`logs.${DOMAINNAME}`)' ]
}

@test "the MCP router passes the inner bearer through to Dozzle" {
    # Only the outer header secret is removed; Dozzle must see Authorization.
    [ "$(labels | grep -c '^traefik\.http\.middlewares\.')" -eq 1 ]
    ! labels | grep -qi 'authorization'
}

@test "only the MCP and health check paths are routed without Forward Auth" {
    [ "$(routers | tr '\n' ' ')" = "dozzle-mcp-rtr dozzle-monitor dozzle-rtr " ]
    for router in $(routers); do
        middlewares="$(label "traefik.http.routers.${router}.middlewares")"
        [[ ",${middlewares}," == *",chain-auth@file,"* ]] && continue
        rule="$(label "traefik.http.routers.${router}.rule")"
        [[ "${rule}" != *PathPrefix* && "${rule}" != *PathRegexp* ]]
        [[ "${rule}" == *'Path(`/api/mcp`)'* || "${rule}" == *'Path(`/healthcheck`)'* ]]
        # Dozzle's OAuth server, OIDC login and discovery stay behind Forward Auth.
        [[ "${rule}" != *oauth* && "${rule}" != *well-known* && "${rule}" != *'/api/auth'* ]]
    done
}

@test "no other Traefik config routes to Dozzle" {
    ! grep -rlE 'logs\.\$\{DOMAINNAME\}|dozzle' "${REPO_ROOT}/services/traefik/config"
}

@test "the MCP and OIDC secrets are SOPS-encrypted" {
    for name in DOZZLE_MCP_PROXY_TOKEN DOZZLE_MCP_TOKEN DOZZLE_AUTH_OIDC_CLIENT_ID DOZZLE_AUTH_OIDC_CLIENT_SECRET; do
        grep -Eq "^${name}=ENC\[AES256_GCM,data:[^]]+\]$" "${SECRETS}"
    done
}
