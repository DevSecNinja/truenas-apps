#!/bin/bash
# Destroy one TrueNAS app and its data, with per-item confirmation.
# Run as the deployment user (not root); host commands are run through sudo:
#   bash scripts/truenas-destroy-app.sh [--dry-run] [--purge] <app>
#
# Default (wipe): stop the app, snapshot its dataset and wipe ./data. The
# dataset, TrueNAS Custom App and service account stay so the app can be
# redeployed immediately. --purge additionally removes the Custom App, the
# dataset, the svc-app-<app> user/group and any extra_accounts of the app.
set -euo pipefail

_DESTROY_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib/log.sh disable=SC1091
. "${_DESTROY_SCRIPT_DIR}/lib/log.sh"
# shellcheck source=lib/deployment-lock.sh disable=SC1091
. "${_DESTROY_SCRIPT_DIR}/lib/deployment-lock.sh"
# shellcheck source=lib/app-registry.sh disable=SC1091
. "${_DESTROY_SCRIPT_DIR}/lib/app-registry.sh"
# shellcheck disable=SC2034
LOG_TAG="destroy-app"

BASE_DIR="$(cd "${_DESTROY_SCRIPT_DIR}/.." && pwd -P)"
SUDO="sudo"
ADMIN_USER="${TRUENAS_ADMIN_USER:-truenas_admin}"
DESTROY_WAIT_TIMEOUT="${DESTROY_WAIT_TIMEOUT:-900}"
BACKUP_MAX_AGE_MINUTES=2880

# Apps whose removal would break the whole environment.
PROTECTED_APPS=(traefik adguard gatus pocket-id _bootstrap shared)

DRY_RUN=0
PURGE=0
INCLUDE_BACKUPS=0
RECURSIVE=0
REMOVE_IMAGES=0
ALLOW_PROTECTED=0
ACCEPT_DATA_LOSS=0
SKIP_BACKUP_CHECK=0
APP=""

PLAN_KEYS=()
declare -A ITEM_LABEL=() ITEM_DETAIL=() ITEM_CMD=() ITEM_REQUIRES=() ITEM_TYPED=() ITEM_STATUS=()
# Items for extra accounts share one handler; ITEM_ARG carries the API ID.
declare -A ITEM_HANDLER=() ITEM_ARG=()

usage() {
    cat <<EOF
Usage: bash scripts/truenas-destroy-app.sh [options] <app>

Destroys an app and its data on TrueNAS. Run as the deployment user, not root.
Every item is listed first and confirmed individually; there is no bypass flag
and a TTY is required, except for --dry-run.

Default (wipe): stop and remove the app's containers and networks, snapshot its
dataset, then wipe ./data. The dataset, Custom App and service account stay.

Options:
  --dry-run            List every item and command; change nothing
  --purge              Also delete the Custom App, dataset and the app's svc-app
                       users/groups, including its extra_accounts
                       (requires --accept-data-loss; no snapshot can survive)
  --accept-data-loss   Acknowledge that --purge permanently destroys the dataset
  --recursive          With --purge, also destroy child datasets and snapshots
  --include-backups    With the default wipe, also wipe ./backups
  --remove-images      Also remove images used only by this app's containers
  --skip-backup-check  With --purge, skip the 48-hour db-backup freshness check
  --allow-protected    Allow infrastructure apps (${PROTECTED_APPS[*]})
  -h, --help           Show this help

Environment:
  TRUENAS_ADMIN_USER     Administrative user in app groups (default: truenas_admin)
  DESTROY_WAIT_TIMEOUT   Seconds to wait for a running backup (default: 900)

Exit codes: 0 done, 1 refused or failed, 2 only partially applied (declined items).
EOF
}

fail() {
    log_error "$1"
    exit 1
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --purge) PURGE=1 ;;
        --accept-data-loss) ACCEPT_DATA_LOSS=1 ;;
        --recursive) RECURSIVE=1 ;;
        --include-backups) INCLUDE_BACKUPS=1 ;;
        --remove-images) REMOVE_IMAGES=1 ;;
        --skip-backup-check) SKIP_BACKUP_CHECK=1 ;;
        --allow-protected) ALLOW_PROTECTED=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        -*)
            usage >&2
            fail "Unknown option: $1"
            ;;
        *)
            [ -z "${APP}" ] || fail "Only one app can be destroyed at a time"
            APP="$1"
            ;;
        esac
        shift
    done

    [ -n "${APP}" ] || {
        usage >&2
        fail "Missing app name"
    }
    if [ "${PURGE}" -eq 1 ] && [ "${ACCEPT_DATA_LOSS}" -ne 1 ] && [ "${DRY_RUN}" -ne 1 ]; then
        fail "--purge permanently destroys the dataset; add --accept-data-loss to proceed"
    fi
    if [ "${RECURSIVE}" -eq 1 ] && [ "${PURGE}" -ne 1 ]; then
        fail "--recursive only applies to --purge"
    fi
}

