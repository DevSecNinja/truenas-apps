#!/usr/bin/env bash
# Applies the Home Assistant agent profile (branding plus a read-only answer
# profile) to the OpenClaw gateway on svlnas, or rolls it back. Run it as the
# normal apps user from /mnt/vm-pool/apps; it uses sudo for ./data and Docker:
#   bash scripts/openclaw-ha-agent-profile.sh [--no-guard] [apply]
#   bash scripts/openclaw-ha-agent-profile.sh rollback [BACKUP_DIR]
#
# It only touches the identity, description and recommendedPrompts of the
# home-assistant agent, the avatar file in its workspace, and a managed block in
# the workspace AGENTS.md and SOUL.md. It never changes tool policies, models,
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
AVATAR_SOURCE="${ASSET_DIR}/home-assistant-logomark.png"
AVATAR_SHA256="78a2f4e5dc994f57ec5cfaaf4d516868b144f8e1733a4c665c66093e7cbe5a22"
START_MARK="<!-- truenas-apps:ha-profile:start -->"
END_MARK="<!-- truenas-apps:ha-profile:end -->"
BACKUP_PREFIX="ha-agent-profile-backup-"
PROFILED_FILES=(AGENTS.md SOUL.md IDENTITY.md)
# Paths the profile must not change. They are compared before and after the write.
GUARD_PATHS=(agents.entries.main agents.entries.home-assistant.tools agents.defaults tools bindings)
# \ud83c\udfe0 is the house emoji, escaped so the script stays ASCII.
CONFIG_BATCH='[{"path":"agents.entries.home-assistant.identity","value":{"name":"Home Assistant","theme":"calm, precise, read-only","emoji":"\ud83c\udfe0","avatar":"avatars/home-assistant.png"}},{"path":"agents.entries.home-assistant.description","value":"Read-only home insights"},{"path":"agents.entries.home-assistant.recommendedPrompts","value":["Give me a current overview of my home","Which exposed sensors are unavailable?"]}]'

declare -a DOCKER=()
declare -a SUDO=()
IMAGE=""
TMP_DIR=""
BACKUP_DIR=""
GUARD_STRICT=true
GATEWAY_STOPPED=false
CONFIG_TOUCHED=false

if [[ -n "${OPENCLAW_PROFILE_SUDO+x}" ]]; then
    read -r -a SUDO <<<"${OPENCLAW_PROFILE_SUDO}"
elif ((EUID != 0)); then
    SUDO=(sudo)
fi

usage() {
    cat <<EOF
Usage: bash scripts/openclaw-ha-agent-profile.sh [--no-guard] [apply]
       bash scripts/openclaw-ha-agent-profile.sh rollback [BACKUP_DIR]

apply     Back up openclaw.json and the workspace files, install the avatar and
          the managed AGENTS.md and SOUL.md blocks, stop the gateway, set the
          identity, description and recommendedPrompts of the home-assistant
          agent offline, start the gateway and wait for it to be healthy.
rollback  Stop the gateway, restore the backup (the newest one unless
          BACKUP_DIR is given), start the gateway and wait for it to be healthy.
          Restoring openclaw.json also reverts any other change made since.

--no-guard  Report, instead of failing on, a difference in the settings that
            the profile must not change.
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
    docker_cmd start "${CONTAINER}" >/dev/null
    GATEWAY_STOPPED=false
}

stop_gateway() {
    docker_cmd stop "${CONTAINER}" >/dev/null
    GATEWAY_STOPPED=true
}

cleanup() {
    local status=$?
    if [[ "${status}" -ne 0 && "${GATEWAY_STOPPED}" == true ]]; then
        log_error "Failed while the gateway was stopped; recovering"
        if [[ "${CONFIG_TOUCHED}" == true && -n "${BACKUP_DIR}" ]]; then
            as_root cp -a "${BACKUP_DIR}/openclaw.json" "${DATA_DIR}/openclaw.json" || log_warn "Could not restore openclaw.json from ${BACKUP_DIR}"
        fi
        start_gateway || log_warn "Could not start the gateway; run 'sudo docker start ${CONTAINER}'"
        if wait_healthy; then
            log_hint "The gateway is healthy again with the pre-run configuration. The backup is in ${BACKUP_DIR:-n/a}."
        fi
    fi
    if [[ -n "${TMP_DIR}" ]]; then
        rm -rf "${TMP_DIR}"
    fi
    return "${status}"
}
trap cleanup EXIT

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
    local file actual
    for file in "${AVATAR_SOURCE}" "${ASSET_DIR}/profile-agents.txt" "${ASSET_DIR}/profile-soul.txt"; do
        [[ -f "${file}" ]] || fail "Missing ${file}"
    done
    actual="$(sha256sum "${AVATAR_SOURCE}" | awk '{print $1}')"
    [[ "${actual}" == "${AVATAR_SHA256}" ]] || fail "The avatar checksum does not match the official asset"
    check_docker
    IMAGE="$(docker_cmd inspect --format '{{.Config.Image}}' "${CONTAINER}" 2>/dev/null)" || fail "Container '${CONTAINER}' does not exist"
    [[ -n "${IMAGE}" ]] || fail "Cannot read the image of '${CONTAINER}'"
    as_root test -f "${DATA_DIR}/openclaw.json" || fail "${DATA_DIR}/openclaw.json not found"
    as_root test -d "${WORKSPACE_DIR}" || fail "${WORKSPACE_DIR} not found; create the home-assistant agent first"
    TMP_DIR="$(mktemp -d)"
    take_lock
}

