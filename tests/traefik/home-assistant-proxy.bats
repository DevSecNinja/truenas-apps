#!/usr/bin/env bats
# Home Assistant trusts X-Forwarded-For only from Traefik's static address on
# home-assistant-frontend. The trusted proxy is set in HA's UI since 2026.8,
# so the checked-in reference is the commented http: block in the template.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    HA_COMPOSE="${REPO_ROOT}/services/home-assistant/compose.yaml"
    HA_CONFIG="${REPO_ROOT}/services/home-assistant/config/configuration.yaml"
    TRAEFIK_COMPOSE="${REPO_ROOT}/services/traefik/compose.yaml"
}

@test "Traefik's static address on home-assistant-frontend is outside the dynamic range" {
    local ip subnet ip_range
    ip="$(yq -r '.services.traefik.networks."home-assistant-frontend".ipv4_address' "${TRAEFIK_COMPOSE}")"
    subnet="$(yq -r '.networks."home-assistant-frontend".ipam.config[0].subnet' "${HA_COMPOSE}")"
    ip_range="$(yq -r '.networks."home-assistant-frontend".ipam.config[0].ip_range' "${HA_COMPOSE}")"
    python3 -c 'import ipaddress, sys
ip, net, dyn = ipaddress.ip_address(sys.argv[1]), ipaddress.ip_network(sys.argv[2]), ipaddress.ip_network(sys.argv[3])
sys.exit(0 if ip in net and ip not in dyn and ip != net.broadcast_address and dyn.subnet_of(net) else 1)' "${ip}" "${subnet}" "${ip_range}"
}

@test "the reference trusted proxy is exactly Traefik's static address" {
    local ip
    ip="$(yq -r '.services.traefik.networks."home-assistant-frontend".ipv4_address' "${TRAEFIK_COMPOSE}")"
    run grep -E '^#\s+- [0-9./]+$' "${HA_CONFIG}"
    [ "${status}" -eq 0 ]
    [ "$(tr -d ' #-' <<<"${output}")" = "${ip}" ]
}