check_user() {
    # shellcheck disable=SC2312  # id -u always succeeds
    [ "$(id -u)" -ne 0 ] || fail "Run as the deployment user, not root (host commands use sudo)"
}

is_interactive() {
    [ -t 0 ] && [ -t 1 ]
}

check_prerequisites() {
    local command
    for command in docker git jq find readlink midclt zfs flock; do
        command -v "${command}" >/dev/null 2>&1 || fail "Required command not found: ${command}"
    done
    [[ "${DESTROY_WAIT_TIMEOUT}" =~ ^[1-9][0-9]{0,4}$ ]] ||
        fail "DESTROY_WAIT_TIMEOUT must be a positive integer of at most five digits"
    if [ -n "${SUDO}" ]; then
        command -v "${SUDO}" >/dev/null 2>&1 || fail "Required command not found: ${SUDO}"
        ${SUDO} -v || fail "sudo access is required"
    fi
}

check_protected() {
    local protected
    for protected in "${PROTECTED_APPS[@]}"; do
        if [ "${APP}" = "${protected}" ] && [ "${ALLOW_PROTECTED}" -ne 1 ]; then
            fail "${APP} is an infrastructure app; destroying it needs --allow-protected"
        fi
    done
    warn_pocket_id
}

# A fresh Pocket ID instance lets the first client that reaches /setup claim the
# administrator, so scheduled deployments must stay paused until it is claimed.
warn_pocket_id() {
    [ "${APP}" = pocket-id ] || return 0
    log_warn "Wiping Pocket ID reopens unauthenticated first-administrator setup on redeploy. Pause scheduled deployments (cron dccd) until you can claim the intended administrator at /setup immediately after redeploying."
}

load_app_config() {
    local config_file="${BASE_DIR}/truenas-apps.json"
    local app_config

    [[ "${APP}" =~ ^[a-z][a-z0-9-]*$ ]] || fail "Invalid app name: ${APP}"
    [ -f "${config_file}" ] || fail "TrueNAS app manifest not found: ${config_file}"
    jq -e --arg app "${APP}" '.apps | has($app)' "${config_file}" >/dev/null 2>&1 ||
        fail "Unsupported app: ${APP} (not in truenas-apps.json)"
    app_config="$(jq -cer --arg app "${APP}" '.apps[$app] | select(type == "object")' "${config_file}")" ||
        fail "Unable to read ${APP} from ${config_file}"
    ACCOUNT_NAME="$(jq -er '.account_name | select(type == "string")' <<<"${app_config}")" ||
        fail "Invalid account_name for ${APP}"
    ACCOUNT_ID="$(jq -er '.account_id | select(type == "number" and floor == .)' <<<"${app_config}")" ||
        fail "Invalid account_id for ${APP}"
    ADMIN_GROUP_MEMBER="$(jq -er '.admin_group_member | select(type == "boolean") | tostring' <<<"${app_config}")" ||
        fail "Invalid admin_group_member for ${APP}"
    [ "${ACCOUNT_NAME}" = "svc-app-${APP}" ] || fail "Invalid account_name for ${APP}: expected svc-app-${APP}"
    load_extra_accounts "${APP}" "${app_config}" "${ACCOUNT_NAME}" "${ACCOUNT_ID}"

    APP_DIR="${BASE_DIR}/services/${APP}"
    PROJECT="ix-${APP}"
    MODE="wipe"
    if [ "${PURGE}" -eq 1 ]; then
        MODE="purge"
    fi
}

host_query() {
    ${SUDO} "$@"
}

inspect_containers() {
    local filter="label=com.docker.compose.project=${PROJECT}" listing
    listing="$(host_query docker ps -a --filter "${filter}" --format '{{.Names}}')" ||
        fail "Unable to list containers for ${PROJECT}"
    CONTAINERS="$(sort <<<"${listing}")"
    listing="$(host_query docker network ls --filter "${filter}" --format '{{.Name}}')" ||
        fail "Unable to list networks for ${PROJECT}"
    NETWORKS="$(sort <<<"${listing}")"
    IMAGES=""
    if [ "${REMOVE_IMAGES}" -eq 1 ]; then
        listing="$(host_query docker ps -a --filter "${filter}" --format '{{.Image}}')" ||
            fail "Unable to list images for ${PROJECT}"
        IMAGES="$(sort -u <<<"${listing}")"
    fi
}

