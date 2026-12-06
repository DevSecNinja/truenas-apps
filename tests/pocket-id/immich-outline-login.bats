#!/usr/bin/env bats
# Offline source checks for the Pocket ID login rollout (issue #1144):
#   - services/immich/config/immich.yaml oauth section and its envsubst.sh (fail-closed)
#   - services/outline/compose.yaml generic OIDC settings next to the retained Azure ones
# No daemon, pulls, real secrets or SOPS files: only synthetic values in a temp dir.

setup_file() {
  local library repo_root
  repo_root="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  for library in bats-support bats-assert bats-file; do
    if [[ ! -f "${repo_root}/tests/libs/${library}/load.bash" ]]; then
      printf 'Missing tests/libs/%s; run tests/setup_libs.sh first\n' "${library}" >&2
      return 1
    fi
  done
}

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  local library
  for library in bats-support bats-assert bats-file; do
    load "${REPO_ROOT}/tests/libs/${library}/load"
  done

  IMMICH_TEMPLATE="${REPO_ROOT}/services/immich/config/immich.yaml"
  IMMICH_ENVSUBST="${REPO_ROOT}/services/immich/config/envsubst.sh"
  OUTLINE_COMPOSE="${REPO_ROOT}/services/outline/compose.yaml"

  TEST_ROOT="$(mktemp -d "${BATS_TMPDIR}/immich-outline-test.XXXXXX")"
  mkdir -p "${TEST_ROOT}/templates" "${TEST_ROOT}/output"
}

teardown() {
  [[ -z "${TEST_ROOT:-}" ]] || rm -rf -- "${TEST_ROOT}"
}

# Non-comment lines of the immich.yaml oauth: block (top-level key to next top-level key).
immich_oauth_active() {
  awk '/^oauth:/ { in_block = 1; next } /^[^[:space:]#]/ { in_block = 0 } in_block' "${IMMICH_TEMPLATE}" |
    grep -vE '^[[:space:]]*#' || true
}

# Non-comment lines of the whole immich.yaml template.
immich_active() {
  grep -vE '^[[:space:]]*#' "${IMMICH_TEMPLATE}" || true
}

