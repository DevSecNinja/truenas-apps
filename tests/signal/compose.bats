#!/usr/bin/env bats
# Offline source-policy checks for the shared Signal stack (services/signal) and its
# Internal API gateway plumbing. These assert isolation and hardening rules; they do
# not start containers (the disposable Podman e2e covers runtime behaviour).

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    command -v yq >/dev/null || skip "yq is required"

    COMPOSE="${REPO_ROOT}/services/signal/compose.yaml"
    SQUID_CONF="${REPO_ROOT}/services/signal/config/signal-squid.conf"
    TRAEFIK_COMPOSE="${REPO_ROOT}/services/traefik/compose.yaml"
    CHAINS="${REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
    MIDDLEWARES="${REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
    SERVICES="signal-init signal signal-egress"
}

@test "signal: every image is registry-prefixed and digest-pinned" {
    local svc image
    for svc in ${SERVICES}; do
        image="$(yq -r ".services.\"${svc}\".image" "${COMPOSE}")"
        [[ "${image}" =~ ^docker\.io/[a-z0-9._/-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$ ]] || {
            echo "unpinned image for ${svc}: ${image}" >&2
            return 1
        }
    done
}

@test "signal: bbernhard image runs in json-rpc mode as the non-root service account" {
    run yq -r '.services.signal.image' "${COMPOSE}"
    assert_output --partial "docker.io/bbernhard/signal-cli-rest-api:"
    run yq -r '.services.signal.environment[] | select(test("^MODE="))' "${COMPOSE}"
    assert_output "MODE=json-rpc"
    run yq -r '.services.signal.user' "${COMPOSE}"
    assert_output "3141:3141"
}

@test "signal: the registry entry matches the container user" {
    run jq -r '.apps.signal | [.account_name, .account_id, .admin_group_member] | join(" ")' "${REPO_ROOT}/truenas-apps.json"
    assert_output "svc-app-signal 3141 false"
}

@test "signal: no service publishes ports or carries a Traefik router" {
    local svc
    for svc in ${SERVICES}; do
        run yq -r ".services.\"${svc}\".ports // [] | length" "${COMPOSE}"
        assert_output "0"
        run yq -r "(.services.\"${svc}\".labels // []) | map(select(test(\"^traefik\\.http\\.(routers|middlewares)\"))) | length" "${COMPOSE}"
        assert_output "0"
    done
}

@test "signal: the stack only provides the Traefik service; routers belong to consumer PRs" {
    run yq -r '.services.signal.labels[] | select(test("^traefik"))' "${COMPOSE}"
    assert_output "$(printf 'traefik.enable=true\ntraefik.docker.network=signal-frontend\ntraefik.http.services.signal-svc.loadbalancer.server.port=8080')"
}

@test "signal: the stack defines no consumer networks and keeps signal-cli off any routed network" {
    run yq -r '.networks | keys | sort | join(" ")' "${COMPOSE}"
    assert_output "signal-egress signal-egress-control signal-frontend"
    run yq -r '.services.signal.networks[]' "${COMPOSE}"
    assert_output "$(printf 'signal-frontend\nsignal-egress-control')"
    run yq -r '.networks."signal-frontend".internal' "${COMPOSE}"
    assert_output "true"
    run yq -r '.networks."signal-egress-control".internal' "${COMPOSE}"
    assert_output "true"
}

@test "signal: only the egress proxy joins the routed egress network" {
    run yq -r '.services | to_entries | .[] | select((.value.networks // []) | any_c(. == "signal-egress")) | .key' "${COMPOSE}"
    assert_output "signal-egress"
    run yq -r '.networks."signal-egress".internal // false' "${COMPOSE}"
    assert_output "false"
}

@test "signal: signal-cli is routed through the proxy and ignores untrusted attachments" {
    run yq -r '.services.signal.environment[]' "${COMPOSE}"
    assert_output --partial "-Dhttps.proxyHost=signal-egress"
    assert_output --partial "JSON_RPC_IGNORE_ATTACHMENTS=true"
    assert_output --partial "JSON_RPC_IGNORE_STORIES=true"
}

@test "signal: services apply the repo container hardening baseline" {
    local svc
    for svc in ${SERVICES}; do
        run yq -r ".services.\"${svc}\" | [.read_only, (.cap_drop | join(\",\")), (.security_opt | join(\",\")), (.pids_limit <= 100), (.mem_limit != null)] | join(\" \")" "${COMPOSE}"
        assert_output "true ALL no-new-privileges=true true true"
    done
    for svc in signal signal-egress; do
        run yq -r ".services.\"${svc}\".healthcheck.test != null" "${COMPOSE}"
        assert_output "true"
    done
}

