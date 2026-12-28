#!/usr/bin/env bash
# Installs the Home Assistant agent's read-only answer profile on svlnas, or
# rolls it back: a managed block in the agent workspace's AGENTS.md and SOUL.md.
# Run it as the normal apps user from /mnt/vm-pool/apps; it uses sudo for ./data:
#   bash scripts/openclaw-ha-agent-profile.sh [apply]
#   bash scripts/openclaw-ha-agent-profile.sh rollback [BACKUP_DIR]
#
# The agent's name, emoji, avatar, description and starter prompts are tracked
# in services/openclaw/config/agents/home-assistant.json5, so this script never
# touches openclaw.json, the gateway or Docker. It changes only the two managed
# blocks, keeps everything outside them, and prints no secret values. OpenClaw
# reads the workspace files when a session starts, so a new chat picks up the
# change. See services/openclaw/README.md.

set +x +v
set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/log.sh disable=SC1091
. "${_SCRIPT_DIR}/lib/log.sh"
# shellcheck source=lib/deployment-lock.sh disable=SC1091
. "${_SCRIPT_DIR}/lib/deployment-lock.sh"
# shellcheck disable=SC2034
LOG_TAG="openclaw-ha-agent-profile"

REPO_ROOT="$(cd "${_SCRIPT_DIR}/.." && pwd -P)"
# The shared deployment lock and maintenance marker live in the apps directory.
# The OPENCLAW_PROFILE_* variables exist so the tests can use scratch paths.
BASE_DIR="${OPENCLAW_PROFILE_BASE_DIR:-${REPO_ROOT}}"
ASSET_DIR="${OPENCLAW_PROFILE_ASSET_DIR:-${REPO_ROOT}/services/openclaw/ha-agent}"
DATA_DIR="${OPENCLAW_PROFILE_DATA_DIR:-/mnt/vm-pool/apps/services/openclaw/data}"
OWNER_UID="${OPENCLAW_PROFILE_UID:-3127}"
OWNER_GID="${OPENCLAW_PROFILE_GID:-3127}"
WORKSPACE_DIR="${DATA_DIR}/workspace-ha"
START_MARK="<!-- truenas-apps:ha-profile:start -->"
END_MARK="<!-- truenas-apps:ha-profile:end -->"
BACKUP_PREFIX="ha-agent-profile-backup-"
PROFILED_FILES=(AGENTS.md SOUL.md)

declare -a SUDO=()
TMP_DIR=""
BACKUP_DIR=""
PARTIAL_DIR=""
WORKSPACE_TOUCHED=false
ROLLBACK_WRITTEN=false

if [[ -n "${OPENCLAW_PROFILE_SUDO+x}" ]]; then
    read -r -a SUDO <<<"${OPENCLAW_PROFILE_SUDO}"
elif ((EUID != 0)); then
    SUDO=(sudo)
fi

usage() {
    cat <<EOF
Usage: bash scripts/openclaw-ha-agent-profile.sh [apply]
       bash scripts/openclaw-ha-agent-profile.sh rollback [BACKUP_DIR]

apply     Back up AGENTS.md and SOUL.md of the home-assistant workspace, then
          install the managed blocks from services/openclaw/ha-agent/.
rollback  Restore AGENTS.md and SOUL.md from the backup (the newest one unless
          BACKUP_DIR is given). openclaw.json is never restored, also not from
          a backup an earlier version of this script wrote.
EOF
}

as_root() {
    "${SUDO[@]+"${SUDO[@]}"}" "$@"
}

fail() {
    log_error "$1"
    exit 1
}

# Runs on every exit. A failed apply puts the workspace files back from the backup.
cleanup() {
    local status=$?
    if [[ "${status}" -ne 0 && "${WORKSPACE_TOUCHED}" == true && -n "${BACKUP_DIR}" ]]; then
        log_error "Restoring the workspace files from ${BACKUP_DIR}"
        restore_workspace || log_warn "Could not restore every workspace file from ${BACKUP_DIR}"
    fi
    if [[ "${status}" -ne 0 && "${ROLLBACK_WRITTEN}" == true ]]; then
        log_error "The rollback is incomplete and the profile is only partly restored. Fix the cause and run the rollback again with the same backup: ${BACKUP_DIR}"
    fi
    if [[ -n "${PARTIAL_DIR}" ]]; then
        as_root rm -rf "${PARTIAL_DIR}" || true
    fi
    if [[ -n "${TMP_DIR}" ]]; then
        rm -rf "${TMP_DIR}"
    fi
    return "${status}"
}
# A signal can reach the EXIT trap with status 0, which would skip the recovery.
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

