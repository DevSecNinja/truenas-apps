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
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"
  COMPOSE="${REPO_ROOT}/services/gitea/compose.yaml"
  SQUID_DIR="${REPO_ROOT}/services/gitea/config/squid"
}

# Asserts one value of the gitea or sync job environment.
assert_env() {
  run yq -r ".services[\"$1\"].environment[\"$2\"]" "${COMPOSE}"
  assert_success
  assert_output "$3"
}

@test "compose-policy: Gitea and the sync job join only internal networks; one-shots have none" {
  local service network networks
  for service in gitea gitea-mirror-sync; do
    run yq -r ".services[\"${service}\"].networks[]" "${COMPOSE}"
    assert_success
    refute_output ""
    networks="${output}"
    while IFS= read -r network; do
      run yq -r ".networks[\"${network}\"].internal // false" "${COMPOSE}"
      assert_success
      assert_output "true"
    done <<<"${networks}"
  done
  for service in gitea-init gitea-bootstrap gitea-db-backup; do
    run yq -r ".services[\"${service}\"].network_mode" "${COMPOSE}"
    assert_success
    assert_output "none"
  done
}

@test "compose-policy: each egress proxy bridges exactly one internal and one egress network" {
  local proxy base
  for proxy in gitea-proxy gitea-mirror-sync-proxy; do
    base="${proxy%-proxy}"
    run yq -r ".services[\"${proxy}\"].networks | sort | join(\",\")" "${COMPOSE}"
    assert_success
    assert_output "${base}-egress,${base}-outbound"
    run yq -r ".networks[\"${base}-outbound\"].internal" "${COMPOSE}"
    assert_output "true"
    run yq -r ".networks[\"${base}-egress\"].internal // false" "${COMPOSE}"
    assert_output "false"
  done
}

@test "compose-policy: proxy configs enforce the GitHub allowlist before their only allow rule" {
  run grep -E '^acl allowed_domains ' "${SQUID_DIR}/gitea.conf"
  assert_success
  assert_output "acl allowed_domains dstdomain github.com"
  run grep -E '^acl allowed_domains ' "${SQUID_DIR}/mirror-sync.conf"
  assert_success
  assert_output "acl allowed_domains dstdomain api.github.com"
  local conf
  for conf in gitea.conf mirror-sync.conf; do
    run grep -E '^http_access ' "${SQUID_DIR}/${conf}"
    assert_success
    assert_output - <<'EOF'
http_access deny manager
http_access deny !CONNECT
http_access deny !tls_ports
http_access deny !allowed_domains
http_access deny !eligible_destination
http_access deny forbidden_destination
http_access allow all
EOF
  done
}

@test "compose-policy: clients use their own proxy and bypass it only for local targets" {
  assert_env gitea HTTPS_PROXY "http://gitea-proxy:3128"
  assert_env gitea GITEA__proxy__PROXY_URL "http://gitea-proxy:3128"
  assert_env gitea GITEA__proxy__PROXY_ENABLED "true"
  assert_env gitea NO_PROXY 'localhost,127.0.0.1,id.${DOMAINNAME}'
  assert_env gitea-mirror-sync HTTPS_PROXY "http://gitea-mirror-sync-proxy:3128"
  assert_env gitea-mirror-sync NO_PROXY "gitea,localhost,127.0.0.1"
}

@test "compose-policy: every container is hardened" {
  local service
  run yq -r '.services | keys | .[]' "${COMPOSE}"
  assert_success
  for service in ${output}; do
    run yq -r ".services[\"${service}\"].security_opt[]" "${COMPOSE}"
    assert_output "no-new-privileges=true"
    run yq -r ".services[\"${service}\"].cap_drop[]" "${COMPOSE}"
    assert_output "ALL"
    run yq -r ".services[\"${service}\"].pids_limit" "${COMPOSE}"
    assert_output "100"
    run yq -r ".services[\"${service}\"].mem_limit // \"\"" "${COMPOSE}"
    refute_output ""
    run yq -r ".services[\"${service}\"].healthcheck.test // \"\"" "${COMPOSE}"
    refute_output ""
    # The db-backup supervisor rewrites system files (documented exception).
    if [ "${service}" != gitea-db-backup ]; then
      run yq -r ".services[\"${service}\"].read_only" "${COMPOSE}"
      assert_output "true"
    fi
  done
  run yq -r '.services.gitea.cap_add // [] | length' "${COMPOSE}"
  assert_output "0"
}

@test "compose-policy: git-tracked config is mounted read-only and init never touches it" {
  run yq -r '.services[].volumes[]? | select(test("^\./config")) | select(test(":ro$") | not)' "${COMPOSE}"
  assert_success
  assert_output ""
  run yq -r '.services["gitea-init"].volumes | join(",")' "${COMPOSE}"
  assert_output "./data:/data"
}

