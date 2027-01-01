#!/usr/bin/env bash
# PATH dispatcher. Mock protocol violations use 97, distinct from injected errors.
# Validators check arguments/data flow; SHA1 uses real file bytes. GPG/SQLite are mocked.
set -euo pipefail

command_name="${0##*/}"
bad_call() {
  printf 'Unexpected TREK mock invocation: %s\n' "${command_name}" >&2
  exit 97
}

# Shared by simulated timeout and its real-timeout mode. Validate before
# injecting a failure or accelerating anything; never accept arbitrary commands.
trek_validate_deadline() {
  # The wrapper passes its remaining 70-second budget, never more.
  [[ $# -ge 4 && "$1" == --signal=TERM && "$2" == --kill-after=10s &&
    "$3" =~ ^([1-9][0-9]?)s$ ]] || bad_call
  deadline_seconds="${BASH_REMATCH[1]}"
  ((deadline_seconds <= 70)) || bad_call
  shift 3
  case "$1" in
  backup01-now)
    [[ $# == 2 && "$2" == now ]] || bad_call
    deadline_stage=dump
    ;;
  find)
    if [[ $# == 9 && "$2" == /backup && "$3" == -type && "$4" == f &&
      "$5" == -name && "$6" == 'sqlite3_travel_*' && "$7" == -mmin &&
      "$8" == +2880 && "$9" == -print0 ]]; then
      deadline_stage=prune-scan
    elif [[ $# == 5 && "$2" == /backup && "$3" == -type && "$4" == f &&
      "$5" == -print0 ]]; then
      # Only the failure cleanup scan uses NUL-delimited output.
      [[ "${deadline_seconds}" == 20 ]] || bad_call
      deadline_stage=cleanup
    elif [[ $# == 5 && "$2" == /backup && "$3" == -type && "$4" == f &&
      "$5" == -print ]]; then
      if [[ -d "${MOCK_LOG}/deadline-inventory" ]]; then
        deadline_stage=discovery
      else
        deadline_stage=inventory
      fi
    else
      bad_call
    fi
    ;;
  */bash)
    [[ "$1" == */bash && $# == 4 && "$2" == "${WORK_ROOT}/"*/prune.sh &&
      "$3" == "${WORK_ROOT}/"*/expired &&
      "$4" == "${BACKUP_ROOT}/sqlite3_travel_current.sqlite3.zst.gpg" ]] || bad_call
    deadline_stage=prune
    ;;
  sha1sum)
    [[ $# == 3 && "$2" == -- &&
      "$3" == "${BACKUP_ROOT}/sqlite3_travel_current.sqlite3.zst.gpg" ]] || bad_call
    deadline_stage=checksum
    ;;
  gpg)
    [[ $# == 10 && "$2" == --batch && "$3" == --homedir &&
      "$4" == "${WORK_ROOT}/"*/gnupg && "$5" == --pinentry-mode &&
      "$6" == loopback && "$7" == --passphrase-fd && "$8" == 0 &&
      "$9" == --decrypt && "${10}" == "${BACKUP_ROOT}/sqlite3_travel_current.sqlite3.zst.gpg" ]] || bad_call
    deadline_stage=decrypt
    ;;
  zstd)
    [[ $# == 3 && "$2" == --decompress && "$3" == --stdout ]] || bad_call
    deadline_stage=decompress
    ;;
  sqlite3)
    [[ $# == 3 && "$2" == "${WORK_ROOT}/"*/restored.sqlite3 ]] || bad_call
    case "$3" in
    'PRAGMA quick_check;') deadline_stage=integrity ;;
    "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('users','trips');")
      deadline_stage=schema
      ;;
    *) bad_call ;;
    esac
    ;;
  *) bad_call ;;
  esac
  # A separate directory per invocation detects duplicates even in the pipeline.
  mkdir "${MOCK_LOG}/deadline-${deadline_stage}" || bad_call
  "${REAL_TOUCH}" "${MOCK_LOG}/deadline-${deadline_stage}/limit-${deadline_seconds}"
}

