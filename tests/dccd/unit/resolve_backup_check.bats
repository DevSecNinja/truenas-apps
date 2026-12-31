#!/usr/bin/env bats
# Unit tests for resolve_backup_check()

setup() {
  load '../helpers/common'
  common_setup
}

teardown() {
  common_teardown
}

@test "resolve_backup_check: a full deployment checks backups by default" {
  run resolve_backup_check 0 "" 1 ""

  assert_success
  assert_output "1"
}

@test "resolve_backup_check: no deployment or an -a run skips the default check" {
  run resolve_backup_check 0 "" 0 ""
  assert_success
  assert_output "0"

  run resolve_backup_check 0 "memos" 1 ""
  assert_success
  assert_output "0"
}

@test "resolve_backup_check: DCCD_CHECK_BACKUPS=0 skips the default, -B still checks" {
  run resolve_backup_check 0 "" 1 "0"
  assert_success
  assert_output "0"

  run resolve_backup_check 1 "memos" 0 "false"
  assert_success
  assert_output "1"
}

@test "resolve_backup_check: DCCD_CHECK_BACKUPS=1 checks without a deployment" {
  run resolve_backup_check 0 "memos" 0 "yes"

  assert_success
  assert_output "1"
}

@test "resolve_backup_check: an invalid DCCD_CHECK_BACKUPS value returns 2" {
  run resolve_backup_check 1 "" 1 "maybe"

  assert_failure 2
  assert_output ""
}