# KEY=VALUE entries of the "outline" service environment list (comments and "- " stripped).
# The service header is anchored exactly so outline-init, outline-db, ... are not matched.
outline_environment() {
  awk '
    /^  outline:[[:space:]]*$/ { in_service = 1; next }
    /^  [^[:space:]#]/ { in_service = 0 }
    in_service && /^    environment:[[:space:]]*$/ { in_env = 1; next }
    in_service && /^    [^[:space:]#]/ { in_env = 0 }
    in_service && in_env
  ' "${OUTLINE_COMPOSE}" |
    grep -vE '^[[:space:]]*#' |
    sed -E 's/^[[:space:]]*-[[:space:]]+//' || true
}

# Run the real envsubst.sh against a temp copy of the template. The script hardcodes
# /templates and /output (container paths), so only those two literals are rewritten
# in a temp copy of the script; the substitution logic itself is unchanged.
# Environment is cleared so host variables cannot mask a missing value.
run_immich_envsubst() {
  cp "${IMMICH_TEMPLATE}" "${TEST_ROOT}/templates/immich.yaml"
  sed -e "s|/templates/immich.yaml|${TEST_ROOT}/templates/immich.yaml|g" \
    -e "s|/output/immich.yaml|${TEST_ROOT}/output/immich.yaml|g" \
    "${IMMICH_ENVSUBST}" >"${TEST_ROOT}/envsubst.sh"
  run env -i PATH="${PATH}" "$@" sh "${TEST_ROOT}/envsubst.sh"
}

# --- Immich oauth template ---------------------------------------------------

@test "immich.yaml: issuerUrl is exactly the Pocket ID origin" {
  run immich_oauth_active
  assert_success
  # shellcheck disable=SC2016  # literal placeholder, must not expand
  assert_line '  issuerUrl: https://id.${DOMAINNAME}'
}

@test "immich.yaml: clientId and clientSecret use the Pocket ID placeholders" {
  run immich_oauth_active
  assert_success
  # shellcheck disable=SC2016
  assert_line '  clientId: ${IMMICH_POCKET_ID_CLIENT_ID}'
  # shellcheck disable=SC2016
  assert_line '  clientSecret: ${IMMICH_POCKET_ID_CLIENT_SECRET}'
}

@test "immich.yaml: buttonText is 'Login with Pocket ID'" {
  run immich_oauth_active
  assert_success
  assert_line '  buttonText: Login with Pocket ID'
}

@test "immich.yaml: no Microsoft Entra reference on active lines" {
  immich_active >"${TEST_ROOT}/active.yaml"
  assert_file_not_empty "${TEST_ROOT}/active.yaml"
  run grep -niE 'login\.microsoftonline\.com|IMMICH_OAUTH_' "${TEST_ROOT}/active.yaml"
  # grep exits 1 for "no match"; 0 would be a hit and 2 a read error.
  assert_equal "${status}" 1
  assert_output ''
}

# --- Immich envsubst.sh ------------------------------------------------------

@test "envsubst.sh: resolves every placeholder when the Pocket ID vars and DOMAINNAME are set" {
  run_immich_envsubst DOMAINNAME=example.test \
    IMMICH_POCKET_ID_CLIENT_ID=synthetic-client-id \
    IMMICH_POCKET_ID_CLIENT_SECRET=synthetic-client-secret
  assert_success
  assert_file_exists "${TEST_ROOT}/output/immich.yaml"

  run grep -E '\$\{[A-Z_][A-Z0-9_]*\}' "${TEST_ROOT}/output/immich.yaml"
  assert_equal "${status}" 1
  assert_output ''

  run cat "${TEST_ROOT}/output/immich.yaml"
  assert_line '  issuerUrl: https://id.example.test'
  assert_line '  clientId: synthetic-client-id'
  assert_line '  clientSecret: synthetic-client-secret'
  assert_line '  buttonText: Login with Pocket ID'
}

@test "envsubst.sh: fails closed when IMMICH_POCKET_ID_CLIENT_ID is missing" {
  run_immich_envsubst DOMAINNAME=example.test \
    IMMICH_POCKET_ID_CLIENT_SECRET=synthetic-client-secret
  assert_failure
  assert_output --partial 'ERROR: unresolved placeholders in immich.yaml'
  # shellcheck disable=SC2016
  assert_output --partial '${IMMICH_POCKET_ID_CLIENT_ID}'
  refute_output --partial 'IMMICH_POCKET_ID_CLIENT_SECRET'
}

@test "envsubst.sh: fails closed when IMMICH_POCKET_ID_CLIENT_SECRET is missing" {
  run_immich_envsubst DOMAINNAME=example.test \
    IMMICH_POCKET_ID_CLIENT_ID=synthetic-client-id
  assert_failure
  assert_output --partial 'ERROR: unresolved placeholders in immich.yaml'
  # shellcheck disable=SC2016
  assert_output --partial '${IMMICH_POCKET_ID_CLIENT_SECRET}'
}

# --- Outline compose environment --------------------------------------------

@test "outline compose: the outline service environment was found" {
  run outline_environment
  assert_success
  assert_line --partial 'SECRET_KEY='
  assert_line --partial 'URL=https://docs.'
}

@test "outline compose: Azure settings are retained next to Pocket ID" {
  run outline_environment
  assert_success
  assert_line --regexp '^AZURE_CLIENT_ID='
  assert_line --regexp '^AZURE_CLIENT_SECRET='
  assert_line --regexp '^AZURE_TENANT_ID='
}

@test "outline compose: declares generic OIDC client credentials that default to empty" {
  run outline_environment
  assert_success
  # shellcheck disable=SC2016  # literal compose interpolation, must not expand
  assert_line 'OIDC_CLIENT_ID=${OUTLINE_POCKET_ID_CLIENT_ID:-}'
  # shellcheck disable=SC2016
  assert_line 'OIDC_CLIENT_SECRET=${OUTLINE_POCKET_ID_CLIENT_SECRET:-}'
}

@test "outline compose: declares manual Pocket ID endpoints" {
  run outline_environment
  assert_success
  # shellcheck disable=SC2016
  assert_line 'OIDC_AUTH_URI=https://id.${DOMAINNAME}/authorize'
  # shellcheck disable=SC2016
  assert_line 'OIDC_TOKEN_URI=https://id.${DOMAINNAME}/api/oidc/token'
  # shellcheck disable=SC2016
  assert_line 'OIDC_USERINFO_URI=https://id.${DOMAINNAME}/api/oidc/userinfo'
}

@test "outline compose: does not set OIDC_ISSUER_URL (no boot-time discovery)" {
  run outline_environment
  assert_success
  refute_line --partial 'OIDC_ISSUER_URL'
}
