#!/usr/bin/env bash
# One-time (and rotation) bootstrap for OpenClaw's read-only Home Assistant
# access. Run on svlnas as the normal apps user, not with sudo:
#   bash scripts/openclaw-ha-token.sh [--output FILE]
#
# It prompts for a Home Assistant owner login, creates (or repairs) the
# non-admin user "openclaw", issues a long-lived access token for it, writes
# HOME_ASSISTANT_TOKEN into services/openclaw/secret.sops.env with SOPS and then
# revokes the previous tokens. The token and all passwords are never printed,
# logged, put in argv or in the environment. See services/openclaw/README.md.

set +x +v
set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/log.sh disable=SC1091
. "${_SCRIPT_DIR}/lib/log.sh"
# shellcheck source=lib/deployment-lock.sh disable=SC1091
. "${_SCRIPT_DIR}/lib/deployment-lock.sh"
# shellcheck source=sops-common.sh disable=SC1091
. "${_SCRIPT_DIR}/sops-common.sh"
# shellcheck disable=SC2034
LOG_TAG="openclaw-ha-token"

REPO_ROOT="$(cd "${_SCRIPT_DIR}/.." && pwd -P)"
# The shared deployment lock and maintenance marker live in the apps directory.
# OPENCLAW_HA_TOKEN_BASE_DIR exists so the tests can use a scratch directory.
BASE_DIR="${OPENCLAW_HA_TOKEN_BASE_DIR:-${REPO_ROOT}}"
HA_CONTAINER="home-assistant"
HA_USER="openclaw"
TOKEN_CLIENT_NAME="openclaw-ha-readonly"
SECRET_VARIABLE="HOME_ASSISTANT_TOKEN"
HELPER_FILE="${_SCRIPT_DIR}/lib/openclaw-ha-token.py"
SECRET_FILE="${OPENCLAW_SECRET_FILE:-${REPO_ROOT}/services/openclaw/secret.sops.env}"
# TTY_DEVICE is overridable so the tests can feed the prompts.
TTY_DEVICE="${OPENCLAW_HA_TOKEN_TTY:-/dev/tty}"
OUTPUT_FILE=""
TEMP_TARGET=""
ADMIN_USER=""
ADMIN_PASSWORD=""
MFA_CODE=""
OPENCLAW_PASSWORD=""
TOKEN=""
TOKEN_ID=""
declare -a DOCKER=()

usage() {
    cat <<EOF
Usage: bash scripts/openclaw-ha-token.sh [--output FILE | --revoke-old]

Creates the non-admin Home Assistant user '${HA_USER}', issues a long-lived
access token for it and stores it as ${SECRET_VARIABLE} in
services/openclaw/secret.sops.env. Re-running rotates the token: the new one is
stored first, then the previous ones are revoked.

  --output FILE   Write the updated encrypted file to FILE and leave the
                  repository file untouched (keeps the git working tree clean).
                  The previous token is not revoked, so the deployed container
                  keeps working until the new file is imported and deployed.
  --revoke-old    After that import and deployment, revoke every token except
                  the one stored in the repository secret.

Prompts (from the terminal only, nothing is stored or echoed):
  Home Assistant owner username, password, and an optional MFA code.

Key lookup: SOPS_BIN, SOPS_AGE_KEY_FILE and SOPS_AGE_KEY_CMD are honoured.
Defaults are <apps dir>/bin/sops-<version> and <apps dir>/age.key, as used by
dccd.sh. OPENCLAW_SECRET_FILE overrides the target file.
EOF
}

cleanup() {
    local status=$?

    if [[ -n "${TEMP_TARGET}" ]]; then
        rm -f -- "${TEMP_TARGET}"
    fi
    unset ADMIN_PASSWORD OPENCLAW_PASSWORD MFA_CODE TOKEN
    return "${status}"
}
trap cleanup EXIT

fail() {
    log_error "$1"
    exit 1
}