inspect_dataset() {
    local datasets name mountpoint mounted listing

    [ -d "${APP_DIR}" ] || fail "Service directory not found: ${APP_DIR}"
    [ ! -L "${APP_DIR}" ] && [ "$(readlink -f "${APP_DIR}")" = "${APP_DIR}" ] ||
        fail "The service directory must not be a symlink: ${APP_DIR}"

    # A shell inside the dataset keeps it busy, so zfs destroy would fail after
    # the Custom App was already deleted.
    if [ "${MODE}" = purge ]; then
        case "$(pwd -P)/" in
        "${APP_DIR}/"*) fail "The current directory is inside ${APP_DIR}; cd elsewhere (for example cd /mnt/vm-pool/apps) and rerun" ;;
        *) ;;
        esac
    fi

    datasets="$(host_query zfs list -H -o name,mountpoint,mounted)" ||
        fail "Unable to list ZFS datasets"
    DATASET=""
    while IFS=$'\t' read -r name mountpoint mounted; do
        if [ "${mountpoint}" = "${APP_DIR}" ] && [ "${mounted}" = yes ]; then
            [ -z "${DATASET}" ] || fail "Multiple datasets report ${APP_DIR} as their mountpoint"
            DATASET="${name}"
        fi
    done <<<"${datasets}"
    [ -n "${DATASET}" ] ||
        fail "No dedicated ZFS dataset is mounted at ${APP_DIR}; refusing to touch a shared parent"

    # A foreign dataset mounted below the app (for example at ./data) would be
    # wiped without being covered by this app's snapshot.
    while IFS=$'\t' read -r name mountpoint mounted; do
        if [ "${mounted}" = yes ] && [[ "${mountpoint}" == "${APP_DIR}/"* ]] &&
            [[ "${name}" != "${DATASET}/"* ]]; then
            fail "Nested mount ${mountpoint} (${name}) is not a child of ${DATASET}; refusing"
        fi
    done <<<"${datasets}"

    DATASET_USED="$(host_query zfs list -H -o used "${DATASET}")" ||
        fail "Unable to read the size of ${DATASET}"
    listing="$(host_query zfs list -H -o name -r "${DATASET}")" ||
        fail "Unable to list child datasets of ${DATASET}"
    CHILDREN="$(grep -vxF "${DATASET}" <<<"${listing}" || true)"
    SNAPSHOTS="$(host_query zfs list -H -t snapshot -o name -r "${DATASET}")" ||
        fail "Unable to list snapshots of ${DATASET}"
}

count_entries() {
    local directory="$1"
    if [ -d "${directory}" ]; then
        host_query find "${directory}" -mindepth 1 -xdev | wc -l | tr -d ' '
    else
        printf '0'
    fi
}

# Refuse state directories that are symlinks or live on another filesystem.
check_state_directory() {
    local directory="$1"
    if [ -L "${directory}" ]; then
        fail "${directory} is a symlink; refusing to treat it as app state"
    fi
    if [ -d "${directory}" ] &&
        [ "$(stat -c %d "${directory}")" != "$(stat -c %d "${APP_DIR}")" ]; then
        fail "${directory} is on a different filesystem than ${APP_DIR}; refusing"
    fi
}

inspect_state() {
    DATA_DIR="${APP_DIR}/data"
    BACKUPS_DIR="${APP_DIR}/backups"
    if [ "${MODE}" = wipe ]; then
        check_state_directory "${DATA_DIR}"
        if [ "${INCLUDE_BACKUPS}" -eq 1 ]; then
            check_state_directory "${BACKUPS_DIR}"
        fi
    fi
    DATA_COUNT="$(count_entries "${DATA_DIR}")"
    BACKUPS_COUNT="$(count_entries "${BACKUPS_DIR}")"
}

