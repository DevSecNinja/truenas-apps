#!/usr/bin/env bats
# Coverage for the declarative TrueNAS application registry.

load '../helpers/common'

setup_file() {
  require_test_jq
}

setup() {
  prep_common_setup
}

teardown() {
  prep_common_teardown
}

@test "load_app_config: loads exactly the approved simple-model accounts" {
  local row app account_id admin_group_member
  local -a cases=(
    "adguard|3101|false"
    "airtrail|3140|false"
    "bitwarden|3126|false"
    "changedetection|3131|false"
    "dawarich|3128|true"
    "dozzle|3109|false"
    "drawio|3119|false"
    "gatus|3103|false"
    "homepage|3102|false"
    "karakeep|3130|false"
    "memos|3129|false"
    "mosquitto|3122|false"
    "openclaw|3127|false"
    "outline|3120|false"
    "pocket-id|3133|false"
    "traefik|3100|false"
    "trek|3134|false"
    "trek-export|3137|false"
    "unifi|3108|false"
    "vector|3146|false"
    "victoria|3142|false"
    "vmagent|3149|false"
    "warehouse|3139|false"
    "wmbusmeters|3123|false"
  )

  # prep_common_setup turns errexit off; without it only the last command
  # decides the result, so a wrong count or row would still pass.
  set -e
  for row in "${cases[@]}"; do
    IFS='|' read -r app account_id admin_group_member <<<"${row}"
    run load_app_config_values "${app}"

    assert_success
    assert_output "${app}|svc-app-${app}|${account_id}|${admin_group_member}"
    assert_dir_exists "${TEST_PROJECT_ROOT}/services/${app}"
    assert_file_exists "${TEST_PROJECT_ROOT}/services/${app}/compose.yaml"
  done

  # Successful loads prove every approved key exists; the count excludes all
  # additional keys, including deferred root/image-only/dataset-only models.
  run jq '.apps | length' "${TEST_REPO_ROOT}/truenas-apps.json"
  assert_success
  assert_output "${#cases[@]}"
}

@test "load_app_config: rejects all eight retired media apps" {
  local app
  for app in bazarr lidarr prowlarr qbittorrent radarr sabnzbd sonarr spottarr; do
    run load_app_config "${app}"

    assert_failure
    assert_output --partial "Unsupported app: ${app}"
  done
}

@test "load_app_config: does not reuse retained prowlarr and spottarr account IDs" {
  # Registry removal disables provisioning; it does not free host identities.
  run jq -c \
    '[.apps | to_entries[] |
      select(.value.account_id == 3113 or .value.account_id == 3117)]' \
    "${TEST_REPO_ROOT}/truenas-apps.json"

  assert_success
  assert_output "[]"
}

@test "load_app_config: loads the Memos JSON registry when yq is absent" {
  hide_test_command yq
  run command -v yq
  assert_failure
  run command -v jq
  assert_success

  run load_app_config_values "memos"

  assert_success
  assert_output "memos|svc-app-memos|3129|false"
}

@test "load_app_config: registered service account names and IDs are unique" {
  local field
  for field in account_name account_id; do
    # Extra accounts share the namespace and ID range of the app accounts.
    run jq -c --arg field "${field}" \
      '[.apps[] | ., (.extra_accounts // [])[] | .[$field]] |
        group_by(.) | map(select(length > 1) | .[0])' \
      "${TEST_REPO_ROOT}/truenas-apps.json"

    assert_success
    assert_output "[]"
  done
}

@test "load_app_config: loads the OpenClaw ops-watch extra account" {
  set -e
  load_app_config "openclaw"

  assert_equal "${EXTRA_ACCOUNT_NAMES[*]}" "svc-app-ops-watch"
  assert_equal "${EXTRA_ACCOUNT_IDS[*]}" "3153"

  load_app_config "memos"

  assert_equal "${#EXTRA_ACCOUNT_NAMES[@]}" "0"
}

@test "load_app_config: rejects invalid extra accounts" {
  local row extras expected
  local -a cases=(
    '{}|Invalid extra_accounts for memos'
    '[{"account_name":"svc-app-x","account_id":3150,"admin_group_member":true}]|Invalid extra_accounts for memos'
    '[{"account_name":"svc-app-x","account_id":"3150"}]|Invalid extra_accounts for memos'
    '[{"account_name":"ops-watch","account_id":3150}]|Invalid extra account name for memos: ops-watch'
    '[{"account_name":"svc-app-x","account_id":3200}]|Invalid extra account ID for memos'
    '[{"account_name":"svc-app-memos","account_id":3150}]|Duplicate account name for memos: svc-app-memos'
    '[{"account_name":"svc-app-x","account_id":3129}]|Duplicate account ID for memos: 3129'
    '[{"account_name":"svc-app-x","account_id":3150},{"account_name":"svc-app-y","account_id":3150}]|Duplicate account ID for memos: 3150'
    '[{"account_name":"svc-app-x\t3150\nsvc-app-y","account_id":3151}]|Invalid extra account name for memos'
  )

  set -e
  for row in "${cases[@]}"; do
    extras="${row%|*}"
    expected="${row##*|}"
    write_test_app_manifest "memos" "svc-app-memos" "3129" "false"
    jq --argjson extras "${extras}" '.apps.memos.extra_accounts = $extras' \
      "${TEST_REPO_ROOT}/truenas-apps.json" >"${TEST_TMPDIR}/apps.json"
    cp "${TEST_TMPDIR}/apps.json" "${TEST_REPO_ROOT}/truenas-apps.json"

    run load_app_config "memos"

    assert_failure
    assert_output --partial "${expected}"
  done
}

