#!/usr/bin/env bats
# Offline source checks for the Hermes stack: no daemon, pulls or secrets.

setup_file() {
  command -v yq >/dev/null || {
    printf 'Required tool missing: yq\n' >&2
    return 1
  }
}

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  COMPOSE="${REPO_ROOT}/services/hermes/compose.yaml"
  CONFIG="${REPO_ROOT}/services/hermes/config/config.yaml"
  SQUID="${REPO_ROOT}/services/hermes/config/squid/hermes.conf"
  TRAEFIK_COMPOSE="${REPO_ROOT}/services/traefik/compose.yaml"
}

hermes_env() {
  yq -r ".services.hermes.environment[\"$1\"]" "${COMPOSE}"
}

# Prints the hermes-proxy entrypoint script with its allowlist path and squid
# exec redirected into the test directory, so it can run without Squid.
proxy_script() {
  yq -r '.services["hermes-proxy"].command[0]' "${COMPOSE}" |
    sed -e 's/\$\$/$/g' \
      -e "s#/tmp/allowed-domains#${BATS_TEST_TMPDIR}/allowed#" \
      -e "s#^exec /usr/sbin/squid-gnutls.*#cat '${BATS_TEST_TMPDIR}/allowed'#"
}

@test "hermes joins only internal networks and nothing publishes ports" {
  local network networks
  networks="$(yq -r '.services.hermes.networks[]' "${COMPOSE}")"
  [ "$(printf '%s\n' "${networks}" | sort | paste -sd, -)" = "hermes-frontend,hermes-outbound" ]
  while IFS= read -r network; do
    run yq -r ".networks[\"${network}\"].internal // false" "${COMPOSE}"
    [ "${output}" = "true" ]
  done <<<"${networks}"
  run yq -r '[.services[] | select(has("ports"))] | length' "${COMPOSE}"
  [ "${output}" = "0" ]
}

@test "Traefik's reserved address is the only trusted proxy and the Pocket ID pin" {
  run yq -r '.networks["hermes-frontend"].ipam.config[0] | .subnet + " " + .ip_range' "${COMPOSE}"
  [ "${output}" = "172.30.100.72/29 172.30.100.72/30" ]
  # Shared Traefik joins hermes-frontend only in the reviewed activation
  # change (blocked-candidate policy); when it does, it must take .78.
  run yq -r '.services.traefik.networks | has("hermes-frontend")' "${TRAEFIK_COMPOSE}"
  if [ "${output}" = "true" ]; then
    run yq -r '.services.traefik.networks["hermes-frontend"].ipv4_address' "${TRAEFIK_COMPOSE}"
    [ "${output}" = "172.30.100.78" ]
    run yq -r '.networks["hermes-frontend"].external' "${TRAEFIK_COMPOSE}"
    [ "${output}" = "true" ]
  fi
  run yq -r '.dashboard.trusted_proxies | join(",")' "${CONFIG}"
  [ "${output}" = "172.30.100.78" ]
  run yq -r '.services.hermes.extra_hosts | join(",")' "${COMPOSE}"
  [ "${output}" = "id.\${DOMAINNAME}:172.30.100.78" ]
}

@test "hermes-proxy bridges exactly the outbound and egress networks" {
  run yq -r '.services["hermes-proxy"].networks | sort | join(",")' "${COMPOSE}"
  [ "${output}" = "hermes-egress,hermes-outbound" ]
  run yq -r '.networks["hermes-egress"].internal // false' "${COMPOSE}"
  [ "${output}" = "false" ]
}

@test "hermes routes egress through its proxy, bypassing it only for loopback and Pocket ID" {
  [ "$(hermes_env HTTP_PROXY)" = "http://hermes-proxy:3128" ]
  [ "$(hermes_env HTTPS_PROXY)" = "http://hermes-proxy:3128" ]
  [ "$(hermes_env NO_PROXY)" = "localhost,127.0.0.1,id.\${DOMAINNAME}" ]
}

@test "the proxy receives only the endpoint URL, never the API key" {
  run yq -r '.services["hermes-proxy"].environment | keys | join(",")' "${COMPOSE}"
  [ "${output}" = "AZURE_FOUNDRY_BASE_URL" ]
  run yq -r '.services["hermes-proxy"].env_file[].path' "${COMPOSE}"
  [ "${output}" = "../shared/env/tz.env" ]
}

@test "the Squid allowlist permits only HTTPS CONNECT to the derived provider host" {
  local expected
  # Squid applies the first matching http_access rule, so the exact order matters.
  expected=$'http_access deny manager\nhttp_access deny !CONNECT\nhttp_access deny !tls_ports\nhttp_access deny !allowed_domains\nhttp_access deny !eligible_destination\nhttp_access deny forbidden_destination\nhttp_access allow all'
  run grep '^[[:space:]]*http_access' "${SQUID}"
  [ "${output}" = "${expected}" ]
  run grep '^acl allowed_domains ' "${SQUID}"
  [ "${output}" = 'acl allowed_domains dstdomain "/tmp/allowed-domains"' ]
  # Same reviewed private and special-use deny list as the Immich proxies.
  [ "$(grep '^acl forbidden_destination ' "${SQUID}")" = "$(grep '^acl forbidden_destination ' "${REPO_ROOT}/services/immich/config/squid/server.conf")" ]
  run grep -c '^acl forbidden_destination ' "${SQUID}"
  [ "${output}" = "5" ]
}

