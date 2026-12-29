#!/usr/bin/env bats
# Unit tests for check_backup_jobs()
# Command/completion evidence only; archive consistency still requires restore testing.

load '../helpers/diagnostics'

setup_file() {
  # Keep this suite offline rather than allowing common.bash to fetch libraries.
  diagnostics_require_helpers
}

setup() {
  load '../helpers/common'
  load '../helpers/mocks'
  common_setup

  SUDO=""
  BACKUP_MAX_AGE_HOURS=48
  WAIT_TIMEOUT=120
  LOG_TIMESTAMP="test"
  BACKUP01_SUCCESS='Backup 01 routines finish time: 2026-09-06 19:00:00 UTC with exit code 0'
  BACKUP02_SUCCESS='Backup 02 routines finish time: 2026-09-06 19:00:00 UTC with exit code 0'
  # nfrastack/db-backup 5.0.12 records captured by the v5 CI job (#1055).
  BACKUP01_V5_COMPLETE='2026-11-24 14:19:45 [INFO] session=2a8824 run_id=4403ac15 action=backup job=db01 type=backup status=complete strategy=full file=/backup/postgres-restore_test-backup_v5_pg_source-full-20261124-135244.sql.zst.age size=1556 timing="dump=170ms comp=1ms encrypt=0ms upload=171ms total=172ms" msg="backup complete"'
  BACKUP02_V5_COMPLETE='2026-11-24 14:19:45 [INFO] session=2a8824 run_id=4403ac16 action=backup job=db02 type=backup status=complete strategy=full file=/backup/redis-0-valkey-full-20261124-135244.rdb.zst.age size=1556 timing="total=10ms" msg="backup complete"'
  BACKUP01_V5_FAILED='2026-11-24 14:19:47 [ERROR] session=06fe55 run_id=35717812 action=backup job=db01 type=backup status=failed stage=connect error="write to storage: connect: failed SASL auth" msg="backup failed"'
  BACKUP_V5_ONESHOT_FAILED='2026-11-24.14:19:47 [ERROR] ** [db-backup-scheduler] One shot backup run failed (exit 1) - halting container'
  # Expected AGE recipients for the v5 artifact check.
  BASE_DIR="${BATS_TEST_TMPDIR}/apps"
  mkdir -p "${BASE_DIR}/services/shared/env"
  printf 'DB_BACKUP_AGE_RECIPIENT=age1test\n' >"${BASE_DIR}/services/shared/env/db-backup.env"
}

teardown() {
  common_teardown
}

mock_backup_container() {
  local inspect_output="$1"
  local inspect_exit="${2:-0}"
  local logs_output="${3:-Backup 01 routines finish time: 2026-09-06 19:00:00 UTC with exit code 0}"
  local logs_exit="${4:-0}"
  local expected_jobs="${5:-}"
  local logs_literal
  # Keep quoted diagnostic payloads and ANSI bytes intact in the generated mock.
  printf -v logs_literal '%q' "${logs_output}"

  cat >"${MOCK_BIN}/docker" <<MOCK
#!/bin/bash
printf '%s\n' "\$*" >>"${MOCK_LOG}/docker.calls"
case "\$1" in
ps)
    printf 'container-1\tapp-db-backup-1\tapp-db-backup\t%s\n' '${expected_jobs}'
    ;;
inspect)
    printf '%s\n' '${inspect_output}'
    exit ${inspect_exit}
    ;;
logs)
    printf '%s\n' ${logs_literal}
    exit ${logs_exit}
    ;;
run)
    # v5 artifact check helper: one result line per file after "verify".
    while [ "\$#" -gt 0 ] && [ "\$1" != verify ]; do shift; done
    shift
    for f in "\$@"; do
        printf '%s|%s|%s\n' "\${MOCK_V5_STATUS:-OK}" "\${f}" "\${MOCK_V5_DETAIL:-age1test}"
    done
    ;;
esac
MOCK
  chmod +x "${MOCK_BIN}/docker"
}