manual_fallback_help() {
    log_hint "Alternative: follow 'Manual fallback' in services/openclaw/README.md (create the user and token in the Home Assistant UI, then add ${SECRET_VARIABLE} with 'sops edit')."
}

resolve_sops() {
    local version
    local candidate

    if [[ -z "${SOPS_BIN:-}" ]]; then
        version="$(sed -n 's/^SOPS_VERSION="\(v[0-9.]*\)".*/\1/p' "${_SCRIPT_DIR}/dccd.sh" | head -n 1)"
        candidate="${REPO_ROOT}/bin/sops-${version}"
        if [[ -n "${version}" && -x "${candidate}" ]]; then
            SOPS_BIN="${candidate}"
        elif command -v sops >/dev/null 2>&1; then
            SOPS_BIN="$(command -v sops)"
        else
            log_error "sops not found (looked for ${candidate} and 'sops' on PATH)"
            manual_fallback_help
            exit 1
        fi
    fi
    export SOPS_BIN
    # shellcheck disable=SC2310
    sops_bin_resolve || exit 1
}

check_sops_access() {
    if [[ -z "${SOPS_AGE_KEY_CMD:-}" && -z "${SOPS_AGE_KEY:-}" ]]; then
        SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${REPO_ROOT}/age.key}"
        export SOPS_AGE_KEY_FILE
        if [[ ! -r "${SOPS_AGE_KEY_FILE}" ]]; then
            log_error "Age key not readable: ${SOPS_AGE_KEY_FILE}. This host cannot decrypt SOPS files."
            manual_fallback_help
            exit 1
        fi
    fi

    if [[ ! -f "${SECRET_FILE}" || -L "${SECRET_FILE}" || ! -r "${SECRET_FILE}" || ! -w "${SECRET_FILE}" ]]; then
        fail "Target must be an existing readable and writable regular file: ${SECRET_FILE}"
    fi
    # shellcheck disable=SC2310
    if ! sops_is_encrypted_dotenv "${SECRET_FILE}"; then
        fail "Target is not a SOPS-encrypted dotenv file: ${SECRET_FILE}"
    fi
    # shellcheck disable=SC2310
    if ! run_sops decrypt --input-type dotenv --output-type dotenv "${SECRET_FILE}" >/dev/null; then
        log_error "SOPS cannot decrypt ${SECRET_FILE} with the available key"
        manual_fallback_help
        exit 1
    fi
}

check_docker() {
    if docker info >/dev/null 2>&1; then
        DOCKER=(docker)
    elif sudo docker info >/dev/null 2>&1; then
        DOCKER=(sudo docker)
    else
        fail "Docker is not reachable (tried 'docker' and 'sudo docker')"
    fi

    if [[ "$("${DOCKER[@]}" inspect -f '{{.State.Running}}' "${HA_CONTAINER}" 2>/dev/null || true)" != "true" ]]; then
        fail "Container ${HA_CONTAINER} is not running. Deploy Home Assistant first (dccd-app home-assistant)."
    fi
    if ! "${DOCKER[@]}" exec "${HA_CONTAINER}" python3 -c 'import aiohttp' >/dev/null 2>&1; then
        fail "python3 with aiohttp is not available inside ${HA_CONTAINER}"
    fi
    if [[ ! -r "${HELPER_FILE}" ]]; then
        fail "Helper not found: ${HELPER_FILE}"
    fi
}

prompt_credentials() {
    if [[ ! -r "${TTY_DEVICE}" ]]; then
        fail "An interactive terminal is required to enter the Home Assistant credentials"
    fi

    exec 3<"${TTY_DEVICE}"
    printf 'Home Assistant owner username: ' >&2
    IFS= read -r ADMIN_USER <&3 || true
    printf 'Home Assistant owner password (hidden): ' >&2
    IFS= read -r -s ADMIN_PASSWORD <&3 || true
    printf '\n' >&2
    printf 'MFA code (press Enter if none): ' >&2
    IFS= read -r -s MFA_CODE <&3 || true
    printf '\n' >&2
    exec 3<&-

    if [[ -z "${ADMIN_USER}" || -z "${ADMIN_PASSWORD}" ]]; then
        fail "Username and password are required"
    fi
}

