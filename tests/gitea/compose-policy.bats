#!/usr/bin/env bats
# Offline source checks for the Gitea mirror stack: no daemon, pulls or secrets.

setup_file() {
  command -v yq >/dev/null || {
    printf 'Required tool missing: yq\n' >&2
    return 1
  }
}

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  COMPOSE="${REPO_ROOT}/services/gitea/compose.yaml"
  SQUID_DIR="${REPO_ROOT}/services/gitea/config/squid"
}

gitea_env() {
  yq -r ".services[\"$1\"].environment[\"$2\"]" "${COMPOSE}"
}

@test "Gitea and the sync job join only internal networks; one-shots have none" {
  local service network networks
  for service in gitea gitea-mirror-sync; do
    networks="$(yq -r ".services[\"${service}\"].networks[]" "${COMPOSE}")"
    [ -n "${networks}" ]
    while IFS= read -r network; do
      run yq -r ".networks[\"${network}\"].internal // false" "${COMPOSE}"
      [ "${output}" = "true" ] || {
        printf '%s joins non-internal network %s\n' "${service}" "${network}" >&2
        return 1
      }
    done <<<"${networks}"
  done
  for service in gitea-init gitea-bootstrap gitea-db-backup; do
    run yq -r ".services[\"${service}\"].network_mode" "${COMPOSE}"
    [ "${output}" = "none" ]
  done
}

@test "each egress proxy bridges exactly one internal and one egress network" {
  local proxy base
  for proxy in gitea-proxy gitea-mirror-sync-proxy; do
    base="${proxy%-proxy}"
    run yq -r ".services[\"${proxy}\"].networks | sort | join(\",\")" "${COMPOSE}"
    [ "${output}" = "${base}-egress,${base}-outbound" ]
    run yq -r ".networks[\"${base}-outbound\"].internal" "${COMPOSE}"
    [ "${output}" = "true" ]
    run yq -r ".networks[\"${base}-egress\"].internal // false" "${COMPOSE}"
    [ "${output}" = "false" ]
  done
}

@test "proxy configs allow only HTTPS CONNECT to the expected GitHub hosts" {
  run grep -E '^acl allowed_domains ' "${SQUID_DIR}/gitea.conf"
  [ "${output}" = "acl allowed_domains dstdomain github.com github-cloud.githubusercontent.com" ]
  run grep -E '^acl allowed_domains ' "${SQUID_DIR}/mirror-sync.conf"
  [ "${output}" = "acl allowed_domains dstdomain api.github.com" ]
  local conf
  for conf in gitea.conf mirror-sync.conf; do
    grep -qx 'http_access deny !CONNECT' "${SQUID_DIR}/${conf}"
    grep -qx 'http_access deny !tls_ports' "${SQUID_DIR}/${conf}"
    grep -qx 'http_access deny forbidden_destination' "${SQUID_DIR}/${conf}"
    run grep -c '^http_access allow' "${SQUID_DIR}/${conf}"
    [ "${output}" = "1" ]
  done
}

@test "clients use their own proxy and bypass it only for local targets" {
  [ "$(gitea_env gitea HTTPS_PROXY)" = "http://gitea-proxy:3128" ]
  [ "$(gitea_env gitea GITEA__proxy__PROXY_URL)" = "http://gitea-proxy:3128" ]
  [ "$(gitea_env gitea GITEA__proxy__PROXY_ENABLED)" = "true" ]
  [ "$(gitea_env gitea NO_PROXY)" = 'localhost,127.0.0.1,id.${DOMAINNAME}' ]
  [ "$(gitea_env gitea-mirror-sync HTTPS_PROXY)" = "http://gitea-mirror-sync-proxy:3128" ]
  [ "$(gitea_env gitea-mirror-sync NO_PROXY)" = "gitea,localhost,127.0.0.1" ]
}

@test "every container is hardened" {
  local service
  for service in $(yq -r '.services | keys | .[]' "${COMPOSE}"); do
    run yq -r ".services[\"${service}\"].security_opt[]" "${COMPOSE}"
    [ "${output}" = "no-new-privileges=true" ] || {
      printf '%s lacks no-new-privileges\n' "${service}" >&2
      return 1
    }
    run yq -r ".services[\"${service}\"].cap_drop[]" "${COMPOSE}"
    [ "${output}" = "ALL" ]
    run yq -r ".services[\"${service}\"].pids_limit" "${COMPOSE}"
    [ "${output}" = "100" ]
    run yq -r ".services[\"${service}\"].mem_limit // \"\"" "${COMPOSE}"
    [ -n "${output}" ]
    run yq -r ".services[\"${service}\"].healthcheck.test // \"\"" "${COMPOSE}"
    [ -n "${output}" ]
    # The db-backup supervisor rewrites system files (documented exception).
    if [ "${service}" != gitea-db-backup ]; then
      run yq -r ".services[\"${service}\"].read_only" "${COMPOSE}"
      [ "${output}" = "true" ] || {
        printf '%s is not read-only\n' "${service}" >&2
        return 1
      }
    fi
  done
  run yq -r '.services.gitea.cap_add // [] | length' "${COMPOSE}"
  [ "${output}" = "0" ]
}

