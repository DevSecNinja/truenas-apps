#!/bin/bash
# Source: https://github.com/loganmarchione/dccd/blob/d5aef3f684e5f63e8ec348652c6dc24e7447336c/dccd.sh
# Usage in TrueNAS Scale:
#   Command: bash /mnt/vm-pool/apps/scripts/dccd.sh -d /mnt/vm-pool/apps -x shared -t -f
#   Cron:    bash /mnt/vm-pool/apps/scripts/dccd.sh -d /mnt/vm-pool/apps -x shared -t -q
#   Run As User: truenas_admin (requires passwordless sudo for two commands:
#                  /usr/bin/docker
#                  /usr/bin/cat /root/.docker/config.json)
#   Output streams: INFO/STATE/RESULT/HINT/STEP → stdout; WARN/ERROR/FATAL → stderr.
#   Select 'Hide Standard Output' to suppress routine info; real errors still appear in stderr.

set -euo pipefail

########################################
# Default configuration values
########################################
BASE_DIR=""                                   # Initialize empty variable
PRUNE=0                                       # Default prune setting
GRACEFUL=0                                    # Default graceful setting
TMPRESTART="/tmp/dccd.restart"                # Default log file for graceful setting
REMOTE_BRANCH="main"                          # Default remote branch name
COMPOSE_OPTS=""                               # Additional options for docker compose
EXCLUDE=""                                    # Exclude pattern for directories
TRUENAS=0                                     # TrueNAS Scale mode
TRUENAS_APPS_BASE="/mnt/.ix-apps/app_configs" # Base path for TrueNAS app configs
# Unencrypted, always-mounted destination for the boot-time host setup script.
# The repo lives on an encrypted dataset that is NOT unlocked when TrueNAS runs
# Post Init scripts, so host-init.sh must be mirrored to boot-pool storage that
# exists before the pool is unlocked. dccd overwrites it on every TrueNAS run.
# The TrueNAS Post Init entry must point at <HOST_INIT_SYNC_DEST>/host-init.sh.
HOST_INIT_SYNC_DEST="${HOST_INIT_SYNC_DEST:-/home/truenas_admin/host-init}"
DECRYPT_ONLY=0   # Decrypt SOPS files and exit (skip deploy)
FORCE=0          # Force redeploy, skip hash check
NO_PULL=0        # Skip pulling images (for local testing)
APP_FILTER=""    # Comma-separated apps to deploy, from one or more -a options (empty = all)
REMOVE_APP=""    # Tear down this specific app (empty = none)
SERVER_NAME=""   # Server name from servers.yaml (empty = deploy all)
SERVER_APPS=()   # Apps assigned to the server (populated by parse_server_apps)
WAIT_TIMEOUT=120 # Timeout in seconds for --wait (0 = no timeout)
CHECK_BACKUPS=0  # Check one-shot database backup containers after deployment
BACKUP_MAX_AGE_HOURS=48
IMAGE_RETENTION_DAYS=14 # Days an unused pulled image is kept as a rollback copy
# Seconds allowed per services/<app>/backup-check.sh hook (env override honored)
BACKUP_CHECK_TIMEOUT="${BACKUP_CHECK_TIMEOUT:-120}"
BACKUP_CHECK_KILL_AFTER=10 # Grace seconds before SIGKILL once the timeout expires
GATUS_URL=""               # Gatus instance URL for CD status reporting (e.g., https://status.example.com)
QUIET=0                    # Quiet mode: suppress output unless deploying or error
GATUS_DNS_SERVER=""        # DNS server for Gatus curl calls (e.g., 192.168.1.1 — overrides system resolver just for Gatus)
# GATUS_URL and GATUS_CD_TOKEN can also be read from services/gatus/.env (already decrypted on disk, never exported)
_DEPLOY_ERRORS=0       # Count of deployment failures (non-fatal errors logged during deploy)
_DEPLOY_ATTEMPTED=0    # Count of deployment attempts
_DEPLOY_CHANGED=0      # Count of apps where containers were recreated/updated
_DEPLOY_UNCHANGED=0    # Count of apps where no changes were detected
_DEPLOY_RESTARTED=0    # Count of containers restarted/recreated during deployment
_DEPLOY_FAILED_APPS=() # Names of failed apps
_DEPLOY_DEFERRED=()    # Apps waiting for an external network created later in the run
_REMOVED_PROJECTS=()   # Compose projects torn down by cleanup_orphaned_projects in this run
_DEPLOY_RETRY_PASS=0   # Set to 1 while deferred apps are retried
_COMPOSE_UP_OUTPUT=""  # Compose output of the last failed compose_up_wait_tolerant
_DHI_LOGIN_OK=0        # Set to 1 by auto_login_dhi when dhi.io login succeeded (skips file-based check)
_DEPLOY_APPS=()        # Apps a deployment was attempted for, in order (may repeat after a deferral)
_DEPLOY_DONE_APPS=()   # Apps whose deployment step ran to completion; an attempted app missing here was aborted
_DEPLOY_STATE_ACTIVE=0 # Set to 1 once a sync or deploy run starts; write_deploy_state records only those
_DEPLOY_RAN=0          # Set to 1 when the run deployed (not up to date, not decrypt-only)
# Commit checked out before this run pulled. A self-update re-exec passes the
# original pre-pull commit in DCCD_PREV_COMMIT so the record is not B->B.
_DEPLOY_PREV_COMMIT=""
[[ "${DCCD_PREV_COMMIT:-}" =~ ^[0-9a-f]{40,64}$ ]] && _DEPLOY_PREV_COMMIT="${DCCD_PREV_COMMIT}"
unset DCCD_PREV_COMMIT
# renovate: datasource=github-releases depName=getsops/sops
SOPS_VERSION="v3.13.3" # SOPS version for secret decryption
SOPS_INSTALL_DIR=""    # Directory to install SOPS binary (default: <BASE_DIR>/bin)
SOPS_AGE_KEY_FILE=""   # Path to Age private key file for SOPS decryption (default: <BASE_DIR>/age.key)
SOPS_BIN=""            # Path to SOPS binary (set by ensure_sops)

########################################
# Functions
########################################

# Remove the export attribute from secret-looking variables (values stay usable
# in this shell) so no child process inherits them. SOPS_* is left alone because
# sops itself reads SOPS_AGE_KEY* from its environment.
unexport_secret_vars() {
    local name
    while IFS= read -r name; do
        # shellcheck disable=SC2163 # Un-exports the variable named by $name.
        case "${name}" in
        SOPS_*) ;;
        *TOKEN* | *PASSWORD* | *PASSPHRASE* | *SECRET*) export -n "${name}" ;;
        *) ;;
        esac
    done < <(compgen -e)
}

# Before any external command runs: TrueNAS cron runs this script inside a
# root-submitted sudo session, and sudo's log_subcmds audit logs every child's
# argv and environment. Everything up to here and the script-dir lookup below
# use bash builtins only.
if [[ "${DCCD_TESTING:-}" != "1" ]]; then
    unexport_secret_vars
fi

# Source the vendored log.sh library for severity/kind helpers, journald
# integration, ANSI/newline injection protection, and TTY-aware colours.
# See docs/logging.md in DevSecNinja/dotfiles for the full API.
_dccd_source="${BASH_SOURCE[0]}"
[[ "${_dccd_source}" == */* ]] || _dccd_source="./${_dccd_source}"
_dccd_source_dir="${_dccd_source%/*}"
_DCCD_SCRIPT_DIR="$(cd "${_dccd_source_dir:-/}" && pwd)"
# shellcheck source=lib/log.sh disable=SC1091
. "${_DCCD_SCRIPT_DIR}/lib/log.sh"
# shellcheck source=lib/deployment-lock.sh disable=SC1091
. "${_DCCD_SCRIPT_DIR}/lib/deployment-lock.sh"
# log.sh reads LOG_TAG from the shell environment (same scope, no export needed).
# shellcheck disable=SC2034
LOG_TAG="dccd"

# Output buffer for quiet mode (created lazily by enable_quiet_mode below,
# cleaned up on EXIT)
_QUIET_BUF=""

# enable_quiet_mode — route log.sh output to _QUIET_BUF instead of stdio.
# Called once after option parsing when -q is set. Uses log.sh's native
# LOG_FILE/LOG_TO_STDIO knobs so every log_*/log_state/log_error call
# transparently writes to the buffer with ASCII-safe formatting.
enable_quiet_mode() {
    [ -n "${_QUIET_BUF}" ] || return 0
    export LOG_FILE="${_QUIET_BUF}"
    # log.sh requires either LOG_FILE_MAX_BYTES or LOG_FILE_TTL_DAYS to be set
    # before it will write to LOG_FILE. 100 MiB is a generous upper bound — the
    # buffer is short-lived and rm-ed on EXIT.
    export LOG_FILE_MAX_BYTES=$((100 * 1024 * 1024))
    export LOG_TO_STDIO=0
}

# Flush the quiet-mode buffer to stdout (called when we decide to deploy or on error)
flush_output_buffer() {
    if [ "${QUIET}" -eq 1 ] && [ -n "${_QUIET_BUF}" ] && [ -f "${_QUIET_BUF}" ]; then
        cat "${_QUIET_BUF}"
        : >"${_QUIET_BUF}" # truncate after flushing
    fi
    QUIET=0 # switch to normal output for the rest of the run
    unset LOG_FILE LOG_FILE_MAX_BYTES
    export LOG_TO_STDIO=1
}

# Non-root execution: always use sudo for docker commands
SUDO="sudo"

ensure_sops() {
    mkdir -p "${SOPS_INSTALL_DIR}"
    local sops_bin="${SOPS_INSTALL_DIR}/sops-${SOPS_VERSION}"
    if [ -x "${sops_bin}" ]; then
        SOPS_BIN="${sops_bin}"
        return
    fi

    local arch
    arch=$(uname -m)
    case "${arch}" in
    x86_64) arch="amd64" ;;
    aarch64) arch="arm64" ;;
    *)
        log_error "Unsupported architecture: ${arch}"
        exit 1
        ;;
    esac

    local binary_name="sops-${SOPS_VERSION}.linux.${arch}"
    local url="https://github.com/getsops/sops/releases/download/${SOPS_VERSION}/${binary_name}"
    local checksums_url="https://github.com/getsops/sops/releases/download/${SOPS_VERSION}/sops-${SOPS_VERSION}.checksums.txt"
    local tmp_bin="/tmp/sops-${SOPS_VERSION}"
    local tmp_checksums="/tmp/sops-${SOPS_VERSION}.checksums.txt"

    log_state "Downloading SOPS ${SOPS_VERSION}..."
    if ! curl -fsSL -o "${tmp_bin}" "${url}"; then
        log_error "Failed to download SOPS from ${url}"
        rm -f "${tmp_bin}"
        exit 1
    fi

    log_state "Verifying SOPS ${SOPS_VERSION} checksum..."
    if ! curl -fsSL -o "${tmp_checksums}" "${checksums_url}"; then
        log_error "Failed to download SOPS checksums from ${checksums_url}"
        rm -f "${tmp_bin}" "${tmp_checksums}"
        exit 1
    fi

    local expected_hash
    expected_hash=$(grep "${binary_name}$" "${tmp_checksums}" | awk '{print $1}')
    rm -f "${tmp_checksums}"

    if [ -z "${expected_hash}" ]; then
        log_error "Could not find checksum for ${binary_name} in checksums file"
        rm -f "${tmp_bin}"
        exit 1
    fi

    local actual_hash
    actual_hash=$(sha256sum "${tmp_bin}" | awk '{print $1}')

    if [ "${expected_hash}" != "${actual_hash}" ]; then
        log_error "SOPS checksum mismatch for ${binary_name} (expected: ${expected_hash}, got: ${actual_hash})"
        rm -f "${tmp_bin}"
        exit 1
    fi

    log_info "SOPS ${SOPS_VERSION} checksum verified"

    if ! mv "${tmp_bin}" "${sops_bin}"; then
        log_error "Failed to move SOPS binary to ${sops_bin} (permission denied?)"
        exit 1
    fi
    if ! chmod +x "${sops_bin}"; then
        log_error "Failed to make ${sops_bin} executable"
        exit 1
    fi
    SOPS_BIN="${sops_bin}"
    log_info "SOPS ${SOPS_VERSION} installed to ${sops_bin}"
}

# Parse the apps assigned to a server from servers.yaml.
# Populates the global SERVER_APPS array.
# Requires yq on PATH.
parse_server_apps() {
    if ! command -v yq >/dev/null 2>&1; then
        log_error "yq is required for server mode (-S) but not found on PATH"
        log_error "Install yq: https://github.com/mikefarah/yq or run 'mise install'"
        exit 1
    fi

    local servers_yaml="${BASE_DIR}/servers.yaml"
    if [ ! -f "${servers_yaml}" ]; then
        log_error "servers.yaml not found at ${servers_yaml}"
        exit 1
    fi

    # Validate the server name exists in servers.yaml
    local server_exists
    server_exists=$(yq -r ".servers.\"${SERVER_NAME}\" // \"\"" "${servers_yaml}")
    if [ -z "${server_exists}" ] || [ "${server_exists}" = "null" ]; then
        log_error "Server '${SERVER_NAME}' not found in ${servers_yaml}"
        local available
        available=$(yq -r '.servers | keys | .[]' "${servers_yaml}" | paste -sd', ') || true
        log_error "Available servers: ${available}"
        exit 1
    fi

    # Read apps into array (if the server has an explicit apps list)
    local has_apps
    has_apps=$(yq -r ".servers.\"${SERVER_NAME}\" | has(\"apps\")" "${servers_yaml}")
    if [ "${has_apps}" != "true" ]; then
        log_info "Server '${SERVER_NAME}' has no apps list — deploying all apps"
        return
    fi

    local app_list
    app_list=$(yq -r ".servers.\"${SERVER_NAME}\".apps[]" "${servers_yaml}")
    if [ -z "${app_list}" ]; then
        log_error "Server '${SERVER_NAME}' has an empty apps list in ${servers_yaml}"
        exit 1
    fi

    while IFS= read -r app; do
        if [ ! -d "${BASE_DIR}/services/${app}" ]; then
            log_error "App '${app}' listed for server '${SERVER_NAME}' but services/${app}/ does not exist"
            exit 1
        fi
        SERVER_APPS+=("${app}")
    done <<<"${app_list}"

    # Traefik must always deploy last: it joins external networks created by
    # other apps (e.g. traefik-forward-auth-frontend). Move it to the end if
    # it is present, regardless of the order in servers.yaml.
    local traefik_present=0
    local reordered=()
    for app in "${SERVER_APPS[@]}"; do
        if [ "${app}" = "traefik" ]; then
            traefik_present=1
        else
            reordered+=("${app}")
        fi
    done
    if [ "${traefik_present}" -eq 1 ]; then
        reordered+=("traefik")
        SERVER_APPS=("${reordered[@]}")
    fi

    log_info "Server '${SERVER_NAME}' has ${#SERVER_APPS[@]} app(s): ${SERVER_APPS[*]}"
}

# Add the app names in $1 (separated by commas or whitespace) to APP_FILTER,
# skipping empty names and duplicates. Called once per -a option.
add_app_filter() {
    local -a apps=()
    local app
    IFS=',' read -r -a apps <<<"${1//[[:space:]]/,}"
    for app in "${apps[@]}"; do
        [ -n "${app}" ] || continue
        app_selected_exactly "${app}" && continue
        APP_FILTER="${APP_FILTER:+${APP_FILTER},}${app}"
    done
}

# Succeed when $1 is one of the apps in APP_FILTER (false when it is empty).
app_selected_exactly() {
    [[ ",${APP_FILTER}," == *",${1},"* ]]
}

# Succeed when no -a filter is set or $1 is one of the requested apps.
app_selected() {
    [ -z "${APP_FILTER}" ] || app_selected_exactly "$1"
}

# Print the -a selection for log messages: app 'a' or apps 'a', 'b'.
describe_app_filter() {
    local -a apps=()
    local app list=""
    IFS=',' read -r -a apps <<<"${APP_FILTER}"
    for app in "${apps[@]}"; do
        list="${list:+${list}, }'${app}'"
    done
    if [ "${#apps[@]}" -eq 1 ]; then
        printf 'app %s' "${list}"
    else
        printf 'apps %s' "${list}"
    fi
}

# Succeed when -x excludes app $1, testing the same subject as the deploy path:
# the app name in TrueNAS mode, the ./services/<app> directory otherwise.
app_excluded() {
    local subject="./services/$1"
    if [ "${TRUENAS}" -eq 1 ]; then
        subject="$1"
    fi
    [ -n "${EXCLUDE}" ] && [[ "${subject}" == *"${EXCLUDE}"* ]]
}