mock_retained_backup_logs() {
  local expected_jobs="${1:-}"
  local current_logs="${2:-Backup 01 routines started but did not report completion}"

  cat >"${MOCK_BIN}/docker" <<MOCK
#!/bin/bash
printf '%s\n' "\$*" >>"${MOCK_LOG}/docker.calls"
case "\$1" in
ps)
    printf 'container-1\tapp-db-backup-1\tapp-db-backup\t%s\n' '${expected_jobs}'
    ;;
inspect)
    printf 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z\n'
    ;;
logs)
    if [ "\$*" = "logs --since 2026-09-06T18:59:00Z container-1" ]; then
        printf '%s\n' '${current_logs}'
    else
        printf 'Backup 01 routines finish time: 2026-09-05 19:00:00 UTC with exit code 0\n'
        printf 'Backup 02 routines finish time: 2026-09-05 19:00:00 UTC with exit code 0\n'
    fi
    ;;
esac
MOCK
  chmod +x "${MOCK_BIN}/docker"
}

mock_fixed_date() {
  local now_epoch="$1"
  local finished_epoch="${2:-$1}"

  cat >"${MOCK_BIN}/date" <<MOCK
#!/bin/bash
printf '%s\n' "\$*" >>"${MOCK_LOG}/date.calls"
case "\$1" in
+%s)
    printf '%s\n' '${now_epoch}'
    ;;
--date=*)
    printf '%s\n' '${finished_epoch}'
    ;;
*)
    exit 1
    ;;
esac
MOCK
  chmod +x "${MOCK_BIN}/date"
}

mock_project_scoped_backups() {
  cp "${REPO_ROOT}/tests/dccd/fixtures/backup-project-command.bash" "${MOCK_BIN}/docker"
  chmod +x "${MOCK_BIN}/docker"
  mock_fixed_date 1000000 996400
}

@test "check_backup_jobs: optional project filter excludes another project's failed backup" {
  mock_project_scoped_backups

  run check_backup_jobs ix-widget

  assert_success
  assert_output --partial "All 1 database backup job(s) completed successfully"
  refute_output --partial "other-db-backup"
  assert_mock_called_with docker 'ps -a --filter label=com.docker.compose.service --filter label=com.docker.compose.project=ix-widget --format'
  run get_mock_call_args docker
  assert_success
  refute_output --partial ' other-1'
}

@test "check_backup_jobs: no project argument still checks backups across all projects" {
  mock_project_scoped_backups

  run check_backup_jobs

  assert_failure
  assert_output --partial "other-db-backup-1: backup failed (state=exited, exit=9)"
  assert_output --partial "1/2 database backup job(s) failed the freshness check"
  run get_mock_call_args docker
  assert_success
  refute_output --partial 'label=com.docker.compose.project='
}

@test "check_backup_jobs: displays 0m ago for a backup exactly 0 seconds old" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z'
  mock_fixed_date 1000000 1000000

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (0m ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"
}

@test "check_backup_jobs: displays 0m ago for a backup exactly 59 seconds old" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z'
  mock_fixed_date 1000000 999941

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (0m ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"
}

@test "check_backup_jobs: displays 1m ago for a backup exactly 60 seconds old" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z'
  mock_fixed_date 1000000 999940

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (1m ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"
}

@test "check_backup_jobs: displays 59m ago for a backup exactly 3599 seconds old" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z'
  mock_fixed_date 1000000 996401

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (59m ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"
}

@test "check_backup_jobs: displays 1h ago for a legacy single-job backup exactly 3600 seconds old without an expected-job label" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (1h ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"
  assert_mock_called_with "docker" "inspect --format"
  assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
}

@test "check_backup_jobs: fails a recent exited-zero backup with no success marker" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 \
    'Backup 01 routines started but did not report completion'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: no successful backup completion found in logs from the last 48 hours"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
  assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
}

