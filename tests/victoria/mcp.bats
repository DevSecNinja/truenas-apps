#!/usr/bin/env bats
# Offline checks of the read-only MCP servers in services/victoria. The
# jwt-gate ForwardAuth (Pocket ID token, audience and scope) and the LAN/VPN
# allowlist are the outer gate on /mcp; each server's MCP_AUTH_TOKEN bearer,
# which only jwt-gate injects, is the inner gate. The servers reach the
# stores only over the internal victoria-mcp network. Reads tracked files only.

bats_require_minimum_version 1.5.0

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/victoria/compose.yaml"
    export REPO_ROOT COMPOSE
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

# Prints the value of one label of service $1.
label() {
    q ".services.\"$1\".labels[]" | awk -v key="$2=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

# Prints the names of every Traefik router defined on service $1.
routers() {
    q ".services.\"$1\".labels[]" | sed -n 's/^traefik\.http\.routers\.\([^.]*\)\..*/\1/p' | sort -u
}

# Runs the entrypoint wrapper of service $1 with MCP_AUTH_TOKEN=$2, after
# undoing Compose's $$ escaping. The server binary is absent here, so a token
# that passes the check ends in exec's "not found" (127) instead of exit 1.
_wrapper() {
    local script
    script="$(q ".services.\"$1\".entrypoint[2]" | sed 's/\$\$/$/g')"
    MCP_AUTH_TOKEN="$2" sh -ec "${script}"
}

