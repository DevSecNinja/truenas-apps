#!/usr/bin/env bats
# Offline invariants for Immich role sync, security headers, the schema check
# sidecar, and integrity checks: no daemon, pulls or secrets.

setup_file() {
  command -v yq >/dev/null || {
    printf 'Required tool missing: yq\n' >&2
    return 1
  }
}

setup() {
  load '../libs/bats-support/load'
  load '../libs/bats-assert/load'

  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  IMMICH_COMPOSE="${REPO_ROOT}/services/immich/compose.yaml"
  IMMICH_CONFIG="${REPO_ROOT}/services/immich/config/immich.yaml"
  SCHEMA_CHECK="${REPO_ROOT}/services/immich/config/schema-check.sh"
  MIDDLEWARES="${REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
}

@test "oauth role sync reads the app-specific immich_role claim" {
  # A generic claim such as groups or roles is shared with other apps; only
  # immich_role keeps Immich admin tied to the Immich-specific group claim.
  run yq -r '.oauth.roleClaim' "${IMMICH_CONFIG}"
  assert_success
  assert_output "immich_role"
  # Pocket ID only sends custom claims with the profile scope.
  run yq -r '.oauth.scope | split(" ") | .[] | select(. == "profile")' "${IMMICH_CONFIG}"
  assert_success
  assert_output "profile"
}

@test "Immich sends its own CSP and Traefik does not overwrite it" {
  run yq -r '.services["immich-server"].environment[] | select(. == "IMMICH_HELMET_FILE=true")' "${IMMICH_COMPOSE}"
  assert_success
  assert_output "IMMICH_HELMET_FILE=true"
  run yq -r '.http.middlewares["middlewares-immich-secure-headers"].headers | has("contentSecurityPolicy")' "${MIDDLEWARES}"
  assert_success
  assert_output "false"
  run yq -r '.http.middlewares["middlewares-immich-secure-headers"].headers.customResponseHeaders | keys | .[]' "${MIDDLEWARES}"
  assert_success
  refute_line --regexp '^[Cc]ontent-[Ss]ecurity-[Pp]olicy$'
}

@test "schema check runs the exact immich-server image after the server is healthy" {
  local server_image check_image
  server_image="$(yq -r '.services["immich-server"].image' "${IMMICH_COMPOSE}")"
  check_image="$(yq -r '.services["immich-schema-check"].image' "${IMMICH_COMPOSE}")"
  assert_equal "${check_image}" "${server_image}"
  run yq -r '.services["immich-schema-check"].depends_on["immich-server"].condition' "${IMMICH_COMPOSE}"
  assert_output "service_healthy"
  run yq -r '.services["immich-schema-check"].depends_on["immich-server"].restart' "${IMMICH_COMPOSE}"
  assert_output "true"
}

@test "schema check healthcheck watches the marker the script writes" {
  local marker
  marker="$(sed -n 's/^marker="\${SCHEMA_CHECK_MARKER:-\(.*\)}"$/\1/p' "${SCHEMA_CHECK}")"
  refute [ -z "${marker}" ]
  run yq -r '.services["immich-schema-check"].healthcheck.test | join(" ")' "${IMMICH_COMPOSE}"
  assert_output "CMD test -f ${marker}"
}

@test "schema check stays on the internal backend network only" {
  run yq -r '.services["immich-schema-check"].networks | join(",")' "${IMMICH_COMPOSE}"
  assert_output "immich-backend"
  run yq -r '.networks["immich-backend"].internal' "${IMMICH_COMPOSE}"
  assert_output "true"
}

@test "all three library integrity checks are enabled on a schedule" {
  local check
  for check in missingFiles untrackedFiles checksumFiles; do
    run yq -r ".integrityChecks.${check}.enabled" "${IMMICH_CONFIG}"
    assert_output "true"
    run yq -r ".integrityChecks.${check}.cronExpression" "${IMMICH_CONFIG}"
    assert_success
    assert_output --regexp '^[^ ]+( [^ ]+){4}$'
  done
}