@test "the proxy entrypoint allowlists only an exact Azure AI Foundry host" {
  local script pair url
  script="$(proxy_script)"
  for pair in \
    "https://my-res.openai.azure.com/openai/v1|my-res.openai.azure.com" \
    "https://my-res.services.ai.azure.com/anthropic|my-res.services.ai.azure.com" \
    "https://my-res.cognitiveservices.azure.com/|my-res.cognitiveservices.azure.com"; do
    AZURE_FOUNDRY_BASE_URL="${pair%%|*}" run sh -ec "${script}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${pair##*|}" ]
  done
}

@test "the proxy entrypoint fails closed on any other endpoint" {
  local script url
  script="$(proxy_script)"
  for url in \
    "" \
    "CHANGE_ME" \
    "http://my-res.openai.azure.com/openai/v1" \
    "https://my-res.openai.azure.com.attacker.example/openai/v1" \
    "https://openai.azure.com/openai/v1" \
    "https://my-res.openai.azure.com:8443/openai/v1" \
    "https://user@my-res.openai.azure.com/openai/v1" \
    "https://api.openai.com/v1"; do
    AZURE_FOUNDRY_BASE_URL="${url}" run sh -ec "${script}"
    [ "${status}" -ne 0 ] || {
      printf 'accepted %s\n' "${url}" >&2
      return 1
    }
  done
}

@test "hermes runs as svc-app-hermes with a read-only root and no extra privileges" {
  run yq -r '.services.hermes | [.user, .read_only, .init, (.cap_drop | join(",")), (.security_opt | join(",")), has("cap_add"), has("privileged")] | join(" ")' "${COMPOSE}"
  [ "${output}" = "3140:3140 true true ALL no-new-privileges=true false false" ]
  run yq -p json -oy -r '.apps.hermes | [.account_name, .account_id, .admin_group_member] | join(" ")' "${REPO_ROOT}/truenas-apps.json"
  [ "${output}" = "svc-app-hermes 3140 false" ]
}

@test "no Hermes service mounts the Docker socket or absolute host paths" {
  run yq -r '.services[].volumes[]? | select(test("docker.sock") or test("^/"))' "${COMPOSE}"
  [ -z "${output}" ]
  run yq -r '.services.hermes.volumes | join(",")' "${COMPOSE}"
  [ "${output}" = "./data/hermes:/opt/data,./config/config.yaml:/opt/data/config.yaml:ro" ]
}

@test "hermes gets only its own secrets, not the backup passphrase" {
  run yq -r '.services.hermes.env_file[].path' "${COMPOSE}"
  [ "${output}" = "../shared/env/tz.env" ]
  run yq -r '.services.hermes.environment | has("DB_ENC_PASSPHRASE")' "${COMPOSE}"
  [ "${output}" = "false" ]
}

@test "the git-managed config keeps sign-in, installs and egress-dependent tools locked down" {
  run yq -r '[.webapp.enabled, .webapp.host, .webapp.public_url, .dashboard.oauth.provider] | join(" ")' "${CONFIG}"
  [ "${output}" = "true 0.0.0.0 https://hermes.\${DOMAINNAME} self-hosted" ]
  run yq -r '[.security.allow_lazy_installs, .updates.check, .telemetry.shared_metrics.enabled, .auth.adopt_external_logins, .terminal.backend] | join(" ")' "${CONFIG}"
  [ "${output}" = "false false false false local" ]
  run yq -r '.agent.disabled_toolsets | sort | join(",")' "${CONFIG}"
  [ "${output}" = "browser,web" ]
  [ "$(hermes_env HERMES_SKIP_CONFIG_MIGRATION)" = "1" ]
}

@test "the browser router uses Forward Auth and the monitor router exposes only the status path" {
  run yq -r '.services.hermes.labels[] | select(test("^traefik.http.routers.hermes-rtr.middlewares="))' "${COMPOSE}"
  [ "${output}" = "traefik.http.routers.hermes-rtr.middlewares=chain-auth@file" ]
  run yq -r '.services.hermes.labels[] | select(test("^traefik.http.routers.hermes-monitor.(rule|entrypoints)="))' "${COMPOSE}"
  [ "${output}" = $'traefik.http.routers.hermes-monitor.rule=Host(`hermes.${DOMAINNAME}`) && Path(`/api/status`)\ntraefik.http.routers.hermes-monitor.entrypoints=monitoring' ]
}

@test "the backup sidecar runs one encrypted job per labelled SQLite database" {
  local svc='.services["hermes-db-backup"]' jobs
  run yq -r "${svc}.labels[] | select(test(\"^dccd.backup-jobs=\"))" "${COMPOSE}"
  [ "${output}" = "dccd.backup-jobs=01,02,03" ]
  jobs="$(yq -r "${svc}.environment | keys | .[] | select(test(\"^DB[0-9]+_TYPE\$\")) | sub(\"^DB\"; \"\") | sub(\"_TYPE\$\"; \"\")" "${COMPOSE}" | paste -sd, -)"
  [ "${jobs}" = "01,02,03" ]
  run yq -r "${svc}.command[2]" "${COMPOSE}"
  [[ "${output}" == *"for job in 01 02 03; do"* ]]
  run yq -r "${svc} | [.environment.DEFAULT_ENCRYPT, .environment.DEFAULT_COMPRESSION, .environment.DEFAULT_CHECKSUM, .environment.DEFAULT_CLEANUP_TIME, .network_mode] | join(\" \")" "${COMPOSE}"
  [ "${output}" = "TRUE ZSTD SHA1 2880 none" ]
  run yq -r "${svc}.volumes[] | select(test(\":/backup\$\"))" "${COMPOSE}"
  [ "${output}" = "./backups/db-backup:/backup" ]
}