@test "both MCP servers are pinned, non-root and hardened" {
    local service
    for service in victoria-metrics-mcp victoria-logs-mcp; do
        [[ "$(q ".services.\"${service}\".image")" =~ ^ghcr\.io/victoriametrics/mcp-victoria(metrics|logs):v[0-9.]+@sha256:[0-9a-f]{64}$ ]]
        [ "$(q ".services.\"${service}\".user")" = "3142:3142" ]
        [ "$(q ".services.\"${service}\".read_only")" = "true" ]
        [ "$(q ".services.\"${service}\".cap_drop | join(\",\")")" = "ALL" ]
        [ "$(q ".services.\"${service}\".cap_add")" = "null" ]
        [ "$(q ".services.\"${service}\".security_opt | join(\",\")")" = "no-new-privileges=true" ]
        [ "$(q ".services.\"${service}\".pids_limit")" = "100" ]
        [ "$(q ".services.\"${service}\".ports")" = "null" ]
        [ "$(q ".services.\"${service}\".volumes")" = "null" ]
        [ "$(q ".services.\"${service}\".tmpfs | join(\",\")")" = "/tmp" ]
        [ "$(q ".services.\"${service}\".healthcheck.test[1]")" = "wget" ]
    done
}

@test "the MCP servers sit only on the internal victoria-mcp network with the stores and Traefik" {
    [ "$(q '.networks."victoria-mcp".internal')" = "true" ]
    [ "$(q '.networks."victoria-mcp".enable_ipv6')" = "false" ]
    [ "$(q '.networks."victoria-mcp".ipam')" = "null" ]
    [ "$(q '.services."victoria-metrics-mcp".networks | join(",")')" = "victoria-mcp" ]
    [ "$(q '.services."victoria-logs-mcp".networks | join(",")')" = "victoria-mcp" ]
    q '.services."victoria-metrics".networks[]' | grep -qx victoria-mcp
    q '.services."victoria-logs".networks[]' | grep -qx victoria-mcp
    local traefik="${REPO_ROOT}/services/traefik/compose.yaml"
    [ "$(yq -r '.services.traefik.networks | has("victoria-mcp")' "${traefik}")" = "true" ]
    [ "$(yq -r '.networks."victoria-mcp".external' "${traefik}")" = "true" ]
}

# Defence in depth: the MCP servers and the stores' read APIs are reachable
# only through Traefik, so no other stack may join victoria-mcp and the MCP
# servers publish no port.
@test "only the stores, the MCP servers and Traefik join victoria-mcp, in any compose file" {
    [ "$(q '.services."victoria-metrics-mcp".ports')" = "null" ]
    [ "$(q '.services."victoria-logs-mcp".ports')" = "null" ]
    assert_equal "$(network_members "${REPO_ROOT}" victoria-mcp)" \
        "traefik/traefik,victoria/victoria-logs,victoria/victoria-logs-mcp,victoria/victoria-metrics,victoria/victoria-metrics-mcp"
}

@test "each server talks to its own store over HTTP mode with its own bearer token" {
    run q '.services."victoria-metrics-mcp".environment | to_entries[] | .key + "=" + .value'
    assert_line 'MCP_SERVER_MODE=http'
    assert_line 'MCP_LISTEN_ADDR=:8080'
    assert_line 'MCP_AUTH_TOKEN=${VICTORIA_METRICS_MCP_TOKEN:-}'
    assert_line 'MCP_LOG_LEVEL=info'
    assert_line 'VM_INSTANCE_ENTRYPOINT=http://victoria-metrics:8428'
    assert_line 'VM_INSTANCE_TYPE=single'
    run q '.services."victoria-logs-mcp".environment | to_entries[] | .key + "=" + .value'
    assert_line 'MCP_SERVER_MODE=http'
    assert_line 'MCP_LISTEN_ADDR=:8081'
    assert_line 'MCP_AUTH_TOKEN=${VICTORIA_LOGS_MCP_TOKEN:-}'
    assert_line 'MCP_LOG_LEVEL=info'
    assert_line 'VL_INSTANCE_ENTRYPOINT=http://victoria-logs:9428'
    # Only the one token each server needs; never the whole .env.
    [ "$(q '[.services[] | select(.env_file != null) | .env_file[].path | select(. == ".env")] | length')" = "0" ]
}

@test "#1761: both servers run stateless, so a request without Mcp-Session-Id is served" {
    [ "$(q '.services."victoria-metrics-mcp".environment.MCP_STATELESS')" = "true" ]
    [ "$(q '.services."victoria-logs-mcp".environment.MCP_STATELESS')" = "true" ]
    # Traefik reaches them over victoria-mcp, not loopback, so the guard stays on.
    [ "$(q '.services."victoria-metrics-mcp".environment.MCP_DISABLE_LOCALHOST_PROTECTION')" = "null" ]
    [ "$(q '.services."victoria-logs-mcp".environment.MCP_DISABLE_LOCALHOST_PROTECTION')" = "null" ]
}

@test "raw export, flags, debug helpers and test_rules stay disabled" {
    local tools tool
    tools=",$(q '.services."victoria-metrics-mcp".environment.MCP_DISABLED_TOOLS'),"
    for tool in export flags metric_relabel_debug downsampling_filters_debug retention_filters_debug test_rules; do
        [[ "${tools}" == *",${tool},"* ]] || fail "victoria-metrics-mcp does not disable ${tool}"
    done
    [ "$(q '.services."victoria-logs-mcp".environment.MCP_DISABLED_TOOLS')" = "flags" ]
}

@test "the entrypoint wrapper refuses an empty, short or non-hex token" {
    local service token
    for service in victoria-metrics-mcp victoria-logs-mcp; do
        for token in "" "abc" "$(printf 'A%.0s' {1..64})" "$(printf '0%.0s' {1..63})" "$(printf '0%.0s' {1..65})" "$(printf 'g%.0s' {1..64})"; do
            run _wrapper "${service}" "${token}"
            assert_failure 1
            assert_output --partial "must be 64 lowercase hex characters"
        done
        # A valid token passes the check and execs the server binary, which
        # does not exist outside the image: exit 127.
        run -127 _wrapper "${service}" "$(printf '0a%.0s' {1..32})"
        refute_output --partial "must be 64 lowercase hex characters"
    done
}

@test "the MCP routers match only the exact path and methods" {
    local store rule methods
    for store in victoria-metrics victoria-logs; do
        rule="$(label "${store}-mcp" "traefik.http.routers.${store}-mcp-rtr.rule")"
        methods='(Method(`POST`) || Method(`GET`) || Method(`DELETE`))'
        [ "${rule}" = "Host(\`${store}.\${DOMAINNAME}\`) && Path(\`/mcp\`) && ${methods}" ]
    done
}

@test "the MCP routers are https-only, LAN/VPN-gated and use the jwt-gate ForwardAuth" {
    local store labels
    for store in victoria-metrics victoria-logs; do
        [ "$(label "${store}-mcp" "traefik.http.routers.${store}-mcp-rtr.entrypoints")" = "https" ]
        [ "$(label "${store}-mcp" "traefik.http.routers.${store}-mcp-rtr.middlewares")" = "chain-no-auth-mobile@file,jwt-gate-${store}@docker" ]
        [ "$(label "${store}-mcp" "traefik.http.routers.${store}-mcp-rtr.service")" = "${store}-mcp-svc" ]
        [ "$(label "${store}-mcp" "traefik.docker.network")" = "victoria-mcp" ]
        labels="$(q ".services.\"${store}-mcp\".labels[]")"
        # No local middlewares and no static credential in labels: jwt-gate
        # holds the upstream token and swaps it in.
        run grep -c '^traefik\.http\.middlewares\.' <<<"${labels}"
        assert_output "0"
        run grep -qiE 'authorization|token' <<<"${labels}"
        assert_failure
    done
}

