#!/usr/bin/env bash
# Shared setup, stateful mocks and runners for truenas-destroy-app.sh tests.

TEST_PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

load "${TEST_PROJECT_ROOT}/tests/libs/bats-support/load"
load "${TEST_PROJECT_ROOT}/tests/libs/bats-assert/load"
load "${TEST_PROJECT_ROOT}/tests/libs/bats-file/load"

TEST_APP="openclaw"

destroy_common_setup() {
  TEST_TMPDIR="$(mktemp -d "${BATS_TMPDIR}/destroy-test.XXXXXX")"
  MOCK_BIN="${TEST_TMPDIR}/bin"
  MOCK_LOG="${TEST_TMPDIR}/log"
  MOCK_STATE="${TEST_TMPDIR}/state"
  TEST_REPO_ROOT="$(mkdir -p "${TEST_TMPDIR}/repo" && cd "${TEST_TMPDIR}/repo" && pwd -P)"
  mkdir -p "${MOCK_BIN}" "${MOCK_LOG}" "${MOCK_STATE}" \
    "${TEST_REPO_ROOT}/services/${TEST_APP}/data/sub" \
    "${TEST_REPO_ROOT}/services/${TEST_APP}/config" \
    "${TEST_REPO_ROOT}/services/${TEST_APP}/backups/db-backup"
  cp "${TEST_PROJECT_ROOT}/truenas-apps.json" "${TEST_REPO_ROOT}/truenas-apps.json"
  : >"${TEST_REPO_ROOT}/services/${TEST_APP}/data/file1"
  : >"${TEST_REPO_ROOT}/services/${TEST_APP}/data/sub/file2"
  : >"${TEST_REPO_ROOT}/services/${TEST_APP}/config/keep.yml"
  : >"${TEST_REPO_ROOT}/services/${TEST_APP}/backups/db-backup/dump.sql.zst"
  printf 'services:\n  openclaw:\n    image: x\n' >"${TEST_REPO_ROOT}/services/${TEST_APP}/compose.yaml"
  : >"${MOCK_LOG}/all.calls"

  # Default host state: running app, Custom App, user and group.
  touch "${MOCK_STATE}/containers.exist" "${MOCK_STATE}/custom-app.exist" \
    "${MOCK_STATE}/user.exist" "${MOCK_STATE}/group.exist"

  create_destroy_mocks

  ORIGINAL_PATH="${PATH}"
  export MOCK_BIN MOCK_LOG MOCK_STATE TEST_REPO_ROOT
  export PATH="${MOCK_BIN}:${PATH}"
  export LOG_COLOR=never LOG_JOURNAL=never LOG_TIMESTAMP="2026-09-07 07:28:02"
  export DESTROY_WAIT_TIMEOUT=5
  DESTROY_SCRIPT="${TEST_PROJECT_ROOT}/scripts/truenas-destroy-app.sh"
  DESTROY_SEAMS="${TEST_TMPDIR}/seams.bash"
  create_destroy_seams
}

# Host-dependent seams, sourced after the script inside each fresh strict-mode
# shell so errexit and pipefail behave exactly as in production.
create_destroy_seams() {
  cat >"${DESTROY_SEAMS}" <<'SEAMS'
BASE_DIR="${TEST_REPO_ROOT}"
SUDO=""

check_user() { :; }
dccd_acquire_lock() { printf 'lock\n' >>"${MOCK_LOG}/all.calls"; }
is_interactive() { [[ ! -e "${MOCK_STATE}/non-interactive" ]]; }
run_dccd_remove() {
    printf 'dccd-remove %s\n' "${APP}" >>"${MOCK_LOG}/all.calls"
    if [[ -e "${MOCK_STATE}/dccd-fails" ]]; then
        return 1
    fi
    [[ -e "${MOCK_STATE}/dccd-keeps" ]] || rm -f "${MOCK_STATE}/containers.exist"
}
SEAMS
}

destroy_common_teardown() {
  PATH="${ORIGINAL_PATH}"
  export PATH
  rm -rf "${TEST_TMPDIR}"
}

create_destroy_mocks() {
  cat >"${MOCK_BIN}/zfs" <<'MOCK'
#!/usr/bin/env bash
printf 'zfs %s\n' "$*" >>"${MOCK_LOG}/all.calls"
app_dir="${TEST_REPO_ROOT}/services/openclaw"
case "$*" in
list*)
    [[ -e "${MOCK_STATE}/list-fails" ]] && exit 1
    ;;&
"list -H -o name,mountpoint,mounted")
    printf 'tank/services\t%s\tyes\n' "${TEST_REPO_ROOT}/services"
    [[ -e "${MOCK_STATE}/no-dataset" ]] || printf 'tank/services/openclaw\t%s\tyes\n' "${app_dir}"
    [[ -e "${MOCK_STATE}/foreign-mount" ]] && printf 'tank/other\t%s\tyes\n' "${app_dir}/data"
    ;;
"list -H -o used tank/services/openclaw") printf '1.2G\n' ;;
"list -H -o name -r tank/services/openclaw")
    printf 'tank/services/openclaw\n'
    [[ -e "${MOCK_STATE}/children" ]] && cat "${MOCK_STATE}/children"
    ;;
"list -H -t snapshot -o name -r tank/services/openclaw")
    [[ -e "${MOCK_STATE}/snapshots" ]] && cat "${MOCK_STATE}/snapshots"
    ;;
