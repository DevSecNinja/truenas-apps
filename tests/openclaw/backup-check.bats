#!/usr/bin/env bats
# Tests for services/openclaw/backup-check.sh with a mocked `docker exec`.
# The list parser runs on the real `node`, as it does inside the container.
# The JSON shape is derived from docs; confirm it against `backup list --json` on svlnas.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"

  SCRIPT="${REPO_ROOT}/services/openclaw/backup-check.sh"
  MOCK_BIN="$(mktemp -d "${BATS_TMPDIR}/openclaw-mock.XXXXXX")"
  export MOCK_BIN
  export MOCK_LIST="${MOCK_BIN}/list.json"
  export DCCD_SUDO=""
  export DCCD_BACKUP_MAX_AGE_HOURS=48
  export BACKUP_CHECK_RETRY_SLEEP=0
  export PATH="${MOCK_BIN}:${PATH}"

  cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"${MOCK_BIN}/docker.calls"
[ "$1" = exec ] || exit 1
shift
[ "$1" = -i ] && shift
shift
if [ -n "${MOCK_DOWN:-}" ]; then exit 1; fi
case "$*" in
true) exit 0 ;;
"node dist/index.js backup list"*)
    n=$(cat "${MOCK_BIN}/list.calls" 2>/dev/null || echo 0)
    echo $((n + 1)) >"${MOCK_BIN}/list.calls"
    if [ "${MOCK_LIST_FAIL_FIRST:-0}" -ge $((n + 1)) ]; then exit 1; fi
    [ -z "${MOCK_LIST_RC:-}" ] || exit "${MOCK_LIST_RC}"
    cat "${MOCK_LIST}"
    ;;
"node dist/index.js backup verify"*) exit "${MOCK_VERIFY_RC:-0}" ;;
"node -e"*) shift && exec node "$@" ;;
esac
MOCK
  chmod +x "${MOCK_BIN}/docker"
}

teardown() {
  rm -rf "${MOCK_BIN}"
}

iso_hours_ago() {
  date -u -d "$1 hours ago" +%Y-%m-%dT%H:%M:%SZ
}

write_list() {
  printf '%s\n' "$1" >"${MOCK_LIST}"
}

@test "backup-check: fresh archive passes and reports age and count" {
  write_list "[{\"name\":\"a1.ocstor\",\"createdAt\":\"$(iso_hours_ago 30)\",\"size\":1000},{\"name\":\"a2.ocstor\",\"createdAt\":\"$(iso_hours_ago 6)\",\"size\":2000},{\"name\":\"a3.ocstor\",\"createdAt\":\"$(iso_hours_ago 54)\",\"size\":3000}]"

  run bash "${SCRIPT}"

  assert_success
  assert_output --partial "newest archive a2.ocstor, 6h old, 2000 bytes, 3 archive(s) retained"
  refute_output --partial "WARN"
}

@test "backup-check: stale newest archive fails" {
  write_list "[{\"name\":\"old.ocstor\",\"createdAt\":\"$(iso_hours_ago 60)\",\"size\":1000}]"

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "old.ocstor is 60h old (limit 48h)"
}

@test "backup-check: empty list fails" {
  write_list "[]"

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "no backup archives found"
}

@test "backup-check: zero-byte newest archive fails" {
  write_list "[{\"name\":\"zero.ocstor\",\"createdAt\":\"$(iso_hours_ago 1)\",\"size\":0}]"

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "zero.ocstor is empty"
}

@test "backup-check: archive without a readable size fails" {
  write_list "[{\"name\":\"nosize.ocstor\",\"createdAt\":\"$(iso_hours_ago 1)\"}]"

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "reports no size"
}

@test "backup-check: archive timestamped in the future fails" {
  write_list "[{\"name\":\"future.ocstor\",\"createdAt\":\"$(iso_hours_ago -24)\",\"size\":10}]"

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "in the future"
}

@test "backup-check: fewer than the retained dailies warns but passes" {
  write_list "{\"archives\":[{\"name\":\"first.ocstor\",\"timestamp\":$(($(date +%s) * 1000 - 3600000)),\"bytes\":10}]}"

  run bash "${SCRIPT}"

  assert_success
  assert_output --partial "WARN: only 1 of 3 daily archives retained"
}

@test "backup-check: unrecognised JSON shape fails with a clear message" {
  write_list "[{\"name\":\"x\"}]"

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "no timestamp field found"
}

@test "backup-check: non-JSON output fails" {
  write_list "not json"

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "not JSON"
}

@test "backup-check: container not running fails" {
  export MOCK_DOWN=1

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "container openclaw is not running"
}

@test "backup-check: retries the list command during startup maintenance" {
  write_list "[{\"name\":\"ok.ocstor\",\"createdAt\":\"$(iso_hours_ago 2)\",\"size\":5}]"
  export MOCK_LIST_FAIL_FIRST=2

  run bash "${SCRIPT}"

  assert_success
  assert_equal "$(cat "${MOCK_BIN}/list.calls")" 3
}

@test "backup-check: persistent list failure fails after the attempts" {
  export MOCK_LIST_RC=1
  write_list "[]"

  run bash "${SCRIPT}"

  assert_failure
  assert_output --partial "backup list failed 3 time(s)"
}

@test "backup-check: verify only runs when BACKUP_CHECK_VERIFY=1" {
  write_list "[{\"name\":\"ok.ocstor\",\"createdAt\":\"$(iso_hours_ago 2)\",\"size\":5}]"

  run bash "${SCRIPT}"
  assert_success
  refute_output --partial "backup verify"
  run grep -c "backup verify" "${MOCK_BIN}/docker.calls"
  assert_output 0

  BACKUP_CHECK_VERIFY=1 run bash "${SCRIPT}"
  assert_success
  assert_output --partial "backup verify latest passed"

  MOCK_VERIFY_RC=1 BACKUP_CHECK_VERIFY=1 run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "backup verify latest failed"
}