trek_tree_worker() {
  # Synthetic find replacement: no database, encryption, network, or Docker.
  # The child self-exits even if the stage deadline and test watchdog both break.
  local role="${1:?parent or child required}" child_pid=''
  case "${role}:${BACKUP_SCENARIO}" in
  parent:tree-cooperative | child:tree-cooperative | parent:tree-ignoring | child:tree-ignoring) ;;
  *) bad_call ;;
  esac

  # shellcheck disable=SC2329 # Invoked indirectly by the TERM trap.
  on_term() {
    "${REAL_TOUCH}" "${MOCK_LOG}/tree-${role}-term"
    if [[ -n "${child_pid}" ]]; then
      # Reap the TERM-cooperative child before the monitored parent exits.
      wait "${child_pid}" || true
    fi
    exit 0
  }

  if [[ "${BACKUP_SCENARIO}" == tree-cooperative ]]; then
    trap on_term TERM
  else
    # Keep the monitored parent alive too, so timeout must escalate the group.
    trap '' TERM
  fi
  "${REAL_TOUCH}" "${MOCK_LOG}/tree-${role}-pid-${BASHPID}"
  "${REAL_TOUCH}" "${MOCK_LOG}/tree-${role}-ready"

  if [[ "${role}" == parent ]]; then
    "${BASH}" "${MOCK_BIN}/tree-worker" child &
    child_pid=$!
    # set -e is enabled in this dispatcher; capture a nonzero wait explicitly.
    if wait "${child_pid}"; then
      exit 0
    else
      exit "$?"
    fi
  fi

  SECONDS=0
  while ((SECONDS < 7)); do
    sleep 0.05
  done
  "${REAL_TOUCH}" "${MOCK_LOG}/tree-self-limit"
  exit 88
}

"${REAL_TOUCH}" "${MOCK_LOG}/${command_name}"

case "${TREK_MOCK_CONTEXT}:${command_name}" in
init:mkdir)
  [[ "$*" == '-p /data/app /data/uploads' ]] || bad_call
  exit 0
  ;;
init:chown)
  [[ "$*" == '-R 3134:3134 /data/app /data/uploads' ]] || bad_call
  exit 0
  ;;
init:chmod)
  case "$*" in
  '-R u=rwX,g=,o= /data/app /data/uploads')
    "${REAL_TOUCH}" "${MOCK_LOG}/chmod-recursive"
    exit 0
    ;;
  '700 /data')
    "${REAL_TOUCH}" "${MOCK_LOG}/chmod-data-root"
    exit 0
    ;;
  *) bad_call ;;
  esac
  ;;
identity:grep)
  [[ "$*" == "-q ^trekbackup: /etc/group" ]] || bad_call
  [[ "${IDENTITY_EXISTS}" == true ]]
  exit
  ;;
identity:id)
  case "$*" in
  trekbackup) [[ "${IDENTITY_EXISTS}" == true ]] ;;
  '-u trekbackup') printf '%s\n' "${IDENTITY_UID}" ;;
  '-g trekbackup') printf '%s\n' "${IDENTITY_GID}" ;;
  *) bad_call ;;
  esac
  exit
  ;;
identity:addgroup)
  [[ "$*" == '-g 3134 trekbackup' ]] || bad_call
  exit 0
  ;;
identity:adduser)
  [[ "$*" == '-D -H -u 3134 -G trekbackup trekbackup' ]] || bad_call
  exit 0
  ;;
*) ;;
esac

[[ "${TREK_MOCK_CONTEXT}" == backup ]] || bad_call
dump="${BACKUP_ROOT}/sqlite3_travel_current.sqlite3.zst.gpg"

case "${command_name}" in
timeout)
  trek_validate_deadline "$@"
  if [[ "${BACKUP_SCENARIO}" == timeout && "${deadline_stage}" == dump ]]; then
    printf '%s\n' 'mock upstream timed out' >&2
    exit 124
  fi
  shift 3
  if [[ "${BACKUP_SCENARIO}" == "timeout-${deadline_stage}" ]]; then
    # Leave realistic partial/success-shaped stdout and private state behind.
    # The caller must reject the exit status, not merely inspect that output.
    "$@"
    exit 124
  fi
  if [[ "${BACKUP_SCENARIO}" == slow-prune && "${deadline_stage}" == prune ]]; then
    "${REAL_TOUCH}" "${MOCK_LOG}/real-deadline"
    exec "${REAL_TIMEOUT}" --signal=TERM --kill-after=1s 2s "$@"
  fi
  if [[ "${BACKUP_SCENARIO}" == tree-* && "${deadline_stage}" == discovery ]]; then
    # Test-only acceleration, AFTER validating every production argument.
    "${REAL_TOUCH}" "${MOCK_LOG}/real-deadline"
    exec "${REAL_TIMEOUT}" --signal=TERM --kill-after=1s 2s "$@"
  fi
  exec "$@"
  ;;
