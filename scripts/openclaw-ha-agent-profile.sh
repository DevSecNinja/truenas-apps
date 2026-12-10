#!/usr/bin/env bash
# Applies the Home Assistant agent profile (branding plus a read-only answer
# profile) to the OpenClaw gateway on svlnas, or rolls it back. Run it as the
# normal apps user from /mnt/vm-pool/apps; it uses sudo for ./data and Docker:
#   bash scripts/openclaw-ha-agent-profile.sh [--no-guard] [--avatar FILE] [apply]
#   bash scripts/openclaw-ha-agent-profile.sh rollback [BACKUP_DIR]
#
# It only touches the identity, description and recommendedPrompts of the
# home-assistant agent, an optional avatar file in its workspace, and a managed
# block in the workspace AGENTS.md and SOUL.md. It never changes tool policies, models,
# memory, schedules, bindings or secrets, and it prints no secret values.
# See services/openclaw/README.md.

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
HEALTH_ATTEMPTS="${OPENCLAW_PROFILE_HEALTH_ATTEMPTS:-30}"
HEALTH_INTERVAL="${OPENCLAW_PROFILE_HEALTH_INTERVAL:-10}"
CONTAINER="openclaw"
WORKSPACE_DIR="${DATA_DIR}/workspace-ha"
AVATAR_NAME="home-assistant.png"
AVATAR_SOURCE=""
AVATAR_MAX_BYTES=2097152
START_MARK="<!-- truenas-apps:ha-profile:start -->"
END_MARK="<!-- truenas-apps:ha-profile:end -->"
BACKUP_PREFIX="ha-agent-profile-backup-"
PROFILED_FILES=(AGENTS.md SOUL.md IDENTITY.md)
# Paths the profile must not change. They are compared before and after the write.
GUARD_PATHS=(agents.entries.main agents.entries.home-assistant.tools agents.defaults tools bindings)
# \ud83c\udfe0 is the house emoji, escaped so the script stays ASCII. The avatar key
# is added only when --avatar is given.
IDENTITY_FIELDS='"name":"Home Assistant","theme":"calm, precise, read-only","emoji":"\ud83c\udfe0"'
OTHER_BATCH='{"path":"agents.entries.home-assistant.description","value":"Read-only home insights"},{"path":"agents.entries.home-assistant.recommendedPrompts","value":["Give me a current overview of my home","Which exposed sensors are unavailable?"]}'
CONFIG_BATCH=""

declare -a DOCKER=()
declare -a SUDO=()
IMAGE=""
TMP_DIR=""
BACKUP_DIR=""
PARTIAL_DIR=""
SNAPSHOT_INCOMPLETE=false
ROLLBACK_WRITTEN=false
GUARD_STRICT=true
GATEWAY_STOPPED=false
CONFIG_TOUCHED=false
WORKSPACE_TOUCHED=false

if [[ -n "${OPENCLAW_PROFILE_SUDO+x}" ]]; then
    read -r -a SUDO <<<"${OPENCLAW_PROFILE_SUDO}"
elif ((EUID != 0)); then
    SUDO=(sudo)
fi

usage() {
    cat <<EOF
Usage: bash scripts/openclaw-ha-agent-profile.sh [--no-guard] [--avatar FILE] [apply]
       bash scripts/openclaw-ha-agent-profile.sh rollback [BACKUP_DIR]

apply     Back up openclaw.json and the workspace files, install the managed
          AGENTS.md and SOUL.md blocks (and the avatar, if given), stop the gateway, set the
          identity, description and recommendedPrompts of the home-assistant
          agent offline, start the gateway and wait for it to be healthy.
rollback  Stop the gateway, restore the backup (the newest one unless
          BACKUP_DIR is given), start the gateway and wait for it to be healthy.
          Restoring openclaw.json also reverts any other change made since.

--no-guard    Report, instead of failing on, a difference in, or a failed read
              of, the settings that the profile must not change.
--avatar FILE  A PNG of at most 2 MB to use as the agent logo.
              Without it the agent keeps the emoji and no avatar is set.
EOF
}

as_root() {
    "${SUDO[@]+"${SUDO[@]}"}" "$@"
}

docker_cmd() {
    "${DOCKER[@]}" "$@"
}

fail() {
    log_error "$1"
    exit 1
}

# The gateway is the container's PID 1 and holds exclusive ownership of the
# state directory, so these commands run in a one-off container while it is stopped.
offline() {
    docker_cmd run --rm --network none --user "${OWNER_UID}:${OWNER_GID}" --read-only --cap-drop ALL --security-opt no-new-privileges=true --memory 2g --pids-limit 100 --tmpfs /tmp --tmpfs "/home/node:uid=${OWNER_UID},gid=${OWNER_GID},mode=0700" -e HOME=/home/node -e XDG_CACHE_HOME=/tmp/.cache -v "${DATA_DIR}:/home/node/.openclaw" "${IMAGE}" node dist/index.js "$@"
}

