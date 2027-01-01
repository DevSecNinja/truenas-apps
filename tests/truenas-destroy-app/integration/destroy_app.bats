#!/usr/bin/env bats
# Coverage for scripts/truenas-destroy-app.sh: guardrails, dry run, per-item
# confirmation and the wipe/purge execution order (mock-based, no real host).

load '../helpers/common'

setup_file() {
  if ! command -v jq >/dev/null 2>&1; then
    printf '%s\n' "jq is required; run this suite with: mise exec -- bats tests/truenas-destroy-app" >&2
    return 1
  fi
}

setup() {
  destroy_common_setup
  APP_PATH="${TEST_REPO_ROOT}/services/${TEST_APP}"
}

teardown() {
  destroy_common_teardown
}

########################################
# Guardrails
########################################

@test "refuses an app that is not in truenas-apps.json" {
  run_destroy nosuchapp
  assert_failure 1
  assert_output --partial "Unsupported app: nosuchapp"
  assert_equal "$(mutating_calls)" 0
}

@test "refuses a protected app without --allow-protected" {
  run_destroy traefik
  assert_failure 1
  assert_output --partial "needs --allow-protected"
  assert_equal "$(mutating_calls)" 0
}

@test "pocket-id is protected and warns about first-administrator setup" {
  run_destroy pocket-id
  assert_failure 1
  assert_output --partial "needs --allow-protected"
  run_destroy --allow-protected --dry-run pocket-id
  assert_output --partial "first-administrator setup"
}

@test "refuses an invalid app name before touching the host" {
  run_destroy "../etc"
  assert_failure 1
  assert_output --partial "Invalid app name"
}

@test "refuses unknown options and extra apps" {
  run_destroy --yes openclaw
  assert_failure 1
  assert_output --partial "Unknown option: --yes"
  run_destroy openclaw dozzle
  assert_failure 1
  assert_output --partial "Only one app"
}

@test "refuses a live run without a terminal" {
  touch "${MOCK_STATE}/non-interactive"
  run_destroy openclaw
  assert_failure 1
  assert_output --partial "needs a terminal"
  assert_output --partial "--dry-run"
  assert_equal "$(mutating_calls)" 0
}