@test "jwt-gate has a route for each MCP server that injects that server's token" {
    local gate="${REPO_ROOT}/services/jwt-gate/config/jwt-gate.json"
    local gate_compose="${REPO_ROOT}/services/jwt-gate/compose.yaml"
    local store env
    for store in victoria-metrics victoria-logs; do
        [ "$(yq -p json -r ".routes.\"${store}\".resource" "${gate}")" = "https://${store}.\${DOMAINNAME}/mcp" ]
        env="$(yq -p json -r ".routes.\"${store}\".upstream_token_env" "${gate}")"
        [ "$(q ".services.\"${store}-mcp\".environment.MCP_AUTH_TOKEN")" = "\${${env}:-}" ]
        yq -r '.services."jwt-gate".labels[]' "${gate_compose}" |
            grep -qx "traefik.http.middlewares.jwt-gate-${store}.forwardauth.address=http://jwt-gate:8080/verify/${store}"
    done
}

@test "only /mcp and the Gatus readiness check are routed to the MCP servers" {
    local store
    for store in victoria-metrics victoria-logs; do
        [ "$(routers "${store}-mcp" | tr '\n' ' ')" = "${store}-mcp-monitor ${store}-mcp-rtr " ]
        [ "$(label "${store}-mcp" "traefik.http.routers.${store}-mcp-monitor.rule")" = "Host(\`${store}.\${DOMAINNAME}\`) && Path(\`/health/readiness\`) && Method(\`GET\`)" ]
        [ "$(label "${store}-mcp" "traefik.http.routers.${store}-mcp-monitor.entrypoints")" = "monitoring" ]
        [ "$(label "${store}-mcp" "gatus.url")" = "http://172.30.100.6:8444/health/readiness" ]
        [ "$(label "${store}-mcp" "gatus.headers.Host")" = "${store}.\${DOMAINNAME}" ]
        label "${store}-mcp" "gatus.alerts" | grep -q email
    done
}

@test "the store UI routers never match /mcp" {
    local store rule
    for store in victoria-metrics victoria-logs; do
        rule="$(label "${store}" "traefik.http.routers.${store}-rtr.rule")"
        [[ "${rule}" != *'/mcp'* ]]
        [[ "${rule}" != *'PathPrefix(`/`)'* ]]
    done
}