generate_password() {
    local value

    value="$(od -An -N 32 -tx1 /dev/urandom | tr -d '[:space:]')"
    if [[ ! "${value}" =~ ^[0-9a-f]{64}$ ]]; then
        fail "Unable to generate a random password"
    fi
    OPENCLAW_PASSWORD="${value}"
    unset value
}

# Runs the helper inside the Home Assistant container. The secrets travel over
# stdin as six lines, so nothing sensitive appears in the process list.
run_helper() {
    local mode="$1"
    local keep_id="${2:-}"
    local code

    code="$(<"${HELPER_FILE}")"
    printf '%s\n%s\n%s\n%s\n%s\n%s\n' \
        "${mode}" "${ADMIN_USER}" "${ADMIN_PASSWORD}" "${MFA_CODE}" \
        "${OPENCLAW_PASSWORD}" "${keep_id}" |
        "${DOCKER[@]}" exec -i "${HA_CONTAINER}" python3 -c "${code}" \
            "${HA_USER}" "${TOKEN_CLIENT_NAME}"
}

provision_token() {
    local output
    local line

    log_step "Creating or repairing user '${HA_USER}' and issuing a token"
    # shellcheck disable=SC2310
    if ! output="$(run_helper provision)"; then
        fail "Home Assistant provisioning failed (see the error code above); nothing was changed in SOPS"
    fi
    while IFS= read -r line; do
        case "${line}" in
        TOKEN=*) TOKEN="${line#TOKEN=}" ;;
        TOKEN_ID=*) TOKEN_ID="${line#TOKEN_ID=}" ;;
        *) ;;
        esac
    done <<<"${output}"
    unset output line
    if [[ -z "${TOKEN}" || -z "${TOKEN_ID}" ]]; then
        fail "The helper returned no token; nothing was changed in SOPS"
    fi
}

store_token() {
    local stored

    umask 077
    TEMP_TARGET="$(mktemp "${SECRET_FILE}.ha-token.XXXXXX")"
    cp -p -- "${SECRET_FILE}" "${TEMP_TARGET}" ||
        fail "Failed to create an encrypted working copy of ${SECRET_FILE}"

    # shellcheck disable=SC2310
    if ! printf '"%s"\n' "${TOKEN}" |
        run_sops set --input-type dotenv --output-type dotenv --value-stdin \
            "${TEMP_TARGET}" "[\"${SECRET_VARIABLE}\"]" >/dev/null; then
        fail "SOPS failed to set ${SECRET_VARIABLE}; ${SECRET_FILE} is unchanged. The new token exists in Home Assistant; re-run to replace it."
    fi

    # shellcheck disable=SC2310
    if ! stored="$(run_sops decrypt --input-type dotenv --output-type dotenv \
        --extract "[\"${SECRET_VARIABLE}\"]" "${TEMP_TARGET}")" ||
        [[ "${stored}" != "${TOKEN}" ]]; then
        unset stored
        fail "The re-encrypted file did not verify; ${SECRET_FILE} is unchanged. Re-run to replace the token."
    fi
    unset stored

    if [[ -n "${OUTPUT_FILE}" ]]; then
        mv -f -- "${TEMP_TARGET}" "${OUTPUT_FILE}" ||
            fail "Failed to write ${OUTPUT_FILE}"
        TEMP_TARGET=""
        log_result "Wrote the updated encrypted file to ${OUTPUT_FILE}; ${SECRET_FILE} is unchanged"
    else
        mv -f -- "${TEMP_TARGET}" "${SECRET_FILE}" ||
            fail "Failed to replace ${SECRET_FILE}; the original is unchanged"
        TEMP_TARGET=""
        log_result "Stored ${SECRET_VARIABLE} in ${SECRET_FILE}"
    fi
}

