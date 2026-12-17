#!/usr/bin/env bats
# Offline tests for services/immich/config/schema-check.sh. A stub replaces
# immich-admin; the real CLI was exercised against a disposable Immich 3.2.4
# database (clean pass, dropped index, wrong password) during development.

setup() {
  load '../libs/bats-support/load'
  load '../libs/bats-assert/load'
  load '../libs/bats-file/load'

  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  SCRIPT="${REPO_ROOT}/services/immich/config/schema-check.sh"
  STUB_DIR="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${STUB_DIR}"
  cat >"${STUB_DIR}/immich-admin" <<'STUB'
#!/bin/sh
[ "$1" = "schema-check" ] || exit 64
printf '%s' "${STUB_REPORT}"
exit "${STUB_STATUS:-0}"
STUB
  chmod +x "${STUB_DIR}/immich-admin"

  export PATH="${STUB_DIR}:${PATH}"
  export SCHEMA_CHECK_HOLD=0
  export SCHEMA_CHECK_MARKER="${BATS_TEST_TMPDIR}/schema-check.ok"
  export STUB_STATUS=0
  CLEAN_REPORT=$'Migrations are up to date\n\nNo schema drift detected\n'
}

@test "schema-check: a clean report passes and creates the health marker" {
  export STUB_REPORT="${CLEAN_REPORT}"
  run sh "${SCRIPT}"
  assert_success
  assert_line 'Immich database schema check passed'
  assert_file_exists "${SCHEMA_CHECK_MARKER}"
}

@test "schema-check: schema drift fails and removes a stale marker" {
  : >"${SCHEMA_CHECK_MARKER}"
  export STUB_REPORT=$'Migrations are up to date\n\nDetected schema drift. For more information, see https://docs.immich.app/errors#schema-drift\n  - IndexCreate: The index "asset"."UQ_assets_owner_checksum" is missing and needs to be created\n'
  run sh "${SCRIPT}"
  assert_failure
  assert_output --partial 'IndexCreate'
  assert_output --partial 'missing: No schema drift detected'
  assert_file_not_exists "${SCHEMA_CHECK_MARKER}"
}

@test "schema-check: a pending migration fails" {
  export STUB_REPORT=$'Migration issues detected:\n  - 1790000000000-Example exists on disk, but has not been applied to the database\n\nNo schema drift detected\n'
  run sh "${SCRIPT}"
  assert_failure
  assert_output --partial 'missing: Migrations are up to date'
  assert_file_not_exists "${SCHEMA_CHECK_MARKER}"
}

@test "schema-check: a database error fails even though the CLI exits 0" {
  export STUB_REPORT=$'PostgresError: password authentication failed for user "immich"\nUnable to debug migrations\n'
  run sh "${SCRIPT}"
  assert_failure
  assert_output --partial 'Unable to debug migrations'
  assert_file_not_exists "${SCHEMA_CHECK_MARKER}"
}

@test "schema-check: a non-zero CLI exit fails despite a clean report" {
  export STUB_REPORT="${CLEAN_REPORT}"
  export STUB_STATUS=1
  run sh "${SCRIPT}"
  assert_failure
  assert_output --partial 'exited with status 1'
  assert_file_not_exists "${SCHEMA_CHECK_MARKER}"
}

@test "schema-check: success phrases must be whole lines" {
  export STUB_REPORT=$'Not: Migrations are up to date\nNo schema drift detected yet\n'
  run sh "${SCRIPT}"
  assert_failure
  assert_file_not_exists "${SCHEMA_CHECK_MARKER}"
}