@test "git-tracked config is mounted read-only and init never touches it" {
  run yq -r '.services[].volumes[]? | select(test("^\./config")) | select(test(":ro$") | not)' "${COMPOSE}"
  [ -z "${output}" ]
  run yq -r '.services["gitea-init"].volumes | join(",")' "${COMPOSE}"
  [ "${output}" = "./data:/data" ]
}

@test "Gitea runs no workflows, packages, SSH or self-registration and keeps mirrors private" {
  [ "$(gitea_env gitea GITEA__actions__ENABLED)" = "false" ]
  [ "$(gitea_env gitea GITEA__packages__ENABLED)" = "false" ]
  [ "$(gitea_env gitea GITEA__server__DISABLE_SSH)" = "true" ]
  [ "$(gitea_env gitea GITEA__server__START_SSH_SERVER)" = "false" ]
  [ "$(gitea_env gitea GITEA__service__DISABLE_REGISTRATION)" = "true" ]
  [ "$(gitea_env gitea GITEA__service__REQUIRE_SIGNIN_VIEW)" = "true" ]
  [ "$(gitea_env gitea GITEA__service__ENABLE_BASIC_AUTHENTICATION)" = "false" ]
  [ "$(gitea_env gitea GITEA__oauth2_client__ENABLE_AUTO_REGISTRATION)" = "false" ]
  [ "$(gitea_env gitea GITEA__oauth2_client__ACCOUNT_LINKING)" = "login" ]
  [ "$(gitea_env gitea GITEA__repository__FORCE_PRIVATE)" = "true" ]
  # The sync job needs the migration API to create pull mirrors.
  [ "$(gitea_env gitea GITEA__repository__DISABLE_MIGRATIONS)" = "false" ]
  run yq -r '.services.gitea.ports // [] | length' "${COMPOSE}"
  [ "${output}" = "0" ]
}

@test "the GitHub token reaches only the init check and the sync job" {
  run yq -r '.services[].env_file[]?.path' "${COMPOSE}"
  [[ $'\n'"${output}"$'\n' != *$'\n.env\n'* ]]
  run yq -r '[.services | to_entries[] | select(.value.environment.GITHUB_MIRROR_TOKEN) | .key] | sort | join(",")' "${COMPOSE}"
  [ "${output}" = "gitea-init,gitea-mirror-sync" ]
}

@test "only read-only git operations skip Forward Auth" {
  run yq -r '.services.gitea.labels[] | select(test("routers.gitea-rtr.middlewares"))' "${COMPOSE}"
  [ "${output}" = "traefik.http.routers.gitea-rtr.middlewares=chain-auth@file" ]
  run yq -r '.services.gitea.labels[] | select(test("routers.gitea-git-rtr.rule"))' "${COMPOSE}"
  [[ "${output}" == *'(Method(`GET`) || Method(`HEAD`)) && PathRegexp(`^/[^/]+/[^/]+(\.git)?/(info/refs|info/lfs/objects/[0-9a-f]{64}(/[^/]+)?)$`)'* ]]
  [[ "${output}" == *'Method(`POST`) && PathRegexp(`^/[^/]+/[^/]+(\.git)?/(git-upload-pack|info/lfs/objects/batch)$`)'* ]]
  [[ "${output}" != *"receive-pack"* ]]
  [[ "${output}" != *"PUT"* ]]
  [[ "${output}" != *"/api"* ]]
}

@test "the blocked candidate is not attached to shared Traefik" {
  run yq -r '.networks | has("gitea-frontend")' "${REPO_ROOT}/services/traefik/compose.yaml"
  [ "${output}" = "false" ]
}

@test "the backup is the AGE-encrypted v5 pilot with the standard contract" {
  run yq -r '.services["gitea-db-backup"].image' "${COMPOSE}"
  [[ "${output}" == docker.io/nfrastack/db-backup:5.* ]]
  run yq -r '.services["gitea-db-backup"].labels[] | select(test("^dccd.backup-jobs="))' "${COMPOSE}"
  [ "${output}" = "dccd.backup-jobs=01" ]
  run yq -r '.services["gitea-db-backup"].command // "none"' "${COMPOSE}"
  [ "${output}" = "none" ]
  run yq -r '.services["gitea-db-backup"].volumes[] | select(test(":/backup$"))' "${COMPOSE}"
  [ "${output}" = "./backups/db-backup:/backup" ]
  local cfg="${REPO_ROOT}/services/gitea/config/db-backup.yml"
  [ "$(yq -r '.defaults.retention.within' "${cfg}")" = "2880m" ]
  [ "$(yq -r '.defaults.checksum' "${cfg}")" = "sha1" ]
  [ "$(yq -r '.defaults.compression.type' "${cfg}")" = "zstd" ]
  [ "$(yq -r '.jobs[0].name + "/" + .jobs[0].encryption' "${cfg}")" = "db01/age" ]
}