@test "compose-policy: Gitea runs no workflows, packages, LFS, SSH or self-registration" {
  assert_env gitea GITEA__actions__ENABLED "false"
  assert_env gitea GITEA__packages__ENABLED "false"
  assert_env gitea GITEA__server__LFS_START_SERVER "false"
  assert_env gitea GITEA__server__DISABLE_SSH "true"
  assert_env gitea GITEA__server__START_SSH_SERVER "false"
  assert_env gitea GITEA__service__DISABLE_REGISTRATION "true"
  assert_env gitea GITEA__service__REQUIRE_SIGNIN_VIEW "true"
  assert_env gitea GITEA__service__ENABLE_BASIC_AUTHENTICATION "false"
  assert_env gitea GITEA__oauth2_client__ENABLE_AUTO_REGISTRATION "false"
  assert_env gitea GITEA__oauth2_client__ACCOUNT_LINKING "login"
  assert_env gitea GITEA__repository__FORCE_PRIVATE "true"
  # The sync job needs the migration API to create pull mirrors.
  assert_env gitea GITEA__repository__DISABLE_MIGRATIONS "false"
  run yq -r '.services.gitea.ports // [] | length' "${COMPOSE}"
  assert_output "0"
}

@test "compose-policy: the GitHub token reaches only the init check and the sync job" {
  run yq -r '.services[].env_file[]?.path' "${COMPOSE}"
  assert_success
  refute_line ".env"
  run yq -r '[.services | to_entries[] | select(.value.environment.GITHUB_MIRROR_TOKEN) | .key] | sort | join(",")' "${COMPOSE}"
  assert_output "gitea-init,gitea-mirror-sync"
}

@test "compose-policy: git clients need the header secret, and only ref discovery and fetch skip Forward Auth" {
  run yq -r '.services.gitea.labels[] | select(test("routers.gitea-rtr.middlewares"))' "${COMPOSE}"
  assert_output "traefik.http.routers.gitea-rtr.middlewares=chain-auth@file"
  run yq -r '.services.gitea.labels[] | select(test("routers.gitea-git-rtr.rule"))' "${COMPOSE}"
  assert_success
  # The complete rule: a missing header or any added method or path branch fails this comparison.
  assert_output 'traefik.http.routers.gitea-git-rtr.rule=Host(`git.${DOMAINNAME}`) && Header(`X-Gitea-Proxy-Token`, `${GITEA_GIT_PROXY_TOKEN}`) && (((Method(`GET`) || Method(`HEAD`)) && PathRegexp(`^/[^/]+/[^/]+(\.git)?/info/refs$`)) || (Method(`POST`) && PathRegexp(`^/[^/]+/[^/]+(\.git)?/git-upload-pack$`)))'
  run yq -r '.services.gitea.labels[] | select(test("routers.gitea-git-rtr.middlewares"))' "${COMPOSE}"
  assert_output "traefik.http.routers.gitea-git-rtr.middlewares=chain-no-auth@file,gitea-git-strip"
  # An empty custom request header value makes Traefik remove the header.
  run yq -r '.services.gitea.labels[] | select(test("middlewares.gitea-git-strip"))' "${COMPOSE}"
  assert_output "traefik.http.middlewares.gitea-git-strip.headers.customrequestheaders.X-Gitea-Proxy-Token="
  run grep -Eq '^GITEA_GIT_PROXY_TOKEN=ENC\[AES256_GCM,data:[^]]+\]$' "${REPO_ROOT}/services/gitea/secret.sops.env"
  assert_success
}

@test "compose-policy: gitea-init rejects a missing or rule-unsafe git proxy token" {
  local script
  run yq -r '.services["gitea-init"].command[2]' "${COMPOSE}"
  assert_success
  # Keep only the validation, before the directory setup; undo Compose escaping.
  script="${output%%umask 077*}"
  script="${script//\$\$/\$}"
  check() {
    env -i PATH="${PATH}" DOMAINNAME=example.test GITEA_SECRET_KEY=key \
      GITHUB_MIRROR_TOKEN=token GITEA_GIT_PROXY_TOKEN="$1" sh -ec "${script}"
  }
  run check "$(printf 'a%.0s' {1..64})"
  assert_success
  for value in "" GENERATE "short1234" "$(printf 'a%.0s' {1..31})" "abc\`def$(printf 'a%.0s' {1..40})" "$(printf 'a%.0s' {1..257})" "$(printf 'a%.0s' {1..64})"$'\n'"bad\`suffix"; do
    run check "${value}"
    assert_failure
    assert_output --partial "ERROR:"
  done
}

@test "compose-policy: the blocked candidate is not attached to shared Traefik" {
  run yq -r '.networks | has("gitea-frontend")' "${REPO_ROOT}/services/traefik/compose.yaml"
  assert_success
  assert_output "false"
}

@test "compose-policy: the backup is the AGE-encrypted v5 pilot with the standard contract" {
  run yq -r '.services["gitea-db-backup"].image' "${COMPOSE}"
  assert_output --regexp '^docker\.io/nfrastack/db-backup:5\.'
  run yq -r '.services["gitea-db-backup"].labels[] | select(test("^dccd.backup-jobs="))' "${COMPOSE}"
  assert_output "dccd.backup-jobs=01"
  run yq -r '.services["gitea-db-backup"].command // "none"' "${COMPOSE}"
  assert_output "none"
  run yq -r '.services["gitea-db-backup"].volumes[] | select(test(":/backup$"))' "${COMPOSE}"
  assert_output "./backups/db-backup:/backup"
  local cfg="${REPO_ROOT}/services/gitea/config/db-backup.yml"
  run yq -r '.defaults.retention.within + " " + .defaults.checksum + " " + .defaults.compression.type + " " + .jobs[0].name + "/" + .jobs[0].encryption' "${cfg}"
  assert_success
  assert_output "2880m sha1 zstd db01/age"
}