wait_healthy() {
    local attempt status=""
    for ((attempt = 1; attempt <= HEALTH_ATTEMPTS; attempt++)); do
        status="$(docker_cmd inspect --format '{{.State.Health.Status}}' "${CONTAINER}" 2>/dev/null || true)"
        if [[ "${status}" == "healthy" ]]; then
            return 0
        fi
        sleep "${HEALTH_INTERVAL}"
    done
    log_warn "The gateway health status is '${status:-unknown}' after ${HEALTH_ATTEMPTS} checks"
    return 1
}

start_gateway() {
    docker_cmd start "${CONTAINER}" >/dev/null || return 1
    GATEWAY_STOPPED=false
}

stop_gateway() {
    docker_cmd stop "${CONTAINER}" >/dev/null
    GATEWAY_STOPPED=true
}

# Runs on every exit. A failed apply puts back the workspace files and, once the
# config was touched, openclaw.json; a gateway that was stopped, or restarted with
# the new config and never became healthy, is stopped, restored and started again.
cleanup() {
    local status=$?
    if [[ "${status}" -ne 0 ]]; then
        if [[ "${GATEWAY_STOPPED}" == true ]]; then
            log_error "Failed while the gateway was stopped or unhealthy; recovering"
            docker_cmd stop "${CONTAINER}" >/dev/null 2>&1 || true
            if [[ "$(docker_cmd inspect --format '{{.State.Running}}' "${CONTAINER}" 2>/dev/null)" != "false" ]]; then
                log_error "The gateway could not be confirmed stopped, so nothing was restored. Stop it with 'sudo docker stop ${CONTAINER}', then restore from ${BACKUP_DIR:-the backup} by hand or run the rollback."
                [[ -z "${PARTIAL_DIR}" ]] || as_root rm -rf "${PARTIAL_DIR}" || true
                [[ -z "${TMP_DIR}" ]] || rm -rf "${TMP_DIR}"
                return "${status}"
            fi
            if [[ "${CONFIG_TOUCHED}" == true && -n "${BACKUP_DIR}" ]]; then
                as_root cp -a "${BACKUP_DIR}/openclaw.json" "${DATA_DIR}/openclaw.json" || log_warn "Could not restore openclaw.json from ${BACKUP_DIR}"
            fi
        fi
        if [[ "${WORKSPACE_TOUCHED}" == true && -n "${BACKUP_DIR}" ]]; then
            log_error "Restoring the workspace files from ${BACKUP_DIR}"
            restore_workspace || log_warn "Could not restore every workspace file from ${BACKUP_DIR}"
        fi
        if [[ "${GATEWAY_STOPPED}" == true ]]; then
            start_gateway || log_warn "Could not start the gateway; run 'sudo docker start ${CONTAINER}'"
            if [[ "${ROLLBACK_WRITTEN}" == true ]]; then
                log_error "The rollback is incomplete and the profile is only partly restored. Fix the cause and run the rollback again with the same backup: ${BACKUP_DIR}"
            elif wait_healthy; then
                log_hint "The gateway is healthy again with the pre-run configuration. The backup is in ${BACKUP_DIR:-n/a}."
            fi
        fi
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

check_docker() {
    if docker info >/dev/null 2>&1; then
        DOCKER=(docker)
    elif sudo docker info >/dev/null 2>&1; then
        DOCKER=(sudo docker)
    else
        fail "Docker is not reachable (tried 'docker' and 'sudo docker')"
    fi
}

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
    local file magic size identity
    command -v jq >/dev/null 2>&1 || fail "jq is required to read the OpenClaw config output"
    for file in "${ASSET_DIR}/profile-agents.txt" "${ASSET_DIR}/profile-soul.txt"; do
        [[ -f "${file}" ]] || fail "Missing ${file}"
    done
    if [[ -n "${AVATAR_SOURCE}" ]]; then
        [[ -f "${AVATAR_SOURCE}" ]] || fail "The avatar file ${AVATAR_SOURCE} does not exist"
        magic="$(head -c 8 "${AVATAR_SOURCE}" | od -An -tx1 | tr -d ' \n')"
        [[ "${magic}" == "89504e470d0a1a0a" ]] || fail "The avatar must be a PNG file"
        size="$(stat -c %s "${AVATAR_SOURCE}")"
        ((size > 0 && size <= AVATAR_MAX_BYTES)) || fail "The avatar must be at most ${AVATAR_MAX_BYTES} bytes"
        identity="{${IDENTITY_FIELDS},\"avatar\":\"avatars/${AVATAR_NAME}\"}"
    else
        identity="{${IDENTITY_FIELDS}}"
    fi
    CONFIG_BATCH="[{\"path\":\"agents.entries.home-assistant.identity\",\"value\":${identity}},${OTHER_BATCH}]"
    check_docker
    IMAGE="$(docker_cmd inspect --format '{{.Config.Image}}' "${CONTAINER}" 2>/dev/null)" || fail "Container '${CONTAINER}' does not exist"
    [[ -n "${IMAGE}" ]] || fail "Cannot read the image of '${CONTAINER}'"
    as_root test -f "${DATA_DIR}/openclaw.json" || fail "${DATA_DIR}/openclaw.json not found"
    as_root test -d "${WORKSPACE_DIR}" || fail "${WORKSPACE_DIR} not found; create the home-assistant agent first"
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
    if as_root test -L "${WORKSPACE_DIR}/avatars/${AVATAR_NAME}"; then
        fail "${WORKSPACE_DIR}/avatars/${AVATAR_NAME} is a symlink; replace it with a regular file first"
    fi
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
    as_root cp -a "${DATA_DIR}/openclaw.json" "${PARTIAL_DIR}/openclaw.json"
    for file in "${PROFILED_FILES[@]}"; do
        backup_item "${WORKSPACE_DIR}/${file}" "${file}"
    done
    backup_item "${WORKSPACE_DIR}/avatars/${AVATAR_NAME}" "avatar.png"
    # The gateway's own backup walks this tree as the service user, so it must be able to read the directory.
    as_root chown -R "${OWNER_UID}:${OWNER_GID}" "${PARTIAL_DIR}"
    as_root mv "${PARTIAL_DIR}" "${final}"
    PARTIAL_DIR=""
    BACKUP_DIR="${final}"
    log_info "Backup written to ${BACKUP_DIR}"
    if as_root test -f "${WORKSPACE_DIR}/BOOTSTRAP.md"; then
        log_warn "${WORKSPACE_DIR}/BOOTSTRAP.md exists; the agent has no file tools to finish it, and it is left untouched"
    fi
}