take_lock() {
    local status=0
    dccd_acquire_lock || status=$?
    if ((status != 0)); then
        fail "Cannot take the deployment lock in ${BASE_DIR}; retry when the running deployment or recovery finishes"
    fi
    dccd_check_maintenance || status=$?
    if ((status != 0)); then
        fail "Deployments are paused for a recovery; finish it first"
    fi
}

preflight() {
    local file
    for file in "${ASSET_DIR}/profile-agents.txt" "${ASSET_DIR}/profile-soul.txt"; do
        [[ -f "${file}" ]] || fail "Missing ${file}"
    done
    as_root test -d "${WORKSPACE_DIR}" || fail "${WORKSPACE_DIR} not found; the home-assistant agent's workspace must exist first"
    TMP_DIR="$(mktemp -d)"
    take_lock
}

# A symlinked file would be backed up as a link whose target is not in the backup.
reject_links() {
    local file
    for file in "${PROFILED_FILES[@]}"; do
        if as_root test -L "${WORKSPACE_DIR}/${file}"; then
            fail "${WORKSPACE_DIR}/${file} is a symlink; replace it with a regular file first"
        fi
    done
}

backup_item() {
    local source="$1" name="$2"
    if as_root test -f "${source}"; then
        as_root cp -a "${source}" "${PARTIAL_DIR}/${name}"
    else
        as_root touch "${PARTIAL_DIR}/${name}.absent"
    fi
}

# The backup is built under a dot-prefixed name that rollback never selects and is
# renamed only when every entry is saved, so a backup is either complete or absent.
make_backup() {
    local file final
    final="${DATA_DIR}/${BACKUP_PREFIX}$(date +%Y%m%d-%H%M%S)-$$"
    PARTIAL_DIR="${DATA_DIR}/.${BACKUP_PREFIX}partial-$$"
    as_root rm -rf "${PARTIAL_DIR}"
    as_root mkdir -m 0700 "${PARTIAL_DIR}"
    for file in "${PROFILED_FILES[@]}"; do
        backup_item "${WORKSPACE_DIR}/${file}" "${file}"
    done
    # The gateway's own backup walks this tree as the service user, so it must be able to read the directory.
    as_root chown -R "${OWNER_UID}:${OWNER_GID}" "${PARTIAL_DIR}"
    as_root mv "${PARTIAL_DIR}" "${final}"
    PARTIAL_DIR=""
    BACKUP_DIR="${final}"
    log_info "Backup written to ${BACKUP_DIR}"
}

# Prints a checksum of the current file, or "absent".
file_state() {
    if as_root test -f "$1"; then
        as_root sha256sum "$1" | cut -d' ' -f1
    else
        printf 'absent\n'
    fi
}

# Builds the new file in the temp directory and checks the markers, so a bad file
# is found before anything in the workspace is written.
build_managed_block() {
    local name="$1" block="$2"
    local target="${WORKSPACE_DIR}/${name}"
    local current="${TMP_DIR}/${name}.current" stripped="${TMP_DIR}/${name}.stripped" updated="${TMP_DIR}/${name}.new"
    local mode=644 starts ends first_start first_end

    file_state "${target}" >"${TMP_DIR}/${name}.state"
    if as_root test -f "${target}"; then
        as_root cat "${target}" >"${current}"
        mode="$(as_root stat -c %a "${target}")"
    else
        : >"${current}"
    fi
    starts="$(grep -c -x -F -- "${START_MARK}" "${current}" || true)"
    ends="$(grep -c -x -F -- "${END_MARK}" "${current}" || true)"
    if ((starts != ends || starts > 1)); then
        fail "${target} has unbalanced or repeated profile markers; fix it by hand first"
    fi
    if ((starts == 1)); then
        first_start="$(grep -n -x -F -- "${START_MARK}" "${current}" | cut -d: -f1)"
        first_end="$(grep -n -x -F -- "${END_MARK}" "${current}" | cut -d: -f1)"
        ((first_start < first_end)) || fail "${target} has its profile markers in the wrong order; fix it by hand first"
    fi
    # Drop an earlier managed block and the blank lines it leaves at the end, so a
    # rerun gives the same file.
    awk -v start="${START_MARK}" -v end="${END_MARK}" '$0 == start { skip = 1; next } $0 == end { skip = 0; next } !skip { print }' "${current}" |
        awk '/^[[:space:]]*$/ { blank++; next } { while (blank > 0) { print ""; blank-- } print }' >"${stripped}"
    {
        if [[ -s "${stripped}" ]]; then
            cat "${stripped}"
            printf '\n'
        fi
        printf '%s\n' "${START_MARK}"
        cat "${block}"
        printf '%s\n' "${END_MARK}"
    } >"${updated}"
    printf '%s\n' "${mode}" >"${TMP_DIR}/${name}.mode"
}

