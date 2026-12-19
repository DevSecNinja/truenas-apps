#!/usr/bin/env bash
# Offline helpers for the AirTrail stack: tracked configuration and synthetic
# inputs only, no daemon, network or secret store. Deliberately do not
# auto-download missing BATS libraries.

AIRTRAIL_HELPER_DIR="${BASH_SOURCE[0]%/*}"
AIRTRAIL_REPO_ROOT="$(cd "${AIRTRAIL_HELPER_DIR}/../../.." && pwd)"
load "${AIRTRAIL_REPO_ROOT}/tests/libs/bats-support/load"
load "${AIRTRAIL_REPO_ROOT}/tests/libs/bats-assert/load"
load "${AIRTRAIL_REPO_ROOT}/tests/libs/bats-file/load"

AIRTRAIL_COMPOSE="${AIRTRAIL_REPO_ROOT}/services/airtrail/compose.yaml"
# Used by the .bats files that load this helper.
# shellcheck disable=SC2034
AIRTRAIL_SQUID_CONF="${AIRTRAIL_REPO_ROOT}/services/airtrail/config/squid/squid.conf"

airtrail_setup_file() {
  local tool
  for tool in yq perl; do
    if ! command -v "${tool}" >/dev/null; then
      printf 'Required tool missing: %s\n' "${tool}" >&2
      return 1
    fi
  done
}

airtrail_setup() {
  TEST_ROOT="$(mktemp -d "${BATS_TMPDIR}/dccd-test.XXXXXX")"
  ORIGINAL_PATH="${PATH}"
  MOCK_BIN="${TEST_ROOT}/bin"
  MOCK_LOG="${TEST_ROOT}/log"
  REAL_SH="$(command -v sh)"
  mkdir -p "${MOCK_BIN}" "${MOCK_LOG}"
  cp "${AIRTRAIL_REPO_ROOT}/tests/airtrail/helpers/mock-command.bash" "${TEST_ROOT}/mock-command"
  chmod +x "${TEST_ROOT}/mock-command"
  # Prepended only in the child under test; these stubs never touch /uploads
  # or /etc/group.
  local command_name
  for command_name in chown chmod grep id addgroup adduser; do
    ln -s "${TEST_ROOT}/mock-command" "${MOCK_BIN}/${command_name}"
  done
}

airtrail_teardown() {
  rm -rf -- "${TEST_ROOT}"
}

assert_compose_value() {
  run yq -r "${1}" "${AIRTRAIL_COMPOSE}"
  assert_success
  assert_output "${2}"
}

# Exactly one label on the service has this key (the text before the first
# =), and its value is exact. A duplicated key fails as a second line.
assert_label() {
  local service="${1}" key="${2}" value="${3}"
  run yq -r ".services.\"${service}\".labels[] | select((split(\"=\") | .[0]) == \"${key}\")" \
    "${AIRTRAIL_COMPOSE}"
  assert_success
  assert_output "${key}=${value}"
}

assert_mock_calls() {
  assert_file_exists "${MOCK_LOG}/${1}.calls"
  run cat "${MOCK_LOG}/${1}.calls"
  assert_success
  assert_output "${2}"
}

assert_not_called() {
  assert_file_not_exists "${MOCK_LOG}/${1}.calls"
}

# Runs the init script with distinct synthetic inputs. NAME=value arguments
# override them (env applies the last assignment of a name).
# AIRTRAIL_INIT_COMMAND is exported by setup_file.
# shellcheck disable=SC2154
run_airtrail_init() {
  run env -i PATH="${MOCK_BIN}:${ORIGINAL_PATH}" HOME="${TEST_ROOT}" MOCK_LOG="${MOCK_LOG}" \
    DOMAINNAME=synthetic-airtrail.invalid \
    AIRTRAIL_DB_PASSWORD=airtrailtestonly \
    AIRTRAIL_OAUTH_CLIENT_ID=synthetic-airtrail-client-id \
    AIRTRAIL_OAUTH_CLIENT_SECRET=synthetic-airtrail-client-secret \
    DB_ENC_PASSPHRASE=synthetic-airtrail-gpg-passphrase \
    "$@" "${REAL_SH}" -c "${AIRTRAIL_INIT_COMMAND//\$\$/\$}"
}

# Runs the db-backup identity pre-command: exists (true/false), UID, GID.
# AIRTRAIL_IDENTITY_COMMAND is exported by setup_file.
# shellcheck disable=SC2154
run_backup_identity() {
  run env -i PATH="${MOCK_BIN}:${ORIGINAL_PATH}" HOME="${TEST_ROOT}" MOCK_LOG="${MOCK_LOG}" \
    IDENTITY_EXISTS="${1}" IDENTITY_UID="${2}" IDENTITY_GID="${3}" \
    "${REAL_SH}" -c "${AIRTRAIL_IDENTITY_COMMAND//\$\$/\$}"
}