# Builds the new file in the temp directory and checks the markers, so a bad file
# is found before anything in the workspace is written.
build_managed_block() {
    local name="$1" block="$2"
    local target="${WORKSPACE_DIR}/${name}"
    local current="${TMP_DIR}/${name}.current" stripped="${TMP_DIR}/${name}.stripped" updated="${TMP_DIR}/${name}.new"
    local mode=644 starts ends first_start first_end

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

install_built_block() {
    local name="$1"
    as_root install -o "${OWNER_UID}" -g "${OWNER_GID}" -m "$(cat "${TMP_DIR}/${name}.mode")" "${TMP_DIR}/${name}.new" "${WORKSPACE_DIR}/${name}"
}

install_profile() {
    WORKSPACE_TOUCHED=true
    if [[ -n "${AVATAR_SOURCE}" ]]; then
        as_root install -d -o "${OWNER_UID}" -g "${OWNER_GID}" -m 0755 "${WORKSPACE_DIR}/avatars"
        as_root install -o "${OWNER_UID}" -g "${OWNER_GID}" -m 0644 "${AVATAR_SOURCE}" "${WORKSPACE_DIR}/avatars/${AVATAR_NAME}"
    fi
    install_built_block AGENTS.md
    install_built_block SOUL.md
    log_info "Installed the managed AGENTS.md and SOUL.md blocks in ${WORKSPACE_DIR}"
}

# The pinned CLI reports a valid but unset path as exit 1 with a JSON error envelope on
# stdout. Only the stable start of the message is matched, as the rest of it changes
# between builds.
config_path_unset() {
    jq -e '.ok == false and .error.type == "cli_error" and (.error.message | type == "string" and startswith("Config path is valid but unset:"))' "$1" >/dev/null 2>&1
}

# Records the protected settings. A path that is not set is recorded as absent; any
# other read error fails the snapshot, so an unreadable policy is never reported as
# unchanged.
snapshot() {
    local output="$1" path rc failed=0
    : >"${output}"
    for path in "${GUARD_PATHS[@]}"; do
        rc=0
        printf '## %s\n' "${path}" >>"${output}"
        offline config get "${path}" --json >"${TMP_DIR}/get.out" 2>"${TMP_DIR}/get.err" || rc=$?
        if ((rc == 0)); then
            cat "${TMP_DIR}/get.out" >>"${output}"
        elif config_path_unset "${TMP_DIR}/get.out"; then
            printf 'absent\n' >>"${output}"
        else
            log_warn "Could not read ${path} (exit ${rc})"
            failed=1
        fi
    done
    return "${failed}"
}

guard_read_failed() {
    if [[ "${GUARD_STRICT}" == true ]]; then
        fail "Could not read the protected settings, so they cannot be checked; the previous configuration is restored (use --no-guard to continue anyway)"
    fi
    SNAPSHOT_INCOMPLETE=true
    log_warn "The protected settings could not be read in full; the comparison below is incomplete"
}

compare_snapshots() {
    if diff -u "${TMP_DIR}/before" "${TMP_DIR}/after" >"${TMP_DIR}/guard.diff"; then
        if [[ "${SNAPSHOT_INCOMPLETE}" == true ]]; then
            log_warn "No difference was found in the settings that could be read, but some were unreadable, so nothing is verified"
        else
            log_info "Tool policies, models, defaults and bindings are unchanged"
        fi
        return 0
    fi
    cat "${TMP_DIR}/guard.diff" >&2
    if [[ "${GUARD_STRICT}" == true ]]; then
        fail "A setting the profile must not change differs after the write; the previous configuration is restored (use --no-guard to only report it)"
    fi
    log_warn "A setting the profile must not change differs; see the diff above"
}

show_result() {
    local path
    for path in identity description recommendedPrompts; do
        printf '## agents.entries.home-assistant.%s\n' "${path}"
        offline config get "agents.entries.home-assistant.${path}" --json
    done
}

apply_profile() {
    preflight
    build_managed_block AGENTS.md "${ASSET_DIR}/profile-agents.txt"
    build_managed_block SOUL.md "${ASSET_DIR}/profile-soul.txt"
    reject_links
    log_step "Stopping the gateway"
    stop_gateway
    # Rebuilt from the stopped workspace, so an edit saved while the gateway was running is kept.
    build_managed_block AGENTS.md "${ASSET_DIR}/profile-agents.txt"
    build_managed_block SOUL.md "${ASSET_DIR}/profile-soul.txt"
    make_backup
    install_profile
    snapshot "${TMP_DIR}/before" || guard_read_failed
    CONFIG_TOUCHED=true
    offline config set --batch-json "${CONFIG_BATCH}"
    snapshot "${TMP_DIR}/after" || guard_read_failed
    compare_snapshots
    show_result
    log_step "Starting the gateway"
    docker_cmd start "${CONTAINER}" >/dev/null
    # GATEWAY_STOPPED stays set until the gateway is healthy, so a gateway that
    # does not come up with the new config is stopped, restored and restarted.
    wait_healthy || fail "The gateway did not become healthy with the new configuration; check 'sudo docker logs --tail 20 ${CONTAINER}'"
    GATEWAY_STOPPED=false
    log_result "Profile applied. Backup: ${BACKUP_DIR}"
    log_hint "Open the Control UI, start a new chat with the Home Assistant agent and check the name, description and starter prompts."
}
validate_backup() {
    local dir="$1" name
    as_root test -f "${dir}/openclaw.json" || fail "${dir}/openclaw.json not found"
    for name in "${PROFILED_FILES[@]}" avatar.png; do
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
    (restore_item "avatar.png" "${WORKSPACE_DIR}/avatars/${AVATAR_NAME}") || rc=1
    return "${rc}"
}

rollback_profile() {
    local requested="${1:-}"
    preflight
    if [[ -n "${requested}" ]]; then
        BACKUP_DIR="${requested}"
    else
        BACKUP_DIR="$(as_root find "${DATA_DIR}" -maxdepth 1 -type d -name "${BACKUP_PREFIX}*" | sort | tail -n 1)"
    fi
    [[ -n "${BACKUP_DIR}" ]] || fail "No backup found in ${DATA_DIR}"
    [[ "${BACKUP_DIR}" == "${DATA_DIR}/${BACKUP_PREFIX}"* ]] || fail "The backup must be a ${DATA_DIR}/${BACKUP_PREFIX}* directory"
    validate_backup "${BACKUP_DIR}"
    log_step "Stopping the gateway"
    stop_gateway
    ROLLBACK_WRITTEN=true
    as_root cp -a "${BACKUP_DIR}/openclaw.json" "${DATA_DIR}/openclaw.json"
    restore_workspace || fail "Could not restore every workspace file from ${BACKUP_DIR}"
    log_step "Starting the gateway"
    start_gateway
    wait_healthy || fail "The gateway did not become healthy; check 'sudo docker logs --tail 20 ${CONTAINER}'"
    ROLLBACK_WRITTEN=false
    log_result "Rolled back to ${BACKUP_DIR}"
}

main() {
    local command="apply"
    while (($# > 0)); do
        case "$1" in
        -h | --help)
            usage
            return 0
            ;;
        --no-guard)
            GUARD_STRICT=false
            shift
            ;;
        --avatar)
            (($# >= 2)) || {
                usage >&2
                return 2
            }
            AVATAR_SOURCE="$2"
            shift 2
            ;;
        apply | rollback)
            command="$1"
            shift
            break
            ;;
        *)
            usage >&2
            return 2
            ;;
        esac
    done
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