# The gateway keeps running, so a file edited since it was read (for example in
# the Control UI) stops the apply instead of being overwritten.
check_unchanged() {
    local name
    for name in "${PROFILED_FILES[@]}"; do
        [[ "$(file_state "${WORKSPACE_DIR}/${name}")" == "$(cat "${TMP_DIR}/${name}.state")" ]] ||
            fail "${WORKSPACE_DIR}/${name} changed while the profile was prepared; run the apply again"
    done
}

install_built_block() {
    local name="$1"
    as_root install -o "${OWNER_UID}" -g "${OWNER_GID}" -m "$(cat "${TMP_DIR}/${name}.mode")" "${TMP_DIR}/${name}.new" "${WORKSPACE_DIR}/${name}"
}

apply_profile() {
    preflight
    reject_links
    build_managed_block AGENTS.md "${ASSET_DIR}/profile-agents.txt"
    build_managed_block SOUL.md "${ASSET_DIR}/profile-soul.txt"
    make_backup
    check_unchanged
    WORKSPACE_TOUCHED=true
    install_built_block AGENTS.md
    install_built_block SOUL.md
    WORKSPACE_TOUCHED=false
    log_result "Profile applied to ${WORKSPACE_DIR}. Backup: ${BACKUP_DIR}"
    log_hint "Start a new chat with the Home Assistant agent; OpenClaw reads the workspace files when a session starts."
}

validate_backup() {
    local dir="$1" name
    for name in "${PROFILED_FILES[@]}"; do
        as_root test -f "${dir}/${name}" || as_root test -f "${dir}/${name}.absent" || fail "${dir} is incomplete: no entry for ${name}"
    done
}

restore_item() {
    local name="$1" target="$2"
    if as_root test -f "${BACKUP_DIR}/${name}"; then
        as_root cp -a "${BACKUP_DIR}/${name}" "${target}"
    elif as_root test -f "${BACKUP_DIR}/${name}.absent"; then
        as_root rm -f "${target}"
    else
        fail "${BACKUP_DIR} has no entry for ${name}"
    fi
}

restore_workspace() {
    local file rc=0
    for file in "${PROFILED_FILES[@]}"; do
        (restore_item "${file}" "${WORKSPACE_DIR}/${file}") || rc=1
    done
    return "${rc}"
}

rollback_profile() {
    local requested="${1:-}"
    preflight
    reject_links
    if [[ -n "${requested}" ]]; then
        BACKUP_DIR="${requested}"
    else
        BACKUP_DIR="$(as_root find "${DATA_DIR}" -maxdepth 1 -type d -name "${BACKUP_PREFIX}*" | sort | tail -n 1)"
    fi
    [[ -n "${BACKUP_DIR}" ]] || fail "No backup found in ${DATA_DIR}"
    [[ "${BACKUP_DIR}" == "${DATA_DIR}/${BACKUP_PREFIX}"* ]] || fail "The backup must be a ${DATA_DIR}/${BACKUP_PREFIX}* directory"
    validate_backup "${BACKUP_DIR}"
    ROLLBACK_WRITTEN=true
    restore_workspace || fail "Could not restore every workspace file from ${BACKUP_DIR}"
    ROLLBACK_WRITTEN=false
    log_result "Rolled back ${WORKSPACE_DIR} to ${BACKUP_DIR}"
}

main() {
    local command="apply"
    if (($# > 0)); then
        case "$1" in
        -h | --help)
            usage
            return 0
            ;;
        apply | rollback)
            command="$1"
            shift
            ;;
        *)
            usage >&2
            return 2
            ;;
        esac
    fi
    case "${command}" in
    apply)
        (($# == 0)) || {
            usage >&2
            return 2
        }
        apply_profile
        ;;
    rollback)
        (($# <= 1)) || {
            usage >&2
            return 2
        }
        rollback_profile "${1:-}"
        ;;
    *)
        usage >&2
        return 2
        ;;
    esac
}

main "$@"