@test "check_backup_jobs: accepts Pocket ID verified v4 receipt once for job 01" {
  local receipt='2026-10-29.18:53:58 [INFO] ** [01_pocket-id-data_pocket-id.db] Backup 01 routines finish time: 2026-10-29 18:53:58 UTC with exit code 0'
  local verified='Pocket ID backup verified: one GPG/ZSTD/SHA1 snapshot, SQLite integrity and keys present'
  mock_fixed_date 1000000 996400
  mock_backup_container 'exited|0|2026-10-29T18:53:47Z|2026-10-29T18:54:35Z' 0 \
    "${receipt}"$'\n'"${verified}" 0 '01'

  run check_backup_jobs

  assert_success
  assert_output --partial 'All 1 database backup job(s) completed successfully'

  mock_backup_container 'exited|0|2026-10-29T18:53:47Z|2026-10-29T18:54:35Z' 0 \
    "${receipt}"$'\n'"${receipt}"$'\n'"${verified}" 0 '01'
  run check_backup_jobs
  assert_failure
  assert_output --partial 'expected one successful completion for backup routine 01, found 2'
}

@test "check_backup_jobs: accepts one v5 completion per job with and without an expected-job label" {
  local expected_jobs
  local logs="${BACKUP01_V5_COMPLETE}"$'\n'"${BACKUP02_V5_COMPLETE}"
  mock_fixed_date 1000000 996400

  for expected_jobs in '' '01,02'; do
    mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 "${expected_jobs}"

    run check_backup_jobs

    assert_success
    assert_output --partial "app-db-backup: successful backup confirmed in logs (1h ago)"
    assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
  done
}

@test "check_backup_jobs: rejects a failed v5 run that still exited zero" {
  local logs
  mock_fixed_date 1000000 996400

  for logs in "${BACKUP01_V5_FAILED}" "${BACKUP01_V5_COMPLETE}"$'\n'"${BACKUP_V5_ONESHOT_FAILED}"; do
    mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}"

    run check_backup_jobs

    assert_failure
    assert_output --partial "app-db-backup-1: backup reported an error record"
    refute_output --partial "successful backup confirmed"
  done
}

@test "check_backup_jobs: rejects a second v5 run of the same job without an expected-job label" {
  # The #849 symptom: backup-now plus the MODE=MANUAL service ran db01 twice.
  local logs="${BACKUP01_V5_COMPLETE}"$'\n'"${BACKUP01_V5_COMPLETE}"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: backup job db01 completed more than once in one run"
  refute_output --partial "successful backup confirmed"
}

@test "check_backup_jobs: ignores successful v5 prune and archive records" {
  # Field layout from jlog() in 5.0.12 internal/scheduler/retention.go.
  local prune='2026-11-24 14:19:45 [INFO] session=2a8824 run_id=4403ac15 action=prune job=db01 type=backup status=complete deleted=1 policy="within=2880m" msg="prune complete"'
  local archive='2026-11-24 14:19:45 [INFO] session=2a8824 run_id=4403ac15 action=archive job=db01 type=backup status=complete msg="nothing to archive"'
  local logs="${BACKUP01_V5_COMPLETE}"$'\n'"${prune}"$'\n'"${archive}"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 '01'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (1h ago)"
}

@test "check_backup_jobs: rejects a v5 completion whose job is not named dbNN" {
  local logs="${BACKUP01_V5_COMPLETE/job=db01/job=gatus}"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: malformed backup completion record"
}

@test "check_backup_jobs: a missing labelled v5 job fails despite another v5 completion" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${BACKUP01_V5_COMPLETE}" 0 '01,02'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: expected one successful completion for backup routine 02, found 0"
  refute_output --partial "successful backup confirmed"
}

@test "check_backup_jobs: checks v5 artifacts in the sidecar image without network or write access" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${BACKUP01_V5_COMPLETE}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  assert_mock_called_with "docker" "run --rm --network none --volumes-from container-1:ro --entrypoint /bin/bash"
  run get_mock_call_args docker
  assert_output --partial "verify /backup/postgres-restore_test-backup_v5_pg_source-full-20261124-135244.sql.zst.age"
}

@test "check_backup_jobs: rejects a v5 completion that wrote an unencrypted file" {
  # The #849 symptom: a v5 run that produced .sql.zst instead of an AGE file.
  local logs="${BACKUP01_V5_COMPLETE/.sql.zst.age/.sql.zst}"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: backup job db01 did not write an AGE-encrypted file"
}