inspect_accounts() {
    local app_json user_json group_json admin_json

    CUSTOM_APP_EXISTS=0
    app_json="$(host_query midclt call app.query "[[\"id\",\"=\",\"${APP}\"]]")"
    if jq -e 'length > 0' <<<"${app_json}" >/dev/null; then
        CUSTOM_APP_EXISTS=1
    fi

    USER_API_ID=""
    user_json="$(host_query midclt call user.query "[[\"username\",\"=\",\"${ACCOUNT_NAME}\"],[\"local\",\"=\",true]]")"
    if jq -e 'length > 0' <<<"${user_json}" >/dev/null; then
        [ "$(jq -r '.[0].uid' <<<"${user_json}")" = "${ACCOUNT_ID}" ] ||
            fail "User ${ACCOUNT_NAME} does not have UID ${ACCOUNT_ID}; refusing to delete it"
        USER_API_ID="$(jq -r '.[0].id' <<<"${user_json}")"
    fi

    GROUP_API_ID=""
    group_json="$(host_query midclt call group.query "[[\"name\",\"=\",\"${ACCOUNT_NAME}\"],[\"local\",\"=\",true]]")"
    if jq -e 'length > 0' <<<"${group_json}" >/dev/null; then
        [ "$(jq -r '.[0].gid' <<<"${group_json}")" = "${ACCOUNT_ID}" ] ||
            fail "Group ${ACCOUNT_NAME} does not have GID ${ACCOUNT_ID}; refusing to delete it"
        GROUP_API_ID="$(jq -r '.[0].id' <<<"${group_json}")"
    fi

    inspect_extra_accounts

    ADMIN_API_ID=""
    if [ "${ADMIN_GROUP_MEMBER}" = true ] && [ -n "${GROUP_API_ID}" ]; then
        admin_json="$(host_query midclt call user.query "[[\"username\",\"=\",\"${ADMIN_USER}\"],[\"local\",\"=\",true]]")"
        if jq -e --argjson gid "${GROUP_API_ID}" 'length > 0 and (.[0].groups | index($gid) != null)' \
            <<<"${admin_json}" >/dev/null; then
            ADMIN_API_ID="$(jq -r '.[0].id' <<<"${admin_json}")"
        fi
    fi
}

# Each extra account must match its registry ID before it can be deleted.
inspect_extra_accounts() {
    local index name id user_json group_json

    EXTRA_USER_API_IDS=()
    EXTRA_GROUP_API_IDS=()
    for index in "${!EXTRA_ACCOUNT_NAMES[@]}"; do
        name="${EXTRA_ACCOUNT_NAMES[${index}]}"
        id="${EXTRA_ACCOUNT_IDS[${index}]}"
        EXTRA_USER_API_IDS[index]=""
        EXTRA_GROUP_API_IDS[index]=""

        user_json="$(host_query midclt call user.query "[[\"username\",\"=\",\"${name}\"],[\"local\",\"=\",true]]")"
        if jq -e 'length > 0' <<<"${user_json}" >/dev/null; then
            [ "$(jq -r '.[0].uid' <<<"${user_json}")" = "${id}" ] ||
                fail "User ${name} does not have UID ${id}; refusing to delete it"
            EXTRA_USER_API_IDS[index]="$(jq -r '.[0].id' <<<"${user_json}")"
        fi

        group_json="$(host_query midclt call group.query "[[\"name\",\"=\",\"${name}\"],[\"local\",\"=\",true]]")"
        if jq -e 'length > 0' <<<"${group_json}" >/dev/null; then
            [ "$(jq -r '.[0].gid' <<<"${group_json}")" = "${id}" ] ||
                fail "Group ${name} does not have GID ${id}; refusing to delete it"
            EXTRA_GROUP_API_IDS[index]="$(jq -r '.[0].id' <<<"${group_json}")"
        fi
    done
}

backup_is_fresh() {
    local prefix="${1:-}" file
    # A completed dump is a non-empty, recent artifact with a non-empty SHA1
    # sidecar (DEFAULT_CHECKSUM=SHA1); empty or partial output does not count.
    # An optional prefix restricts the match to one job's engine (<type>_...).
    while IFS= read -r -d '' file; do
        case "${file}" in *.sha1 | *.log | *.tmp | *.part) continue ;; *) ;; esac
        case "${file##*/}" in "${prefix}"*) ;; *) continue ;; esac
        if host_query test -s "${file}.sha1"; then
            return 0
        fi
    done < <(host_query find "${APP_DIR}/backups/db-backup" -type f -size +0 -mmin "-${BACKUP_MAX_AGE_MINUTES}" -print0 2>/dev/null)
    return 1
}

# Dump file prefix (<type>_) of one declared backup job, from its DBnn_TYPE.
backup_job_prefix() {
    local job="$1" type
    type="$(sed -n -E "s/^[[:space:]-]*DB${job}_TYPE[:=][[:space:]]*['\"]?([A-Za-z0-9_]+).*/\1/p" "${APP_DIR}/compose.yaml" | head -n1)"
    case "${type}" in
    mariadb) type="mysql" ;;
    postgres | postgresql) type="pgsql" ;;
    *) ;;
    esac
    printf '%s' "${type}"
}