backup_item() {
    local source="$1" name="$2"
    if as_root test -f "${source}"; then
        as_root cp -a "${source}" "${BACKUP_DIR}/${name}"
    else
        as_root touch "${BACKUP_DIR}/${name}.absent"
    fi
}

make_backup() {
    local file
    BACKUP_DIR="${DATA_DIR}/${BACKUP_PREFIX}$(date +%Y%m%d-%H%M%S)-$$"
    as_root mkdir -m 0700 "${BACKUP_DIR}"
    as_root cp -a "${DATA_DIR}/openclaw.json" "${BACKUP_DIR}/openclaw.json"
    for file in "${PROFILED_FILES[@]}"; do
        backup_item "${WORKSPACE_DIR}/${file}" "${file}"
    done
    backup_item "${WORKSPACE_DIR}/avatars/${AVATAR_NAME}" "avatar.png"
    log_info "Backup written to ${BACKUP_DIR}"
    if as_root test -f "${WORKSPACE_DIR}/BOOTSTRAP.md"; then
        log_warn "${WORKSPACE_DIR}/BOOTSTRAP.md exists; the agent has no file tools to finish it, and it is left untouched"
    fi
}

install_managed_block() {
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
    as_root install -o "${OWNER_UID}" -g "${OWNER_GID}" -m "${mode}" "${updated}" "${target}"
}

install_profile() {
    as_root install -d -o "${OWNER_UID}" -g "${OWNER_GID}" -m 0755 "${WORKSPACE_DIR}/avatars"
    as_root install -o "${OWNER_UID}" -g "${OWNER_GID}" -m 0644 "${AVATAR_SOURCE}" "${WORKSPACE_DIR}/avatars/${AVATAR_NAME}"
    install_managed_block AGENTS.md "${ASSET_DIR}/profile-agents.txt"
    install_managed_block SOUL.md "${ASSET_DIR}/profile-soul.txt"
    log_info "Installed the avatar and the AGENTS.md and SOUL.md blocks in ${WORKSPACE_DIR}"
}

snapshot() {
    local output="$1" path rc
    : >"${output}"
    for path in "${GUARD_PATHS[@]}"; do
        rc=0
        printf '## %s\n' "${path}" >>"${output}"
        offline config get "${path}" --json >>"${output}" 2>/dev/null || rc=$?
        printf 'rc=%s\n' "${rc}" >>"${output}"
    done
}

compare_snapshots() {
    if diff -u "${TMP_DIR}/before" "${TMP_DIR}/after" >"${TMP_DIR}/guard.diff"; then
        log_info "Tool policies, models, defaults and bindings are unchanged"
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
    make_backup
    install_profile
    log_step "Stopping the gateway"
    stop_gateway
    snapshot "${TMP_DIR}/before"
    CONFIG_TOUCHED=true
    offline config set --batch-json "${CONFIG_BATCH}"
    snapshot "${TMP_DIR}/after"
    compare_snapshots
    show_result
    log_step "Starting the gateway"
    start_gateway
    wait_healthy || fail "The gateway did not become healthy; check 'sudo docker logs --tail 20 ${CONTAINER}'"
    log_result "Profile applied. Backup: ${BACKUP_DIR}"
    log_hint "Open the Control UI, start a new chat with the Home Assistant agent and check the name, avatar, description and starter prompts."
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

rollback_profile() {
    local requested="${1:-}" file
    preflight
    if [[ -n "${requested}" ]]; then
        BACKUP_DIR="${requested}"
    else
        BACKUP_DIR="$(as_root find "${DATA_DIR}" -maxdepth 1 -type d -name "${BACKUP_PREFIX}*" | sort | tail -n 1)"
    fi
    [[ -n "${BACKUP_DIR}" ]] || fail "No backup found in ${DATA_DIR}"
    [[ "${BACKUP_DIR}" == "${DATA_DIR}/${BACKUP_PREFIX}"* ]] || fail "The backup must be a ${DATA_DIR}/${BACKUP_PREFIX}* directory"
    as_root test -f "${BACKUP_DIR}/openclaw.json" || fail "${BACKUP_DIR}/openclaw.json not found"
    log_step "Stopping the gateway"
    stop_gateway
    as_root cp -a "${BACKUP_DIR}/openclaw.json" "${DATA_DIR}/openclaw.json"
    for file in "${PROFILED_FILES[@]}"; do
        restore_item "${file}" "${WORKSPACE_DIR}/${file}"
    done
    restore_item "avatar.png" "${WORKSPACE_DIR}/avatars/${AVATAR_NAME}"
    log_step "Starting the gateway"
    start_gateway
    wait_healthy || fail "The gateway did not become healthy; check 'sudo docker logs --tail 20 ${CONTAINER}'"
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