@test "check_backup_jobs: rejects a v5 artifact the helper could not verify" {
  export MOCK_V5_STATUS=ERR MOCK_V5_DETAIL="no AGE header"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${BACKUP01_V5_COMPLETE}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: postgres-restore_test-backup_v5_pg_source-full-20261124-135244.sql.zst.age: no AGE header"
  refute_output --partial "successful backup confirmed"
}

@test "check_backup_jobs: rejects a v5 artifact encrypted to other recipients" {
  export MOCK_V5_DETAIL="age1other"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${BACKUP01_V5_COMPLETE}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "is encrypted to 'age1other', expected 'age1test'"
}

@test "check_backup_jobs: accepts 5.2.0 v5 artifacts encrypted to two post-quantum recipients" {
  # Primary and break-glass hybrid recipients are 1959 characters each; the
  # file order differs from the helper's sorted output.
  local primary breakglass logs
  primary="age1pq1$(printf 'q%.0s' {1..1952})"
  breakglass="age1pq1$(printf 'z%.0s' {1..1952})"
  printf 'DB_BACKUP_AGE_RECIPIENT=%s\nDB_BACKUP_AGE_RECIPIENT_BREAKGLASS=%s\n' "${breakglass}" "${primary}" \
    >"${BASE_DIR}/services/shared/env/db-backup.env"
  export MOCK_V5_DETAIL="${primary},${breakglass}"
  # nfrastack/db-backup 5.2.0 records from a non-root run with DBBACKUP_HOME set.
  logs='2026-12-20 11:25:37 [INFO] session=cfabc1 run_id=a695a33f action=backup job=db01 type=backup status=started strategy=full msg="job starting"
2026-12-20 11:25:37 [INFO] session=cfabc1 run_id=a695a33f action=backup job=db01 type=backup status=starting encryption=age msg="encrypting backup"
2026-12-20 11:25:38 [INFO] session=cfabc1 run_id=a695a33f action=backup job=db01 type=backup status=complete strategy=full file=/backup/postgres-restore_test-backup_v5_pg_source-full-20261220-112537.sql.zst.age size=3012 timing="dump=555ms comp=8ms encrypt=3ms upload=576ms total=585ms" msg="backup complete"
2026-12-20 11:25:38 [INFO] session=cfabc1 run_id=a695a33f action=backup job=db01 type=backup status=finished timing="prune=0s backup=637ms total=637ms" msg="job finished"
2026-12-20 11:25:38 [INFO] session=cfabc1 action=scheduler msg="all jobs complete"'
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 01
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  refute_output --partial "is encrypted to"
  run get_mock_call_args docker
  assert_output --partial "verify /backup/postgres-restore_test-backup_v5_pg_source-full-20261220-112537.sql.zst.age"
}

@test "check_backup_jobs: fails v5 artifact checks without the expected recipients file" {
  rm "${BASE_DIR}/services/shared/env/db-backup.env"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${BACKUP01_V5_COMPLETE}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: cannot read ${BASE_DIR}/services/shared/env/db-backup.env"
}

@test "check_backup_jobs: does not accept a retained success marker from an older execution" {
  mock_retained_backup_logs
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: no successful backup completion found in logs from the last 48 hours"
  assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
}

@test "check_backup_jobs: does not accept an explicit backup exit code 1 marker" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 \
    'Backup 01 routines finish time: 2026-09-06 19:00:00 UTC with exit code 1'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: backup routine 01 reported exit code 1"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
  refute_output --partial "successful backup confirmed"
  assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
}

@test "check_backup_jobs: a later success cannot mask a failed job in an exited-zero container" {
  local expected_jobs
  local logs=$'Backup 01 routines finish time: 2026-09-06 19:00:00 UTC with exit code 23\n'
  logs+="${BACKUP02_SUCCESS}"
  mock_fixed_date 1000000 996400

  for expected_jobs in '' '01,02'; do
    mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 "${expected_jobs}"

    run check_backup_jobs

    assert_failure
    assert_output --partial "app-db-backup-1: backup routine 01 reported exit code 23"
    assert_output --partial "1/1 database backup job(s) failed the freshness check"
    refute_output --partial "successful backup confirmed"
    assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
  done
}

