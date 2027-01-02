#!/usr/bin/env bats
# Offline source checks for the Immich egress policy: no daemon, pulls or secrets.

setup_file() {
  command -v yq >/dev/null || {
    printf 'Required tool missing: yq\n' >&2
    return 1
  }
}

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  IMMICH_COMPOSE="${REPO_ROOT}/services/immich/compose.yaml"
  TRAEFIK_COMPOSE="${REPO_ROOT}/services/traefik/compose.yaml"
  SQUID_DIR="${REPO_ROOT}/services/immich/config/squid"
}

@test "immich-server and immich-machine-learning join only internal networks" {
  local service network networks
  for service in immich-server immich-machine-learning; do
    networks="$(yq -r ".services[\"${service}\"].networks[]" "${IMMICH_COMPOSE}")"
    [ -n "${networks}" ]
    while IFS= read -r network; do
      run yq -r ".networks[\"${network}\"].internal // false" "${IMMICH_COMPOSE}"
      [ "${output}" = "true" ] || {
        printf '%s joins non-internal network %s\n' "${service}" "${network}" >&2
        return 1
      }
    done <<<"${networks}"
  done
}

@test "Traefik reaches immich-server over the internal immich-ingress network" {
  run yq -r '.networks["immich-ingress"].internal' "${IMMICH_COMPOSE}"
  [ "${output}" = "true" ]
  run yq -r '.services["immich-server"].labels[] | select(. == "traefik.docker.network=immich-ingress")' "${IMMICH_COMPOSE}"
  [ -n "${output}" ]
  run yq -r '.networks["immich-ingress"].external' "${TRAEFIK_COMPOSE}"
  [ "${output}" = "true" ]
  run yq -r '.networks | has("immich-frontend")' "${TRAEFIK_COMPOSE}"
  [ "${output}" = "false" ]
  run yq -r '.networks | has("immich-frontend")' "${IMMICH_COMPOSE}"
  [ "${output}" = "false" ]
}

@test "immich-server trusts X-Forwarded-For only from Traefik's static ingress address" {
  local ip subnet ip_range
  ip="$(yq -r '.services.traefik.networks["immich-ingress"].ipv4_address' "${TRAEFIK_COMPOSE}")"
  subnet="$(yq -r '.networks["immich-ingress"].ipam.config[0].subnet' "${IMMICH_COMPOSE}")"
  ip_range="$(yq -r '.networks["immich-ingress"].ipam.config[0].ip_range' "${IMMICH_COMPOSE}")"
  run yq -r '.services["immich-server"].environment[] | select(test("^IMMICH_TRUSTED_PROXIES="))' "${IMMICH_COMPOSE}"
  [ "${output}" = "IMMICH_TRUSTED_PROXIES=${ip}" ]
  # Inside the pinned subnet, outside Docker's dynamic range.
  python3 -c 'import ipaddress, sys
ip, net, dyn = ipaddress.ip_address(sys.argv[1]), ipaddress.ip_network(sys.argv[2]), ipaddress.ip_network(sys.argv[3])
sys.exit(0 if ip in net and ip not in dyn and ip != net.broadcast_address and dyn.subnet_of(net) else 1)' "${ip}" "${subnet}" "${ip_range}"
}

@test "immich-server reaches the Pocket ID issuer through Traefik's static ingress address" {
  local ip
  ip="$(yq -r '.services.traefik.networks["immich-ingress"].ipv4_address' "${TRAEFIK_COMPOSE}")"
  run yq -r '.oauth.issuerUrl' "${REPO_ROOT}/services/immich/config/immich.yaml"
  [ "${output}" = 'https://id.${DOMAINNAME}' ]
  run yq -r '.services["immich-server"].extra_hosts[]' "${IMMICH_COMPOSE}"
  [ "${output}" = "id.\${DOMAINNAME}:${ip}" ]
}

@test "each egress proxy bridges exactly one internal and one egress network" {
  local proxy client_net egress_net
  for proxy in immich-server-proxy immich-ml-proxy; do
    client_net="${proxy%-proxy}-outbound"
    egress_net="${proxy%-proxy}-egress"
    run yq -r ".services[\"${proxy}\"].networks | sort | join(\",\")" "${IMMICH_COMPOSE}"
    [ "${output}" = "${egress_net},${client_net}" ]
    run yq -r ".networks[\"${client_net}\"].internal" "${IMMICH_COMPOSE}"
    [ "${output}" = "true" ]
    run yq -r ".networks[\"${egress_net}\"].internal // false" "${IMMICH_COMPOSE}"
    [ "${output}" = "false" ]
  done
}

@test "clients route through their own proxy and bypass it only for local targets" {
  run yq -r '.services["immich-server"].environment[]' "${IMMICH_COMPOSE}"
  [[ "${output}" == *"NODE_USE_ENV_PROXY=1"* ]]
  [[ "${output}" == *"HTTPS_PROXY=http://immich-server-proxy:3128"* ]]
  [[ "${output}" == *"NO_PROXY=localhost,127.0.0.1,immich-machine-learning,id.\${DOMAINNAME}"* ]]
  run yq -r '.services["immich-machine-learning"].environment[]' "${IMMICH_COMPOSE}"
  [[ "${output}" == *"HTTPS_PROXY=http://immich-ml-proxy:3128"* ]]
  [[ "${output}" == *"NO_PROXY=localhost,127.0.0.1"* ]]
}

@test "proxy configs allow only HTTPS CONNECT to the expected host allowlist" {
  local conf expected
  # Squid applies the first matching http_access rule, so the exact order matters.
  expected=$'http_access deny manager\nhttp_access deny !CONNECT\nhttp_access deny !tls_ports\nhttp_access deny !allowed_domains\nhttp_access deny !eligible_destination\nhttp_access deny forbidden_destination\nhttp_access allow all'
  for conf in server ml; do
    run grep '^[[:space:]]*http_access' "${SQUID_DIR}/${conf}.conf"
    [ "${output}" = "${expected}" ]
  done
  run grep '^acl allowed_domains ' "${SQUID_DIR}/server.conf"
  [ "${output}" = "acl allowed_domains dstdomain -n login.microsoftonline.com graph.microsoft.com" ]
  run grep '^acl allowed_domains ' "${SQUID_DIR}/ml.conf"
  [ "${output}" = "acl allowed_domains dstdomain -n huggingface.co .hf.co .modelscope.cn" ]
}

@test "the server version check stays disabled without general egress" {
  run yq -r '.newVersionCheck.enabled' "${REPO_ROOT}/services/immich/config/immich.yaml"
  [ "${output}" = "false" ]
}