@test "without a dedicated dataset a wipe never touches the shared parent" {
  touch "${MOCK_STATE}/no-dataset"
  ANSWERS=$'openclaw\ny' run_destroy openclaw
  assert_success
  assert_output --partial "No dedicated ZFS dataset is mounted at ${APP_PATH}"
  assert_output --partial "snapshot: skipped (no dedicated dataset"
  assert_output --partial "data: skipped (no dedicated dataset"
  run grep -cE '^(zfs (snapshot|destroy)|git )' "${MOCK_LOG}/all.calls"
  assert_output 0
  run grep -c '^dccd-remove' "${MOCK_LOG}/all.calls"
  assert_output 1
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "without a dedicated dataset a purge still plans the Custom App and account steps" {
  touch "${MOCK_STATE}/no-dataset"
  run_destroy --dry-run --purge openclaw
  assert_success
  assert_output --partial "dataset: skipped (no dedicated dataset at ${APP_PATH}; the shared parent is never touched)"
  assert_output --partial "containers: Stop and remove project ix-openclaw"
  assert_output --partial "custom_app: Delete TrueNAS Custom App openclaw"
  assert_output --partial "account: Delete user svc-app-openclaw"
  assert_output --partial "group: Delete group svc-app-openclaw"
  refute_output --partial "Destroy dataset"
  assert_output --partial "Dry run complete"
  run grep -cE '^zfs list -H -o (used|name -r)' "${MOCK_LOG}/all.calls"
  assert_output 0
  assert_equal "$(mutating_calls)" 0
}

@test "without a dedicated dataset a purge removes a leftover account without --accept-data-loss" {
  touch "${MOCK_STATE}/no-dataset"
  rm -f "${MOCK_STATE}/containers.exist" "${MOCK_STATE}/custom-app.exist"
  ANSWERS=$'openclaw\nsvc-app-openclaw\ny' run_destroy --purge openclaw
  assert_success
  assert_output --partial "dataset              skipped (no dedicated dataset)"
  assert_output --partial "account              done"
  assert_output --partial "group                done"
  [ "$(call_line '^midclt call user.delete 55')" -lt "$(call_line '^midclt call group.delete 41')" ]
  run grep -cE '^(zfs (snapshot|destroy)|git |dccd-remove)' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "without a dedicated dataset the account waits for the Custom App deletion" {
  touch "${MOCK_STATE}/no-dataset"
  ANSWERS=$'openclaw\ny\nn' run_destroy --purge openclaw
  assert_failure 2
  assert_output --partial "custom_app           declined"
  assert_output --partial "account              skipped (custom_app not done)"
  assert_output --partial "group                skipped (custom_app not done)"
  run grep -cE '^midclt call (user|group)\.delete' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "without a dedicated dataset or any other resource there is nothing to remove" {
  touch "${MOCK_STATE}/no-dataset"
  rm -f "${MOCK_STATE}/containers.exist" "${MOCK_STATE}/custom-app.exist" \
    "${MOCK_STATE}/user.exist" "${MOCK_STATE}/group.exist"
  run_destroy --dry-run --purge openclaw
  assert_success
  assert_output --partial "Nothing to remove for openclaw"
  unset ANSWERS
  run_destroy --purge openclaw
  assert_success
  assert_output --partial "Nothing to remove for openclaw"
  refute_output --partial "Type the app name"
  assert_equal "$(mutating_calls)" 0
}

@test "a dataset mounted below the app directory without its own dataset is reported, not touched" {
  touch "${MOCK_STATE}/no-dataset" "${MOCK_STATE}/foreign-mount"
  run_destroy --dry-run --purge openclaw
  assert_success
  assert_output --partial "Dataset tank/other is mounted at ${APP_PATH}/data"
  refute_output --partial "Destroy dataset"
  assert_equal "$(mutating_calls)" 0
}

@test "refuses a wipe when the dataset has child datasets" {
  printf 'tank/services/openclaw/child\n' >"${MOCK_STATE}/children"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "child datasets"
  assert_equal "$(mutating_calls)" 0
}

@test "purge needs --accept-data-loss" {
  run_destroy --purge openclaw
  assert_failure 1
  assert_output --partial "--accept-data-loss"
}

@test "--recursive only applies to --purge" {
  run_destroy --recursive openclaw
  assert_failure 1
  assert_output --partial "--recursive only applies to --purge"
}

@test "purge refuses snapshots and children without --recursive" {
  printf 'tank/services/openclaw@auto-1\n' >"${MOCK_STATE}/snapshots"
  ANSWERS=$'openclaw' run_destroy --purge --accept-data-loss openclaw
  assert_failure 1
  assert_output --partial "tank/services/openclaw@auto-1"
  assert_output --partial "--recursive"
  assert_equal "$(mutating_calls)" 0
}

@test "purge refuses when a db-backup service has no fresh backup" {
  printf 'services:\n  openclaw-db-backup:\n    image: x\n' >"${APP_PATH}/compose.yaml"
  touch -d '5 days ago' "${APP_PATH}/backups/db-backup/dump.sql.zst"
  ANSWERS=$'openclaw' run_destroy --purge --accept-data-loss openclaw
  assert_failure 1
  assert_output --partial "newer than 48 hours"
  assert_equal "$(mutating_calls)" 0
}

@test "purge refuses an empty or checksum-less recent db-backup dump" {
  printf 'services:\n  openclaw-db-backup:\n    image: x\n' >"${APP_PATH}/compose.yaml"
  run_destroy --purge --accept-data-loss openclaw
  assert_failure 1
  assert_output --partial "newer than 48 hours"
  printf 'dump\n' >"${APP_PATH}/backups/db-backup/dump.sql.zst"
  run_destroy --purge --accept-data-loss openclaw
  assert_failure 1
  assert_output --partial "newer than 48 hours"
}

@test "purge accepts a recent non-empty db-backup dump with a SHA1 sidecar" {
  printf 'services:\n  openclaw-db-backup:\n    image: x\n' >"${APP_PATH}/compose.yaml"
  printf 'dump\n' >"${APP_PATH}/backups/db-backup/dump.sql.zst"
  printf 'abc  dump.sql.zst\n' >"${APP_PATH}/backups/db-backup/dump.sql.zst.sha1"
  run_destroy --dry-run --purge openclaw
  assert_success
}

@test "purge requires a fresh dump for every declared backup job" {
  cat >"${APP_PATH}/compose.yaml" <<'YAML'
services:
  openclaw-db-backup:
    image: x
    labels:
      - "dccd.backup-jobs=01,02"
    environment:
      DB01_TYPE: pgsql
      DB02_TYPE: redis
YAML
  printf 'dump\n' >"${APP_PATH}/backups/db-backup/pgsql_db_host_20260101.sql.zst"
  printf 'abc\n' >"${APP_PATH}/backups/db-backup/pgsql_db_host_20260101.sql.zst.sha1"
  run_destroy --dry-run --purge openclaw
  assert_failure 1
  assert_output --partial "backup job 02"
  printf 'dump\n' >"${APP_PATH}/backups/db-backup/redis_host_20260101.rdb.zst"
  printf 'abc\n' >"${APP_PATH}/backups/db-backup/redis_host_20260101.rdb.zst.sha1"
  run_destroy --dry-run --purge openclaw
  assert_success
}

@test "purge refuses when run from inside the app directory" {
  cd "${APP_PATH}"
  run_destroy --dry-run --purge openclaw
  assert_failure 1
  assert_output --partial "current directory is inside"
  assert_equal "$(mutating_calls)" 0
}

@test "purge refuses when compose.yaml is gone, so backups cannot be classified" {
  rm -f "${APP_PATH}/compose.yaml"
  run_destroy --purge --accept-data-loss openclaw
  assert_failure 1
  assert_output --partial "backups cannot be classified"
  assert_equal "$(mutating_calls)" 0
}

@test "purge allows a stale backup with --skip-backup-check" {
  printf 'services:\n  openclaw-db-backup:\n    image: x\n' >"${APP_PATH}/compose.yaml"
  touch -d '5 days ago' "${APP_PATH}/backups/db-backup/dump.sql.zst"
  run_destroy --dry-run --purge --skip-backup-check openclaw
  assert_success
}

@test "refuses a foreign dataset mounted below the app directory" {
  touch "${MOCK_STATE}/foreign-mount"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "Nested mount"
  assert_equal "$(mutating_calls)" 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "refuses when the ZFS inventory cannot be read" {
  touch "${MOCK_STATE}/list-fails"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "Unable to list ZFS datasets"
  assert_equal "$(mutating_calls)" 0
}

@test "refuses a symlinked data directory before changing anything" {
  mv "${APP_PATH}/data" "${TEST_TMPDIR}/elsewhere"
  ln -s "${TEST_TMPDIR}/elsewhere" "${APP_PATH}/data"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "is a symlink"
  assert_equal "$(mutating_calls)" 0
  assert_file_exist "${TEST_TMPDIR}/elsewhere/file1"
}

@test "a pending recovery marker blocks a live run" {
  printf 'widget\ntank/services/widget@pre-dccd-20261010T210000Z-42\n' >"${TEST_REPO_ROOT}/.dccd-maintenance"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 75
  assert_output --partial "Deployments are paused for widget"
  assert_equal "$(mutating_calls)" 0
}

########################################
# Dry run
########################################

@test "dry run lists every wipe item and changes nothing" {
  run_destroy --dry-run openclaw
  assert_success
  assert_output --partial "DRY RUN plan for openclaw (wipe)"
  assert_output --partial "containers: Stop and remove project ix-openclaw"
  assert_output --partial "snapshot: Create safety snapshot"
  assert_output --partial "data: Wipe ${APP_PATH}/data contents"
  assert_output --partial "Dry run complete"
  assert_equal "$(mutating_calls)" 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "dry run works without a terminal and takes no lock" {
  touch "${MOCK_STATE}/non-interactive"
  run_destroy --dry-run openclaw
  assert_success
  run grep -c '^lock' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "dry run lists every purge item including children and snapshots" {
  printf 'tank/services/openclaw@auto-1\n' >"${MOCK_STATE}/snapshots"
  run_destroy --dry-run --purge --recursive openclaw
  assert_success
  assert_output --partial "custom_app: Delete TrueNAS Custom App openclaw"
  assert_output --partial "dataset: Destroy dataset tank/services/openclaw"
  assert_output --partial "tank/services/openclaw@auto-1"
  assert_output --partial "account: Delete user svc-app-openclaw"
  assert_output --partial "group: Delete group svc-app-openclaw"
  assert_output --partial "zfs destroy -r tank/services/openclaw"
  assert_equal "$(mutating_calls)" 0
}

@test "dry run includes optional backups and images when requested" {
  run_destroy --dry-run --include-backups --remove-images openclaw
  assert_success
  assert_output --partial "backups: Wipe ${APP_PATH}/backups contents"
  assert_output --partial "images: Remove images used by the app"
}

########################################
# Wipe
########################################

@test "wipe: aborts without changes when the typed app name is wrong" {
  ANSWERS=$'wrong\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "Confirmation did not match"
  assert_equal "$(mutating_calls)" 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "wipe: runs items in order and keeps config, dataset and account" {
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_success
  assert_output --partial "openclaw destroyed (wipe)"
  assert_file_not_exist "${APP_PATH}/data/file1"
  assert_file_not_exist "${APP_PATH}/data/sub"
  assert_dir_exist "${APP_PATH}/data"
  assert_file_exist "${APP_PATH}/config/keep.yml"
  assert_file_exist "${APP_PATH}/backups/db-backup/dump.sql.zst"
  [ "$(call_line '^dccd-remove')" -lt "$(call_line '^zfs snapshot')" ]
  run grep -E '^zfs snapshot -o org.truenas-apps:destroy-app=openclaw .*tank/services/openclaw@pre-destroy-' "${MOCK_LOG}/all.calls"
  assert_success
  run grep -cE '^(zfs destroy|midclt call (--job app\.delete|user\.(update|delete)|group\.delete))' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "wipe: --include-backups also wipes ./backups" {
  ANSWERS=$'openclaw\ny\ny\ny\ny' run_destroy --include-backups openclaw
  assert_success
  assert_file_not_exist "${APP_PATH}/backups/db-backup/dump.sql.zst"
  assert_file_exist "${APP_PATH}/config/keep.yml"
}

@test "wipe: a declined item is skipped and its dependents are not run" {
  ANSWERS=$'openclaw\ny\nn' run_destroy openclaw
  assert_failure 2
  assert_output --partial "snapshot             declined"
  assert_output --partial "data                 skipped (snapshot not done)"
  assert_file_exist "${APP_PATH}/data/file1"
  run grep -c '^zfs snapshot' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "wipe: declining the snapshot also skips the optional backups wipe" {
  ANSWERS=$'openclaw\ny\nn' run_destroy --include-backups openclaw
  assert_failure 2
  assert_output --partial "backups              skipped (snapshot not done)"
  assert_file_exist "${APP_PATH}/backups/db-backup/dump.sql.zst"
}

@test "wipe: declining the container removal aborts the whole run" {
  ANSWERS=$'openclaw\nn' run_destroy openclaw
  assert_failure 1
  assert_output --partial "must be stopped first"
  assert_equal "$(mutating_calls)" 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "wipe: a failed snapshot stops before data is wiped" {
  touch "${MOCK_STATE}/snapshot-fails"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "Step snapshot failed"
  assert_output --partial "snapshot             failed"
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "wipe: a failed container check is not treated as stopped" {
  touch "${MOCK_STATE}/ps-fails"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "Unable to verify that the containers"
  assert_output --partial "Step containers failed"
  run grep -c '^zfs snapshot' "${MOCK_LOG}/all.calls"
  assert_output 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "wipe: a failed container removal stops later steps" {
  touch "${MOCK_STATE}/dccd-fails"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "Step containers failed"
  run grep -c '^zfs snapshot' "${MOCK_LOG}/all.calls"
  assert_output 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "wipe: teardown that leaves containers behind is refused before any snapshot" {
  touch "${MOCK_STATE}/dccd-keeps"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "Containers still exist"
  assert_output --partial "Step containers failed"
  run grep -c '^zfs snapshot' "${MOCK_LOG}/all.calls"
  assert_output 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "wipe: a backup that stays running until the timeout aborts before removal" {
  touch "${MOCK_STATE}/backup-running"
  DESTROY_WAIT_TIMEOUT=1 ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "still active"
  run grep -cE '^(dccd-remove|zfs snapshot)' "${MOCK_LOG}/all.calls"
  assert_output 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "wipe: a failed backup status query aborts before removal" {
  touch "${MOCK_STATE}/backup-running" "${MOCK_STATE}/backup-status-fails"
  ANSWERS=$'openclaw\ny\ny\ny' run_destroy openclaw
  assert_failure 1
  assert_output --partial "Unable to read the state of backup"
  run grep -cE '^(dccd-remove|zfs snapshot)' "${MOCK_LOG}/all.calls"
  assert_output 0
  assert_file_exist "${APP_PATH}/data/file1"
}

@test "wipe: closed input fails closed" {
  unset ANSWERS
  run_destroy openclaw
  assert_failure 1
  assert_output --partial "Input closed"
  assert_equal "$(mutating_calls)" 0
}

@test "wipe: --remove-images skips images still used by another container" {
  touch "${MOCK_STATE}/image-shared"
  ANSWERS=$'openclaw\ny\ny\ny\ny' run_destroy --remove-images openclaw
  assert_success
  assert_output --partial "another container uses it"
  run grep -c '^docker rmi' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "wipe: a failed image removal fails the step and the run" {
  touch "${MOCK_STATE}/rmi-fails"
  ANSWERS=$'openclaw\ny\ny\ny\ny' run_destroy --remove-images openclaw
  assert_failure 1
  assert_output --partial "Could not remove image"
  assert_output --partial "images               failed"
}

@test "wipe: --remove-images removes unshared images" {
  ANSWERS=$'openclaw\ny\ny\ny\ny' run_destroy --remove-images openclaw
  assert_success
  run grep -c '^docker rmi docker.io/example/openclaw@sha256:abc' "${MOCK_LOG}/all.calls"
  assert_output 1
}

########################################
# Purge
########################################

@test "purge: removes the app, dataset, user and group in order" {
  ANSWERS=$'openclaw\ny\ny\ntank/services/openclaw\nsvc-app-openclaw\ny' \
    run_destroy --purge --accept-data-loss openclaw
  assert_success
  assert_output --partial "openclaw destroyed (purge)"
  local remove app dataset user group
  remove="$(call_line '^dccd-remove')"
  app="$(call_line '^midclt call --job app.delete openclaw')"
  dataset="$(call_line '^zfs destroy tank/services/openclaw$')"
  user="$(call_line '^midclt call user.delete 55')"
  group="$(call_line '^midclt call group.delete 41')"
  [ "${remove}" -lt "${app}" ]
  [ "${app}" -lt "${dataset}" ]
  [ "${dataset}" -lt "${user}" ]
  [ "${user}" -lt "${group}" ]
  run grep -c '^git -C .* checkout -- services/openclaw' "${MOCK_LOG}/all.calls"
  assert_output 1
  run grep -c '^zfs snapshot' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "purge: the dataset prompt needs the dataset name, not y" {
  ANSWERS=$'openclaw\ny\ny\ny\ny\ny' run_destroy --purge --accept-data-loss openclaw
  assert_failure 2
  assert_output --partial "dataset              declined"
  assert_output --partial "account              skipped (dataset not done)"
  run grep -c '^zfs destroy' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "purge: --recursive destroys with -r after listing snapshots" {
  printf 'tank/services/openclaw@auto-1\n' >"${MOCK_STATE}/snapshots"
  ANSWERS=$'openclaw\ny\ny\ntank/services/openclaw\nsvc-app-openclaw\ny' \
    run_destroy --purge --accept-data-loss --recursive openclaw
  assert_success
  assert_output --partial "tank/services/openclaw@auto-1"
  run grep -c '^zfs destroy -r tank/services/openclaw$' "${MOCK_LOG}/all.calls"
  assert_output 1
}

@test "purge: a failed dataset destroy leaves the account and group alone" {
  touch "${MOCK_STATE}/destroy-fails"
  ANSWERS=$'openclaw\ny\ny\ntank/services/openclaw\nsvc-app-openclaw\ny' \
    run_destroy --purge --accept-data-loss openclaw
  assert_failure 1
  assert_output --partial "Step dataset failed"
  run grep -cE '^(midclt call (user|group)\.delete|git )' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "purge: group deletion keeps the dataset prerequisite when the user is gone" {
  rm -f "${MOCK_STATE}/user.exist"
  ANSWERS=$'openclaw\ny\ny\nnope\ny' run_destroy --purge --accept-data-loss openclaw
  assert_failure 2
  assert_output --partial "dataset              declined"
  assert_output --partial "group                skipped (dataset not done)"
  run grep -c '^midclt call group.delete' "${MOCK_LOG}/all.calls"
  assert_output 0
}

@test "purge: the admin membership update keeps groups added after inspection" {
  touch "${MOCK_STATE}/admin-changed"
  rm -f "${MOCK_STATE}/user.exist"
  jq '.apps.openclaw.admin_group_member = true' "${TEST_REPO_ROOT}/truenas-apps.json" >"${TEST_TMPDIR}/apps.json"
  cp "${TEST_TMPDIR}/apps.json" "${TEST_REPO_ROOT}/truenas-apps.json"
  ANSWERS=$'openclaw\ny\ny\ntank/services/openclaw\ny\ny' \
    run_destroy --purge --accept-data-loss openclaw
  assert_success
  run grep -F 'user.update 1 {"groups":[7,99]}' "${MOCK_LOG}/all.calls"
  assert_success
}

@test "purge: skips the Custom App item when none is registered" {
  rm -f "${MOCK_STATE}/custom-app.exist"
  run_destroy --dry-run --purge openclaw
  assert_success
  refute_output --partial "custom_app:"
  assert_output --partial "dataset: Destroy dataset"
}