@test "check_backup_jobs: an earlier success cannot mask a later failed job in an exited-zero container" {
  local expected_jobs
  local logs="${BACKUP01_SUCCESS}"$'\nBackup 02 routines finish time: 2026-09-06 19:00:00 UTC with exit code 47'
  mock_fixed_date 1000000 996400

  for expected_jobs in '' '01,02'; do
    mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 "${expected_jobs}"

    run check_backup_jobs

    assert_failure
    assert_output --partial "app-db-backup-1: backup routine 02 reported exit code 47"
    assert_output --partial "1/1 database backup job(s) failed the freshness check"
    refute_output --partial "successful backup confirmed"
    assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
  done
}

@test "check_backup_jobs: rejects negative job status even alongside a successful completion" {
  local code logs
  mock_fixed_date 1000000 996400

  for code in -1 -143; do
    logs="${BACKUP01_SUCCESS}"$'\n'"Backup 02 routines finish time: 2026-09-06 19:00:00 UTC with exit code ${code}"
    mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}"

    run check_backup_jobs

    assert_failure
    assert_output --partial "app-db-backup-1: backup routine 02 reported exit code ${code}"
    assert_output --partial "1/1 database backup job(s) failed the freshness check"
    refute_output --partial "successful backup confirmed"
  done
}

@test "check_backup_jobs: rejects malformed completion status even alongside a successful completion" {
  local code logs
  mock_fixed_date 1000000 996400

  for code in '' unknown 0oops 0.5; do
    logs="Backup 01 routines finish time: 2026-09-06 19:00:00 UTC with exit code ${code}"$'\n'"${BACKUP02_SUCCESS}"
    mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}"

    run check_backup_jobs

    assert_failure
    assert_output --partial "app-db-backup-1: malformed backup completion record"
    assert_output --partial "1/1 database backup job(s) failed the freshness check"
    refute_output --partial "successful backup confirmed"
  done
}

@test "check_backup_jobs: rejects a completion record missing its exit-code field despite another success" {
  local logs="${BACKUP01_SUCCESS}"$'\nBackup 02 routines finish time: 2026-09-06 19:00:00 UTC'
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 '01,02'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: malformed backup completion record"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
  refute_output --partial "successful backup confirmed"
}

@test "check_backup_jobs: a dump-error diagnostic overrides all-zero completion evidence" {
  local expected_jobs logs
  local diagnostic="DB Backup of 'synthetic_database' reported errors"
  local completions="${BACKUP01_SUCCESS}"$'\n'"${BACKUP02_SUCCESS}"
  mock_fixed_date 1000000 996400

  for expected_jobs in '' '01,02'; do
    for logs in "${diagnostic}"$'\n'"${completions}" "${completions}"$'\n'"${diagnostic}"; do
      mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 "${expected_jobs}"

      run check_backup_jobs

      assert_failure
      assert_output --partial "app-db-backup-1: backup reported a dump or output-move error"
      assert_output --partial "1/1 database backup job(s) failed the freshness check"
      refute_output --partial "malformed backup completion record"
      refute_output --partial "successful backup confirmed"
      assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
    done
  done
}

@test "check_backup_jobs: a prefixed output-move error overrides all-zero completion evidence" {
  local expected_jobs logs
  local diagnostic=$'2026-09-06T19:00:00Z stderr F \033[31m'
  diagnostic+="Moving of backup 'synthetic_archive.sql.zst' reported errors"
  diagnostic+=$'\033[0m'
  local completions="${BACKUP01_SUCCESS}"$'\033[0m\n'"${BACKUP02_SUCCESS}"$'\033[0m'
  mock_fixed_date 1000000 996400

  for expected_jobs in '' '01,02'; do
    for logs in "${diagnostic}"$'\n'"${completions}" "${completions}"$'\n'"${diagnostic}"; do
      mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 "${expected_jobs}"

      run check_backup_jobs

      assert_failure
      assert_output --partial "app-db-backup-1: backup reported a dump or output-move error"
      assert_output --partial "1/1 database backup job(s) failed the freshness check"
      refute_output --partial "malformed backup completion record"
      refute_output --partial "successful backup confirmed"
      assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
    done
  done
}

