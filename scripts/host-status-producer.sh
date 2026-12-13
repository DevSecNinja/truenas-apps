#!/usr/bin/env bash
# Writes a minimal, secret-free host status snapshot as JSON for the
# host-status app (served read-only by services/host-status).
#
# Runs as root from cron on svlazext (see services/host-status/README.md).
# Dependencies: bash, docker CLI, apt-get, and coreutils — all present on the
# Debian host. No jq, so JSON is assembled with printf.
#
# Usage: host-status-producer.sh [OUTPUT_FILE]
#   OUTPUT_FILE defaults to /opt/apps/services/host-status/data/status.json

set -euo pipefail

OUTPUT_FILE="${1:-${STATUS_FILE:-/opt/apps/services/host-status/data/status.json}}"
OUTPUT_DIR="$(dirname "${OUTPUT_FILE}")"
APT_STAMP_DIR="${APT_STAMP_DIR:-/var/lib/apt/periodic}"
REBOOT_REQUIRED_FILE="${REBOOT_REQUIRED_FILE:-/var/run/reboot-required}"

json_escape() {
    local value="${1}"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    printf '%s' "${value}"
}

file_mtime() {
    if [ -f "${1}" ]; then
        stat -c %Y "${1}"
    else
        printf '0'
    fi
}

is_oneshot() {
    case "${1}" in
    *-init | adguard-unbound-flush) return 0 ;;
    *) return 1 ;;
    esac
}

collect_containers() {
    local ids
    containers_json=""
    containers_total=0
    containers_unhealthy=0
    inspect_failures=0

    if ! ids="$(docker ps -aq 2>/dev/null)"; then
        docker_ok="false"
        return 0
    fi
    docker_ok="true"

    local id line name state health exit_code problem
    for id in ${ids}; do
        line="$(docker inspect -f '{{.Name}}|{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}|{{.State.ExitCode}}' "${id}" 2>/dev/null)" || {
            inspect_failures=$((inspect_failures + 1))
            continue
        }
        IFS='|' read -r name state health exit_code <<<"${line}"
        name="${name#/}"
        containers_total=$((containers_total + 1))

        # Only known one-shot containers may exit 0; everything else that is
        # not running, or any failing healthcheck, counts as a problem.
        problem=0
        if [ "${state}" = "exited" ] && [ "${exit_code}" = "0" ] && is_oneshot "${name}"; then
            problem=0
        elif [ "${state}" != "running" ]; then
            problem=1
        elif [ "${health}" = "unhealthy" ]; then
            problem=1
        fi
        containers_unhealthy=$((containers_unhealthy + problem))

        # Only problem containers are listed (names and state, nothing else) to
        # keep the exposed surface minimal.
        if [ "${problem}" -eq 0 ]; then
            continue
        fi
        if [ -n "${containers_json}" ]; then
            containers_json+=","
        fi
        local e_name e_state e_health
        e_name="$(json_escape "${name}")"
        e_state="$(json_escape "${state}")"
        e_health="$(json_escape "${health}")"
        containers_json+="$(printf '{"name":"%s","state":"%s","health":"%s"}' "${e_name}" "${e_state}" "${e_health}")"
    done
}

collect_updates() {
    local simulation
    pending_upgrades=0
    pending_security_upgrades=0
    # On failure exit without writing so the previous snapshot goes stale and
    # the monitor alerts, instead of publishing false zero counts.
    if ! simulation="$(apt-get -s --with-new-pkgs upgrade 2>/dev/null)"; then
        echo "apt-get -s --with-new-pkgs upgrade failed; not publishing a snapshot" >&2
        exit 1
    fi
    pending_upgrades="$(grep -c '^Inst ' <<<"${simulation}" || true)"
    pending_security_upgrades="$(grep '^Inst ' <<<"${simulation}" | grep -c -- '-security' || true)"

    reboot_required="false"
    if [ -f "${REBOOT_REQUIRED_FILE}" ]; then
        reboot_required="true"
    fi

    apt_update_epoch="$(file_mtime "${APT_STAMP_DIR}/update-stamp")"
    last_unattended_upgrade_epoch="$(file_mtime "${APT_STAMP_DIR}/upgrade-stamp")"
}

collect_containers
collect_updates

# Only container problems flip health; pending updates are judged by the
# monitor's own thresholds so a normal upgrade window does not alert here.
health="ok"
if [ "${docker_ok}" != "true" ] || [ "${containers_unhealthy}" -gt 0 ] || [ "${inspect_failures}" -gt 0 ]; then
    health="degraded"
fi

now_epoch="$(date +%s)"
generated_at="$(date -u -d "@${now_epoch}" +%Y-%m-%dT%H:%M:%SZ)"

mkdir -p "${OUTPUT_DIR}"
chmod 0755 "${OUTPUT_DIR}"
tmp_file="$(mktemp "${OUTPUT_DIR}/.status.XXXXXX")"
trap 'rm -f "${tmp_file}"' EXIT

printf '{"health":"%s","epoch":%s,"generated_at":"%s","docker_reachable":%s,"containers_total":%s,"containers_unhealthy":%s,"pending_upgrades":%s,"pending_security_upgrades":%s,"reboot_required":%s,"apt_update_epoch":%s,"last_unattended_upgrade_epoch":%s,"problem_containers":[%s]}\n' \
    "${health}" "${now_epoch}" "${generated_at}" "${docker_ok}" \
    "${containers_total}" "${containers_unhealthy}" \
    "${pending_upgrades}" "${pending_security_upgrades}" "${reboot_required}" \
    "${apt_update_epoch}" "${last_unattended_upgrade_epoch}" \
    "${containers_json}" >"${tmp_file}"

chmod 0644 "${tmp_file}"
mv -f "${tmp_file}" "${OUTPUT_FILE}"
trap - EXIT