find)
  if [[ $# == 8 && "$1" == /backup && "$2" == -type && "$3" == f &&
    "$4" == -name && "$5" == 'sqlite3_travel_*' && "$6" == -mmin &&
    "$7" == +2880 && "$8" == -print0 ]]; then
    "${REAL_TOUCH}" "${MOCK_LOG}/find-prune"
    if [[ "${BACKUP_SCENARIO}" == prune-failure ]]; then
      exit 37
    fi
    shift
    exec "${REAL_FIND}" "${BACKUP_ROOT}" "$@"
  fi
  [[ $# == 4 && "$1" == /backup && "$2" == -type && "$3" == f &&
    ("$4" == -print || "$4" == -print0) ]] || bad_call
  shift
  if [[ "$3" == -print0 ]]; then
    "${REAL_TOUCH}" "${MOCK_LOG}/find-cleanup"
    exec "${REAL_FIND}" "${BACKUP_ROOT}" "$@"
  fi
  if [[ ! -e "${MOCK_LOG}/find-inventory" ]]; then
    "${REAL_TOUCH}" "${MOCK_LOG}/find-inventory"
    exec "${REAL_FIND}" "${BACKUP_ROOT}" "$@"
  fi
  case "${BACKUP_SCENARIO}" in
  discovery-partial-failure)
    printf '%s\n' "${dump}"
    exit 36
    ;;
  discovery-pair-failure)
    printf '%s\n' "${dump}" "${dump}.sha1"
    exit 36
    ;;
  discovery-failure-plaintext)
    printf '%s\n' "${dump}"
    exit 36
    ;;
  tree-cooperative | tree-ignoring)
    exec "${BASH}" "${MOCK_BIN}/tree-worker" parent
    ;;
  *) ;;
  esac
  # The only path substitution: execute the unmodified production script.
  exec "${REAL_FIND}" "${BACKUP_ROOT}" "$@"
  ;;
rm)
  if [[ "${BACKUP_SCENARIO}" == scratch-rm-failure && "$*" == *"/restored.sqlite3"* ]]; then
    "${REAL_TOUCH}" "${MOCK_LOG}/rm-scratch-failure"
    exit 43
  fi
  if [[ "${BACKUP_SCENARIO}" == cleanup-rm-failure &&
    "$*" == *"${BACKUP_ROOT}/sqlite3_travel_current.sqlite3"* ]]; then
    "${REAL_TOUCH}" "${MOCK_LOG}/rm-output-failure"
    exit 42
  fi
  if [[ "$*" == *"${WORK_ROOT}/"* ]]; then
    "${REAL_TOUCH}" "${MOCK_LOG}/rm-scratch"
  fi
  if [[ "${BACKUP_SCENARIO}" == slow-prune &&
    ("$*" == *"${BACKUP_ROOT}/sqlite3_travel_20200101-000000"* ||
    "$*" == *"${BACKUP_ROOT}/sqlite3_travel_20200102-000000"*) ]]; then
    "${REAL_TOUCH}" "${MOCK_LOG}/rm-prune"
    sleep 10
  fi
  exec "${REAL_RM}" "$@"
  ;;
tree-worker)
  trek_tree_worker "$@"
  ;;
backup01-now)
  [[ "$*" == now ]] || bad_call
  current_umask="$(umask)"
  [[ "${current_umask}" == 0022 ]] || bad_call
  "${REAL_TOUCH}" "${MOCK_LOG}/upstream-umask-022"
  case "${BACKUP_SCENARIO}" in
  no-dump) exit 0 ;;
  slow-dump)
    sleep 3
    cp "${FIXTURE_DIR}/dump.txt" "${dump}"
    ;;
  upstream-failure) exit 23 ;;
  upstream-failure-plaintext | cleanup-rm-failure)
    cp "${FIXTURE_DIR}/dump.txt" "${BACKUP_ROOT}/sqlite3_travel_current.sqlite3"
    exit 23
    ;;
  empty-dump) "${REAL_TOUCH}" "${dump}" ;;
  checksum-content-mismatch | checksum-old-record-different)
    cp "${FIXTURE_DIR}/dump-different.txt" "${dump}"
    ;;
  *) cp "${FIXTURE_DIR}/dump.txt" "${dump}" ;;
  esac
  case "${BACKUP_SCENARIO}" in
  missing-sha1) ;;
  wrong-sidecar-name)
    cp "${FIXTURE_DIR}/sidecar.txt" "${BACKUP_ROOT}/sqlite3_travel_other.sqlite3.zst.gpg.sha1"
    ;;
  *) cp "${FIXTURE_DIR}/sidecar.txt" "${dump}.sha1" ;;
  esac
  case "${BACKUP_SCENARIO}" in
  checksum-old-record | checksum-old-record-different)
    cp "${FIXTURE_DIR}/retained-sidecar.txt" "${dump}.sha1"
    ;;
  checksum-multiple-records) sed -i p "${dump}.sha1" ;;
  checksum-invalid-digest) sed -i 's/^./g/' "${dump}.sha1" ;;
  checksum-binary-marker) sed -i 's/  / */' "${dump}.sha1" ;;
  multiple-dumps | multiple-pairs)
    cp "${dump}" "${BACKUP_ROOT}/sqlite3_travel_second.sqlite3.zst.gpg"
    if [[ "${BACKUP_SCENARIO}" == multiple-pairs ]]; then
      cp "${dump}.sha1" "${BACKUP_ROOT}/sqlite3_travel_second.sqlite3.zst.gpg.sha1"
    fi
    ;;
  multiple-sidecars)
    cp "${dump}.sha1" "${BACKUP_ROOT}/sqlite3_travel_second.sqlite3.zst.gpg.sha1"
    ;;
  plaintext) cp "${FIXTURE_DIR}/dump.txt" "${BACKUP_ROOT}/sqlite3_travel_current.sqlite3" ;;
  compressed-plaintext) cp "${FIXTURE_DIR}/dump.txt" "${BACKUP_ROOT}/sqlite3_travel_current.sqlite3.zst" ;;
  unexpected-output) cp "${FIXTURE_DIR}/dump.txt" "${BACKUP_ROOT}/partial.tmp" ;;
  discovery-failure-plaintext)
    cp "${FIXTURE_DIR}/dump.txt" "${BACKUP_ROOT}/sqlite3_travel_current.sqlite3"
    ;;
  *) ;;
  esac
  ;;