check_backup_freshness() {
    local jobs job prefix
    [ "${SKIP_BACKUP_CHECK}" -ne 1 ] || return 0
    [ -f "${APP_DIR}/compose.yaml" ] ||
        fail "${APP_DIR}/compose.yaml is missing, so database backups cannot be classified; verify a fresh backup and add --skip-backup-check"
    grep -q -- '-db-backup' "${APP_DIR}/compose.yaml" || return 0

    # Every job declared in dccd.backup-jobs needs its own fresh dump.
    jobs="$(sed -n -E "s/.*dccd\.backup-jobs=['\"]?([0-9A-Za-z,]+).*/\1/p" "${APP_DIR}/compose.yaml" | head -n1 | tr ',' ' ')"
    if [ -z "${jobs}" ]; then
        backup_is_fresh ||
            fail "No completed db-backup dump (non-empty, with a SHA1 sidecar) newer than 48 hours in ${APP_DIR}/backups/db-backup; run a backup or add --skip-backup-check"
        return 0
    fi
    for job in ${jobs}; do
        prefix="$(backup_job_prefix "${job}")"
        [ -n "${prefix}" ] ||
            fail "Cannot determine the DB${job}_TYPE of backup job ${job} in ${APP_DIR}/compose.yaml; verify the backups and add --skip-backup-check"
        backup_is_fresh "${prefix}_" ||
            fail "No completed ${prefix} dump for backup job ${job} (non-empty, with a SHA1 sidecar) newer than 48 hours in ${APP_DIR}/backups/db-backup; run a backup or add --skip-backup-check"
    done
}

enforce_guardrails() {
    if [ "${MODE}" = purge ]; then
        if [ -n "${CHILDREN}" ] || [ -n "${SNAPSHOTS}" ]; then
            if [ "${RECURSIVE}" -ne 1 ]; then
                log_error "${DATASET} has child datasets or snapshots (including recovery points and backups):"
                printf '%s\n' "${CHILDREN}" "${SNAPSHOTS}" | sed '/^$/d' >&2
                fail "Refusing to destroy them; add --recursive after reviewing the list"
            fi
        fi
        check_backup_freshness
    elif [ -n "${CHILDREN}" ]; then
        log_error "${DATASET} has child datasets, so a wipe cannot be scoped safely:"
        printf '%s\n' "${CHILDREN}" >&2
        fail "Handle child datasets manually or use --purge --recursive"
    fi
}

add_item() {
    local key="$1"
    PLAN_KEYS+=("${key}")
    ITEM_LABEL["${key}"]="$2"
    ITEM_DETAIL["${key}"]="$3"
    ITEM_CMD["${key}"]="$4"
    ITEM_REQUIRES["${key}"]="${5:-}"
    ITEM_TYPED["${key}"]="${6:-}"
}

join_lines() {
    local joined
    joined="$(printf '%s' "$1" | tr '\n' ' ')"
    joined="${joined% }"
    printf '%s' "${joined:-none}"
}

build_plan() {
    local recursive_flag="" detail
    SNAPSHOT="${DATASET}@pre-destroy-$(date -u +%Y%m%dT%H%M%SZ)-$$"

    if [ -n "${CONTAINERS}" ] || [ -n "${NETWORKS}" ]; then
        add_item containers "Stop and remove project ${PROJECT}" \
            "containers: $(join_lines "${CONTAINERS}"); networks: $(join_lines "${NETWORKS}")" \
            "bash scripts/dccd.sh -d ${BASE_DIR} -t -R ${APP}" ""
    fi

    if [ "${MODE}" = wipe ]; then
        add_item snapshot "Create safety snapshot (kept; not removed)" \
            "${SNAPSHOT}" \
            "zfs snapshot -o org.truenas-apps:destroy-app=${APP} ${SNAPSHOT}" "containers"
        if [ "${DATA_COUNT}" -gt 0 ]; then
            add_item data "Wipe ${DATA_DIR} contents" \
                "${DATA_COUNT} entries; the directory, ./config and the dataset are kept" \
                "find ${DATA_DIR} -mindepth 1 -xdev -delete" "containers snapshot"
        fi
        if [ "${INCLUDE_BACKUPS}" -eq 1 ] && [ "${BACKUPS_COUNT}" -gt 0 ]; then
            add_item backups "Wipe ${BACKUPS_DIR} contents" \
                "${BACKUPS_COUNT} entries, including local db-backup dumps" \
                "find ${BACKUPS_DIR} -mindepth 1 -xdev -delete" "containers snapshot"
        fi
    else
        if [ "${RECURSIVE}" -eq 1 ]; then
            recursive_flag="-r "
        fi
        if [ "${CUSTOM_APP_EXISTS}" -eq 1 ]; then
            add_item custom_app "Delete TrueNAS Custom App ${APP}" \
                "registration only; images and volumes are not selected" \
                "midclt call --job app.delete ${APP} {remove_images:false,remove_ix_volumes:false}" "containers"
        fi
        detail="${DATASET} (${DATASET_USED} used, includes ./data, ./backups and the tracked service files)"
        if [ -n "${CHILDREN}${SNAPSHOTS}" ]; then
            detail="${detail}; also destroys children: $(join_lines "${CHILDREN}") snapshots: $(join_lines "${SNAPSHOTS}")"
        fi
        if [ -n "${ADMIN_API_ID}${USER_API_ID}${GROUP_API_ID}${EXTRA_USER_API_IDS[*]}${EXTRA_GROUP_API_IDS[*]}" ]; then
            detail="${detail}. Afterwards this helper cannot be rerun for ${APP}; if a later account step is declined or fails, remove the remaining admin membership, user and group manually"
        fi
        add_item dataset "Destroy dataset ${DATASET}" "${detail}" \
            "zfs destroy ${recursive_flag}${DATASET}; then git checkout -- services/${APP}" \
            "containers custom_app" "${DATASET}"
        if [ -n "${ADMIN_API_ID}" ]; then
            add_item admin_membership "Remove ${ADMIN_USER} from group ${ACCOUNT_NAME}" \
                "auxiliary group membership" "midclt call user.update ${ADMIN_API_ID} {groups:...}" "dataset"
        fi
        if [ -n "${USER_API_ID}" ]; then
            add_item account "Delete user ${ACCOUNT_NAME}" "UID ${ACCOUNT_ID}; record it in the retained reservations (docs/INFRASTRUCTURE.md) and never reuse it" \
                "midclt call user.delete ${USER_API_ID} {delete_group:false}" "dataset admin_membership" "${ACCOUNT_NAME}"
        fi
        if [ -n "${GROUP_API_ID}" ]; then
            add_item group "Delete group ${ACCOUNT_NAME}" "GID ${ACCOUNT_ID}; record it in the retained reservations (docs/INFRASTRUCTURE.md) and never reuse it" \
                "midclt call group.delete ${GROUP_API_ID} {delete_users:false}" "dataset admin_membership account"
        fi
        plan_extra_accounts
    fi

    if [ "${REMOVE_IMAGES}" -eq 1 ] && [ -n "${IMAGES}" ]; then
        add_item images "Remove images used by the app" \
            "$(join_lines "${IMAGES}"); only if no other container uses them" \
            "docker rmi <image>" "containers"
    fi
}

plan_extra_accounts() {
    local index number name id user_key group_key

    for index in "${!EXTRA_ACCOUNT_NAMES[@]}"; do
        number=$((index + 1))
        name="${EXTRA_ACCOUNT_NAMES[${index}]}"
        id="${EXTRA_ACCOUNT_IDS[${index}]}"
        user_key="extra_account_${number}"
        group_key="extra_group_${number}"
        if [ -n "${EXTRA_USER_API_IDS[${index}]}" ]; then
            add_item "${user_key}" "Delete user ${name}" "UID ${id}; record it in the retained reservations (docs/INFRASTRUCTURE.md) and never reuse it" \
                "midclt call user.delete ${EXTRA_USER_API_IDS[${index}]} {delete_group:false}" "dataset" "${name}"
            ITEM_HANDLER["${user_key}"]=account
            ITEM_ARG["${user_key}"]="${EXTRA_USER_API_IDS[${index}]}"
        fi
        if [ -n "${EXTRA_GROUP_API_IDS[${index}]}" ]; then
            add_item "${group_key}" "Delete group ${name}" "GID ${id}; record it in the retained reservations (docs/INFRASTRUCTURE.md) and never reuse it" \
                "midclt call group.delete ${EXTRA_GROUP_API_IDS[${index}]} {delete_users:false}" "dataset ${user_key}"
            ITEM_HANDLER["${group_key}"]=group
            ITEM_ARG["${group_key}"]="${EXTRA_GROUP_API_IDS[${index}]}"
        fi
    done
}

print_plan() {
    local index=1 key heading="Plan"
    if [ "${DRY_RUN}" -eq 1 ]; then
        heading="DRY RUN plan"
    fi
    printf '\n%s for %s (%s)\n' "${heading}" "${APP}" "${MODE}"
    if [ "${#PLAN_KEYS[@]}" -eq 0 ]; then
        printf '  Nothing to do.\n'
        return
    fi
    for key in "${PLAN_KEYS[@]}"; do
        printf '\n  [%s] %s: %s\n' "${index}" "${key}" "${ITEM_LABEL[${key}]}"
        printf '      %s\n' "${ITEM_DETAIL[${key}]}"
        printf '      $ %s\n' "${ITEM_CMD[${key}]}"
        index=$((index + 1))
    done
    printf '\n'
}

# Reads into ANSWER without a subshell so EOF aborts the whole run (fail closed).
read_answer() {
    ANSWER=""
    IFS= read -r ANSWER || fail "Input closed; later steps were not run"
}

confirm_app_name() {
    printf 'Type the app name (%s) to start, anything else aborts: ' "${APP}" >&2
    read_answer
    [ "${ANSWER}" = "${APP}" ] || fail "Confirmation did not match; nothing was changed"
}

confirm_item() {
    local key="$1" typed="${ITEM_TYPED[$1]:-}"
    printf '\n[%s] %s\n    %s\n' "${key}" "${ITEM_LABEL[${key}]}" "${ITEM_DETAIL[${key}]}" >&2
    if [ -n "${typed}" ]; then
        printf '    Type "%s" to confirm, anything else skips: ' "${typed}" >&2
        read_answer
        [ "${ANSWER}" = "${typed}" ]
    else
        printf '    Proceed? [y/N]: ' >&2
        read_answer
        [ "${ANSWER}" = y ] || [ "${ANSWER}" = Y ]
    fi
}

run_dccd_remove() {
    bash "${BASE_DIR}/scripts/dccd.sh" -d "${BASE_DIR}" -t -R "${APP}"
}

wait_for_backups() {
    local deadline=$((SECONDS + DESTROY_WAIT_TIMEOUT)) ids id service state
    ids="$(host_query docker ps -q --filter "label=com.docker.compose.project=${PROJECT}")" ||
        fail "Unable to list running containers for ${PROJECT}"
    for id in ${ids}; do
        service="$(host_query docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}}' "${id}")" ||
            fail "Unable to inspect container ${id}"
        [[ "${service}" == *-db-backup ]] || continue
        while :; do
            state="$(host_query docker inspect --format '{{.State.Status}}' "${id}")" ||
                fail "Unable to read the state of backup ${service}; not removing the containers"
            [[ "${state}" == running || "${state}" == restarting ]] || break
            ((SECONDS < deadline)) || fail "Backup ${service} is still active; retry when it finishes"
            sleep 2
        done
    done
}

safe_directory() {
    [ -d "$1" ] && [ ! -L "$1" ] && [ "$(readlink -f "$1")" = "$1" ] &&
        [[ "$1" == "${APP_DIR}/"* ]] &&
        [ "$(stat -c %d "$1")" = "$(stat -c %d "${APP_DIR}")" ]
}

wipe_directory() {
    safe_directory "$1" || {
        log_error "Refusing to wipe unexpected path: $1"
        return 1
    }
    host_query find "$1" -mindepth 1 -xdev -delete
}

# Handlers run inside an `if`, where errexit is off: every command that can
# fail must return explicitly so a failure is never masked by a later success.
item_containers() {
    local remaining networks
    wait_for_backups
    run_dccd_remove || {
        log_error "Container removal failed"
        return 1
    }
    remaining="$(host_query docker ps -aq --filter "label=com.docker.compose.project=${PROJECT}")" || {
        log_error "Unable to verify that the containers of ${PROJECT} are gone"
        return 1
    }
    [ -z "${remaining}" ] || {
        log_error "Containers still exist for ${PROJECT}"
        return 1
    }
    networks="$(host_query docker network ls -q --filter "label=com.docker.compose.project=${PROJECT}")" || {
        log_error "Unable to verify that the networks of ${PROJECT} are gone"
        return 1
    }
    if [ -n "${networks}" ]; then
        if [ "${MODE}" = wipe ]; then
            log_warn "A project network remains while Traefik still declares it external; keep it for the redeploy with dccd-app ${APP}"
        else
            log_warn "A project network remains while Traefik still declares it external; remove its Traefik attachment through the retirement process, then remove the network manually"
        fi
    fi
}

item_snapshot() {
    if ! host_query zfs snapshot \
        -o "org.truenas-apps:destroy-app=${APP}" \
        -o "org.truenas-apps:destroy-mode=${MODE}" "${SNAPSHOT}"; then
        log_error "Snapshot ${SNAPSHOT} failed; nothing was wiped"
        return 1
    fi
    log_hint "Snapshot kept. Remove it later with: sudo zfs destroy ${SNAPSHOT}"
}

item_data() { wipe_directory "${DATA_DIR}"; }
item_backups() { wipe_directory "${BACKUPS_DIR}"; }

item_custom_app() {
    host_query midclt call --job app.delete "${APP}" '{"remove_images":false,"remove_ix_volumes":false}'
}

item_dataset() {
    if [ "${RECURSIVE}" -eq 1 ]; then
        host_query zfs destroy -r "${DATASET}" || return 1
    else
        host_query zfs destroy "${DATASET}" || return 1
    fi
    # The tracked service files lived in the dataset; recreate them from Git.
    if ! git -C "${BASE_DIR}" checkout -- "services/${APP}"; then
        log_warn "Could not restore services/${APP}; run: git -C ${BASE_DIR} checkout -- services/${APP}"
    fi
}

item_admin_membership() {
    local admin_json groups
    # Re-read the membership so a change made while confirming is not reverted.
    admin_json="$(host_query midclt call user.query "[[\"username\",\"=\",\"${ADMIN_USER}\"],[\"local\",\"=\",true]]")" || return 1
    groups="$(jq -c --argjson gid "${GROUP_API_ID}" '.[0].groups - [$gid]' <<<"${admin_json}")" || return 1
    host_query midclt call user.update "${ADMIN_API_ID}" "$(jq -cn --argjson groups "${groups}" '{groups: $groups}')"
}

item_account() {
    host_query midclt call user.delete "${1:-${USER_API_ID}}" '{"delete_group":false}'
}

item_group() {
    host_query midclt call group.delete "${1:-${GROUP_API_ID}}" '{"delete_users":false}'
}

item_images() {
    local image users failed=0
    while IFS= read -r image; do
        [ -n "${image}" ] || continue
        users="$(host_query docker ps -aq --filter "ancestor=${image}")" || {
            log_error "Unable to check which containers use ${image}"
            failed=1
            continue
        }
        if [ -n "${users}" ]; then
            log_info "Keeping ${image}; another container uses it"
        elif ! host_query docker rmi "${image}" >/dev/null; then
            log_error "Could not remove image ${image}"
            failed=1
        fi
    done <<<"${IMAGES}"
    return "${failed}"
}

run_plan() {
    local key requirement unmet

    for key in "${PLAN_KEYS[@]}"; do
        unmet=""
        for requirement in ${ITEM_REQUIRES[${key}]}; do
            if [ -n "${ITEM_LABEL[${requirement}]+set}" ] && [ "${ITEM_STATUS[${requirement}]:-}" != "done" ]; then
                unmet="${requirement}"
                break
            fi
        done
        if [ -n "${unmet}" ]; then
            ITEM_STATUS["${key}"]="skipped (${unmet} not done)"
            continue
        fi

        if ! confirm_item "${key}"; then
            if [ "${key}" = containers ]; then
                fail "The app must be stopped first; nothing was changed"
            fi
            ITEM_STATUS["${key}"]="declined"
            continue
        fi

        log_step "${ITEM_LABEL[${key}]}"
        if "item_${ITEM_HANDLER[${key}]:-${key}}" ${ITEM_ARG[${key}]:+"${ITEM_ARG[${key}]}"}; then
            ITEM_STATUS["${key}"]="done"
        else
            ITEM_STATUS["${key}"]="failed"
            print_summary || true
            fail "Step ${key} failed; later steps were not run"
        fi
    done
}

print_summary() {
    local key partial=0
    printf '\nSummary for %s (%s):\n' "${APP}" "${MODE}"
    for key in "${PLAN_KEYS[@]}"; do
        printf '  %-20s %s\n' "${key}" "${ITEM_STATUS[${key}]:-not run}"
        [ "${ITEM_STATUS[${key}]:-}" = "done" ] || partial=1
    done
    return "${partial}"
}

print_followups() {
    log_hint "Repo-side config is never changed here. If the app is retired, follow the retire-docker-app skill for: services/${APP}/, Traefik network, DNS record, Gatus checks, SOPS secrets, truenas-apps.json and docs."
    if [ "${MODE}" = wipe ]; then
        log_hint "Redeploy a fresh instance with: dccd-app ${APP}"
    else
        log_hint "Re-onboarding needs truenas-prep-app.sh, a new Custom App and dccd-all (see docs/INFRASTRUCTURE.md)."
    fi
    warn_pocket_id
}

main() {
    local status=0

    parse_args "$@"
    check_protected
    check_user
    check_prerequisites
    load_app_config
    if [ "${DRY_RUN}" -ne 1 ]; then
        is_interactive || fail "Per-item confirmation needs a terminal; use --dry-run to review the plan"
        dccd_acquire_lock || exit $?
        # Any pending recovery blocks a destroy, even for the same app.
        dccd_check_maintenance || exit $?
    fi

    log_banner "Destroy ${APP} (${MODE})"
    inspect_containers
    inspect_dataset
    inspect_state
    inspect_accounts
    enforce_guardrails
    build_plan
    print_plan

    if [ "${DRY_RUN}" -eq 1 ]; then
        log_result "Dry run complete; nothing was changed"
        print_followups
        return 0
    fi
    [ "${#PLAN_KEYS[@]}" -gt 0 ] || {
        log_result "Nothing to destroy for ${APP}"
        return 0
    }

    confirm_app_name
    run_plan
    print_summary || status=2
    print_followups
    if [ "${status}" -eq 0 ]; then
        log_result "${APP} destroyed (${MODE})"
    else
        log_warn "${APP} was only partially destroyed; declined items were left in place"
    fi
    return "${status}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