@test "check_backup_jobs: accepts all-zero completion evidence with ANSI reset suffixes and no operation errors" {
  local logs="${BACKUP01_SUCCESS}"$'\033[0m\n'"${BACKUP02_SUCCESS}"$'\033[0m'
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 '01,02'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (1h ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"
  refute_output --partial "malformed backup completion record"
  refute_output --partial "backup reported a dump or output-move error"
}

@test "check_backup_jobs: accepts one completion per labelled job using only label and state metadata" {
  local logs="${BACKUP01_SUCCESS}"$'\n'"${BACKUP02_SUCCESS}"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 '01,02'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (1h ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"

  # Assert the complete call list: no full inspect or environment/secret lookup.
  run get_mock_call_args "docker"
  assert_success
  assert_equal "${#lines[@]}" 3
  assert_line --index 0 'ps -a --filter label=com.docker.compose.service --format {{.ID}}\t{{.Names}}\t{{.Label "com.docker.compose.service"}}\t{{.Label "dccd.backup-jobs"}}'
  assert_line --index 1 'inspect --format {{.State.Status}}|{{.State.ExitCode}}|{{.State.StartedAt}}|{{.State.FinishedAt}} container-1'
  assert_line --index 2 'logs --since 2026-09-06T18:59:00Z container-1'
}

@test "check_backup_jobs: matches labelled job IDs independently of completion order" {
  local logs="${BACKUP02_SUCCESS}"$'\n'"${BACKUP01_SUCCESS}"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 '01,02'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (1h ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"
}

@test "check_backup_jobs: fails when labelled job 01 has no completion despite job 02 succeeding" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${BACKUP02_SUCCESS}" 0 '01,02'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: expected one successful completion for backup routine 01, found 0"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
  refute_output --partial "successful backup confirmed"
}

@test "check_backup_jobs: fails when labelled job 02 has no completion despite job 01 succeeding" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${BACKUP01_SUCCESS}" 0 '01,02'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: expected one successful completion for backup routine 02, found 0"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
  refute_output --partial "successful backup confirmed"
}

@test "check_backup_jobs: rejects duplicate expected job IDs even when both jobs completed" {
  local logs="${BACKUP01_SUCCESS}"$'\n'"${BACKUP02_SUCCESS}"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 '01,01,02'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: duplicate job 01 in dccd.backup-jobs"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
  refute_output --partial "successful backup confirmed"
}

@test "check_backup_jobs: rejects invalid expected-job labels despite successful completions" {
  local expected_jobs
  local logs="${BACKUP01_SUCCESS}"$'\n'"${BACKUP02_SUCCESS}"
  mock_fixed_date 1000000 996400

  for expected_jobs in '01,two' ',01,02' '01,02,' '01,,02' '01, 02' '-01,02' '01.0,02' '01;02'; do
    mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 "${expected_jobs}"

    run check_backup_jobs

    assert_failure
    assert_output --partial "app-db-backup-1: invalid dccd.backup-jobs label"
    assert_output --partial "1/1 database backup job(s) failed the freshness check"
    refute_output --partial "successful backup confirmed"
  done
}

@test "check_backup_jobs: rejects duplicate completion of either labelled job even when neither is missing" {
  local job logs
  mock_fixed_date 1000000 996400

  for job in 01 02; do
    logs="${BACKUP01_SUCCESS}"$'\n'"${BACKUP02_SUCCESS}"$'\n'
    logs+="Backup ${job} routines finish time: 2026-09-06 19:00:00 UTC with exit code 0"
    mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}" 0 '01,02'

    run check_backup_jobs

    assert_failure
    assert_output --partial "app-db-backup-1: expected one successful completion for backup routine ${job}, found 2"
    assert_output --partial "1/1 database backup job(s) failed the freshness check"
    refute_output --partial "successful backup confirmed"
  done
}