sha1sum)
  [[ $# == 2 && "$1" == -- && "$2" == "${dump}" ]] || bad_call
  if [[ "${BACKUP_SCENARIO}" == checksum-failure ]]; then
    printf '%s\n' 'mock SHA1 mismatch' >&2
    exit 31
  fi
  exec "${REAL_SHA1SUM}" "$@"
  ;;
gpg)
  # Nine arguments; never accept a passphrase on the command line.
  [[ $# == 9 && "$1" == --batch && "$2" == --homedir &&
    "$3" == "${WORK_ROOT}/"*/gnupg && -d "$3" &&
    "$4" == --pinentry-mode && "$5" == loopback &&
    "$6" == --passphrase-fd && "$7" == 0 &&
    "$8" == --decrypt && "$9" == "${dump}" ]] || bad_call
  passphrase_input="$(cat)"
  dump_content="$(cat "${dump}")"
  current_umask="$(umask)"
  private_home="$("${REAL_FIND}" "$3" -prune -perm 0700 -print)"
  [[ "${passphrase_input}" == "${DEFAULT_ENCRYPT_PASSPHRASE}" &&
    "${dump_content}" == 'test-only encrypted dump' ]] || bad_call
  [[ "${current_umask}" == 0077 && "${private_home}" == "$3" ]] || bad_call
  "${REAL_TOUCH}" "${MOCK_LOG}/verification-umask-077"
  # Exercise removal of nonempty GnuPG state on success AND failure.
  mkdir -p "$3/private-keys-v1.d"
  cp "${FIXTURE_DIR}/dump.txt" "$3/private-keys-v1.d/test-state"
  printf '%s\n' 'test-only zstd stream'
  if [[ "${BACKUP_SCENARIO}" == gpg-failure || "${BACKUP_SCENARIO}" == pipeline-failure ]]; then
    printf '%s\n' 'mock GPG failure' >&2
    exit 32
  fi
  ;;
zstd)
  compressed_input="$(cat)"
  [[ "$*" == '--decompress --stdout' && "${compressed_input}" == 'test-only zstd stream' ]] || bad_call
  printf '%s\n' 'test-only restored SQLite'
  if [[ "${BACKUP_SCENARIO}" == zstd-failure || "${BACKUP_SCENARIO}" == pipeline-failure ]]; then
    printf '%s\n' 'mock ZSTD failure' >&2
    exit 33
  fi
  "${REAL_TOUCH}" "${MOCK_LOG}/zstd-completed"
  ;;
sqlite3)
  [[ $# == 2 && "$1" == "${WORK_ROOT}/"*/restored.sqlite3 ]] || bad_call
  restored_content="$(cat "$1")"
  private_restored="$("${REAL_FIND}" "$1" -prune -perm 0600 -print)"
  [[ "${restored_content}" == 'test-only restored SQLite' && "${private_restored}" == "$1" ]] || bad_call
  case "$2" in
  'PRAGMA quick_check;')
    "${REAL_TOUCH}" "${MOCK_LOG}/sqlite-integrity"
    case "${BACKUP_SCENARIO}" in
    integrity-error) exit 34 ;;
    integrity-error-with-output)
      printf '%s\n' ok
      exit 34
      ;;
    integrity-failure) printf '%s\n' 'database disk image is malformed' ;;
    *) printf '%s\n' ok ;;
    esac
    ;;
  "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('users','trips');")
    "${REAL_TOUCH}" "${MOCK_LOG}/sqlite-schema"
    case "${BACKUP_SCENARIO}" in
    schema-error) exit 35 ;;
    schema-error-with-output)
      printf '%s\n' 2
      exit 35
      ;;
    schema-failure) printf '%s\n' 1 ;;
    *) printf '%s\n' 2 ;;
    esac
    ;;
  *) bad_call ;;
  esac
  ;;
*) bad_call ;;
esac
