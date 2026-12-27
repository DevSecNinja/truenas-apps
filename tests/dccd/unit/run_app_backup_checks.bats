#!/usr/bin/env bats
# Unit tests for run_app_backup_checks() (per-app services/<app>/backup-check.sh hook)

setup() {
  load '../helpers/common'
  load '../helpers/mocks'
  common_setup

  SUDO=""
  BACKUP_MAX_AGE_HOURS=48
  BACKUP_CHECK_TIMEOUT=5
  LOG_TIMESTAMP="test"

  cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"${MOCK_LOG}/docker.calls"
case "$1" in
ps)
    case "$*" in
    *"project=ix-widget"* | *"project=widget"* | *"project=other"*)
        if [ "${MOCK_RUNNING:-1}" != 0 ]; then
            echo container-1
        fi
        ;;
    esac
    ;;
esac
MOCK
  chmod +x "${MOCK_BIN}/docker"
}

teardown() {
  common_teardown
}

add_hook() {
  local app="$1" body="$2"
  mkdir -p "${BASE_DIR}/services/${app}"
  printf '#!/usr/bin/env bash\n%s\n' "${body}" >"${BASE_DIR}/services/${app}/backup-check.sh"
}

@test "run_app_backup_checks: no hooks is a silent success" {
  mkdir -p "${BASE_DIR}/services/widget"

  run run_app_backup_checks

  assert_success
  refute_output --partial "App Backup Check"
}

@test "run_app_backup_checks: passing hook logs its output and succeeds" {
  add_hook widget 'echo "newest archive ok"'

  run run_app_backup_checks

  assert_success
  assert_output --partial "widget: newest archive ok"
  assert_output --partial "All 1 app backup check(s) passed"
}

@test "run_app_backup_checks: failing hook fails the run and shows its output" {
  add_hook widget 'echo "archive is stale" >&2; exit 3'

  run run_app_backup_checks

  assert_failure
  assert_output --partial "app backup check failed (exit 3)"
  assert_output --partial "archive is stale"
}

@test "run_app_backup_checks: hook exceeding the timeout fails" {
  BACKUP_CHECK_TIMEOUT=1
  add_hook widget 'sleep 5'

  run run_app_backup_checks

  assert_failure
  assert_output --partial "timed out after 1s"
}

@test "run_app_backup_checks: hook ignoring SIGTERM is killed after the grace period" {
  BACKUP_CHECK_TIMEOUT=1
  BACKUP_CHECK_KILL_AFTER=1
  add_hook widget 'trap "" TERM; while :; do sleep 1; done'

  run run_app_backup_checks

  assert_failure
  assert_output --partial "timed out after 1s"
}

@test "run_app_backup_checks: relative base dir still runs the hook" {
  add_hook widget 'echo "ran from $PWD"'
  cd "${BASE_DIR}"
  BASE_DIR="."

  run run_app_backup_checks

  assert_success
  assert_output --partial "widget: app backup check passed"
}

@test "run_app_backup_checks: app without running containers is skipped" {
  export MOCK_RUNNING=0
  add_hook widget 'exit 1'

  run run_app_backup_checks

  assert_success
  assert_output --partial "widget: not running; skipping app backup check"
}

@test "run_app_backup_checks: hook receives the documented environment" {
  add_hook widget 'echo "$DCCD_APP|$DCCD_APP_DIR|$DCCD_BASE_DIR|$DCCD_PROJECT|$DCCD_BACKUP_MAX_AGE_HOURS|$PWD"'

  run run_app_backup_checks

  assert_success
  assert_output --partial "widget|${BASE_DIR}/services/widget|${BASE_DIR}|widget|48|${BASE_DIR}/services/widget"
}

@test "run_app_backup_checks: TrueNAS mode uses the ix- project name" {
  TRUENAS=1
  add_hook widget 'echo "$DCCD_PROJECT"'

  run run_app_backup_checks

  assert_success
  assert_output --partial "widget: ix-widget"
  assert_mock_called_with docker 'ps --filter label=com.docker.compose.project=ix-widget'
}

@test "run_app_backup_checks: app argument limits the run to one app" {
  add_hook widget 'exit 1'
  add_hook other 'echo other-ok'

  run run_app_backup_checks other

  assert_success
  assert_output --partial "other: other-ok"
}

@test "run_app_backup_checks: exclusion matches the service directory path" {
  EXCLUDE="services/widget"
  add_hook widget 'exit 1'

  run run_app_backup_checks

  assert_success
}

@test "run_app_backup_checks: excluded apps are not checked" {
  EXCLUDE="widget"
  add_hook widget 'exit 1'

  run run_app_backup_checks

  assert_success
}

@test "run_app_backup_checks: an excluded hook marks the pass as incomplete" {
  _BACKUP_HOOKS_EXCLUDED=0
  add_hook other 'echo other-ok'
  EXCLUDE="shared"
  run_app_backup_checks >/dev/null
  assert_equal "${_BACKUP_HOOKS_EXCLUDED}" "0"

  add_hook widget 'exit 1'
  EXCLUDE="widget"
  run_app_backup_checks >/dev/null
  assert_equal "${_BACKUP_HOOKS_EXCLUDED}" "1"
}

@test "run_app_backup_checks: server mode only checks assigned apps" {
  SERVER_APPS=(other)
  add_hook widget 'exit 1'
  add_hook other 'echo other-ok'

  run run_app_backup_checks

  assert_success
  assert_output --partial "other: other-ok"
}

@test "run_app_backup_checks: one failing hook fails even when another passes" {
  add_hook widget 'exit 1'
  add_hook other 'echo other-ok'

  run run_app_backup_checks

  assert_failure
  assert_output --partial "other: other-ok"
  assert_output --partial "1 app backup check(s) failed"
}