@test "check_backup_jobs: preserves at-least-one-success legacy behavior without expected-job counts" {
  local logs="${BACKUP01_SUCCESS}"$'\n'"${BACKUP01_SUCCESS}"
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 "${logs}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (1h ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully within 48 hours"
}

@test "check_backup_jobs: retained older completions cannot satisfy a missing labelled job in the current run" {
  mock_retained_backup_logs '01,02' "${BACKUP01_SUCCESS}"
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: expected one successful completion for backup routine 02, found 0"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
  refute_output --partial "successful backup confirmed"
  assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
}

@test "check_backup_jobs: fails when recent backup logs cannot be read" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 'daemon unavailable' 1
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: unable to read backup logs"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
  assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
}

@test "check_backup_jobs: accepts a prefixed production-style success marker" {
  mock_backup_container 'exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z' 0 \
    '2026-09-06T19:00:01.123456789Z stdout F Backup 01 routines finish time: 2026-09-06 19:00:00 UTC with exit code 0'
  mock_fixed_date 1000000 996400

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (1h ago)"
  assert_mock_called_with "docker" "logs --since 2026-09-06T18:59:00Z container-1"
}

@test "check_backup_jobs: fails a successful backup older than 48 hours" {
  mock_backup_container 'exited|0|2026-09-04T18:59:00Z|2026-09-04T19:00:00Z'
  mock_fixed_date 1000000 827199

  run check_backup_jobs

  assert_failure
  assert_output --partial "latest successful backup is older than 48 hours"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
}

@test "check_backup_jobs: accepts a backup exactly 48 hours old" {
  mock_backup_container 'exited|0|2026-09-04T19:59:00Z|2026-09-04T20:00:00Z'
  mock_fixed_date 1000000 827200

  run check_backup_jobs

  assert_success
  assert_output --partial "successful backup confirmed in logs (48h ago)"
  refute_output --partial "older than 48 hours"
  assert_mock_called_with "docker" "logs --since 2026-09-04T19:59:00Z container-1"
}

@test "check_backup_jobs: fails an exited backup with a non-zero status" {
  mock_backup_container 'exited|2|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z'
  mock_fixed_date 1000000

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: backup failed (state=exited, exit=2)"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
}

@test "check_backup_jobs: succeeds with a warning when no backup containers match" {
  create_mock "docker" 0 ""

  run check_backup_jobs

  assert_success
  assert_output --partial "No database backup containers found"
  refute_output --partial "Backup Job Check"
}

@test "check_backup_jobs: times out an active backup without a real delay" {
  WAIT_TIMEOUT=4
  cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"${MOCK_LOG}/docker.calls"
case "$1" in
ps)
    printf 'container-1\tapp-db-backup-1\tapp-db-backup\n'
    ;;
inspect)
    printf 'running|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z\n'
    ;;
esac
MOCK
  chmod +x "${MOCK_BIN}/docker"

  cat >"${MOCK_BIN}/date" <<'MOCK'
#!/bin/bash
counter_file="${MOCK_LOG}/date.counter"
count=0
if [ -f "${counter_file}" ]; then
    count=$(<"${counter_file}")
fi
count=$((count + 1))
printf '%s\n' "${count}" >"${counter_file}"
case "${count}" in
1) printf '100\n' ;;
2) printf '102\n' ;;
*) printf '104\n' ;;
esac
MOCK
  chmod +x "${MOCK_BIN}/date"
  create_mock "sleep" 0 ""

  run check_backup_jobs

  assert_failure
  assert_output --partial "backup did not finish within 4s"
  assert_mock_called_with "sleep" "2"
  run get_mock_call_count "docker"
  assert_success
  assert_output "3"
}

@test "check_backup_jobs: fails when a backup container cannot be inspected" {
  mock_backup_container '' 1
  mock_fixed_date 1000000

  run check_backup_jobs

  assert_failure
  assert_output --partial "app-db-backup-1: unable to inspect backup container"
  assert_output --partial "1/1 database backup job(s) failed the freshness check"
}