# Succeed when services/$1/ holds a Compose file the deploy path reads and $1
# is not excluded by -x. A server apps list deploys only compose.yaml.
is_deployable_app() {
    local app="$1" file
    local -a files=(compose.yaml compose.yml docker-compose.yaml docker-compose.yml)
    if [ -z "${app}" ] || [[ "${app}" == */* || "${app}" == .* ]]; then
        return 1
    fi
    if app_excluded "${app}"; then
        return 1
    fi
    if [ "${#SERVER_APPS[@]}" -gt 0 ]; then
        files=(compose.yaml)
    fi
    for file in "${files[@]}"; do
        [ -f "${BASE_DIR}/services/${app}/${file}" ] && return 0
    done
    return 1
}

# Print the Levenshtein distance between $1 and $2.
edit_distance() {
    local a="$1" b="$2"
    local -i i j cost best la=${#1} lb=${#2}
    local -a prev=() cur=()
    for ((j = 0; j <= lb; j++)); do
        prev[j]=${j}
    done
    for ((i = 1; i <= la; i++)); do
        cur=("${i}")
        for ((j = 1; j <= lb; j++)); do
            cost=1
            if [ "${a:i-1:1}" = "${b:j-1:1}" ]; then
                cost=0
            fi
            best=$((prev[j] + 1))
            if ((cur[j - 1] + 1 < best)); then
                best=$((cur[j - 1] + 1))
            fi
            if ((prev[j - 1] + cost < best)); then
                best=$((prev[j - 1] + cost))
            fi
            cur[j]=${best}
        done
        prev=("${cur[@]}")
    done
    printf '%s' "${prev[lb]}"
}

# Exit before any secret is decrypted, registry login or deployment happens
# when an -a app is not deployable: services/<app>/ must hold a Compose file,
# must not match the -x pattern and, in server mode, must be assigned to the
# server. Every unknown app is reported, with close matches and the valid apps.
# Runs after the git sync, so an app added by the incoming commits is known.
validate_app_filter() {
    [ -n "${APP_FILTER}" ] || return 0

    local -a requested=() valid=() unknown=()
    local app dir
    for dir in "${BASE_DIR}/services"/*/; do
        app="${dir%/}"
        app="${app##*/}"
        is_deployable_app "${app}" || continue
        if [ "${#SERVER_APPS[@]}" -gt 0 ] && [[ " ${SERVER_APPS[*]} " != *" ${app} "* ]]; then
            continue
        fi
        valid+=("${app}")
    done

    IFS=',' read -r -a requested <<<"${APP_FILTER}"
    for app in "${requested[@]}"; do
        if [[ " ${valid[*]} " != *" ${app} "* ]]; then
            unknown+=("${app}")
        fi
    done
    [ "${#unknown[@]}" -eq 0 ] && return 0

    local candidate matches reason distance
    for app in "${unknown[@]}"; do
        if [[ "${app}" == */* || "${app}" == .* ]]; then
            reason="an app name cannot contain '/' or start with '.'"
        elif app_excluded "${app}"; then
            reason="it matches the -x exclude pattern '${EXCLUDE}' and is not a deployable app"
        elif is_deployable_app "${app}"; then
            reason="it is not assigned to server '${SERVER_NAME}' in servers.yaml"
        elif [ -d "${BASE_DIR}/services/${app}" ] && [ "${#SERVER_APPS[@]}" -gt 0 ]; then
            reason="services/${app}/ has no compose.yaml, the only Compose file a server apps list deploys"
        elif [ -d "${BASE_DIR}/services/${app}" ]; then
            reason="services/${app}/ has no Compose file"
        else
            reason="services/${app}/ does not exist"
        fi
        log_error "Unknown app '${app}': ${reason}"

        matches=""
        for candidate in "${valid[@]}"; do
            distance=$(edit_distance "${app}" "${candidate}")
            if [ "${distance}" -le 2 ] ||
                { [ "${#app}" -ge 3 ] && [[ "${candidate}" == *"${app}"* || "${app}" == *"${candidate}"* ]]; }; then
                matches="${matches:+${matches}, }${candidate}"
            fi
        done
        if [ -n "${matches}" ]; then
            log_hint "Did you mean: ${matches}?"
        fi
    done

    local valid_list
    valid_list=$(
        IFS=','
        printf '%s' "${valid[*]}"
    )
    log_hint "Valid apps: ${valid_list//,/, }"
    log_error "Nothing was decrypted or deployed; fix the app name(s) and retry"
    exit 1
}

decrypt_sops_files() {
    local src_dir="${BASE_DIR}/services"

    if [ ! -d "${src_dir}" ]; then
        return
    fi

    local sops_files
    if [ "${#SERVER_APPS[@]}" -gt 0 ]; then
        # Server mode: only decrypt SOPS files for apps assigned to this server
        sops_files=""
        for app in "${SERVER_APPS[@]}"; do
            local app_dir="${src_dir}/${app}"
            if [ -d "${app_dir}" ]; then
                local found
                found=$(find "${app_dir}" \( -name config -o -name data -o -name backups \) -prune -o -name '*.sops.env' -type f -print)
                if [ -n "${found}" ]; then
                    if [ -n "${sops_files}" ]; then
                        sops_files="${sops_files}"$'\n'"${found}"
                    else
                        sops_files="${found}"
                    fi
                fi
            fi
        done
        # Always decrypt services/shared/env/secret.sops.env when it exists, regardless
        # of which apps are assigned to this server — it holds credentials shared
        # across all servers (e.g. DOCKERHUB_USERNAME / DOCKERHUB_TOKEN for dhi.io).
        local shared_sops="${src_dir}/shared/env/secret.sops.env"
        if [ -f "${shared_sops}" ]; then
            if [ -n "${sops_files}" ]; then
                sops_files="${sops_files}"$'\n'"${shared_sops}"
            else
                sops_files="${shared_sops}"
            fi
        fi
    else
        sops_files=$(find "${src_dir}" \( -name config -o -name data -o -name backups \) -prune -o -name '*.sops.env' -type f -print)
    fi

    if [ -z "${sops_files}" ]; then
        log_info "No *.sops.env files found, skipping decryption"
        return
    fi

    if [ -z "${SOPS_AGE_KEY_FILE}" ]; then
        log_error "SOPS_AGE_KEY_FILE is not set; use -k to specify the Age private key file"
        exit 1
    fi

    if [ ! -f "${SOPS_AGE_KEY_FILE}" ]; then
        log_error "SOPS Age key file not found: ${SOPS_AGE_KEY_FILE}"
        exit 1
    fi

    export SOPS_AGE_KEY_FILE

    ensure_sops

    local count=0
    while IFS= read -r sops_file; do
        local dir sops_basename
        dir=$(dirname "${sops_file}")
        sops_basename=$(basename "${sops_file}")

        # Per-server secret file handling:
        #   secret.sops.env            → base secrets (all servers without a per-server file)
        #   secret.<server>.sops.env   → server-specific secrets (credential isolation)
        if [ -n "${SERVER_NAME}" ]; then
            # Server mode: select the right secret file per app
            if [ "${sops_basename}" != "secret.sops.env" ] && [ "${sops_basename}" != "secret.${SERVER_NAME}.sops.env" ]; then
                # Skip other servers' secret files (can't decrypt with this server's key)
                log_info "Skipping ${sops_basename} (not for server ${SERVER_NAME})"
                continue
            elif [ "${sops_basename}" = "secret.sops.env" ]; then
                local server_specific="${dir}/secret.${SERVER_NAME}.sops.env"
                if [ -f "${server_specific}" ]; then
                    # Skip base when server-specific exists (credential isolation)
                    log_info "Skipping base secret.sops.env for $(basename "${dir}") (using server-specific file)"
                    continue
                fi
            fi
        else
            # Non-server mode: skip server-specific files (anything not named secret.sops.env)
            if [ "${sops_basename}" != "secret.sops.env" ]; then
                continue
            fi
        fi

        # All secret files (base and server-specific) decrypt to .env so
        # compose env_file references work without changes.
        local secret_env="${dir}/.env"

        log_state "Decrypting $(basename "${dir}")/${sops_basename}"
        if "${SOPS_BIN}" -d "${sops_file}" >"${secret_env}"; then
            chmod 600 "${secret_env}"
            count=$((count + 1))
        else
            log_error "Failed to decrypt ${sops_file}"
            exit 1
        fi
    done <<<"${sops_files}"

    log_info "Decrypted ${count} secret file(s)"
}

# Auto-login to Docker Hub registries (dhi.io for hardened images and docker.io
# for regular images) using credentials from services/shared/env/.env (decrypted
# from services/shared/env/secret.sops.env by decrypt_sops_files). Safe to call
# repeatedly — if the credentials file doesn't exist or the variables are unset,
# this is a no-op. The docker login token is passed via stdin so it never
# touches the filesystem.
#
# Logging in to docker.io in addition to dhi.io raises the anonymous pull-rate
# limit on the regular Docker Hub registry, which matters when many compose
# stacks pull docker.io/library/* base images on every deploy.
auto_login_dhi() {
    local shared_env="${BASE_DIR}/services/shared/env/.env"
    [ -f "${shared_env}" ] || return 0

    local username token
    username=$(grep -E '^DOCKERHUB_USERNAME=' "${shared_env}" | cut -d= -f2-)
    token=$(grep -E '^DOCKERHUB_TOKEN=' "${shared_env}" | cut -d= -f2-)

    if [ -z "${username}" ] || [ -z "${token}" ]; then
        return 0
    fi

    local registry
    for registry in dhi.io docker.io; do
        log_state "Logging in to ${registry} as ${username}..."
        if printf '%s' "${token}" | ${SUDO} docker login "${registry}" \
            --username "${username}" --password-stdin >/dev/null 2>&1; then
            log_info "${registry} login succeeded"
            # Note: do not use `[ ... ] && _DHI_LOGIN_OK=1` here — when this is
            # the last command of an iteration where the test is false (i.e.
            # registry=docker.io), the && chain exits 1, becomes the function's
            # final exit status, and `set -e` aborts the script silently.
            if [ "${registry}" = "dhi.io" ]; then
                _DHI_LOGIN_OK=1
            fi
        else
            log_error "${registry} login failed — check DOCKERHUB_USERNAME and DOCKERHUB_TOKEN in services/shared/env/secret.sops.env"
            exit 1
        fi
    done
}

# Verify Docker is authenticated to dhi.io before attempting to pull images.
# Scans only the compose files in the current deployment scope (respects
# SERVER_APPS and APP_FILTER). Exits with a helpful error if any dhi.io image
# is referenced but Docker has no stored credentials for the registry.
check_dhi_login() {
    # If auto_login_dhi already logged in successfully this run, trust the
    # exit code from `docker login` instead of inspecting config.json. The
    # file-based check below is fragile under cron because sudo's HOME/env
    # handling can cause `docker login` to write the config to a different
    # path than the one we read here, even when the login itself succeeded.
    if [ "${_DHI_LOGIN_OK}" -eq 1 ]; then
        return 0
    fi

    local compose_dir="${BASE_DIR}/services"
    local -a files_to_scan=()

    if [ "${#SERVER_APPS[@]}" -gt 0 ]; then
        for app in "${SERVER_APPS[@]}"; do
            app_selected "${app}" || continue
            local f="${compose_dir}/${app}/compose.yaml"
            [ -f "${f}" ] && files_to_scan+=("${f}")
        done
    else
        local rel
        # shellcheck disable=SC2312  # find exit code in process substitution is non-fatal
        while IFS= read -r f; do
            rel="${f#"${compose_dir}/"}"
            app_selected "${rel%%/*}" || continue
            files_to_scan+=("${f}")
        done < <(find "${compose_dir}" \( -name data -o -name backups \) -prune -o \
            -type f \( -name 'compose.yaml' -o -name 'compose.yml' \) -print 2>/dev/null)
    fi

    [ "${#files_to_scan[@]}" -eq 0 ] && return 0

    # No dhi.io images in scope — nothing to check
    if ! grep -qs "dhi\.io/" "${files_to_scan[@]}"; then
        return 0
    fi

    # 'docker login dhi.io' always writes an entry for dhi.io into the active Docker
    # config, even when a credential helper is used. docker commands in this script
    # run via sudo, so check root's config (/root/.docker/config.json).
    local docker_cfg
    docker_cfg=$(${SUDO} cat /root/.docker/config.json 2>/dev/null || true)
    if [ -z "${docker_cfg}" ] || ! grep -q '"dhi\.io"' <<<"${docker_cfg}"; then
        log_error "One or more compose files reference dhi.io images but Docker is not logged in."
        log_error "Automated (recommended): add credentials to services/shared/env/secret.sops.env:"
        log_error "DOCKERHUB_USERNAME=<your-dockerhub-username>"
        log_error "DOCKERHUB_TOKEN=<read-only-personal-access-token>"
        log_error "dccd.sh will then log in automatically on every deploy."
        log_error "Manual (one-time per server): sudo docker login dhi.io"
        log_error "See docs/INFRASTRUCTURE.md for full setup instructions."
        exit 1
    fi

    log_info "dhi.io authentication verified"
}

# Compute a SHA256 hash of a path (file or directory) relative to <app_dir>.
# Arguments:
#   $1  app_dir   — absolute path to the app's service directory
#   $2  watch     — optional: path relative to app_dir to hash, a
#                   comma-separated list of such paths, or "none" to disable
#                   hashing. Defaults to "config" (the full config dir).
# This hash is exported as CONFIG_HASH so compose.yaml labels can reference it
# via ${CONFIG_HASH:-}, causing Docker Compose to recreate containers when the
# watched path changes.
# Returns the hash on stdout, or an empty string when hashing is disabled or
# the target path does not exist (for a list: when none of the paths exist).
compute_config_hash() {
    local app_dir="$1"
    local watch="${2:-config}"

    # "none" explicitly disables config-change detection for this service
    if [ "${watch}" = "none" ]; then
        echo ""
        return 0
    fi

    # A list hashes each path on its own and then the "path hash" lines, so a
    # single path keeps exactly the hash it had before lists were supported.
    if [[ "${watch}" == *,* ]]; then
        local part part_hash combined=""
        local -a parts
        IFS=',' read -r -a parts <<<"${watch}"
        for part in "${parts[@]}"; do
            [ -n "${part}" ] || continue
            part_hash=$(compute_config_hash "${app_dir}" "${part}")
            [ -n "${part_hash}" ] || continue
            combined+="${part} ${part_hash}"$'\n'
        done
        if [ -n "${combined}" ]; then
            printf '%s' "${combined}" | sha256sum | cut -d' ' -f1
        else
            echo ""
        fi
        return 0
    fi

    local target="${app_dir}/${watch}"

    if [ ! -e "${target}" ]; then
        echo ""
        return 0
    fi

    if [ -f "${target}" ]; then
        # Single file — hash its content and path directly
        sha256sum "${target}" | cut -d' ' -f1
    else
        # Directory — hash the content and path of every file, sorted for
        # determinism. -r: do not run sha256sum when find produces no files.
        find "${target}" -type f | sort | xargs -r sha256sum 2>/dev/null | sha256sum | cut -d' ' -f1
    fi
}

# Extract the value of the config.watch label from one or more compose YAML files.
# The label specifies which path (relative to the service directory) to hash for
# CONFIG_HASH, or "none" to disable config-change detection for this service.
# Returns the label value on stdout, or an empty string when the label is absent.
# Usage: get_config_watch_path <compose_file> [additional_compose_files...]
#
# Note: We intentionally use grep rather than yq here. yq is only required when
# SERVER_NAME is set (server mode); it is not guaranteed to be on PATH in all
# deployment environments. The label value is a simple key=value pair that grep
# handles reliably for the normalised YAML that Compose files use.
get_config_watch_path() {
    # Match: - "config.watch=value"  or  - config.watch=value
    # `|| true` ensures the function returns 0 when grep finds no match (set -o pipefail safe).
    grep -h 'config\.watch=' "$@" 2>/dev/null | head -1 |
        sed 's/.*config\.watch=//' | tr -d '"'"'" | sed 's/[[:space:]]*$//' || true
}

# Write CONFIG_HASH into a dedicated per-app env file (.config-hash.env) for
# docker compose ${CONFIG_HASH:-} variable interpolation. We can't pass the
# variable through `sudo`, which strips env vars (env_reset) and would prompt
# for a password under TrueNAS-style NOPASSWD rules that grant neither SETENV
# nor a NOPASSWD entry for /usr/bin/env. We also can't append to the regular
# .env file, since that's owned by the sops-decryption step and would mix
# concerns.
#
# Compose's --env-file flag is used by run_compose_command() to load this file
# for variable interpolation. Note: --env-file disables compose's automatic
# loading of .env, so when both files exist run_compose_command() passes both
# --env-file flags explicitly (compose merges them, later wins).
#
# Side effect: sets the global _CONFIG_HASH_ENV_FILE to the file path so
# run_compose_command() can read it without an extra argument. Cleared by the
# caller after the deploy completes.
#
# Arguments:
#   $1  app_dir  — absolute path to the app's service directory
#   $2  hash     — the hash value to write (may be empty)
write_config_hash_env() {
    local app_dir="$1"
    local hash="${2:-}"
    local hash_file="${app_dir}/.config-hash.env"

    printf 'CONFIG_HASH=%s\n' "${hash}" >"${hash_file}"
    chmod 600 "${hash_file}"
    _CONFIG_HASH_ENV_FILE="${hash_file}"
}

# Returns sorted lines of "<service>=<image-reference>" for all containers in a compose project.
# Uses docker inspect on container IDs for reliable image info (including digest).
# Includes stopped/exited containers (-a) so one-shot services (e.g. backup sidecars) are
# captured in the "before" snapshot and not falsely reported as "new".
get_project_image_info() {
    local project_name="$1"
    ${SUDO} docker ps -aq \
        --filter "label=com.docker.compose.project=${project_name}" \
        2>/dev/null |
        xargs -r "${SUDO}" docker inspect \
            --format '{{index .Config.Labels "com.docker.compose.service"}}={{.Config.Image}}' \
            2>/dev/null |
        sort
}

# Log image changes between two snapshots captured by get_project_image_info
log_image_changes() {
    local app_name="$1"
    local before="$2"
    local after="$3"

    if [ -z "${before}" ] && [ -z "${after}" ]; then
        return
    fi

    if [ -z "${before}" ]; then
        log_rule RESULT "${app_name}"
        log_result "Initial deployment:"
        while IFS= read -r line; do
            local svc="${line%%=*}"
            local img="${line#*=}"
            log_result "${svc}: ${img}"
        done <<<"${after}"
        return
    fi

    if [ "${before}" = "${after}" ]; then
        log_rule RESULT "${app_name}"
        log_result "No updates (images unchanged)"
        return
    fi

    log_rule RESULT "${app_name}"
    log_result "Image changes detected!"
    while IFS= read -r after_line; do
        local svc="${after_line%%=*}"
        local after_img="${after_line#*=}"
        local before_line
        before_line=$(echo "${before}" | grep "^${svc}=" | head -1) || true
        local before_img="${before_line#*=}"
        if [ -z "${before_img}" ]; then
            log_result "${svc}: new -> ${after_img}"
        elif [ "${before_img}" = "${after_img}" ]; then
            log_result "${svc}: unchanged (${after_img})"
        else
            log_result "${svc}: UPDATED"
            log_result "from: ${before_img}"
            log_result "to:   ${after_img}"
        fi
    done <<<"${after}"
}

# Extract container names that Docker Compose reports as restarted/recreated.
extract_restarted_containers() {
    local output="$1"

    printf '%s\n' "${output}" | awk '
        {
            restarted = 0
            for (i = 1; i <= NF; i++) {
                if ($i == "Recreate" || $i == "Recreated" || $i == "Restarting" || $i == "Restarted") {
                    restarted = 1
                }
            }
            if (!restarted) {
                next
            }
            for (i = 1; i <= NF; i++) {
                if ($i == "Container" && (i + 1) <= NF) {
                    print $(i + 1)
                }
            }
        }
    ' | sort -u
}

# Log and count containers restarted/recreated by Docker Compose.
record_container_restarts() {
    local app_name="$1"
    local output="$2"
    local containers
    containers=$(extract_restarted_containers "${output}")

    if [ -z "${containers}" ]; then
        return
    fi

    local count
    count=$(printf '%s\n' "${containers}" | grep -c .)
    _DEPLOY_RESTARTED=$((_DEPLOY_RESTARTED + count))

    log_rule RESULT "${app_name}"
    log_result "${count} container(s) restarted:"
    while IFS= read -r container; do
        log_result "${container}"
    done <<<"${containers}"
}

# Dump state, failed health probes and log tails from every project container.
# Arguments: $1 = project name, $2 = (optional) line count
dump_project_logs_tail() {
    local project="$1"
    local lines="${2:-10}"
    local containers container state logs
    # Select state only, never the full inspect (which includes secrets in Env).
    local state_format='status={{.State.Status}} exit_code={{.State.ExitCode}} oom_killed={{.State.OOMKilled}}{{if .State.Error}} error={{.State.Error}}{{end}}{{if .State.Health}} health={{.State.Health.Status}} failing_streak={{.State.Health.FailingStreak}}{{range .State.Health.Log}}{{if ne .ExitCode 0}}{{printf "\nprobe %s: exit_code=%d\n%s" .End .ExitCode .Output}}{{end}}{{end}}{{else}} health=not-configured{{end}}'
    if ! containers=$(${SUDO} docker ps -a \
        --filter "label=com.docker.compose.project=${project}" \
        --format '{{.Names}}' 2>&1); then
        printf '%s\n' "${containers}" | log_data WARN "${project}: unable to list containers for diagnostics"
        return 0
    fi

    while IFS= read -r container; do
        [ -z "${container}" ] && continue
        if state=$(${SUDO} docker inspect --format "${state_format}" "${container}" 2>&1); then
            printf '%s\n' "${state}" | log_data WARN "${container}: container state and failed health probes"
        else
            printf '%s\n' "${state}" | log_data WARN "${container}: unable to inspect container state"
        fi
        if logs=$(${SUDO} docker logs --tail "${lines}" "${container}" 2>&1); then
            printf '%s\n' "${logs:-(no log output)}" | log_data WARN "${container}: last ${lines} log lines"
        else
            printf '%s\n' "${logs}" | log_data WARN "${container}: unable to read container logs"
        fi
    done <<<"${containers}"
}

# Check nfrastack/db-backup v5 artifacts without decrypting them: each file is
# non-empty, starts with the AGE header, and its JSON sidecar reports status ok
# and exactly the recipients in services/shared/env/db-backup.env. The checks
# run in the sidecar's own image with its volumes mounted read-only, because
# the artifacts belong to the backup identity with mode 600.
verify_v5_artifacts() {
    local container_id="$1" container_name="$2"
    shift 2
    local recipients_file="${BASE_DIR}/services/shared/env/db-backup.env"
    local expected image result file status result_file detail seen ok rc=0
    if [ ! -r "${recipients_file}" ]; then
        log_error "${container_name}: cannot read ${recipients_file} for the expected AGE recipients"
        return 1
    fi
    expected=$(sed -n 's/^DB_BACKUP_AGE_RECIPIENT[A-Z0-9_]*=//p' "${recipients_file}" | sort | paste -sd, -)
    if [ -z "${expected}" ]; then
        log_error "${container_name}: no DB_BACKUP_AGE_RECIPIENT in ${recipients_file}"
        return 1
    fi
    if ! image=$(${SUDO} docker inspect --format '{{.Image}}' "${container_id}" 2>/dev/null); then
        log_error "${container_name}: unable to inspect the backup image"
        return 1
    fi
    # shellcheck disable=SC2016 # Expanded by bash inside the helper container.
    local script='
for f in "$@"; do
    if [ ! -s "${f}" ]; then echo "ERR|${f}|missing or empty"; continue; fi
    header=""
    IFS= read -r -n 21 header <"${f}" || true
    if [ "${header}" != "age-encryption.org/v1" ]; then echo "ERR|${f}|no AGE header"; continue; fi
    if ! status=$(yq -p json ".status" "${f}.json" 2>/dev/null); then echo "ERR|${f}|unreadable JSON sidecar"; continue; fi
    if [ "${status}" != ok ]; then echo "ERR|${f}|sidecar status ${status}"; continue; fi
    recipients=$(yq -p json ".encryption.recipients | sort | join(\",\")" "${f}.json" 2>/dev/null) || recipients=""
    echo "OK|${f}|${recipients}"
done'
    if ! result=$(
        ${SUDO} docker run --rm --network none --volumes-from "${container_id}:ro" \
            --entrypoint /bin/bash "${image}" -c "${script}" verify "$@" 2>&1
    ); then
        log_error "${container_name}: artifact check container failed"
        return 1
    fi
    for file in "$@"; do
        seen=0
        ok=0
        while IFS='|' read -r status result_file detail; do
            [ "${result_file}" = "${file}" ] || continue
            seen=1
            if [ "${status}" != OK ]; then
                log_error "${container_name}: ${file##*/}: ${detail}"
            elif [ "${detail}" != "${expected}" ]; then
                log_error "${container_name}: ${file##*/} is encrypted to '${detail}', expected '${expected}'"
            else
                ok=1
            fi
        done <<<"${result}"
        if [ "${seen}" -eq 0 ]; then
            log_error "${container_name}: no artifact check result for ${file##*/}"
        fi
        if [ "${ok}" -ne 1 ]; then
            rc=1
        fi
    done
    return "${rc}"
}

# Verify every Compose-managed database backup container has exited successfully
# within the configured freshness window. Active jobs are allowed to finish for
# up to WAIT_TIMEOUT seconds, shared across all backup containers.
# Other one-shot services opt in with the label dccd.backup=oneshot: they get
# the same exit, timestamp and freshness checks and must log exactly one
# "dccd.backup: complete" line (and no "dccd.backup: failed" line) per run.
# Optional $1 scopes discovery to a Compose project; empty checks all projects.
check_backup_jobs() {
    local all_containers backup_containers
    local -a project_filter=()
    if [ -n "${1:-}" ]; then
        project_filter=(--filter "label=com.docker.compose.project=$1")
    fi
    if ! all_containers=$(
        ${SUDO} docker ps -a \
            --filter "label=com.docker.compose.service" \
            "${project_filter[@]}" \
            --format '{{.ID}}\t{{.Names}}\t{{.Label "com.docker.compose.service"}}\t{{.Label "dccd.backup-jobs"}}\t{{.Label "dccd.backup"}}' \
            2>/dev/null
    ); then
        log_error "Unable to discover database backup containers"
        return 1
    fi
    # Empty fields become "-": read collapses consecutive tab separators.
    backup_containers=$(printf '%s\n' "${all_containers}" | awk 'BEGIN { FS = OFS = "\t" }
        $3 ~ /-db-backup$/ || $5 != "" { for (i = 1; i <= 5; i++) if ($i == "") $i = "-"; print }')

    if [ -z "${backup_containers}" ]; then
        log_warn "No database backup containers found; skipping backup freshness check"
        return 0
    fi

    log_banner "Backup Job Check" RESULT

    local now deadline
    now=$(date +%s)
    deadline=$((now + WAIT_TIMEOUT))

    local checked=0
    local failed=0
    local container_id container_name service_name expected_jobs backup_mode
    while IFS=$'\t' read -r container_id container_name service_name expected_jobs backup_mode; do
        [ -z "${container_id}" ] && continue
        checked=$((checked + 1))
        [ "${expected_jobs}" = "-" ] && expected_jobs=""
        # The -db-backup naming convention wins; otherwise the label decides.
        if [[ "${service_name}" == *-db-backup ]]; then
            backup_mode=""
        elif [ "${backup_mode}" != "oneshot" ]; then
            log_error "${container_name}: invalid dccd.backup label (only oneshot is supported)"
            failed=$((failed + 1))
            continue
        fi

        local state exit_code started_at finished_at
        local inspect_output=""
        while true; do
            if ! inspect_output=$(
                ${SUDO} docker inspect \
                    --format '{{.State.Status}}|{{.State.ExitCode}}|{{.State.StartedAt}}|{{.State.FinishedAt}}' \
                    "${container_id}" 2>/dev/null
            ); then
                log_error "${container_name}: unable to inspect backup container"
                failed=$((failed + 1))
                break
            fi

            IFS='|' read -r state exit_code started_at finished_at <<<"${inspect_output}"
            case "${state}" in
            created | running | restarting)
                now=$(date +%s)
                if [ "${WAIT_TIMEOUT}" -ne 0 ] && [ "${now}" -ge "${deadline}" ]; then
                    log_error "${container_name}: backup did not finish within ${WAIT_TIMEOUT}s"
                    failed=$((failed + 1))
                    break
                fi
                sleep 2
                ;;
            *)
                break
                ;;
            esac
        done

        if [ -z "${inspect_output}" ] || [[ "${state}" == "created" || "${state}" == "running" || "${state}" == "restarting" ]]; then
            continue
        fi

        if [ "${state}" != "exited" ] || [ "${exit_code}" -ne 0 ]; then
            log_error "${container_name}: backup failed (state=${state}, exit=${exit_code})"
            failed=$((failed + 1))
            continue
        fi

        local started_epoch finished_epoch
        if ! started_epoch=$(date --date="${started_at}" +%s 2>/dev/null); then
            log_error "${container_name}: invalid start timestamp '${started_at}'"
            failed=$((failed + 1))
            continue
        fi
        if ! finished_epoch=$(date --date="${finished_at}" +%s 2>/dev/null); then
            log_error "${container_name}: invalid completion timestamp '${finished_at}'"
            failed=$((failed + 1))
            continue
        fi
        if [ "${started_epoch}" -gt "${finished_epoch}" ]; then
            log_error "${container_name}: backup completion precedes its start time"
            failed=$((failed + 1))
            continue
        fi

        now=$(date +%s)
        local age_seconds=$((now - finished_epoch))
        local max_age_seconds=$((BACKUP_MAX_AGE_HOURS * 60 * 60))
        if [ "${age_seconds}" -lt 0 ]; then
            log_error "${container_name}: completion timestamp is in the future (${finished_at})"
            failed=$((failed + 1))
        elif [ "${age_seconds}" -gt "${max_age_seconds}" ]; then
            log_error "${container_name}: latest successful backup is older than ${BACKUP_MAX_AGE_HOURS} hours (${finished_at})"
            failed=$((failed + 1))
        else
            local backup_logs
            if ! backup_logs=$(
                ${SUDO} docker logs \
                    --since "${started_at}" \
                    "${container_id}" 2>&1
            ); then
                log_error "${container_name}: unable to read backup logs"
                failed=$((failed + 1))
                continue
            fi

            local age_display
            if [ "${age_seconds}" -lt 3600 ]; then
                age_display="$((age_seconds / 60))m"
            else
                age_display="$((age_seconds / 60 / 60))h"
            fi

            if [ "${backup_mode}" = "oneshot" ]; then
                local oneshot_line oneshot_completions=0 oneshot_failed=0
                while IFS= read -r oneshot_line; do
                    if [[ "${oneshot_line}" =~ ^dccd\.backup:\ complete([[:space:]]|$) ]]; then
                        oneshot_completions=$((oneshot_completions + 1))
                    elif [[ "${oneshot_line}" =~ ^dccd\.backup:\ failed([[:space:]]|$) ]]; then
                        oneshot_failed=1
                    fi
                done <<<"${backup_logs}"
                if [ "${oneshot_failed}" -eq 1 ]; then
                    log_error "${container_name}: backup job reported a failure"
                    failed=$((failed + 1))
                elif [ "${oneshot_completions}" -ne 1 ]; then
                    log_error "${container_name}: expected one 'dccd.backup: complete' line in this run, found ${oneshot_completions}"
                    failed=$((failed + 1))
                else
                    log_result "${service_name}: successful backup job confirmed in logs (${age_display} ago)"
                fi
                continue
            fi

            local log_line job_code completed_jobs="" v5_completed_jobs="" invalid_completion=0
            local -a v5_files=()
            local completion_pattern=$'Backup ([[:digit:]]+) routines finish time: .+ with exit code (-?[[:digit:]]+)([[:space:]]|$|\033\\[[0-9;]*m)'
            local operation_error_pattern="(DB Backup of|Moving of backup) '.+' reported errors"
            # nfrastack/db-backup v5 logfmt records; jobs must be named dbNN.
            # Only action=backup records are completions: prune and archive
            # records carry the same type=backup status=complete fields.
            # A failed v5 one-shot run still exits 0 (5.0.12), so any error
            # record fails the check.
            local v5_completion_marker=' type=backup status=complete'
            local v5_completion_pattern=' action=backup job=db([[:digit:]]+) type=backup status=complete([[:space:]]|$)'
            local v5_error_pattern='( type=backup status=failed|\[ERROR\] session=|One shot backup run failed)'
            while IFS= read -r log_line; do
                # The compatibility image can log an operation error but still emit exit code 0.
                if [[ "${log_line}" =~ ${operation_error_pattern} ]]; then
                    log_error "${container_name}: backup reported a dump or output-move error"
                    invalid_completion=1
                fi
                if [[ "${log_line}" =~ ${v5_error_pattern} ]]; then
                    log_error "${container_name}: backup reported an error record"
                    invalid_completion=1
                fi
                if [[ "${log_line}" == *" action=backup "*"${v5_completion_marker}"* ]]; then
                    if [[ "${log_line}" =~ ${v5_completion_pattern} ]]; then
                        local v5_job="${BASH_REMATCH[1]}"
                        # One run per container start: a repeat means a second
                        # scheduler ran, with or without an expected-job label.
                        if [[ "${v5_completed_jobs} " == *" ${v5_job} "* ]]; then
                            log_error "${container_name}: backup job db${v5_job} completed more than once in one run"
                            invalid_completion=1
                        fi
                        v5_completed_jobs="${v5_completed_jobs} ${v5_job}"
                        completed_jobs="${completed_jobs} ${v5_job}"
                        if [[ "${log_line}" =~ [[:space:]]file=([^[:space:]]+\.age)([[:space:]]|$) ]]; then
                            v5_files+=("${BASH_REMATCH[1]}")
                        else
                            log_error "${container_name}: backup job db${v5_job} did not write an AGE-encrypted file"
                            invalid_completion=1
                        fi
                    else
                        log_error "${container_name}: malformed backup completion record"
                        invalid_completion=1
                    fi
                fi
                if [[ "${log_line}" =~ Backup[[:space:]][[:digit:]]+[[:space:]]routines[[:space:]]finish[[:space:]]time: ]]; then
                    if [[ "${log_line}" =~ ${completion_pattern} ]]; then
                        local job_id="${BASH_REMATCH[1]}"
                        job_code="${BASH_REMATCH[2]}"
                        if [ "${job_code}" != "0" ]; then
                            log_error "${container_name}: backup routine ${job_id} reported exit code ${job_code}"
                            invalid_completion=1
                        fi
                        completed_jobs="${completed_jobs} ${job_id}"
                    else
                        log_error "${container_name}: malformed backup completion record"
                        invalid_completion=1
                    fi
                fi
            done <<<"${backup_logs}"

            if [ "${invalid_completion}" -eq 1 ]; then
                failed=$((failed + 1))
                continue
            fi
            if [ -z "${completed_jobs}" ]; then
                log_error "${container_name}: no successful backup completion found in logs from the last ${BACKUP_MAX_AGE_HOURS} hours"
                failed=$((failed + 1))
                continue
            fi

            if [ -n "${expected_jobs}" ]; then
                if [[ ! "${expected_jobs}" =~ ^[[:digit:]]+(,[[:digit:]]+)*$ ]]; then
                    log_error "${container_name}: invalid dccd.backup-jobs label"
                    failed=$((failed + 1))
                    continue
                fi
                local expected_job completed_job job_count seen_jobs=" "
                # These lists contain only validated numeric job IDs.
                for expected_job in ${expected_jobs//,/ }; do
                    if [[ "${seen_jobs}" == *" ${expected_job} "* ]]; then
                        log_error "${container_name}: duplicate job ${expected_job} in dccd.backup-jobs"
                        invalid_completion=1
                        continue
                    fi
                    seen_jobs="${seen_jobs}${expected_job} "
                    job_count=0
                    for completed_job in ${completed_jobs}; do
                        if [ "${completed_job}" = "${expected_job}" ]; then
                            job_count=$((job_count + 1))
                        fi
                    done
                    if [ "${job_count}" -ne 1 ]; then
                        log_error "${container_name}: expected one successful completion for backup routine ${expected_job}, found ${job_count}"
                        invalid_completion=1
                    fi
                done
                if [ "${invalid_completion}" -eq 1 ]; then
                    failed=$((failed + 1))
                    continue
                fi
            fi

            # shellcheck disable=SC2310  # failure is handled by the surrounding if block
            if [ "${#v5_files[@]}" -gt 0 ] &&
                ! verify_v5_artifacts "${container_id}" "${container_name}" "${v5_files[@]}"; then
                failed=$((failed + 1))
                continue
            fi

            log_result "${service_name}: successful backup confirmed in logs (${age_display} ago)"
        fi
    done <<<"${backup_containers}"

    if [ "${failed}" -gt 0 ]; then
        log_error "${failed}/${checked} database backup job(s) failed the freshness check"
        return 1
    fi

    log_result "All ${checked} database backup job(s) completed successfully within ${BACKUP_MAX_AGE_HOURS} hours"
}

# Run each deployed app's optional services/<app>/backup-check.sh hook.
# Contract: executed with bash as the dccd user from the app directory under
# BACKUP_CHECK_TIMEOUT seconds. Exit 0 = ok; non-zero or timeout = failed.
# Output is logged and must never contain secrets. Context is passed through
# DCCD_APP, DCCD_APP_DIR, DCCD_BASE_DIR, DCCD_PROJECT, DCCD_SUDO and
# DCCD_BACKUP_MAX_AGE_HOURS. Apps without a running container are skipped.
# Optional $1 limits the run to one app directory name.
run_app_backup_checks() {
    local only_app="${1:-}"
    local services_dir="${BASE_DIR}/services"
    local checked=0 failed=0
    local app_dir abs_dir app_name project running output rc line

    for app_dir in "${services_dir}"/*/; do
        [ -f "${app_dir}backup-check.sh" ] || continue
        app_name=$(basename "${app_dir}")

        if [ -n "${only_app}" ] && [ "${app_name}" != "${only_app}" ]; then
            continue
        fi
        if [ -n "${EXCLUDE}" ] && [[ "${app_dir%/}" == *"${EXCLUDE}"* ]]; then
            continue
        fi
        if [ "${#SERVER_APPS[@]}" -gt 0 ]; then
            local assigned=0 srv_app
            for srv_app in "${SERVER_APPS[@]}"; do
                if [ "${srv_app}" = "${app_name}" ]; then
                    assigned=1
                    break
                fi
            done
            [ "${assigned}" -eq 1 ] || continue
        fi

        project="${app_name}"
        if [ "${TRUENAS}" -eq 1 ]; then
            project="ix-${app_name#_}"
        fi

        if ! running=$(
            ${SUDO} docker ps \
                --filter "label=com.docker.compose.project=${project}" \
                --format '{{.ID}}' 2>/dev/null
        ); then
            log_error "${app_name}: unable to list running containers for the backup check"
            failed=$((failed + 1))
            continue
        fi
        if [ -z "${running}" ]; then
            log_warn "${app_name}: not running; skipping app backup check"
            continue
        fi

        if ! abs_dir=$(cd "${app_dir}" && pwd); then
            log_error "${app_name}: unable to resolve the app directory for the backup check"
            failed=$((failed + 1))
            continue
        fi

        checked=$((checked + 1))
        [ "${checked}" -eq 1 ] && log_banner "App Backup Check" RESULT

        rc=0
        output=$(
            cd "${abs_dir}" &&
                DCCD_APP="${app_name}" \
                    DCCD_APP_DIR="${abs_dir}" \
                    DCCD_BASE_DIR="${BASE_DIR}" \
                    DCCD_PROJECT="${project}" \
                    DCCD_SUDO="${SUDO}" \
                    DCCD_BACKUP_MAX_AGE_HOURS="${BACKUP_MAX_AGE_HOURS}" \
                    timeout --kill-after="${BACKUP_CHECK_KILL_AFTER}" "${BACKUP_CHECK_TIMEOUT}" bash ./backup-check.sh 2>&1
        ) || rc=$?

        if [ "${rc}" -eq 0 ]; then
            while IFS= read -r line; do
                [ -n "${line}" ] && log_result "${app_name}: ${line}"
            done <<<"${output}"
            log_result "${app_name}: app backup check passed"
        else
            if [ "${rc}" -eq 124 ] || [ "${rc}" -eq 137 ]; then
                log_error "${app_name}: app backup check timed out after ${BACKUP_CHECK_TIMEOUT}s"
            else
                log_error "${app_name}: app backup check failed (exit ${rc})"
            fi
            [ -n "${output}" ] && printf '%s\n' "${output}" | log_data ERROR "${app_name}: backup check output"
            failed=$((failed + 1))
        fi
    done

    if [ "${checked}" -eq 0 ] && [ "${failed}" -eq 0 ]; then
        return 0
    fi
    if [ "${failed}" -gt 0 ]; then
        log_error "${failed} app backup check(s) failed"
        return 1
    fi
    log_result "All ${checked} app backup check(s) passed"
}

redeploy_truenas_apps() {
    local src_dir="${BASE_DIR}/services"

    if [ ! -d "${src_dir}" ]; then
        log_error "Source directory ${src_dir} does not exist, exiting..."
        exit 1
    fi

    _DEPLOY_DEFERRED=()
    local app_dir
    for app_dir in "${src_dir}"/*/; do
        deploy_truenas_app "${app_dir}"
    done
    retry_deferred_deploys deploy_truenas_app
}

# Deploy one TrueNAS Custom App from its services/<app>/ directory.
# Arguments: $1 = app directory (with trailing slash)
deploy_truenas_app() {
    local app_dir=$1
    local app_name
    app_name=$(basename "${app_dir}")

    # TrueNAS does not allow underscores in app names. Strip leading
    # underscores so directory names like _bootstrap map to the TrueNAS
    # app name "bootstrap" while preserving the sort-first behaviour.
    local truenas_app_name="${app_name#_}"
    local project_name="ix-${truenas_app_name}"
    local app_config_dir="${TRUENAS_APPS_BASE}/${truenas_app_name}/versions"

    # If APP_FILTER is set, only deploy the requested apps
    app_selected "${app_name}" || return 0

    # If EXCLUDE is set and the app matches, skip it
    if [ -n "${EXCLUDE}" ] && [[ "${app_name}" == *"${EXCLUDE}"* ]]; then
        log_state "Skipping excluded app '${app_name}'"
        return 0
    fi

    # Skip empty directories (stale dataset mount points after a service is retired)
    if [ ! -f "${app_dir}/compose.yaml" ] && [ ! -f "${app_dir}/compose.yml" ] &&
        [ ! -f "${app_dir}/docker-compose.yaml" ] && [ ! -f "${app_dir}/docker-compose.yml" ]; then
        return 0
    fi

    if [ ! -d "${app_config_dir}" ]; then
        log_info "TrueNAS app config directory not found: ${app_config_dir}, skipping..."
        return 0
    fi

    # Auto-detect the version directory (use the latest/only version)
    local version_dir
    version_dir=$(find "${app_config_dir}" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1)

    if [ -z "${version_dir}" ]; then
        log_error "No version directory found in ${app_config_dir}, skipping..."
        return 0
    fi

    local rendered_dir="${version_dir}/templates/rendered"
    local compose_file="${rendered_dir}/docker-compose.yaml"

    if [ ! -f "${compose_file}" ]; then
        log_error "Compose file not found: ${compose_file}, skipping..."
        return 0
    fi

    local version
    version=$(basename "${version_dir}")

    # Validate the compose file before touching any running containers
    if ! ${SUDO} docker compose "${COMPOSE_PROFILE_ARGS[@]}" --project-name "${project_name}" --file "${compose_file}" config --quiet 2>/dev/null; then
        log_warn "${app_name}: Skipping deployment — compose config validation failed"
        return 0
    fi

    # Skip apps where all services require a profile that isn't active
    local _services
    _services=$(${SUDO} docker compose "${COMPOSE_PROFILE_ARGS[@]}" --project-name "${project_name}" --file "${compose_file}" config --services 2>/dev/null)
    if [ -z "${_services}" ]; then
        log_info "${app_name}: Skipping — no services match active profiles"
        return 0
    fi

    log_state "Deploying TrueNAS app ${app_name} (version ${version}, project ${project_name})"
    _DEPLOY_ATTEMPTED=$((_DEPLOY_ATTEMPTED + 1))
    _DEPLOY_APPS+=("${app_name}")

    # Compute and export a hash of the app's watched config path so compose.yaml
    # labels that reference ${CONFIG_HASH:-} change when config files change,
    # causing Docker Compose to recreate affected containers automatically.
    # Read the config.watch label from the git-tracked compose file (not the
    # TrueNAS-rendered one) so the setting is version-controlled with the app.
    local config_watch
    local git_compose="${BASE_DIR}/services/${app_name}/compose.yaml"
    config_watch=$(get_config_watch_path "${git_compose}")
    CONFIG_HASH=$(compute_config_hash "${BASE_DIR}/services/${app_name}" "${config_watch}")
    export CONFIG_HASH
    # Persist CONFIG_HASH to .env for compose interpolation; see write_config_hash_env.
    write_config_hash_env "${BASE_DIR}/services/${app_name}" "${CONFIG_HASH}"

    # Capture image state before pulling so we can report what changed
    local img_before
    # shellcheck disable=SC2310  # || true is intentional; function may fail when no containers exist
    img_before=$(get_project_image_info "${project_name}") || true

    # Pull images (unless NO_PULL is set)
    if [ "${NO_PULL}" -eq 0 ]; then
        pull_compose_images_tolerant "${app_name}" --project-name "${project_name}" --file "${compose_file}"
    else
        log_state "Skipping image pull for ${app_name} (no-pull mode)"
    fi

    # Deploy
    log_state "Starting containers for ${app_name}"
    if [[ "${project_name}" == *bootstrap* ]]; then
        # One-shot project: run in foreground and abort when the container exits.
        # --abort-on-container-exit is incompatible with -d, which is fine — we
        # want to block until the init work is done before deploying later apps.
        log_info "${app_name} output suppressed — check 'sudo docker compose --project-name ${project_name} logs' if needed"
        local bootstrap_output
        # shellcheck disable=SC2310  # set -e disable in `if !` is acceptable here; we handle the failure explicitly
        if ! bootstrap_output=$(run_compose_command \
            --project-name "${project_name}" \
            --file "${compose_file}" \
            up \
            --build \
            --abort-on-container-exit \
            2>&1); then
            log_error "${app_name} one-shot container failed - check 'sudo docker compose --project-name ${project_name} logs' for details"
            printf '%s\n' "${bootstrap_output}" | log_data ERROR "${app_name}: Docker Compose failed"
            dump_project_logs_tail "${project_name}"
            _DEPLOY_ERRORS=$((_DEPLOY_ERRORS + 1))
            _DEPLOY_FAILED_APPS+=("${app_name}")
        fi
    else
        # shellcheck disable=SC2310  # failure is handled by the surrounding if block
        if ! compose_up_wait_tolerant "${app_name}" --project-name "${project_name}" --file "${compose_file}" >/dev/null; then
            # shellcheck disable=SC2310  # the return code selects deferral, it is not an error
            if defer_missing_external_network "${app_name}" "${app_dir}" "${_COMPOSE_UP_OUTPUT}"; then
                return 0
            fi
            log_error "${app_name} deployment failed - see Compose error and container diagnostics"
            log_missing_external_network_hint "${_COMPOSE_UP_OUTPUT}"
            dump_project_logs_tail "${project_name}"
            _DEPLOY_ERRORS=$((_DEPLOY_ERRORS + 1))
            _DEPLOY_FAILED_APPS+=("${app_name}")
        fi
    fi
    _DEPLOY_DONE_APPS+=("${app_name}")

    # Report which images changed (or not) and track changed/unchanged counts
    local img_after
    # shellcheck disable=SC2310  # || true is intentional; function may fail when no containers exist
    img_after=$(get_project_image_info "${project_name}") || true
    log_image_changes "${app_name}" "${img_before}" "${img_after}"
    if [ -n "${img_before}" ] && [ -n "${img_after}" ]; then
        if [ "${img_before}" != "${img_after}" ]; then
            _DEPLOY_CHANGED=$((_DEPLOY_CHANGED + 1))
        else
            _DEPLOY_UNCHANGED=$((_DEPLOY_UNCHANGED + 1))
        fi
    elif [ -z "${img_before}" ] && [ -n "${img_after}" ]; then
        _DEPLOY_CHANGED=$((_DEPLOY_CHANGED + 1))
    fi
}

# Compose rejects a project whose external network does not exist yet. Apps
# deploy alphabetically, so a consumer such as Alloy or Traefik can run before
# the app that creates the network, typically after networks were recreated.
EXTERNAL_NETWORK_MISSING_PATTERN='declared as external, but could not be found'

# Queue an app for one retry after the remaining apps when its deployment
# failed only because an external network does not exist yet. The attempt is
# not counted, so the retry is the one that reaches the deployment summary.
# Arguments: $1 = app name, $2 = argument the retry passes to the deploy function,
#            $3 = Compose output of the failed deployment
# Returns: 0 when deferred, 1 when the caller must record the failure
defer_missing_external_network() {
    local app_name=$1 retry_arg=$2 deploy_output=$3

    if [ "${_DEPLOY_RETRY_PASS}" -eq 1 ]; then
        return 1
    fi
    if ! grep -qF "${EXTERNAL_NETWORK_MISSING_PATTERN}" <<<"${deploy_output}"; then
        return 1
    fi

    log_warn "${app_name}: an external network does not exist yet; retrying after the remaining apps"
    _DEPLOY_DEFERRED+=("${retry_arg}")
    _DEPLOY_ATTEMPTED=$((_DEPLOY_ATTEMPTED - 1))
    return 0
}

log_missing_external_network_hint() {
    if grep -qF "${EXTERNAL_NETWORK_MISSING_PATTERN}" <<<"$1"; then
        log_hint "An external network still did not exist after every other app deployed. Check that the app that creates it deployed successfully."
    fi
}

# Retry deferred apps once, in their original order, after every other app.
# Arguments: $1 = deploy function, called with each deferred argument
retry_deferred_deploys() {
    local deploy_fn=$1

    if [ "${#_DEPLOY_DEFERRED[@]}" -eq 0 ]; then
        return 0
    fi

    local -a deferred=("${_DEPLOY_DEFERRED[@]}")
    _DEPLOY_DEFERRED=()
    log_state "Retrying ${#deferred[@]} app(s) that use an external network created later in this run"
    _DEPLOY_RETRY_PASS=1
    local retry_arg
    for retry_arg in "${deferred[@]}"; do
        "${deploy_fn}" "${retry_arg}"
    done
    _DEPLOY_RETRY_PASS=0
}

# Remove a compose project by stopping its containers and removing its networks.
# Works even after the compose file has been deleted (uses Docker labels).
# Arguments: $1 = project name (e.g. "openspeedtest" or "ix-openspeedtest")
remove_compose_project() {
    local project="$1"
    local containers
    containers=$(${SUDO} docker ps -aq --filter "label=com.docker.compose.project=${project}" 2>/dev/null) || true

    if [ -z "${containers}" ]; then
        log_info "No containers found for project '${project}'"
        return 0
    fi

    log_state "Stopping and removing containers for project '${project}'"
    # shellcheck disable=SC2086  # intentional word splitting on container IDs
    ${SUDO} docker stop ${containers} 2>/dev/null || true
    # shellcheck disable=SC2086
    ${SUDO} docker rm -f ${containers} 2>/dev/null || true

    # Remove project networks (named <project>-* or exact match)
    local networks
    networks=$(${SUDO} docker network ls --filter "label=com.docker.compose.project=${project}" -q 2>/dev/null) || true
    if [ -n "${networks}" ]; then
        log_state "Removing networks for project '${project}'"
        # shellcheck disable=SC2086
        ${SUDO} docker network rm ${networks} 2>/dev/null || true
    fi

    log_info "Project '${project}' cleaned up"
}

# Detect compose projects that were running before a git pull but whose
# compose files no longer exist after the pull. Tears them down automatically.
# Arguments: $1 = base directory, $2 = newline-separated list of app names that existed before the pull
cleanup_orphaned_projects() {
    local dir="$1"
    local before_apps="$2"

    if [ -z "${before_apps}" ]; then
        return 0
    fi

    while IFS= read -r app; do
        [ -z "${app}" ] && continue

        # Skip if the compose file still exists (app was not removed)
        if [ -f "${dir}/services/${app}/compose.yaml" ] ||
            [ -f "${dir}/services/${app}/compose.yml" ] ||
            [ -f "${dir}/services/${app}/docker-compose.yaml" ] ||
            [ -f "${dir}/services/${app}/docker-compose.yml" ]; then
            continue
        fi

        # App was removed — determine the project name by mode
        local project_name="${app}"
        if [ "${TRUENAS}" -eq 1 ]; then
            project_name="ix-${app#_}"
        fi

        log_state "Detected removed service '${app}' — tearing down project '${project_name}'"
        remove_compose_project "${project_name}"
        _REMOVED_PROJECTS+=("${project_name}")
    done <<<"${before_apps}"
}

# Remove images that Docker Compose built (`build:`) for a project dccd
# manages once no container, running or stopped, uses them, then prune build
# cache that no build has used for a week. Compose labels every image it
# builds with com.docker.compose.project and com.docker.compose.service, so the
# label and the project name scope this to dccd's own builds. It never runs a
# global `docker image prune -a` or `docker system prune`, and it removes
# nothing when it cannot list every container: an image in use is never
# removed. `docker image rm` runs without --force, so Docker itself refuses an
# image a container still references.
cleanup_local_builds() {
    local -A projects=()
    local app_dir app project
    for app_dir in "${BASE_DIR}"/services/*/; do
        app=$(basename "${app_dir}")
        if [ "${TRUENAS}" -eq 1 ]; then
            projects["ix-${app#_}"]=1
        else
            projects["${app#_}"]=1
        fi
    done
    for project in "${_REMOVED_PROJECTS[@]}"; do
        projects["${project}"]=1
    done

    local image_ids
    if ! image_ids=$(${SUDO} docker image ls --quiet --no-trunc --filter "label=com.docker.compose.project" 2>/dev/null); then
        log_warn "Local build cleanup skipped: unable to list images"
        return 0
    fi

    if [ -n "${image_ids}" ]; then
        local container_ids used_ids=""
        if ! container_ids=$(${SUDO} docker ps --all --quiet --no-trunc 2>/dev/null); then
            log_warn "Local build cleanup skipped: unable to list containers"
            return 0
        fi
        if [ -n "${container_ids}" ]; then
            # shellcheck disable=SC2086  # intentional word splitting on container IDs
            if ! used_ids=$(${SUDO} docker inspect --format '{{.Image}}' ${container_ids} 2>/dev/null); then
                log_warn "Local build cleanup skipped: unable to inspect containers"
                return 0
            fi
        fi

        local id short info service tags tag removed
        while IFS= read -r id; do
            [ -n "${id}" ] || continue
            if [[ $'\n'"${used_ids}"$'\n' == *$'\n'"${id}"$'\n'* ]]; then
                continue
            fi
            info=$(${SUDO} docker image inspect --format '{{index .Config.Labels "com.docker.compose.project"}}|{{index .Config.Labels "com.docker.compose.service"}}|{{join .RepoTags " "}}' "${id}" 2>/dev/null) || continue
            IFS='|' read -r project service tags <<<"${info}"
            if [ -z "${project}" ] || [ -z "${projects[${project}]:-}" ]; then
                continue
            fi

            short="${id#sha256:}"
            short="${short:0:12}"
            removed=0
            if [ -z "${tags}" ]; then
                ${SUDO} docker image rm "${id}" >/dev/null 2>&1 && removed=1
            else
                removed=1
                # shellcheck disable=SC2086  # RepoTags never contain spaces
                for tag in ${tags}; do
                    ${SUDO} docker image rm "${tag}" >/dev/null 2>&1 || removed=0
                done
            fi
            if [ "${removed}" -eq 1 ]; then
                log_info "Removed unused local build ${tags:-<untagged>} (${short}) of ${project}/${service}"
            else
                log_warn "Could not remove unused local build ${tags:-<untagged>} (${short}) of ${project}/${service}"
            fi
        done < <(sort -u <<<"${image_ids}")
    fi

    local prune_out reclaimed
    # Podman runs `builder prune` as `image prune`, which would remove every
    # image no container uses, not just build cache.
    if ! docker_backend_is_docker; then
        log_warn "Build cache prune skipped: the Docker backend is Podman or could not be identified"
        return 0
    fi
    if prune_out=$(${SUDO} docker builder prune --all --force --filter until=168h 2>&1); then
        reclaimed=$(grep -i 'total' <<<"${prune_out}" | tail -n 1 | tr -s '[:space:]' ' ') || true
        log_info "Pruned build cache unused for 7 days${reclaimed:+ (${reclaimed% })}"
    else
        log_warn "Build cache prune failed: ${prune_out}"
    fi
}

# Succeed only when `docker version` works and reports no Podman engine.
docker_backend_is_docker() {
    local version
    version=$(${SUDO} docker version 2>/dev/null) || return 1
    [[ "${version}" != *[Pp]odman* ]]
}

# Remove pulled images that no container, running or stopped, has used for
# IMAGE_RETENTION_DAYS days, so the version an update replaced stays as a
# rollback copy. Docker records when an image was built, not when it was
# pulled or stopped being used, so `docker image prune --filter until=` could
# remove a version replaced minutes ago. dccd instead records when it first
# saw each image unused, in the persistent state directory outside the git
# checkout (DCCD_STATE_DIR, default ${XDG_STATE_HOME:-~/.local/state}/dccd),
# and forgets an image once a container uses it again. A missing or
# unreadable record only restarts the clock. Images Compose built are left to
# cleanup_local_builds. It never runs a global prune or
# `docker image rm --force`, and removes nothing when it cannot list images
# or containers, or cannot save the record.
cleanup_unused_images() {
    local state_dir="${DCCD_STATE_DIR:-}"
    if [ -z "${state_dir}" ]; then
        if [ -z "${HOME:-}" ]; then
            log_warn "Unused image cleanup skipped: neither DCCD_STATE_DIR nor HOME is set"
            return 0
        fi
        state_dir="${XDG_STATE_HOME:-${HOME}/.local/state}/dccd"
    fi
    if ! mkdir -p "${state_dir}" 2>/dev/null; then
        log_warn "Unused image cleanup skipped: unable to create ${state_dir}"
        return 0
    fi
    local record="${state_dir}/unused-images"
    local image_ids build_ids container_ids used_ids=""
    if ! image_ids=$(${SUDO} docker image ls --quiet --no-trunc 2>/dev/null) ||
        ! build_ids=$(${SUDO} docker image ls --quiet --no-trunc --filter "label=com.docker.compose.project" 2>/dev/null); then
        log_warn "Unused image cleanup skipped: unable to list images"
        return 0
    fi
    [ -n "${image_ids}" ] || return 0
    if ! container_ids=$(${SUDO} docker ps --all --quiet --no-trunc 2>/dev/null); then
        log_warn "Unused image cleanup skipped: unable to list containers"
        return 0
    fi
    if [ -n "${container_ids}" ]; then
        # shellcheck disable=SC2086  # intentional word splitting on container IDs
        if ! used_ids=$(${SUDO} docker inspect --format '{{.Image}}' ${container_ids} 2>/dev/null); then
            log_warn "Unused image cleanup skipped: unable to inspect containers"
            return 0
        fi
        # Podman reports a container's image ID without the sha256: prefix.
        used_ids=$(sed -E 's/^([0-9a-f]{64})$/sha256:\1/' <<<"${used_ids}")
    fi

    local -A first_unused=()
    local id seen
    # An unreadable record must not abort dccd under set -e; it restarts the clock.
    if [ -f "${record}" ] && [ -r "${record}" ]; then
        while IFS=$'\t' read -r id seen; do
            if [[ "${id}" =~ ^sha256:[0-9a-f]{64}$ && "${seen}" =~ ^[0-9]{1,12}$ ]]; then
                first_unused["${id}"]="${seen}"
            fi
        done <"${record}" || true
    fi

    local now cutoff tmp lines=""
    now=$(date +%s)
    cutoff=$((now - IMAGE_RETENTION_DAYS * 86400))
    local -a expired=()
    local kept=0 ref
    while IFS= read -r id; do
        [ -n "${id}" ] || continue
        if [[ $'\n'"${used_ids}"$'\n'"${build_ids}"$'\n' == *$'\n'"${id}"$'\n'* ]]; then
            continue
        fi
        seen="${first_unused[${id}]:-${now}}"
        # Keep the record of an expired image too, so a failed removal retries.
        lines+="${id}"$'\t'"${seen}"$'\n'
        if [ "${seen}" -le "${cutoff}" ]; then
            expired+=("${id}")
        else
            kept=$((kept + 1))
        fi
    done < <(sort -u <<<"${image_ids}")
    # A full or read-only state filesystem keeps the previous record and
    # removes nothing; under set -e an unguarded write would abort dccd.
    if ! tmp=$(mktemp "${record}.XXXXXX" 2>/dev/null) ||
        ! printf '%s' "${lines}" >"${tmp}" 2>/dev/null ||
        ! mv -f "${tmp}" "${record}" 2>/dev/null; then
        [ -z "${tmp:-}" ] || rm -f "${tmp}" 2>/dev/null || true
        log_warn "Unused image cleanup skipped: unable to write ${record}"
        return 0
    fi

    local refs short
    local -a ref_list=()
    for id in "${expired[@]}"; do
        short="${id#sha256:}"
        short="${short:0:12}"
        refs=$(${SUDO} docker image inspect --format '{{join .RepoTags " "}} {{join .RepoDigests " "}}' "${id}" 2>/dev/null) || continue
        read -r -a ref_list <<<"${refs}"
        refs="${ref_list[*]}"
        if [ "${#ref_list[@]}" -eq 0 ]; then
            ${SUDO} docker image rm "${id}" >/dev/null 2>&1 || true
        else
            # Docker drops an image's digest references with its last tag, so
            # a later reference may already be gone; check the image instead.
            for ref in "${ref_list[@]}"; do
                ${SUDO} docker image rm "${ref}" >/dev/null 2>&1 || true
            done
        fi
        if ${SUDO} docker image inspect "${id}" >/dev/null 2>&1; then
            log_warn "Could not remove unused image ${refs:-<untagged>} (${short})"
        else
            log_info "Removed image ${refs:-<untagged>} (${short}), unused for at least ${IMAGE_RETENTION_DAYS} days"
        fi
    done
    if [ "${kept}" -gt 0 ]; then
        log_info "Kept ${kept} unused image(s) as rollback copies until they have been unused for ${IMAGE_RETENTION_DAYS} days"
    fi
}

# Build and execute a docker compose command as an array to avoid eval and command injection
run_compose_command() {
    local -a cmd=()
    if [ -n "${SUDO}" ]; then
        cmd+=("${SUDO}")
    fi
    # CONFIG_HASH is NOT passed via the environment here. sudo strips env vars
    # by default (env_reset), and TrueNAS-style NOPASSWD rules grant neither
    # SETENV (needed for `sudo VAR=val cmd`) nor a NOPASSWD entry for
    # /usr/bin/env (needed for `sudo env VAR=val cmd`). Either workaround would
    # cause sudo to prompt for a password, breaking unattended cron deploys.
    # Instead, the caller writes CONFIG_HASH into a dedicated .config-hash.env
    # file via write_config_hash_env() and exposes its path through the
    # _CONFIG_HASH_ENV_FILE global. We pass it to compose with --env-file so
    # ${CONFIG_HASH:-} interpolation in labels resolves correctly.
    #
    # --env-file replaces compose's automatic loading of .env in the project
    # directory, so when both files exist we pass both: --env-file <project>/.env
    # is mentioned first, then --env-file <project>/.config-hash.env, and
    # compose merges them (later wins, which lets CONFIG_HASH override anything
    # accidentally set in .env).
    cmd+=(docker compose)
    if [ -n "${_CONFIG_HASH_ENV_FILE:-}" ]; then
        local hash_dir
        hash_dir=$(dirname "${_CONFIG_HASH_ENV_FILE}")
        if [ -f "${hash_dir}/.env" ]; then
            cmd+=(--env-file "${hash_dir}/.env")
        fi
        cmd+=(--env-file "${_CONFIG_HASH_ENV_FILE}")
    fi
    cmd+=("${COMPOSE_PROFILE_ARGS[@]}")
    if [ -n "${COMPOSE_OPTS}" ]; then
        # Word-split is intentional: COMPOSE_OPTS is a controlled CLI flag (-o)
        # shellcheck disable=SC2206
        cmd+=(${COMPOSE_OPTS})
    fi
    cmd+=("$@")
    "${cmd[@]}"
}

# Pull compose images, but do not fail the deployment when a remote image is
# unavailable. `docker compose up` can still succeed with a locally cached image.
pull_compose_images_tolerant() {
    local app_name=$1
    shift
    local pull_output

    # shellcheck disable=SC2310  # pull failures are handled as warnings so deployment can continue
    if ! pull_output=$(run_compose_command --progress=plain "$@" pull 2>&1); then
        log_data INFO "Pulling images for ${app_name}" <<<"${pull_output}"
        log_warn "${app_name}: Image pull failed; continuing deployment with locally available images"
        return 0
    fi

    log_data INFO "Pulling images for ${app_name}" <<<"${pull_output}"
}

# Log each container that `up --remove-orphans` removed, from the
# "Container <name> Removed" lines in its output: an orphan of a service
# deleted from the Compose file, or a replica a smaller `deploy.replicas`
# no longer needs. Callers discard stdout, so this warns on stderr: a
# removed container must stay visible.
# Arguments: $1 = app name, $2 = Compose output
log_removed_orphans() {
    local app_name="$1" output="$2" container
    while IFS= read -r container; do
        [ -n "${container}" ] || continue
        log_warn "${app_name}: removed container ${container} (its service was deleted from the Compose file or scaled down)"
    done < <(printf '%s\n' "${output}" | awk '
        {
            for (i = 1; i < NF; i++) {
                if ($i == "Container" && $(i + 2) == "Removed") {
                    print $(i + 1)
                }
            }
        }
    ' | sort -u)
}

# Run `docker compose ... up -d --build --quiet-pull --wait --wait-timeout
# --remove-orphans`, tolerating the case where one or more services have no
# healthcheck.
#
# Compose's `--wait` exits non-zero immediately with the message
#   "container <name> has no healthcheck configured"
# when a long-running service has neither a healthcheck nor a
# service_completed_successfully dependency. The containers themselves are
# still created and started — we just cannot poll them to readiness. When
# this is the only failure cause and the containers are actually running,
# treat the deploy as successful with a warning. This lets us run
# distroless/hardened images that intentionally have no probe binaries.
#
# Args: $1 = app_name (for log messages); $2…$N = compose flag args
#       (e.g. --project-name X --file Y --file Z)
# Globals: SUDO, WAIT_TIMEOUT, COMPOSE_PROFILE_ARGS (via run_compose_command)
# Outputs: deploy output to stdout and _COMPOSE_UP_OUTPUT on real failure;
#          nothing on success. Callers that classify the failure should call
#          this in the current shell and read _COMPOSE_UP_OUTPUT: capturing
#          stdout with $(...) runs it in a subshell and loses the
#          _DEPLOY_RESTARTED update from record_container_restarts.
# Returns: 0 on success (incl. healthcheck-fallback success), 1 on real failure
compose_up_wait_tolerant() {
    local app_name=$1
    shift
    local out rc
    _COMPOSE_UP_OUTPUT=""
    # --remove-orphans removes containers of services deleted from this
    # project's Compose files. Compose keeps containers of services a profile
    # disables and exited one-shot services, because both are still defined.
    out=$(run_compose_command "$@" up -d --build --quiet-pull --wait --wait-timeout "${WAIT_TIMEOUT}" --remove-orphans 2>&1)
    rc=$?
    log_removed_orphans "${app_name}" "${out}"
    if [ "${rc}" -eq 0 ]; then
        record_container_restarts "${app_name}" "${out}"
        return 0
    fi

    if grep -q "has no healthcheck configured" <<<"${out}"; then
        # Verify the containers actually came up before declaring success.
        local running_count
        running_count=$(run_compose_command "$@" ps --status=running --quiet 2>/dev/null | wc -l)
        if [ "${running_count}" -gt 0 ]; then
            local missing
            missing=$(echo "${out}" |
                grep -oE "container [^ ]+ has no healthcheck" |
                awk '{print $2}' |
                paste -sd, -)
            log_info "${app_name}: container(s) without healthcheck (${missing}) — using \"running\" state as readiness"
            record_container_restarts "${app_name}" "${out}"
            return 0
        fi
    fi

    # Cron may hide stdout; keep the actual Compose failure on stderr.
    printf '%s\n' "${out}" | log_data ERROR "${app_name}: Docker Compose failed (exit ${rc})"
    # Preserve the output for callers that classify specific Compose errors.
    _COMPOSE_UP_OUTPUT="${out}"
    echo "${out}"
    return 1
}

# Default-mode discovery: print every Compose file under the current directory,
# sorted. Skips runtime data/ and backups/ directories, and ./tests, which holds
# test fixtures and by-hand host tests that must never be deployed.
discover_compose_files() {
    find . \( -path ./tests -o -name data -o -name backups \) -prune -o -type f \
        \( -name 'docker-compose.yml' -o -name 'docker-compose.yaml' -o -name 'compose.yaml' -o -name 'compose.yml' \) \
        -print | sort
}

# Deploy a single compose file (with optional overrides)
redeploy_compose_file() {
    local file=$1
    local -a extra_files=("${@:2}") # Optional override compose files
    local app_name
    app_name=$(basename "$(dirname "${file}")")

    # Build the compose file arguments
    local -a compose_file_args=(-f "${file}")
    for ef in "${extra_files[@]}"; do
        compose_file_args+=(-f "${ef}")
    done

    # Validate the compose file(s) before touching any running containers
    if ! ${SUDO} docker compose "${COMPOSE_PROFILE_ARGS[@]}" "${compose_file_args[@]}" config --quiet 2>/dev/null; then
        log_warn "${app_name}: Skipping deployment — compose config validation failed"
        return 0
    fi

    # Skip apps where all services require a profile that isn't active
    local _services
    _services=$(${SUDO} docker compose "${COMPOSE_PROFILE_ARGS[@]}" "${compose_file_args[@]}" config --services 2>/dev/null)
    if [ -z "${_services}" ]; then
        log_info "${app_name}: Skipping — no services match active profiles"
        return 0
    fi

    _DEPLOY_ATTEMPTED=$((_DEPLOY_ATTEMPTED + 1))
    _DEPLOY_APPS+=("${app_name}")

    # Compute and export a hash of the app's watched config path so compose.yaml
    # labels that reference ${CONFIG_HASH:-} change when config files change,
    # causing Docker Compose to recreate affected containers automatically.
    # The config.watch label in the compose file controls which path is hashed:
    #   - absent      → hash the entire ./config directory (default)
    #   - config/foo  → hash only that specific file or subdirectory
    #   - none        → disable config-change detection for this service
    local app_dir
    app_dir=$(dirname "${file}")
    local config_watch
    config_watch=$(get_config_watch_path "${file}" "${extra_files[@]+"${extra_files[@]}"}")
    CONFIG_HASH=$(compute_config_hash "${app_dir}" "${config_watch}")
    export CONFIG_HASH
    # Persist CONFIG_HASH to .env for compose interpolation; see write_config_hash_env.
    write_config_hash_env "${app_dir}" "${CONFIG_HASH}"

    # Pull images unless NO_PULL is set
    if [ "${NO_PULL}" -eq 0 ]; then
        pull_compose_images_tolerant "${app_name}" "${compose_file_args[@]}"
    else
        log_state "Skipping image pull for ${file} (no-pull mode)"
    fi

    if [ "${GRACEFUL}" -eq 1 ]; then
        run_compose_command "${compose_file_args[@]}" up -d --dry-run &>"${TMPRESTART}"
        if grep -q "Recreate" "${TMPRESTART}"; then
            log_info "Redeploying compose file for ${file}"
            _DEPLOY_CHANGED=$((_DEPLOY_CHANGED + 1))
            # shellcheck disable=SC2310  # failure is handled by the surrounding if block
            if ! compose_up_wait_tolerant "${app_name}" "${compose_file_args[@]}" >/dev/null; then
                # shellcheck disable=SC2310  # the return code selects deferral, it is not an error
                if defer_missing_external_network "${app_name}" "${file}" "${_COMPOSE_UP_OUTPUT}"; then
                    _DEPLOY_CHANGED=$((_DEPLOY_CHANGED - 1))
                    return 0
                fi
                log_error "Failed to deploy ${file} - containers may be unhealthy"
                log_missing_external_network_hint "${_COMPOSE_UP_OUTPUT}"
                _DEPLOY_ERRORS=$((_DEPLOY_ERRORS + 1))
                _DEPLOY_FAILED_APPS+=("${app_name}")
            fi
        else
            log_info "Skipping Redeploying compose file for ${file} (no change)"
            _DEPLOY_UNCHANGED=$((_DEPLOY_UNCHANGED + 1))
        fi
    else
        log_state "Redeploying compose file for ${file}"
        _DEPLOY_CHANGED=$((_DEPLOY_CHANGED + 1))
        # shellcheck disable=SC2310  # failure is handled by the surrounding if block
        if ! compose_up_wait_tolerant "${app_name}" "${compose_file_args[@]}" >/dev/null; then
            # shellcheck disable=SC2310  # the return code selects deferral, it is not an error
            if defer_missing_external_network "${app_name}" "${file}" "${_COMPOSE_UP_OUTPUT}"; then
                _DEPLOY_CHANGED=$((_DEPLOY_CHANGED - 1))
                return 0
            fi
            log_error "Failed to deploy ${file} - containers may be unhealthy"
            log_missing_external_network_hint "${_COMPOSE_UP_OUTPUT}"
            _DEPLOY_ERRORS=$((_DEPLOY_ERRORS + 1))
            _DEPLOY_FAILED_APPS+=("${app_name}")
        fi
    fi
    _DEPLOY_DONE_APPS+=("${app_name}")
}

# Deploy compose files in the given order (standard and server mode), then
# retry the ones deferred for a missing external network.
# Arguments: $@ = compose files
redeploy_compose_files() {
    _DEPLOY_DEFERRED=()
    local file
    for file in "$@"; do
        deploy_compose_app "${file}"
    done
    retry_deferred_deploys deploy_compose_app
}

# Apply the app filter, exclusion and server override for one compose file,
# then deploy it.
# Arguments: $1 = compose file
deploy_compose_app() {
    local file=$1
    local dir
    dir=$(dirname "${file}")

    # If APP_FILTER is set, only deploy the requested apps
    app_selected "${dir##*/}" || return 0

    # If EXCLUDE is set and the directory contains the pattern, skip it
    if [ -n "${EXCLUDE}" ] && [[ "${dir}" == *"${EXCLUDE}"* ]]; then
        return 0
    fi

    # Check for a server-specific compose override file
    local -a override_args=()
    if [ -n "${SERVER_NAME}" ]; then
        local override_file="${dir}/compose.${SERVER_NAME}.yaml"
        if [ -f "${override_file}" ]; then
            log_info "Applying server override: ${override_file}"
            override_args=("${override_file}")
        fi
    fi

    redeploy_compose_file "${file}" "${override_args[@]}"
}

# sync_host_init — mirror host-init.sh and its log.sh dependency to unencrypted
# boot-pool storage so the TrueNAS Post Init hook can run it at boot, before the
# encrypted apps dataset is unlocked. Idempotent and intentionally dumb: it
# overwrites the destination unconditionally on every run (no change tracking)
# and writes only to a user-owned path so it stays passwordless-cron-safe.
# TrueNAS mode only; failures are non-fatal (logged as warnings).
sync_host_init() {
    local src_script="${BASE_DIR}/scripts/host-init.sh"
    local src_lib="${BASE_DIR}/scripts/lib/log.sh"

    if [ ! -f "${src_script}" ]; then
        log_warn "host-init.sh not found at ${src_script} — skipping host-init sync"
        return 0
    fi
    if [ ! -f "${src_lib}" ]; then
        log_warn "log.sh not found at ${src_lib} — skipping host-init sync"
        return 0
    fi

    # host-init.sh sources lib/log.sh relative to its own directory, so the
    # destination must preserve the lib/ subdirectory layout.
    if ! mkdir -p "${HOST_INIT_SYNC_DEST}/lib" 2>/dev/null; then
        log_warn "Unable to create ${HOST_INIT_SYNC_DEST} — skipping host-init sync"
        return 0
    fi

    if cp -f "${src_script}" "${HOST_INIT_SYNC_DEST}/host-init.sh" &&
        cp -f "${src_lib}" "${HOST_INIT_SYNC_DEST}/lib/log.sh"; then
        chmod 0755 "${HOST_INIT_SYNC_DEST}/host-init.sh" 2>/dev/null || true
        log_state "Synced host-init.sh to ${HOST_INIT_SYNC_DEST} (boot-time copy, off encrypted pool)"
    else
        log_warn "Failed to sync host-init.sh to ${HOST_INIT_SYNC_DEST}"
    fi
}

format_incoming_commits() {
    local LC_ALL=C.UTF-8
    local range="$1" total commits line summary="" shown=0
    total=$(git "${GIT_OPTS[@]}" rev-list --count "${range}" 2>/dev/null) || return 1
    [[ "${total}" =~ ^[0-9]+$ ]] || return 1
    if [ "${total}" -eq 0 ]; then
        printf '%s' "none"
        return 0
    fi

    commits=$(git "${GIT_OPTS[@]}" log --no-color --no-show-signature --no-notes --no-patch \
        --format='%h %s' --max-count=5 "${range}" 2>/dev/null) || return 1
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        # Strip ASCII and UTF-8 C1 controls without corrupting ordinary UTF-8 text.
        line=$(printf '%s' "${line}" | LC_ALL=C tr -d '[:cntrl:]' |
            LC_ALL=C sed $'s/\xc2[\x80-\x9f]//g') || return 1
        if [ "${#line}" -gt 200 ]; then
            line="${line:0:197}..."
        fi
        summary="${summary}${summary:+; }${line}"
        shown=$((shown + 1))
    done <<<"${commits}"
    [ "${shown}" -gt 0 ] || return 1
    if [ "${total}" -gt "${shown}" ]; then
        summary="${summary}; +$((total - shown)) more"
    fi
    printf '%s' "${summary}"
}

update_compose_files() {
    local dir="$1"

    # From here on the run is recorded for the deploy verifier, failures included.
    [ "${DECRYPT_ONLY}" -eq 1 ] || _DEPLOY_STATE_ACTIVE=1

    cd "${dir}" || {
        log_error "Directory doesn't exist, exiting..."
        exit 127
    }

    # Make sure we're in a git repo
    if [ ! -d .git ]; then
        log_error "Directory is not a git repository, exiting..."
        exit 1
    else
        log_info "Git repository found!"
    fi

    # Persist core.filemode=false in the local .git/config so interactive
    # `git status` (outside dccd) also ignores executable-bit-only changes.
    # Init containers and ZFS mounts can flip the +x bit on tracked files,
    # producing spurious "modified" entries that clutter the working tree.
    # This is a one-time bootstrap; subsequent runs are a no-op when already set.
    local _filemode
    _filemode=$(git config --local --get core.filemode 2>/dev/null || echo true)
    if [ "${_filemode}" != "false" ]; then
        log_state "Setting core.filemode=false in local git config (ignore executable-bit changes)"
        git config --local core.filemode false || log_warn "Failed to set core.filemode=false"
    fi

    local SHOULD_DEPLOY=0
    local _pre_pull_apps=""

    if [ "${NO_PULL}" -eq 1 ]; then
        log_state "No-pull mode enabled, skipping git sync..."
        SHOULD_DEPLOY=1
    else
        # Rewrite SSH remote URLs to HTTPS so fetch/pull works without SSH keys (for public repos in cron)
        # Allow root to operate on non-root-owned repos (safe.directory)
        # Ignore file permission changes (init containers chown/chmod volumes, which should not dirty the working tree)
        GIT_OPTS=(-c "url.https://github.com/.insteadOf=git@github.com:" -c "safe.directory=${dir}" -c "core.filemode=false")

        # Pre-flight: detect .git/ files not owned by the current user (e.g. FETCH_HEAD
        # created by a previous root run). git fetch will fail to write to these files.
        local bad_git_files current_user
        current_user=$(whoami) || true
        bad_git_files=$(find "${dir}/.git" -maxdepth 2 ! -user "$(id -u)" -print 2>/dev/null) || true
        if [ -n "${bad_git_files}" ]; then
            log_error ".git/ contains files not owned by the current user (${current_user}):"
            local file_owner
            while IFS= read -r f; do
                file_owner=$(stat -c '%U' "${f}" 2>/dev/null) || file_owner="unknown"
                log_error "${f}  (owner: ${file_owner})"
            done <<<"${bad_git_files}"
            log_error "Fix with: sudo chown -R ${current_user} ${dir}/.git"
            exit 1
        fi

        # Pre-flight: detect git-tracked files not owned by the current user.
        # Init containers must never chown ./config (git-tracked) — but if one
        # does, git pull fails with "unable to unlink old '...': Permission denied".
        # Skip ./data and ./backups (runtime dirs legitimately owned by app UIDs).
        local bad_tracked_files
        bad_tracked_files=$(git "${GIT_OPTS[@]}" ls-files -z |
            xargs -0 -I{} find "${dir}/{}" -maxdepth 0 ! -user "$(id -u)" -print 2>/dev/null |
            grep -v '/data/' | grep -v '/backups/') || true
        if [ -n "${bad_tracked_files}" ]; then
            log_error "Git-tracked files not owned by the current user (${current_user}):"
            while IFS= read -r f; do
                file_owner=$(stat -c '%U(%u)' "${f}" 2>/dev/null) || file_owner="unknown"
                log_error "${f}  (owner: ${file_owner})"
            done <<<"${bad_tracked_files}"
            log_error "git pull will fail. Fix with: sudo chown -R ${current_user} <affected-dirs>"
            exit 1
        fi

        # Snapshot service directories before pulling — used by cleanup_orphaned_projects
        # to detect services that were removed by the incoming commits.
        _pre_pull_apps=$(find "${dir}/services" -maxdepth 2 -name 'compose.yaml' -o -name 'compose.yml' -o -name 'docker-compose.yaml' -o -name 'docker-compose.yml' 2>/dev/null |
            sed 's|.*/services/||; s|/[^/]*$||' | sort -u) || true

        # Check if there are any changes in the Git repository
        if ! git "${GIT_OPTS[@]}" fetch --quiet origin; then
            log_error "Unable to fetch changes from the remote repository (the server may be offline or unreachable)"
            exit 1
        fi

        local_hash=$(git "${GIT_OPTS[@]}" rev-parse HEAD)
        remote_hash=$(git "${GIT_OPTS[@]}" rev-parse "origin/${REMOTE_BRANCH}")

        # Check for uncommitted local changes
        uncommitted_changes=$(git "${GIT_OPTS[@]}" status --porcelain)
        if [ -n "${uncommitted_changes}" ]; then
            if [ "${FORCE}" -eq 1 ]; then
                log_warn "Uncommitted changes detected in ${dir}, continuing anyway (force mode)"
                log_warn "Note: a subsequent 'git pull' may still fail if the working tree conflicts with incoming commits"
            else
                log_error "Uncommitted changes detected in ${dir}, exiting..."
                exit 1
            fi
        fi

        # Ensure we are on the expected branch before comparing hashes or pulling
        if ! git "${GIT_OPTS[@]}" checkout --quiet "${REMOTE_BRANCH}"; then
            log_error "Unable to checkout branch ${REMOTE_BRANCH}. Verify the branch exists and there are no uncommitted changes."
            exit 1
        fi

        # Re-read local hash now that we are confirmed on the correct branch
        local_hash=$(git "${GIT_OPTS[@]}" rev-parse HEAD)
        [ -n "${_DEPLOY_PREV_COMMIT}" ] || _DEPLOY_PREV_COMMIT="${local_hash}"
        local short_local="${local_hash:0:7}"
        local short_remote="${remote_hash:0:7}"

        # Check if the local hash matches the remote hash (skip check in force mode)
        if [ "${FORCE}" -eq 1 ] || [ "${local_hash}" != "${remote_hash}" ]; then
            # Pull any changes in the Git repository
            if [ "${local_hash}" != "${remote_hash}" ]; then
                local incoming_commits pull_message
                pull_message="New commits available on origin/${REMOTE_BRANCH} — pulling (local: ${short_local}, remote: ${short_remote})"
                if incoming_commits=$(format_incoming_commits "${local_hash}..${remote_hash}"); then
                    pull_message="${pull_message} — commits: ${incoming_commits}"
                else
                    log_warn "Unable to list incoming commit subjects; continuing with git pull"
                fi
                log_state "${pull_message}"
                if ! git "${GIT_OPTS[@]}" pull --quiet origin "${REMOTE_BRANCH}"; then
                    log_error "Unable to pull changes from the remote repository (the server may be offline or unreachable)"
                    exit 1
                fi
                log_info "Pulled latest commits from origin/${REMOTE_BRANCH} (now at ${short_remote})"

                # If the script itself was updated by this pull, re-exec with the new
                # version so subsequent deployments run the updated code rather than
                # the old in-memory copy.
                local script_rel
                script_rel=$(git "${GIT_OPTS[@]}" ls-files --full-name -- "${_SCRIPT_PATH}" 2>/dev/null) || true
                local script_diff
                script_diff=$(git "${GIT_OPTS[@]}" diff --name-only "${local_hash}" "${remote_hash}" -- "${script_rel}" 2>/dev/null) || true
                if [ -n "${script_rel}" ] && [ -n "${script_diff}" ]; then
                    log_info "The dccd script itself was updated — re-executing with the new version..."
                    flush_output_buffer
                    trap - EXIT
                    # Invoke via bash so re-exec works even when the script file
                    # itself is not marked executable (common on TrueNAS Scale
                    # where the cron entry runs `bash /path/to/dccd.sh`).
                    DCCD_PREV_COMMIT="${_DEPLOY_PREV_COMMIT}" exec bash "${_SCRIPT_PATH}" "${_ORIG_ARGS[@]}"
                fi

                # Pick up server assignments added by the incoming commits so
                # the -a validation below accepts a newly assigned app.
                if [ -n "${SERVER_NAME}" ]; then
                    SERVER_APPS=()
                    parse_server_apps
                fi

                # Clean up any services that were removed by the incoming commits.
                # This applies the merged retirement and runs even when the -a
                # validation below then rejects the run: deferring it would lose
                # the removed-service list, since the next run is up to date.
                if [ -z "${DCCD_RECOVERY_APP:-}" ] && [ "${DECRYPT_ONLY}" -eq 0 ]; then
                    cleanup_orphaned_projects "${dir}" "${_pre_pull_apps}"
                fi
            else
                log_info "Already up-to-date on origin/${REMOTE_BRANCH} (${short_local}) — force mode, redeploying"
            fi

            SHOULD_DEPLOY=1
        else
            # Even when up-to-date, deploy if no containers are running (fresh server)
            local running_containers
            running_containers=$(${SUDO} docker ps --quiet 2>/dev/null | head -1) || true
            if [ -z "${running_containers}" ]; then
                log_state "Already up-to-date on origin/${REMOTE_BRANCH} (${short_local}) but no containers running — deploying"
                SHOULD_DEPLOY=1
            else
                log_state "Already up-to-date on origin/${REMOTE_BRANCH} (${short_local}) — nothing to do"
            fi
        fi
    fi

    # Reject unknown -a apps now that the checkout is current, before any
    # secret is decrypted, registry login or deployment happens.
    validate_app_filter

    # In decrypt-only mode always run decryption, even when there are no new commits
    if [ "${DECRYPT_ONLY}" -eq 1 ]; then
        SHOULD_DEPLOY=1
    fi

    if [ "${SHOULD_DEPLOY}" -eq 1 ]; then
        # In quiet mode, flush buffered output now that we know we'll deploy
        flush_output_buffer

        # Decrypt SOPS-encrypted secret files before deploying
        decrypt_sops_files

        # Auto-login to dhi.io if credentials are present in services/shared/env/.env.
        # Runs before the DECRYPT_ONLY check so the login is established even when
        # only decrypting (credentials persist for subsequent deploys).
        auto_login_dhi

        if [ "${DECRYPT_ONLY}" -eq 1 ]; then
            log_info "Decrypt-only mode enabled, skipping deployment"
            return 0
        fi

        # Verify Docker is logged in to dhi.io before pulling any images.
        # auto_login_dhi() above will have handled this if credentials are in
        # services/shared/env/.env; this catches the case where no credentials file
        # exists and no prior manual login has been done.
        check_dhi_login

        _DEPLOY_RAN=1
        if [ "${TRUENAS}" -eq 1 ]; then
            redeploy_truenas_apps
        else
            # Collect compose files; traefik must be deployed last because it
            # attaches to networks created by other projects.
            local -a traefik_files=()
            local -a other_files=()

            if [ "${#SERVER_APPS[@]}" -gt 0 ]; then
                # Server mode: build file list from the server's app list only
                for app in "${SERVER_APPS[@]}"; do
                    local compose_file="./services/${app}/compose.yaml"
                    if [ ! -f "${compose_file}" ]; then
                        log_warn "${app}: compose.yaml not found, skipping"
                        continue
                    fi
                    if [[ "${app}" == *traefik* ]]; then
                        traefik_files+=("${compose_file}")
                    else
                        other_files+=("${compose_file}")
                    fi
                done
            else
                # Default mode: discover all compose files via find
                # shellcheck disable=SC2312  # find/sort exit codes in process substitution are non-fatal
                while IFS= read -r file; do
                    if [[ "${file}" == */traefik/* ]]; then
                        traefik_files+=("${file}")
                    else
                        other_files+=("${file}")
                    fi
                done < <(discover_compose_files)
            fi

            redeploy_compose_files "${other_files[@]}" "${traefik_files[@]}"
        fi

        log_state "Cleaning up unused local builds"
        cleanup_local_builds
        log_state "Cleaning up unused images"
        cleanup_unused_images
    fi

    # Check if PRUNE is provided
    if [ "${PRUNE}" -eq 1 ]; then
        log_state "Pruning images"
        ${SUDO} docker image prune --all --force
    fi

    # Cleanup graceful file.
    if [ "${GRACEFUL}" -eq 1 ]; then
        rm -f "${TMPRESTART}"
    fi

    # Check for root-owned files (excluding data/ and backups/).
    # Git fetch/pull and SOPS decryption can create files owned by root when ran with root.
    local root_owned
    root_owned=$(find "${BASE_DIR}" \( -name data -o -name backups \) -prune -o -user root -print 2>/dev/null) || true
    if [ -n "${root_owned}" ]; then
        log_warn "Files owned by root detected (git fetch/pull or SOPS may have created them):"
        while IFS= read -r f; do
            log_warn "${f}"
        done <<<"${root_owned}"
        local current_user
        current_user=$(whoami) || true
        log_warn "To fix, run manually:"
        log_warn "find \"${BASE_DIR}\" \\( -name data -o -name backups \\) -prune -o -user root -print0 | xargs -0 -r sudo chown ${current_user}:${current_user}"
    fi

    if [ "${SHOULD_DEPLOY}" -eq 1 ]; then
        log_banner "Deployment Summary" RESULT
        local succeeded
        succeeded=$((_DEPLOY_ATTEMPTED - _DEPLOY_ERRORS))
        if [ "${_DEPLOY_ERRORS}" -eq 0 ]; then
            log_result "All ${_DEPLOY_ATTEMPTED} app(s) deployed successfully"
        else
            log_result "${succeeded}/${_DEPLOY_ATTEMPTED} app(s) deployed successfully, ${_DEPLOY_ERRORS} failed:"
            if [ "${#_DEPLOY_FAILED_APPS[@]}" -gt 0 ]; then
                for app in "${_DEPLOY_FAILED_APPS[@]}"; do
                    log_result "FAILED: ${app}"
                done
            fi
        fi
        if [ "$((_DEPLOY_CHANGED + _DEPLOY_UNCHANGED))" -gt 0 ]; then
            log_result "${_DEPLOY_CHANGED} changed, ${_DEPLOY_UNCHANGED} unchanged"
        fi
        if [ "${_DEPLOY_RESTARTED}" -gt 0 ]; then
            log_result "${_DEPLOY_RESTARTED} container(s) restarted"
        fi
    fi

}

# Set shell variable $3 (unexported) to the value of key $2 in dotenv file $1.
# Builtins only: no value reaches a child process argv or environment, which
# sudo's log_subcmds audit would log. The last assignment wins, as with
# `source`. Returns 1 when the key is absent.
read_dotenv_value() {
    local file="$1" key="$2" var="$3" line value found=1
    while IFS= read -r line || [ -n "${line}" ]; do
        line="${line%$'\r'}"
        [ "${line#"${key}="}" != "${line}" ] || continue
        value="${line#"${key}="}"
        if [ "${#value}" -ge 2 ]; then
            case "${value}" in
            \"*\" | \'*\') value="${value:1:${#value}-2}" ;;
            *) ;;
            esac
        fi
        found=0
    done <"${file}"
    [ "${found}" -eq 0 ] || return 1
    printf -v "${var}" '%s' "${value}"
}

# Simple URL encoding for query string values (handles spaces and common special chars)
url_encode_simple() {
    printf '%s' "$1" | sed 's/ /%20/g; s/&/%26/g; s/=/%3D/g; s/#/%23/g; s|/|%2F|g'
}

# Report the CD pipeline status to a Gatus external endpoint.
# Requires GATUS_URL (-G flag) and GATUS_CD_TOKEN (env var) to be set.
report_cd_status_to_gatus() {
    local success="$1"
    local error_msg="${2:-}"
    local duration="${3:-}"

    if [ -z "${GATUS_URL}" ] || [ -z "${GATUS_CD_TOKEN:-}" ]; then
        return
    fi

    # Key format: <GROUP>_<NAME> — must match the external-endpoint definition in Gatus config
    local key="Webhooks_docker-compose-cd"
    local query="success=${success}"
    [ -n "${error_msg}" ] && query="${query}&error=$(url_encode_simple "${error_msg}")"
    [ -n "${duration}" ] && query="${query}&duration=${duration}"

    # The bearer token reaches curl as a config file on stdin (a here-string),
    # never on argv or in the environment: sudo's log_subcmds audit logs both.
    local -a curl_opts=(--config - -fsSL --max-time 30 -X POST)
    local header_token="${GATUS_CD_TOKEN//\\/\\\\}"
    header_token="${header_token//\"/\\\"}"
    # --dns-servers requires curl built with c-ares (AsynchDNS), which is not universal.
    # Instead, pre-resolve the hostname via dig and use --resolve (works on all curl builds).
    if [ -n "${GATUS_DNS_SERVER}" ]; then
        local gatus_host gatus_ip
        gatus_host=$(printf '%s' "${GATUS_URL%/}" | sed 's|^https\?://||' | cut -d'/' -f1 | cut -d':' -f1)
        gatus_ip=$(dig +short "${gatus_host}" "@${GATUS_DNS_SERVER}" 2>/dev/null | grep -E '^[0-9]{1,3}\.' | head -n1) || true
        [ -n "${gatus_ip}" ] && curl_opts+=(--resolve "${gatus_host}:443:${gatus_ip}" --resolve "${gatus_host}:80:${gatus_ip}")
    fi

    local curl_output
    if curl_output=$(curl "${curl_opts[@]}" \
        "${GATUS_URL%/}/api/v1/endpoints/${key}/external?${query}" \
        <<<"header = \"Authorization: Bearer ${header_token}\"" 2>&1 >/dev/null); then
        log_info "CD status (success=${success}) reported to Gatus"
    else
        log_warn "Failed to report CD status to Gatus${curl_output:+: ${curl_output}}"
    fi
}

# Fixed docker inspect template for write_deploy_state. It reads only the
# Compose project and service labels, never Env, Mounts or other labels, and
# from HostConfig only the restart policy name, so the deploy state holds no
# secrets (renovate-agent design, RAS-06). The exit code and restart policy
# let the verifier tell a completed one-shot from a stopped service. Docker's
# json function escapes every string.
DEPLOY_STATE_TEMPLATE='{"project":{{json (index .Config.Labels "com.docker.compose.project")}},"service":{{json (index .Config.Labels "com.docker.compose.service")}},"name":{{json .Name}},"image":{{json .Config.Image}},"image_id":{{json .Image}},"created":{{json .Created}},"status":{{json .State.Status}},"health":{{if .State.Health}}{{json .State.Health.Status}}{{else}}"none"{{end}},"restarts":{{.RestartCount}},"exit_code":{{.State.ExitCode}},"restart_policy":{{json .HostConfig.RestartPolicy.Name}}}'

# Print "$@" as a JSON array of strings. Names that are not plain app names
# (letters, digits, dot, underscore, hyphen) are dropped, so nothing needs
# escaping. Repeated names are printed once, in first-seen order.
json_name_array() {
    local name out="" seen=" "
    for name in "$@"; do
        [[ "${name}" =~ ^[A-Za-z0-9._-]+$ ]] || continue
        [[ "${seen}" == *" ${name} "* ]] && continue
        seen+="${name} "
        out+="${out:+,}\"${name}\""
    done
    printf '[%s]' "${out}"
}

# Record this run for the deploy verifier: commits, result, the apps it
# deployed or failed, and the state of every Compose container from
# DEPLOY_STATE_TEMPLATE. Written atomically to DCCD_DEPLOY_STATE_FILE (default
# ${BASE_DIR}/.dccd/deploy-state.json, gitignored) at the end of every sync or
# deploy run, also when nothing changed, so a missing update means DCCD did
# not run. Decrypt-only and remove runs are not recorded. Needs only bash,
# git, date and docker; a failure logs a warning and never changes the run's
# exit status.
write_deploy_state() {
    local exit_code="$1"
    [ "${_DEPLOY_STATE_ACTIVE:-0}" -eq 1 ] || return 0

    local file="${DCCD_DEPLOY_STATE_FILE:-${BASE_DIR}/.dccd/deploy-state.json}"
    local commit prev result finished
    commit=$(git -c "safe.directory=${BASE_DIR}" -C "${BASE_DIR}" rev-parse HEAD 2>/dev/null) || commit=""
    [[ "${commit}" =~ ^[0-9a-f]{40,64}$ ]] || commit=""
    prev="${_DEPLOY_PREV_COMMIT:-}"
    [[ "${prev}" =~ ^[0-9a-f]{40,64}$ ]] || prev=""
    finished=$(date +%s 2>/dev/null) || finished=""
    [[ "${finished}" =~ ^[0-9]+$ ]] || finished=0

    if [ "${exit_code}" -ne 0 ] || [ "${_DEPLOY_ERRORS:-0}" -gt 0 ]; then
        result="failure"
    elif [ "${_DEPLOY_RAN:-0}" -eq 1 ]; then
        result="success"
    else
        result="noop"
    fi

    local -a filter_apps=()
    [ -n "${APP_FILTER:-}" ] && IFS=',' read -r -a filter_apps <<<"${APP_FILTER}"

    local apps_json="" app status seen=" "
    for app in "${_DEPLOY_APPS[@]+"${_DEPLOY_APPS[@]}"}"; do
        [[ "${app}" =~ ^[A-Za-z0-9._-]+$ ]] || continue
        [[ "${seen}" == *" ${app} "* ]] && continue
        seen+="${app} "
        status="deployed"
        # Attempted but never completed (for example set -e exited before
        # Compose ran): the deployment did not happen.
        [[ " ${_DEPLOY_DONE_APPS[*]+"${_DEPLOY_DONE_APPS[*]}"} " == *" ${app} "* ]] || status="failed"
        [[ " ${_DEPLOY_FAILED_APPS[*]+"${_DEPLOY_FAILED_APPS[*]}"} " == *" ${app} "* ]] && status="failed"
        apps_json+="${apps_json:+,}\"${app}\":\"${status}\""
    done

    # "containers" is null when Docker could not list or inspect them, so the
    # verifier sees an incomplete snapshot instead of missing containers.
    local containers="" containers_json="" ids_raw inspect_out line
    local -a ids=()
    # A run that failed before deploying (for example an invalid -a app name)
    # changed no containers; record the failure without touching Docker.
    if [ "${result}" = "failure" ] && [ "${_DEPLOY_RAN:-0}" -ne 1 ]; then
        :
    elif ids_raw=$(${SUDO} docker ps --all --quiet --no-trunc --filter "label=com.docker.compose.project" 2>/dev/null); then
        mapfile -t ids <<<"${ids_raw}"
        if [ -n "${ids[0]:-}" ]; then
            if inspect_out=$(${SUDO} docker inspect --format "${DEPLOY_STATE_TEMPLATE}" "${ids[@]}" 2>/dev/null); then
                while IFS= read -r line; do
                    [[ "${line}" == "{"*"}" ]] || continue
                    containers+="${containers:+,}${line}"
                done <<<"${inspect_out}"
            else
                log_warn "Deploy state: unable to inspect every container; recording the run without container facts"
                containers_json="null"
            fi
        fi
    else
        log_warn "Deploy state: unable to list containers; recording the run without them"
        containers_json="null"
    fi
    [ -n "${containers_json}" ] || containers_json="[${containers}]"

    local json
    json=$(printf '{"schema":1,"started_at":%s,"finished_at":%s,"exit_code":%s,"result":"%s","previous_commit":%s,"commit":%s,"app_filter":%s,"apps":{%s},"containers":%s}' \
        "${_CD_START_TIME:-0}" "${finished}" "${exit_code}" "${result}" \
        "$([ -n "${prev}" ] && printf '"%s"' "${prev}" || printf 'null')" \
        "$([ -n "${commit}" ] && printf '"%s"' "${commit}" || printf 'null')" \
        "$(json_name_array "${filter_apps[@]+"${filter_apps[@]}"}")" \
        "${apps_json}" "${containers_json}")

    local dir tmp=""
    dir=$(dirname "${file}")
    if ! mkdir -p "${dir}" 2>/dev/null ||
        ! tmp=$(mktemp "${file}.XXXXXX" 2>/dev/null) ||
        ! printf '%s\n' "${json}" >"${tmp}" 2>/dev/null ||
        ! chmod 0644 "${tmp}" 2>/dev/null ||
        ! mv -f "${tmp}" "${file}" 2>/dev/null; then
        [ -z "${tmp}" ] || rm -f "${tmp}" 2>/dev/null || true
        log_warn "Deploy state not written: unable to write ${file}"
        return 0
    fi
    log_info "Deploy state recorded (${result}) in ${file}"
}

# EXIT trap handler: report final CD status to Gatus including duration,
# flush quiet-mode buffer on error, and clean up temp files.
_handle_gatus_exit() {
    local exit_code="$1"

    # Flush buffered output on non-zero exit so errors are always visible
    if [ "${exit_code}" -ne 0 ]; then
        flush_output_buffer
    fi

    write_deploy_state "${exit_code}"

    # Report to Gatus
    if [ -n "${_CD_START_TIME:-}" ]; then
        local end_time
        end_time=$(date +%s)
        local duration=$((end_time - _CD_START_TIME))
        if [ "${exit_code}" -eq 0 ] && [ "${_DEPLOY_ERRORS}" -eq 0 ]; then
            report_cd_status_to_gatus "true" "" "${duration}s"
        elif [ "${_DEPLOY_ERRORS}" -gt 0 ]; then
            report_cd_status_to_gatus "false" "${_DEPLOY_ERRORS} deployment(s) failed - check logs for details" "${duration}s"
        else
            report_cd_status_to_gatus "false" "CD pipeline exited with code ${exit_code}" "${duration}s"
        fi
    fi

    # Clean up quiet-mode buffer
    [ -n "${_QUIET_BUF}" ] && rm -f "${_QUIET_BUF}"
    # A non-zero return from an EXIT trap function under set -e replaces the
    # script's exit status, so always return 0 to keep the original one.
    return 0
}

usage() {
    cat <<EOF

    Usage: $0 [OPTIONS]

    Options:
      -a <name>       Only deploy the specified app(s) (optional - matches directory names; repeat -a or use a comma list for several apps, deployed in one run; an unknown app fails the run before anything is decrypted or deployed)
      -b <name>       Specify the remote branch to track (default: main)
      -B              Check database backup jobs and dccd.backup=oneshot jobs within 48 hours and run services/<app>/backup-check.sh hooks (scoped to the apps when -a is used)
      -d <path>       Specify the base directory of the git repository (required)
      -D              Decrypt-only: git sync then decrypt all SOPS secret files, skip deploying
      -f              Force redeploy, skip the hash comparison check (optional)
      -g              Graceful, only restart containers that will be recreated (optional)
      -h              Show this help message
      -q              Quiet mode: suppress output unless a deployment or error occurs (ideal for cron)
      -k <path>       Specify the path to the Age private key file for SOPS decryption (required when *.sops.env files exist)
      -n              No-pull mode: skip pulling images, use local images only (optional)
      -o <options>    Additional options to pass directly to \`docker compose...\` (optional)
      -p              Specify if you want to prune docker images (default: don't prune)
      -R <name>       Tear down the specified app (server-aware: applies compose overrides, uses correct project name)
      -s <path>       Specify the directory to install the SOPS binary (default: <BASE_DIR>/bin)
      -t              TrueNAS Scale mode: deploy apps from services/ using ix-<app> project names (optional)
      -w <seconds>    Timeout in seconds to wait for containers to become healthy (default: 60, 0 = no timeout)
      -x <path>       Exclude directories matching the specified pattern (optional - relative to the base directory)
      -G <url>        Gatus instance URL to report CD status to (optional - falls back to GATUS_URL/GATUS_CD_TOKEN from services/gatus/.env)
      -r <ip>         DNS server to use for Gatus curl calls (optional - overrides system resolver for Gatus only, requires curl with c-ares)
      -S <server>     Server mode: deploy only apps assigned to <server> in servers.yaml (mutually exclusive with -t; combine with -a to target specific apps)

    Example:    /path/to/dccd.sh -b master -d /path/to/git_repo -g -k /path/to/age/keys.txt -o "--env-file /path/to/my.env" -p -x ignore_this_directory
    TrueNAS:    /path/to/dccd.sh -t -d /path/to/git_repo -k /path/to/age/keys.txt -p
    Cron:       /path/to/dccd.sh -t -d /path/to/git_repo -x shared -q
    Local:      /path/to/dccd.sh -d /path/to/git_repo -f -n -a plex
    Two apps:   /path/to/dccd.sh -d /path/to/git_repo -f -a dozzle -a drawio
    Server:     /path/to/dccd.sh -d /path/to/git_repo -S svlazext -k /path/to/age.key -f
    Server+app: /path/to/dccd.sh -d /path/to/git_repo -S svlazext -k /path/to/age.key -f -a plex
    Remove:     /path/to/dccd.sh -d /path/to/git_repo -R openspeedtest

EOF
    exit 1
}

########################################
# Source guard: when DCCD_TESTING=1, stop here so tests can source
# individual functions without executing the main flow.
########################################
if [[ "${DCCD_TESTING:-}" == "1" ]]; then
    # shellcheck disable=SC2317  # invoked indirectly when sourced with DCCD_TESTING=1
    return 0 2>/dev/null || true
fi

########################################
# Guard: refuse to run as root to prevent git/file ownership issues
########################################
# shellcheck disable=SC2312  # id -u always succeeds
if [ "$(id -u)" -eq 0 ]; then
    echo "ERROR: Do not run this script as root. Run as truenas_admin instead." >&2
    echo "       Ensure passwordless sudo is configured for docker:" >&2
    echo "       truenas_admin ALL=(ALL) NOPASSWD: /usr/bin/docker" >&2
    exit 1
fi

########################################
# Options
########################################

_APP_OPTION_SEEN=0
while getopts ":a:b:Bd:DfgG:k:hno:pqR:r:s:S:tw:x:" opt; do
    case "${opt}" in
    a)
        _APP_OPTION_SEEN=1
        add_app_filter "${OPTARG}"
        ;;
    b)
        REMOTE_BRANCH="${OPTARG}"
        ;;
    B)
        CHECK_BACKUPS=1
        ;;
    d)
        BASE_DIR="${OPTARG}"
        ;;
    D)
        DECRYPT_ONLY=1
        ;;
    f)
        FORCE=1
        ;;
    g)
        GRACEFUL=1
        ;;
    h)
        usage
        ;;
    n)
        NO_PULL=1
        ;;
    k)
        SOPS_AGE_KEY_FILE="${OPTARG}"
        ;;
    o)
        COMPOSE_OPTS="${OPTARG}"
        ;;
    p)
        PRUNE=1
        ;;
    q)
        QUIET=1
        ;;
    R)
        REMOVE_APP="${OPTARG}"
        ;;
    s)
        SOPS_INSTALL_DIR="${OPTARG}"
        ;;
    S)
        SERVER_NAME="${OPTARG}"
        ;;
    t)
        TRUENAS=1
        ;;
    w)
        WAIT_TIMEOUT="${OPTARG}"
        ;;
    x)
        EXCLUDE="${OPTARG}"
        ;;
    G)
        GATUS_URL="${OPTARG}"
        ;;
    r)
        GATUS_DNS_SERVER="${OPTARG}"
        ;;
    \?)
        echo "Invalid option: -${OPTARG}" >&2
        usage
        ;;
    :)
        echo "Option -${OPTARG} requires an argument." >&2
        usage
        ;;
    *)
        usage
        ;;
    esac
done

########################################
# Script starts here
########################################

# Preserve original CLI args and absolute script path so the script can
# re-exec itself if a git pull updates the script file on disk.
_ORIG_ARGS=("$@")
_SCRIPT_PATH=$(readlink -f "$0" 2>/dev/null)
if [ -z "${_SCRIPT_PATH}" ]; then
    # readlink not available; resolve the absolute path manually
    _script_dir=$(dirname "$0")
    _script_name=$(basename "$0")
    _SCRIPT_PATH=$(cd "${_script_dir}" && pwd)/${_script_name}
    unset _script_dir _script_name
fi

# Check if BASE_DIR is provided
if [ -z "${BASE_DIR}" ]; then
    log_error "The base directory (-d) is required, exiting..."
    usage
fi

# An -a without any app name must not silently widen the run to every app
if [ "${_APP_OPTION_SEEN}" -eq 1 ] && [ -z "${APP_FILTER}" ]; then
    log_error "Option -a requires at least one app name"
    usage
fi

dccd_acquire_lock || exit $?
dccd_check_maintenance || exit $?

# Do not buffer coordination failures: cron must report why deployment stopped.
if [ "${QUIET}" -eq 1 ]; then
    _QUIET_BUF=$(mktemp /tmp/dccd-quiet.XXXXXX)
    enable_quiet_mode
fi
log_info "Base directory is set to ${BASE_DIR}"

# Check if REMOTE_BRANCH is provided
if [ -z "${REMOTE_BRANCH}" ]; then
    log_info "The remote branch isn't specified, so using ${REMOTE_BRANCH}"
else
    log_info "The remote branch is set to ${REMOTE_BRANCH}"
fi

# Forward COMPOSE_PROFILES as --profile CLI flags (sudo strips env vars,
# so the COMPOSE_PROFILES env var wouldn't reach docker compose).
COMPOSE_PROFILE_ARGS=()
if [ -n "${COMPOSE_PROFILES:-}" ]; then
    IFS=',' read -ra _profiles <<<"${COMPOSE_PROFILES}"
    for _p in "${_profiles[@]}"; do
        COMPOSE_PROFILE_ARGS+=(--profile "${_p}")
    done
    unset _profiles _p
    log_info "Docker Compose profiles: ${COMPOSE_PROFILES}"
fi

# Check if COMPOSE_OPTS is provided
if [ -n "${COMPOSE_OPTS}" ]; then
    log_info "Using additional docker compose options: ${COMPOSE_OPTS}"
fi

# Check if EXCLUDE is provided
if [ -n "${EXCLUDE}" ]; then
    log_info "Will be excluding pattern ${EXCLUDE}"
fi

# Check if FORCE mode is enabled
if [ "${FORCE}" -eq 1 ]; then
    log_info "Force mode enabled, will redeploy regardless of hash match"
fi

# Check if NO_PULL mode is enabled
if [ "${NO_PULL}" -eq 1 ]; then
    log_info "No-pull mode enabled, will skip pulling images"
fi

# Check if backup freshness validation is enabled
if [ "${CHECK_BACKUPS}" -eq 1 ]; then
    log_info "Backup freshness check enabled (maximum age: ${BACKUP_MAX_AGE_HOURS}h)"
fi

# Check if APP_FILTER is provided
if [ -n "${APP_FILTER}" ]; then
    log_info "Will only deploy $(describe_app_filter)"
fi

# Check if SERVER_NAME is provided and validate mutual exclusivity
if [ -n "${SERVER_NAME}" ]; then
    if [ "${TRUENAS}" -eq 1 ]; then
        log_error "-S (server mode) and -t (TrueNAS mode) are mutually exclusive"
        exit 1
    fi
    log_info "Server mode enabled for '${SERVER_NAME}'"
fi

# Resolve SOPS install directory now that BASE_DIR is known
if [ -z "${SOPS_INSTALL_DIR}" ]; then
    SOPS_INSTALL_DIR="${BASE_DIR}/bin"
fi
log_info "SOPS install directory is set to ${SOPS_INSTALL_DIR}"

# Resolve SOPS Age key file now that BASE_DIR is known
if [ -z "${SOPS_AGE_KEY_FILE}" ]; then
    SOPS_AGE_KEY_FILE="${BASE_DIR}/age.key"
fi
log_info "SOPS Age key file is set to ${SOPS_AGE_KEY_FILE}"

# Check if TRUENAS mode is enabled
if [ "${TRUENAS}" -eq 1 ]; then
    log_info "TrueNAS Scale mode enabled (apps base: ${TRUENAS_APPS_BASE})"
fi

log_info "Wait timeout is set to ${WAIT_TIMEOUT}s (0 = no timeout)"

# Read GATUS_CD_TOKEN, DOMAINNAME and GATUS_URL from the already-decrypted
# gatus .env into unexported shell variables. Never source or `set -a` a
# secrets file here: exported values reach every child process, and sudo's
# log_subcmds audit (on by default in TrueNAS 24.10-25.10) logs each child's
# full environment to the journal. The -G flag takes precedence over the file.
_gatus_env="${BASE_DIR}/services/gatus/.env"
if [ -f "${_gatus_env}" ]; then
    _saved_gatus_url="${GATUS_URL}"
    _saved_gatus_dns="${GATUS_DNS_SERVER}"
    read_dotenv_value "${_gatus_env}" GATUS_CD_TOKEN GATUS_CD_TOKEN || true
    read_dotenv_value "${_gatus_env}" DOMAINNAME DOMAINNAME || true
    read_dotenv_value "${_gatus_env}" GATUS_URL GATUS_URL || true
    # Restore CLI-supplied URL so -G always takes precedence over the file
    if [ -n "${_saved_gatus_url}" ]; then
        GATUS_URL="${_saved_gatus_url}"
    elif [ -n "${DOMAINNAME:-}" ] && [ -z "${GATUS_URL}" ]; then
        GATUS_URL="https://status.${DOMAINNAME}"
    fi
    # Restore CLI-supplied DNS server so -r always takes precedence over the file
    if [ -n "${_saved_gatus_dns}" ]; then
        GATUS_DNS_SERVER="${_saved_gatus_dns}"
    else
        GATUS_DNS_SERVER=""
    fi
fi

# Check if Gatus CD reporting is configured
if [ -n "${GATUS_URL}" ]; then
    if [ -n "${GATUS_CD_TOKEN:-}" ]; then
        if [ -n "${GATUS_DNS_SERVER}" ]; then
            log_info "Gatus CD reporting enabled (${GATUS_URL}, DNS: ${GATUS_DNS_SERVER})"
        else
            log_info "Gatus CD reporting enabled (${GATUS_URL})"
        fi
    else
        log_warn "GATUS_URL is set but GATUS_CD_TOKEN is missing - Gatus reporting disabled"
    fi
fi

# Parse server app list if server mode is enabled. Requested -a apps are
# checked against it after the git sync (validate_app_filter), so an app
# assigned by the incoming commits is accepted.
if [ -n "${SERVER_NAME}" ]; then
    parse_server_apps
fi

_CD_START_TIME=$(date +%s)
# Only report CD status to Gatus for full deployments, not app-filtered runs
if [ -z "${APP_FILTER}" ]; then
    trap '_handle_gatus_exit $?' EXIT
else
    # App-filtered runs still need quiet-mode cleanup
    # shellcheck disable=SC2154  # ec is assigned inside the trap at runtime via $?
    trap 'ec=$?; [ "${ec}" -ne 0 ] && flush_output_buffer; write_deploy_state "${ec}"; [ -n "${_QUIET_BUF}" ] && rm -f "${_QUIET_BUF}"' EXIT
fi

# Remove mode: tear down a single app and exit
if [ -n "${REMOVE_APP}" ]; then
    log_state "Remove mode — tearing down '${REMOVE_APP}'"

    local_compose="${BASE_DIR}/services/${REMOVE_APP}/compose.yaml"

    if [ "${TRUENAS}" -eq 1 ]; then
        project_name="ix-${REMOVE_APP#_}"
    else
        project_name="${REMOVE_APP}"
    fi

    # Try a clean docker compose down if the compose file still exists
    if [ -f "${local_compose}" ]; then
        compose_args=(-f "${local_compose}")
        # Apply server-specific override if present
        if [ -n "${SERVER_NAME}" ]; then
            override="${BASE_DIR}/services/${REMOVE_APP}/compose.${SERVER_NAME}.yaml"
            if [ -f "${override}" ]; then
                log_info "Applying server override: ${override}"
                compose_args+=(-f "${override}")
            fi
        fi
        log_state "Running docker compose down for '${REMOVE_APP}' (project: ${project_name})"
        ${SUDO} docker compose "${COMPOSE_PROFILE_ARGS[@]}" "${compose_args[@]}" -p "${project_name}" down --remove-orphans || true
    else
        # Compose file already gone — fall back to label-based cleanup
        log_info "Compose file not found — using label-based cleanup"
        remove_compose_project "${project_name}"
    fi

    log_state "Done removing '${REMOVE_APP}'"
    exit 0
fi

update_compose_files "${BASE_DIR}"

# Mirror the boot-time host setup script to unencrypted storage so it survives
# the next reboot even while the apps dataset is still locked (TrueNAS only).
if [ "${TRUENAS}" -eq 1 ]; then
    sync_host_init
fi

_backup_check_failed=0
if [ "${CHECK_BACKUPS}" -eq 1 ]; then
    # One pass per requested app, or a single unscoped pass without -a
    _backup_apps=("")
    if [ -n "${APP_FILTER}" ]; then
        IFS=',' read -r -a _backup_apps <<<"${APP_FILTER}"
    fi
    for _backup_app in "${_backup_apps[@]}"; do
        _backup_project="${_backup_app}"
        if [ -n "${_backup_project}" ] && [ "${TRUENAS}" -eq 1 ]; then
            _backup_project="ix-${_backup_project#_}"
        fi
        # shellcheck disable=SC2310  # failure is returned after execution timing is logged
        if ! check_backup_jobs "${_backup_project}"; then
            _backup_check_failed=1
        fi
        # shellcheck disable=SC2310  # failure is returned after execution timing is logged
        if ! run_app_backup_checks "${_backup_app}"; then
            _backup_check_failed=1
        fi
    done
fi

_end_time=$(date +%s)
_elapsed_time=$((_end_time - _CD_START_TIME))
log_info "Total execution time: ${_elapsed_time}s"

if [ "${_backup_check_failed}" -eq 1 ]; then
    exit 1
fi

if [ -n "${APP_FILTER}" ] && [ "${_DEPLOY_ERRORS}" -gt 0 ]; then
    _app_description=$(describe_app_filter)
    log_error "${_app_description^} deployment failed"
    exit 1
fi

log_state "Done!"