@test "signal: read-only signal container has writable exec tmpfs for /tmp and /run" {
    run yq -r '.services.signal.tmpfs[]' "${COMPOSE}"
    assert_output --partial "/tmp:exec,"
    assert_output --partial "/run:exec,"
}

@test "signal: every network disables IPv6" {
    run yq -r '.networks[] | .enable_ipv6' "${COMPOSE}"
    assert_output "$(printf 'false\nfalse\nfalse')"
}

@test "signal: state is mounted only into signal-cli and the init container, never config" {
    run yq -r '.services.signal.volumes[]' "${COMPOSE}"
    assert_output "./data:/home/.local/share/signal-cli"
    run yq -r '.services."signal-init".volumes[]' "${COMPOSE}"
    assert_output "./data:/signal-data"
    run yq -r '.services."signal-init".network_mode' "${COMPOSE}"
    assert_output "none"
}

@test "signal: the stack needs no secrets and ships none" {
    [ ! -e "${REPO_ROOT}/services/signal/secret.sops.env" ]
    run yq -r '[.services[] | .env_file // [] | .[] | .path // .] | map(select(test("secret|\\.env$") and (test("tz\\.env") | not))) | length' "${COMPOSE}"
    assert_output "0"
}

@test "signal: egress proxy allows only CONNECT to signal.org on 443 and denies everything else" {
    run grep -E '^http_access allow ' "${SQUID_CONF}"
    assert_output "http_access allow CONNECT signal_domains tls_ports"
    run grep -E '^acl (signal_domains|tls_ports) ' "${SQUID_CONF}"
    assert_output "$(printf 'acl signal_domains dstdomain -n .signal.org\nacl tls_ports port 443')"
    run cat "${SQUID_CONF}"
    assert_output --partial "http_access deny all"
    refute_output --partial "http_access allow all"
}

@test "signal: egress proxy denies non-public and special-use destinations, including IPv6, before allowing CONNECT" {
    run grep -E '^acl (eligible|forbidden)_destination ' "${SQUID_CONF}"
    assert_output --partial "acl eligible_destination dst 1.0.0.0-223.255.255.255 2000::/3"
    assert_output --partial "acl forbidden_destination dst 2001::/23 2001:db8::/32 2002::/16 3fff::/20"
    run grep -E '^http_access (deny !eligible_destination|deny forbidden_destination|allow CONNECT)' "${SQUID_CONF}"
    assert_line --index 0 --partial "deny !eligible_destination"
    assert_line --index 1 --partial "deny forbidden_destination"
    assert_line --index 2 --partial "allow CONNECT"
}

@test "signal: egress proxy mounts its config read-only from the git-tracked config directory" {
    run yq -r '.services."signal-egress".volumes[]' "${COMPOSE}"
    assert_output "./config/signal-squid.conf:/etc/squid/squid.conf:ro"
}

@test "signal: Traefik joins the provider network and no consumer network exists yet" {
    run yq -r '.services.traefik.networks | has("signal-frontend")' "${TRAEFIK_COMPOSE}"
    assert_output "true"
    run yq -r '.networks."signal-frontend".external' "${TRAEFIK_COMPOSE}"
    assert_output "true"
    run yq -r '.networks | keys | map(select(test("^api-.*signal|signal.*api"))) | length' "${TRAEFIK_COMPOSE}"
    assert_output "0"
}

@test "signal: the gateway chain caps the body, rate-limits strictly and strips identity headers" {
    run yq -r '.http.middlewares."chain-internal-api-signal".chain.middlewares | join(",")' "${CHAINS}"
    assert_output "middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit-strict,middlewares-signal-body-limit,middlewares-secure-headers"
    run yq -r '.http.middlewares."middlewares-signal-body-limit".buffering | [.maxRequestBodyBytes, .memRequestBodyBytes] | join(" ")' "${MIDDLEWARES}"
    assert_output "65536 65536"
}

@test "signal: no Internal API allowlist entry exists before a consumer PR adds one" {
    run yq -r '.http.middlewares."internal-api-ipallowlist".ipAllowList.sourceRange | map(select(test("^172\\.30\\.100\\.(6[4-9]|[7-9][0-9]|1[0-2][0-9])/"))) | length' "${MIDDLEWARES}"
    assert_output "0"
}