revoke_old_tokens() {
    local output

    log_step "Revoking previous '${TOKEN_CLIENT_NAME}' tokens"
    # shellcheck disable=SC2310
    if ! output="$(run_helper revoke "${TOKEN_ID}")"; then
        log_warn "The new token is stored, but revoking the previous tokens failed. Re-run this script to retry."
        return 3
    fi
    log_info "Revoked previous tokens (${output#REVOKED=})"
}

# Revokes every managed token except the one in the repository secret. Run it
# after a --output file was imported and deployed.
revoke_stored_old_tokens() {
    local output

    log_step "Revoking tokens other than the one stored in ${SECRET_FILE}"
    # shellcheck disable=SC2310
    if ! TOKEN="$(run_sops decrypt --input-type dotenv --output-type dotenv \
        --extract "[\"${SECRET_VARIABLE}\"]" "${SECRET_FILE}")" || [[ -z "${TOKEN}" ]]; then
        fail "Unable to read ${SECRET_VARIABLE} from ${SECRET_FILE}; nothing was revoked"
    fi
    # shellcheck disable=SC2310
    if ! output="$(run_helper revoke-stored "${TOKEN}")"; then
        fail "Revoking failed (see the error code above); the stored token was not touched"
    fi
    log_result "Revoked previous tokens (${output#REVOKED=})"
}

# Take the same lock as dccd.sh and truenas-recover-app.sh, and refuse to run
# while a recovery is paused, so rotation cannot change the secret or revoke the
# credential during a deployment or an OpenClaw recovery.
acquire_lock() {
    local status=0

    # shellcheck disable=SC2310
    dccd_acquire_lock || status=$?
    if ((status != 0)); then
        fail "Cannot take the deployment lock in ${BASE_DIR}; retry when the running deployment or recovery finishes"
    fi
    # shellcheck disable=SC2310
    dccd_check_maintenance || status=$?
    if ((status != 0)); then
        fail "Deployments are paused for a recovery; finish it before rotating the token"
    fi
}

main() {
    local status=0
    local revoke_only=false

    while (($#)); do
        case "$1" in
        -h | --help)
            usage
            return 0
            ;;
        --output)
            [[ -n "${2:-}" ]] || fail "--output needs a file path"
            OUTPUT_FILE="$2"
            shift 2
            ;;
        --revoke-old)
            revoke_only=true
            shift
            ;;
        *)
            usage >&2
            return 2
            ;;
        esac
    done
    if [[ "${revoke_only}" == true && -n "${OUTPUT_FILE}" ]]; then
        fail "--revoke-old cannot be combined with --output"
    fi

    acquire_lock
    resolve_sops
    check_sops_access
    check_docker
    prompt_credentials
    generate_password
    if [[ "${revoke_only}" == true ]]; then
        revoke_stored_old_tokens
        unset ADMIN_PASSWORD OPENCLAW_PASSWORD MFA_CODE TOKEN
        return 0
    fi
    provision_token
    store_token
    # With --output the deployed token is still the previous one, so it must
    # stay valid until the new file is imported and deployed.
    if [[ -z "${OUTPUT_FILE}" ]]; then
        revoke_old_tokens || status=$?
    fi
    unset ADMIN_PASSWORD OPENCLAW_PASSWORD MFA_CODE TOKEN

    if ((status == 0)); then
        if [[ -n "${OUTPUT_FILE}" ]]; then
            log_hint "The repository secret is unchanged and the previous token is still valid. Import ${OUTPUT_FILE} into ${SECRET_FILE} (for example through a pull request that merges the encrypted file), run 'dccd-app openclaw' so the container uses the new token, then run 'bash scripts/openclaw-ha-token.sh --revoke-old' to revoke the older tokens."
        else
            log_hint "Next: run 'dccd-app openclaw' so the container picks up ${SECRET_VARIABLE}."
            log_hint "The repository checkout is now modified (git status). Commit the encrypted file through a pull request, then reset it here, or non-forced dccd runs stop on the dirty tree."
        fi
    fi
    return "${status}"
}

main "$@"