@test "check_backup_jobs: fails when Docker container discovery fails" {
  create_mock "docker" 1 "daemon unavailable"

  set -o pipefail
  run check_backup_jobs
  set +o pipefail

  assert_failure
  assert_output --partial "Unable to discover database backup containers"
}

# One-shot jobs opted in with dccd.backup=<mode>; ps lines carry five fields.
mock_oneshot_container() {
  local logs_output="$1"
  local inspect_output="${2:-exited|0|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z}"
  local mode="${3-oneshot}"
  local service="${4:-trek-export}"
  local logs_literal
  printf -v logs_literal '%q' "${logs_output}"

  cat >"${MOCK_BIN}/docker" <<MOCK
#!/bin/bash
printf '%s\n' "\$*" >>"${MOCK_LOG}/docker.calls"
case "\$1" in
ps)
    printf 'container-1\t${service}-1\t${service}\t\t%s\n' '${mode}'
    printf 'container-2\tweb-1\tweb\t\t\n'
    ;;
inspect)
    printf '%s\n' '${inspect_output}'
    ;;
logs)
    printf '%s\n' ${logs_literal}
    ;;
esac
MOCK
  chmod +x "${MOCK_BIN}/docker"
}

@test "check_backup_jobs: confirms a labelled one-shot job with one completion line" {
  mock_oneshot_container $'starting\ndccd.backup: complete trips=3 changed=1'
  mock_fixed_date 1000000 999400

  run check_backup_jobs

  assert_success
  assert_output --partial "trek-export: successful backup job confirmed in logs (10m ago)"
  assert_output --partial "All 1 database backup job(s) completed successfully"
  refute_output --partial "web"
}

@test "check_backup_jobs: fails a labelled one-shot job that exited zero without a completion line" {
  mock_oneshot_container 'starting'
  mock_fixed_date 1000000 999400

  run check_backup_jobs

  assert_failure
  assert_output --partial "trek-export-1: expected one 'dccd.backup: complete' line in this run, found 0"
}

@test "check_backup_jobs: fails a labelled one-shot job with two completion lines" {
  mock_oneshot_container $'dccd.backup: complete\ndccd.backup: complete'
  mock_fixed_date 1000000 999400

  run check_backup_jobs

  assert_failure
  assert_output --partial "found 2"
}

@test "check_backup_jobs: fails a labelled one-shot job that logged a failure line" {
  mock_oneshot_container $'dccd.backup: failed upstream unavailable\ndccd.backup: complete'
  mock_fixed_date 1000000 999400

  run check_backup_jobs

  assert_failure
  assert_output --partial "trek-export-1: backup job reported a failure"
}

@test "check_backup_jobs: fails a labelled one-shot job with a non-zero exit" {
  mock_oneshot_container 'dccd.backup: failed key rejected' 'exited|1|2026-09-06T18:59:00Z|2026-09-06T19:00:00Z'
  mock_fixed_date 1000000 999400

  run check_backup_jobs

  assert_failure
  assert_output --partial "trek-export-1: backup failed (state=exited, exit=1)"
}

@test "check_backup_jobs: fails a stale labelled one-shot job" {
  mock_oneshot_container 'dccd.backup: complete'
  mock_fixed_date 1000000 800000

  run check_backup_jobs

  assert_failure
  assert_output --partial "trek-export-1: latest successful backup is older than 48 hours"
}

@test "check_backup_jobs: rejects an unsupported dccd.backup label value" {
  mock_oneshot_container 'dccd.backup: complete' '' 'true'
  mock_fixed_date 1000000 999400

  run check_backup_jobs

  assert_failure
  assert_output --partial "trek-export-1: invalid dccd.backup label (only oneshot is supported)"
  run grep -c '^inspect' "${MOCK_LOG}/docker.calls"
  assert_output "0"
}

@test "check_backup_jobs: the -db-backup naming convention wins over the dccd.backup label" {
  mock_oneshot_container "${BACKUP01_SUCCESS}" '' 'oneshot' 'app-db-backup'
  mock_fixed_date 1000000 999400

  run check_backup_jobs

  assert_success
  assert_output --partial "app-db-backup: successful backup confirmed in logs (10m ago)"
}
