#!/usr/bin/env bats
# Offline source-policy checks for the OpenClaw Signal sidecars in services/openclaw/compose.yaml.
# These assert isolation and hardening rules; they do not start containers.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    command -v yq >/dev/null || skip "yq is required"

    COMPOSE="${REPO_ROOT}/services/openclaw/compose.yaml"
    SQUID_CONF="${REPO_ROOT}/services/openclaw/config/signal-squid.conf"
    SIGNAL_SERVICES="openclaw-signal-init openclaw-signal openclaw-signal-egress"
}

@test "signal: every sidecar image is registry-prefixed and digest-pinned" {
    local svc image
    for svc in ${SIGNAL_SERVICES}; do
        image="$(yq -r ".services.\"${svc}\".image" "${COMPOSE}")"
        [[ "${image}" =~ ^docker\.io/[a-z0-9._/-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$ ]] || {
            echo "unpinned image for ${svc}: ${image}" >&2
            return 1
        }
    done
}

@test "signal: bbernhard image runs in json-rpc mode, the only mode OpenClaw's container transport supports" {
    run yq -r '.services."openclaw-signal".image' "${COMPOSE}"
    assert_output --partial "docker.io/bbernhard/signal-cli-rest-api:"
    run yq -r '.services."openclaw-signal".environment[] | select(test("^MODE="))' "${COMPOSE}"
    assert_output "MODE=json-rpc"
}

@test "signal: sidecars publish no ports and carry no Traefik labels" {
    local svc
    for svc in ${SIGNAL_SERVICES}; do
        run yq -r ".services.\"${svc}\".ports // [] | length" "${COMPOSE}"
        assert_output "0"
        run yq -r "(.services.\"${svc}\".labels // []) | map(select(test(\"^traefik\"))) | length" "${COMPOSE}"
        assert_output "0"
    done
}

@test "signal: only openclaw and openclaw-signal join the internal openclaw-signal network" {
    run yq -r '.services | to_entries | .[] | select((.value.networks // []) | any_c(. == "openclaw-signal")) | .key' "${COMPOSE}"
    assert_output "$(printf 'openclaw\nopenclaw-signal')"
    run yq -r '.networks."openclaw-signal".internal' "${COMPOSE}"
    assert_output "true"
}

@test "signal: signal-cli has no routed network; only the egress proxy does" {
    run yq -r '.services."openclaw-signal".networks[]' "${COMPOSE}"
    assert_output "$(printf 'openclaw-signal\nopenclaw-signal-egress-control')"
    run yq -r '.networks."openclaw-signal-egress-control".internal' "${COMPOSE}"
    assert_output "true"
    run yq -r '.services."openclaw-signal-egress".networks[]' "${COMPOSE}"
    assert_output "$(printf 'openclaw-signal-egress-control\nopenclaw-signal-egress')"
    run yq -r '.networks."openclaw-signal-egress".internal // false' "${COMPOSE}"
    assert_output "false"
}

@test "signal: OpenClaw keeps its existing networks and never joins the Signal egress networks" {
    run yq -r '.services.openclaw.networks[]' "${COMPOSE}"
    assert_output --partial "openclaw-frontend"
    assert_output --partial "openclaw-signal"
    refute_output --partial "openclaw-signal-egress"
}

@test "signal: signal-cli is routed through the proxy and ignores untrusted attachments" {
    run yq -r '.services."openclaw-signal".environment[]' "${COMPOSE}"
    assert_output --partial "-Dhttps.proxyHost=openclaw-signal-egress"
    assert_output --partial "JSON_RPC_IGNORE_ATTACHMENTS=true"
}

@test "signal: sidecars apply the repo container hardening baseline" {
    local svc
    for svc in ${SIGNAL_SERVICES}; do
        run yq -r ".services.\"${svc}\" | [.read_only, (.cap_drop | join(\",\")), (.security_opt | join(\",\")), (.pids_limit <= 100), (.mem_limit != null)] | join(\" \")" "${COMPOSE}"
        assert_output "true ALL no-new-privileges=true true true"
    done
    for svc in openclaw-signal openclaw-signal-egress; do
        run yq -r ".services.\"${svc}\".healthcheck.test != null" "${COMPOSE}"
        assert_output "true"
    done
}

@test "signal: Signal state is mounted only into signal-cli and never into the OpenClaw gateway" {
    run yq -r '.services."openclaw-signal".volumes[]' "${COMPOSE}"
    assert_output "./signal/data:/home/.local/share/signal-cli"
    run yq -r '.services.openclaw.volumes[]' "${COMPOSE}"
    refute_output --partial "signal"
    run yq -r '.services."openclaw-signal-init".volumes[]' "${COMPOSE}"
    assert_output "./signal/data:/signal-data"
}

@test "signal: egress proxy allows only CONNECT to signal.org on 443 and denies everything else" {
    run grep -E '^http_access allow ' "${SQUID_CONF}"
    assert_output "http_access allow CONNECT signal_domains tls_ports"
    run grep -E '^acl (signal_domains|tls_ports) ' "${SQUID_CONF}"
    assert_output "$(printf 'acl signal_domains dstdomain -n .signal.org\nacl tls_ports port 443')"
    run tail -n +1 "${SQUID_CONF}"
    assert_output --partial "http_access deny all"
    refute_output --partial "http_access allow all"
}

@test "signal: egress proxy denies non-public and special-use destinations, including IPv6, before allowing CONNECT" {
    run grep -E '^acl (eligible|forbidden)_destination ' "${SQUID_CONF}"
    assert_output --partial "acl eligible_destination dst 1.0.0.0-223.255.255.255 2000::/3"
    assert_output --partial "acl forbidden_destination dst 2001::/23 2001:db8::/32 2002::/16 3fff::/20"
    run grep -nE '^http_access (deny !eligible_destination|deny forbidden_destination|allow CONNECT)' "${SQUID_CONF}"
    assert_line --index 0 --partial "deny !eligible_destination"
    assert_line --index 1 --partial "deny forbidden_destination"
    assert_line --index 2 --partial "allow CONNECT"
}

@test "signal: egress proxy mounts its config read-only from the git-tracked config directory" {
    run yq -r '.services."openclaw-signal-egress".volumes[]' "${COMPOSE}"
    assert_output "./config/signal-squid.conf:/etc/squid/squid.conf:ro"
}