@test "ensure_extra_accounts: provisions each extra account and restores the app account" {
  set -e
  ensure_group() { printf 'group %s %s\n' "${ACCOUNT_NAME}" "${ACCOUNT_ID}"; GROUP_API_ID=99; }
  ensure_user() { printf 'user %s %s %s\n' "${ACCOUNT_NAME}" "${ACCOUNT_ID}" "${ACCOUNT_FULL_NAME}"; }
  load_app_config "openclaw"
  GROUP_API_ID=41

  run ensure_extra_accounts

  assert_success
  assert_output $'group svc-app-ops-watch 3153\nuser svc-app-ops-watch 3153 Service account for openclaw (ops-watch)'

  ensure_extra_accounts >/dev/null

  assert_equal "${ACCOUNT_NAME}|${ACCOUNT_ID}|${GROUP_API_ID}" "svc-app-openclaw|3127|41"
  assert_equal "${ACCOUNT_FULL_NAME:-unset}" "unset"
}

@test "load_app_config: advanced aliases, shared identities and non-app directories remain excluded" {
  local app
  for app in echo-server matter-server traefik-forward-auth \
    media photos plex cloudflared shared _bootstrap; do
    run jq -e --arg app "${app}" '.apps | has($app)' \
      "${TEST_REPO_ROOT}/truenas-apps.json"

    assert_failure
    assert_output "false"
  done

  # Do not repurpose legacy alias IDs, media/photos groups, Plex's identity,
  # root or an image-internal UID as a simple-model host service account.
  run jq -c --argjson excluded '[0, 911, 1000, 3104, 3105, 3124, 3200, 3202]' \
    '[.apps | to_entries[] |
      select(.value.account_id as $id | $excluded | index($id) != null)]' \
    "${TEST_REPO_ROOT}/truenas-apps.json"
  assert_success
  assert_output "[]"
}

@test "load_app_config: rejects an unsupported app" {
  run load_app_config "not-registered"

  assert_failure
  assert_output --partial "Unsupported app: not-registered"
}

@test "load_app_config: rejects an invalid app name before querying the registry" {
  run load_app_config "../memos"

  assert_failure
  assert_output --partial "Invalid app name: ../memos"
}

@test "load_app_config: rejects an account name that does not match the app" {
  write_test_app_manifest "dawarich" "svc-app-wrong" "3128" "true"

  run load_app_config "dawarich"

  assert_failure
  assert_output --partial \
    "Invalid account_name for dawarich: expected svc-app-dawarich"
}

@test "load_app_config: rejects a non-integer account ID" {
  write_test_app_manifest "dawarich" "svc-app-dawarich" "not-an-id" "true"

  run load_app_config "dawarich"

  assert_failure
  assert_output --partial \
    "Invalid account_id for dawarich: expected an integer"
}

@test "load_app_config: rejects an account ID outside the service range" {
  write_test_app_manifest "dawarich" "svc-app-dawarich" "3200" "true"

  run load_app_config "dawarich"

  assert_failure
  assert_output --partial \
    "Invalid account_id for dawarich: expected a value from 3100 to 3199"
}

@test "load_app_config: rejects a non-boolean admin membership value" {
  write_test_app_manifest "memos" "svc-app-memos" "3129" "yes"

  run load_app_config "memos"

  assert_failure
  assert_output --partial \
    "Invalid admin_group_member for memos: expected true or false"
}

@test "list_supported_apps: lists every registry key" {
  run jq -r '.apps | keys[] | "  \(.)"' \
    "${TEST_REPO_ROOT}/truenas-apps.json"
  assert_success
  local expected="${output}"

  run list_supported_apps

  assert_success
  assert_output "${expected}"
}

@test "usage: lists all registry keys and follows a replacement manifest" {
  local app
  local -a registered_apps
  run jq -r '.apps | keys[]' "${TEST_REPO_ROOT}/truenas-apps.json"
  assert_success
  mapfile -t registered_apps <<<"${output}"

  run usage
  assert_success
  assert_line "Supported apps:"
  for app in "${registered_apps[@]}"; do
    assert_line "  ${app}"
  done

  write_test_app_manifest "registry-fixture" "svc-app-registry-fixture" "3199" "false"
  run usage
  assert_success
  assert_line "  registry-fixture"
  for app in "${registered_apps[@]}"; do
    refute_line "  ${app}"
  done
}

@test "main's account steps reach the extra accounts under errexit when admin membership is off" {
  # Regression: a bare `return` after the admin-membership guard returned 1,
  # so `set -e` stopped main before the extra accounts and the dataset.
  run bash -c '
    set -euo pipefail
    source "$1"
    ADMIN_GROUP_MEMBER=false
    ensure_admin_membership
    echo reached
  ' _ "${TEST_PROJECT_ROOT}/scripts/truenas-prep-app.sh"

  assert_success
  assert_output "reached"
}