snapshot*)
    [[ -e "${MOCK_STATE}/snapshot-fails" ]] && exit 1
    ;;
destroy*)
    [[ -e "${MOCK_STATE}/destroy-fails" ]] && exit 1
    ;;
*)
    printf 'Unexpected zfs call: %s\n' "$*" >&2
    exit 2
    ;;
esac
exit 0
MOCK

  cat >"${MOCK_BIN}/midclt" <<'MOCK'
#!/usr/bin/env bash
printf 'midclt %s\n' "$*" >>"${MOCK_LOG}/all.calls"
case "$*" in
"call app.query"*)
    [[ -e "${MOCK_STATE}/custom-app.exist" ]] && printf '[{"id":"openclaw"}]\n' || printf '[]\n'
    ;;
"call user.query"*svc-app-ops-watch*)
    if [[ -e "${MOCK_STATE}/extra-user.exist" ]]; then
        printf '[{"id":56,"uid":%s,"groups":[]}]\n' "$(cat "${MOCK_STATE}/extra-user.exist" 2>/dev/null || true)"
    else
        printf '[]\n'
    fi
    ;;
"call group.query"*svc-app-ops-watch*)
    [[ -e "${MOCK_STATE}/extra-group.exist" ]] && printf '[{"id":42,"gid":3153}]\n' || printf '[]\n'
    ;;
"call user.query"*svc-app-openclaw*)
    [[ -e "${MOCK_STATE}/user.exist" ]] && printf '[{"id":55,"uid":3127,"groups":[]}]\n' || printf '[]\n'
    ;;
"call user.query"*truenas_admin*)
    # A group added after the inspection must survive the membership update.
    if [[ "$(grep -c 'user.query.*truenas_admin' "${MOCK_LOG}/all.calls")" -ge 2 && -e "${MOCK_STATE}/admin-changed" ]]; then
        printf '[{"id":1,"groups":[7,41,99]}]\n'
    else
        printf '[{"id":1,"groups":[7,41]}]\n'
    fi
    ;;
"call group.query"*)
    [[ -e "${MOCK_STATE}/group.exist" ]] && printf '[{"id":41,"gid":3127}]\n' || printf '[]\n'
    ;;
"call user.update"* | "call user.delete"* | "call group.delete"* | "call --job app.delete"*)
    [[ -e "${MOCK_STATE}/midclt-fails" ]] && exit 1
    printf '{}\n'
    ;;
*)
    printf 'Unexpected midclt call: %s\n' "$*" >&2
    exit 2
    ;;
esac
MOCK

  cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"${MOCK_LOG}/all.calls"
exists=0
[[ -e "${MOCK_STATE}/containers.exist" ]] && exists=1
case "$*" in
"ps -q --filter"*) [[ -e "${MOCK_STATE}/backup-running" ]] && printf 'bk1\n' ;;
*"Config.Labels"*) printf 'openclaw-db-backup\n' ;;
*"State.Status"*)
    [[ -e "${MOCK_STATE}/backup-status-fails" ]] && exit 1
    printf 'running\n'
    ;;
"rmi "*) [[ -e "${MOCK_STATE}/rmi-fails" ]] && exit 1 ;;
*"--format {{.Names}}"*) [[ "${exists}" -eq 1 ]] && printf 'openclaw\n' ;;
"network ls --filter"*"--format {{.Name}}"*) [[ "${exists}" -eq 1 ]] && printf 'ix-openclaw_default\n' ;;
*"--format {{.Image}}"*) [[ "${exists}" -eq 1 ]] && printf 'docker.io/example/openclaw@sha256:abc\n' ;;
"ps -aq --filter ancestor="*) [[ -e "${MOCK_STATE}/image-shared" ]] && printf 'other\n' ;;
"ps -aq"*)
    [[ -e "${MOCK_STATE}/ps-fails" ]] && exit 1
    [[ "${exists}" -eq 1 ]] && printf 'abc\n'
    ;;
esac
exit 0
MOCK

  cat >"${MOCK_BIN}/git" <<'MOCK'
#!/usr/bin/env bash
printf 'git %s\n' "$*" >>"${MOCK_LOG}/all.calls"
MOCK

  chmod +x "${MOCK_BIN}"/*
}

# Count of mutating host calls recorded, for "nothing changed" assertions.
mutating_calls() {
  grep -cE '^(dccd-remove|zfs (snapshot|destroy)|midclt call (--job app\.delete|user\.(update|delete)|group\.delete)|git |docker rmi)' \
    "${MOCK_LOG}/all.calls" || true
}

# Run main with ANSWERS (newline-separated) on stdin, in a fresh strict-mode
# shell (the script sets errexit and pipefail itself).
run_destroy() {
  if [[ -z "${ANSWERS+x}" ]]; then
    run bash -c 'source "$1" && source "$2" && shift 2 && main "$@"' \
      destroy-test "${DESTROY_SCRIPT}" "${DESTROY_SEAMS}" "$@" </dev/null
    return
  fi
  run bash -c 'source "$1" && source "$2" && shift 2 && main "$@"' \
    destroy-test "${DESTROY_SCRIPT}" "${DESTROY_SEAMS}" "$@" <<<"${ANSWERS}"
}

# Line number of the first call matching a pattern in the call log.
call_line() {
  grep -nE -- "$1" "${MOCK_LOG}/all.calls" | head -n1 | cut -d: -f1
}
