#!/bin/bash
# Shell aliases and helper functions for TrueNAS NAS administration.
#
# Source this file from your shell's RC file with a one-time addition:
#   TrueNAS: echo 'source /mnt/vm-pool/apps/scripts/aliases.sh' >> ~/.zshrc
#   Bash: echo 'source /opt/apps/scripts/aliases.sh' >> ~/.bashrc
#.  Zsh:  echo 'source /opt/apps/scripts/aliases.sh' >> ~/.zshrc
#
# dccd.sh updates this file on git pull. Re-source it or open a new shell to
# load updated functions into an already-running shell.

########################################
# Environment Detection
########################################

if [ -d "/mnt/vm-pool/apps" ]; then
    APPS_DIR="/mnt/vm-pool/apps"
    DCCD_MODE=(-t)
elif [ -d "/opt/apps" ]; then
    APPS_DIR="/opt/apps"
    DCCD_MODE=(-S "$(hostname -s)")
fi

########################################
# Docker
########################################

# Show all containers with their health status
# shellcheck disable=SC2154 # $header is assigned by read inside the alias at runtime
alias dps='sudo docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Image}}" | (read -r header; echo "$header"; sort)'

# List containers that need attention: unhealthy, restarting, dead, exited with
# a non-zero code, or still in health "starting" after 5 minutes. One-shot init
# containers that exited 0 are skipped. Returns 1 when any are listed, 2 on error.
# Usage: dps-bad [-l [lines]]   (-l also prints each one's last log lines, default 20)
dps_bad() {
    local log_lines=0 rows found="" width=4
    local ctr_name ctr_state ctr_status problem exit_code age mins rest

    case "$#:${1:-}" in
    0:) ;;
    1:-l) log_lines=20 ;;
    2:-l) log_lines="$2" ;;
    *) log_lines="" ;;
    esac
    case "${log_lines}" in
    '' | *[!0-9]*)
        echo "Usage: dps-bad [-l [lines]]" >&2
        return 2
        ;;
    *) ;;
    esac

    rows=$(sudo docker ps -a --format '{{.Names}}|{{.State}}|{{.Status}}') || {
        echo "ERROR: docker ps failed." >&2
        return 2
    }

    while IFS='|' read -r ctr_name ctr_state ctr_status; do
        [ -n "${ctr_name}" ] || continue
        problem=""
        exit_code="-"
        case "${ctr_status}" in
        "Exited ("* | "Restarting ("*)
            exit_code="${ctr_status#*"("}"
            exit_code="${exit_code%%")"*}"
            ;;
        *) ;;
        esac
        case "${ctr_state}" in
        restarting | dead) problem="${ctr_state}" ;;
        exited) [ "${exit_code}" = "0" ] || problem="exited" ;;
        running)
            case "${ctr_status}" in
            *"(unhealthy)"*) problem="unhealthy" ;;
            *"(health: starting)"*)
                age="${ctr_status#Up }"
                age="${age%%" ("*}"
                case "${age}" in
                *hour* | *day* | *week* | *month* | *year*) problem="starting" ;;
                [0-9]*" minutes")
                    mins="${age%% *}"
                    [ "${mins}" -lt 5 ] || problem="starting"
                    ;;
                *) ;;
                esac
                ;;
            *) ;;
            esac
            ;;
        *) ;;
        esac
        [ -n "${problem}" ] || continue
        [ "${#ctr_name}" -le "${width}" ] || width="${#ctr_name}"
        found="${found}${ctr_name}|${problem}|${exit_code}|${ctr_status}
"
    done <<EOF
${rows}
EOF

    if [ -z "${found}" ]; then
        echo "All containers healthy."
        return 0
    fi

    found=$(printf '%s' "${found}" | sort)
    printf "%-${width}s  %-10s  %-4s  %s\n" NAME PROBLEM EXIT STATUS
    while IFS='|' read -r ctr_name problem exit_code ctr_status; do
        printf "%-${width}s  %-10s  %-4s  %s\n" "${ctr_name}" "${problem}" "${exit_code}" "${ctr_status}"
    done <<EOF
${found}
EOF

    if [ "${log_lines}" -gt 0 ]; then
        while IFS='|' read -r ctr_name rest; do
            printf '\n==> %s (last %s log lines) <==\n' "${ctr_name}" "${log_lines}"
            sudo docker logs --tail "${log_lines}" "${ctr_name}" 2>&1 </dev/null
        done <<EOF
${found}
EOF
    fi
    return 1
}
alias dps-bad='dps_bad'

# Follow logs for a container: dlog <container-name>
dlog() {
    sudo docker logs -f --tail 100 "$1"
}

# Restart a compose stack by app name: dre <appname>
# Example: dre gatus
dre() {
    sudo docker compose --project-name "ix-${1}" restart
}

# Pull and redeploy a single app via dccd: ddeploy <appname>
# Example: ddeploy gatus
ddeploy() {
    bash "${APPS_DIR}/scripts/dccd.sh" \
        -d "${APPS_DIR}" \
        -k "${APPS_DIR}/age.key" \
        -x shared "${DCCD_MODE[@]}" -f -a "$1"
}

# Bring down a compose stack by app name: ddown <appname>
# Example: ddown gatus
ddown() {
    sudo docker compose --project-name "ix-${1}" down
}

# Bring down one or more apps via dccd (server-aware with compose overrides).
# Accepts space-separated and/or comma-separated app names, or --all for every service.
# Examples:
#   dccd-down openspeedtest
#   dccd-down traefik hadiscover
#   dccd-down traefik,hadiscover
#   dccd-down --all
dccd_down() {
    if [ -z "${APPS_DIR:-}" ]; then
        echo "ERROR: APPS_DIR is not set." >&2
        return 1
    fi

    if [ "$#" -eq 0 ]; then
        echo "Usage: dccd-down <app> [<app> ...] | --all" >&2
        return 1
    fi

    local apps="" svc_dir svc_name app arg_part arg_rest

    for arg in "$@"; do
        case "${arg}" in
        --all)
            for svc_dir in "${APPS_DIR}/services"/*/; do
                svc_name="${svc_dir%/}"
                svc_name="${svc_name##*/}"
                [ "${svc_name}" = "shared" ] && continue
                apps="${apps}${svc_name}
"
            done
            ;;
        *)
            # Support comma-separated names within a single argument (e.g. "app1,app2")
            arg_rest="${arg}"
            while [[ "${arg_rest}" == *,* ]]; do
                arg_part="${arg_rest%%,*}"
                arg_rest="${arg_rest#*,}"
                apps="${apps}${arg_part}
"
            done
            apps="${apps}${arg_rest}
"
            ;;
        esac
    done

    while IFS= read -r app; do
        [ -z "${app}" ] && continue
        bash "${APPS_DIR}/scripts/dccd.sh" \
            -d "${APPS_DIR}" \
            "${DCCD_MODE[@]}" -R "${app}"
    done <<EOF
${apps}
EOF
}
alias dccd-down='dccd_down'

# Show resource usage of all containers
alias dstats='sudo docker stats --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemPerc}}\t{{.MemUsage}}\t{{.NetIO}}\t{{.BlockIO}}\t{{.PIDs}}"'

# Prune unused images
alias dprune='sudo docker image prune --all --force'

########################################
# Cleaning (confirmation-gated)
########################################

# Remove all stopped/exited/dead containers (with confirmation)
dclean_stopped() {
    local ids
    ids=$(sudo docker ps -aq --filter status=exited --filter status=dead)
    if [ -z "${ids}" ]; then
        echo "No stopped containers found."
        return 0
    fi
    echo "Stopped containers to remove:"
    # shellcheck disable=SC2086 # word splitting is intentional: $ids is a list of IDs
    sudo docker ps -a --filter status=exited --filter status=dead \
        --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
    printf "Remove all of the above? [y/N] "
    read -r reply
    case "${reply}" in
    [Yy])
        # shellcheck disable=SC2086
        sudo docker rm ${ids}
        echo "Done."
        ;;
    *)
        echo "Aborted."
        ;;
    esac
}
alias dclean-stopped='dclean_stopped'

# Remove orphaned containers — those whose Compose project has no matching
# services/<app>/ directory, and those started outside of Compose entirely.
dclean_orphans() {
    if [ -z "${APPS_DIR:-}" ]; then
        echo "ERROR: APPS_DIR is not set — cannot determine which projects are active."
        return 1
    fi

    local orphan_ids=""
    local orphan_names=""

    local raw_containers
    raw_containers=$(sudo docker ps -aq --format '{{.ID}}|{{.Names}}|{{index .Labels "com.docker.compose.project"}}') || true

    while IFS="|" read -r cid cname project; do
        # No compose project label → started outside Compose
        if [ -z "${project}" ]; then
            orphan_ids="${orphan_ids} ${cid}"
            orphan_names="${orphan_names}\n  ${cname} (no compose project)"
            continue
        fi

        # In TrueNAS mode strip the ix- prefix to get the service directory name
        local app_name="${project}"
        case "${DCCD_MODE[0]:-}" in
        -t) app_name="${project#ix-}" ;;
        *) ;;
        esac

        # Flag the container if its services directory no longer exists
        if [ ! -d "${APPS_DIR}/services/${app_name}" ]; then
            orphan_ids="${orphan_ids} ${cid}"
            orphan_names="${orphan_names}\n  ${cname} (project: ${project}, dir missing: services/${app_name})"
        fi
    done <<EOF
${raw_containers}
EOF

    local trimmed_ids
    trimmed_ids=$(echo "${orphan_ids}" | tr -s ' ' | sed 's/^ //') || true
    orphan_ids="${trimmed_ids}"
    if [ -z "${orphan_ids}" ]; then
        echo "No orphaned containers found."
        return 0
    fi

    echo "Orphaned containers to remove:"
    printf '%b\n' "${orphan_names}"
    printf "Remove all of the above? [y/N] "
    read -r reply
    case "${reply}" in
    [Yy])
        # shellcheck disable=SC2086
        sudo docker rm ${orphan_ids}
        echo "Done."
        ;;
    *)
        echo "Aborted."
        ;;
    esac
}
alias dclean-orphans='dclean_orphans'

# Remove dangling (unreferenced) images (with confirmation)
dclean_images() {
    local count
    count=$(sudo docker images --filter dangling=true -q | wc -l) || true
    if [ "${count}" -eq 0 ]; then
        echo "No dangling images found."
        return 0
    fi
    echo "Dangling images to remove (${count}):"
    sudo docker images --filter dangling=true --format "table {{.Repository}}\t{{.Tag}}\t{{.ID}}\t{{.Size}}"
    printf "Remove all of the above? [y/N] "
    read -r reply
    case "${reply}" in
    [Yy])
        sudo docker image prune --force
        echo "Done."
        ;;
    *)
        echo "Aborted."
        ;;
    esac
}
alias dclean-images='dclean_images'

# Remove unused (dangling) volumes (with confirmation)
dclean_volumes() {
    local count
    count=$(sudo docker volume ls --filter dangling=true -q | wc -l) || true
    if [ "${count}" -eq 0 ]; then
        echo "No dangling volumes found."
        return 0
    fi
    echo "Dangling volumes to remove (${count}):"
    sudo docker volume ls --filter dangling=true
    printf "Remove all of the above? [y/N] "
    read -r reply
    case "${reply}" in
    [Yy])
        sudo docker volume prune --force
        echo "Done."
        ;;
    *)
        echo "Aborted."
        ;;
    esac
}
alias dclean-volumes='dclean_volumes'

# Remove unused custom networks (with confirmation)
dclean_networks() {
    local count
    count=$(sudo docker network ls --filter type=custom -q | wc -l) || true
    if [ "${count}" -eq 0 ]; then
        echo "No custom networks found."
        return 0
    fi
    echo "Custom networks (Docker will only remove those with no active endpoints):"
    sudo docker network ls --filter type=custom
    printf "Prune unused networks? [y/N] "
    read -r reply
    case "${reply}" in
    [Yy])
        sudo docker network prune --force
        echo "Done."
        ;;
    *)
        echo "Aborted."
        ;;
    esac
}
alias dclean-networks='dclean_networks'

# Run all cleaning steps in sequence
dclean_all() {
    echo "=== Stopped containers ==="
    dclean_stopped
    echo ""
    echo "=== Orphaned containers ==="
    dclean_orphans
    echo ""
    echo "=== Dangling images ==="
    dclean_images
    echo ""
    echo "=== Dangling volumes ==="
    dclean_volumes
    echo ""
    echo "=== Unused networks ==="
    dclean_networks
}
alias dclean-all='dclean_all'

########################################
# DCCD (Docker Compose Continuous Deploy)
########################################

# Force-deploy all apps, excluding shared, then verify database backups.
# Set DCCD_CHECK_BACKUPS=0 to skip the backup freshness check.
dccd_all() {
    local -a backup_check_args=()
    case "${DCCD_CHECK_BACKUPS:-1}" in
    1 | true | TRUE | yes | YES)
        backup_check_args=(-B)
        ;;
    0 | false | FALSE | no | NO)
        ;;
    *)
        echo "ERROR: DCCD_CHECK_BACKUPS must be 1/0, true/false, or yes/no." >&2
        return 2
        ;;
    esac

    bash "${APPS_DIR}/scripts/dccd.sh" \
        -d "${APPS_DIR}" \
        -k "${APPS_DIR}/age.key" \
        -x shared "${DCCD_MODE[@]}" "${backup_check_args[@]}" -f
}
alias dccd-all='dccd_all'

# Graceful deploy: only restart containers that changed
dccd_graceful() {
    bash "${APPS_DIR}/scripts/dccd.sh" \
        -d "${APPS_DIR}" \
        -k "${APPS_DIR}/age.key" \
        -x shared "${DCCD_MODE[@]}" -g
}
alias dccd-graceful='dccd_graceful'

# Force-deploy one or more apps: dccd-app <app1> <app2> ... or dccd-app app1,app2,...
# Example: dccd-app traefik   or   dccd-app dozzle drawio traefik   or   dccd-app dozzle,drawio,traefik
# All apps deploy in one dccd run (one pull, decrypt and login, one summary),
# in the normal dccd order. dccd fails before decrypting anything if any name
# is not a deployable app.
dccd_app() {
    if [ -z "${APPS_DIR:-}" ]; then
        echo "ERROR: APPS_DIR is not set." >&2
        return 1
    fi

    local -a app_args=()
    local arg rest app rc
    for arg in "$@"; do
        rest="${arg//[[:space:]]/,}"
        while :; do
            app="${rest%%,*}"
            [ -z "${app}" ] || app_args+=(-a "${app}")
            case "${rest}" in
            *,*) rest="${rest#*,}" ;;
            *) break ;;
            esac
        done
    done

    if [ "${#app_args[@]}" -eq 0 ]; then
        echo "Usage: dccd-app <app1> [app2 ...] or dccd-app app1,app2,..." >&2
        return 1
    fi

    if bash "${APPS_DIR}/scripts/dccd.sh" \
        -d "${APPS_DIR}" \
        -k "${APPS_DIR}/age.key" \
        -x shared "${DCCD_MODE[@]}" -f "${app_args[@]}"; then
        return 0
    else
        rc=$?
        echo "ERROR: dccd-app failed (exit ${rc})." >&2
        return "${rc}"
    fi
}
alias dccd-app='dccd_app'

# Decrypt all SOPS-encrypted env files without deploying
dccd_decrypt() {
    bash "${APPS_DIR}/scripts/dccd.sh" \
        -d "${APPS_DIR}" \
        -k "${APPS_DIR}/age.key" -D
}
alias dccd-decrypt='dccd_decrypt'

# Destroy an app and its data (TrueNAS only). Lists every item and asks per item.
# Examples:
#   destroy-app --dry-run openclaw
#   destroy-app openclaw
#   destroy-app --purge --accept-data-loss openclaw
destroy_app() {
    if [ -z "${APPS_DIR:-}" ] || [ "${APPS_DIR}" != "/mnt/vm-pool/apps" ]; then
        echo "ERROR: destroy-app is only supported on TrueNAS (APPS_DIR=/mnt/vm-pool/apps)." >&2
        return 1
    fi
    bash "${APPS_DIR}/scripts/truenas-destroy-app.sh" "$@"
}
alias destroy-app='destroy_app'

# View recent dccd cron job logs from the system journal (syslog tag set by logger -t dccd)
alias dccd-logs='sudo journalctl -t dccd -n 200 --no-pager'

########################################
# DNS
########################################

# Read-only AdGuard/Unbound/Redis diagnostics; paste the output when DNS misbehaves.
# Extra names are looked up through every resolver: dns-diag plex example.com
dns_diag() {
    bash "${APPS_DIR}/scripts/dns-diagnostics.sh" -d "${APPS_DIR}" "$@"
}
alias dns-diag='dns_diag'

########################################
# Storage
########################################

# Read-only report of where ZFS pool space goes: pools, datasets, snapshots,
# Docker and optionally du. Paste the output when a pool keeps filling up.
# Examples: storage-report   storage-report --growth   storage-report --du /mnt/vm-pool/apps/services/immich
storage_report() {
    bash "${APPS_DIR}/scripts/storage-report.sh" "$@"
}
alias storage-report='storage_report'

########################################
# SOPS
########################################

# Regenerate .sops.yaml from servers.yaml and re-encrypt all secrets
# Run this after changing server-app mappings or Age keys
sops_rekey() {
    local base_dir
    base_dir="${1:-$(pwd)}"
    bash "${base_dir}/scripts/generate-sops-rules.sh" -d "${base_dir}" || return 1
    echo ""
    echo "Re-encrypting all secret.sops.env files..."
    for f in "${base_dir}"/services/*/secret.sops.env; do
        [ -f "${f}" ] || continue
        echo "  ${f}"
        sops updatekeys -y "${f}" || {
            echo "FAILED: ${f}"
            return 1
        }
    done
    echo "Done. Review changes with: git diff"
}
alias sops-rekey='sops_rekey'

########################################
# Help
########################################

# Show all available aliases and functions
halp() {
    cat <<'EOF'
Docker:
  dps               Show all containers (name, status, image)
  dps-bad [-l [n]]  List containers needing attention (exit 1 if any); -l adds last n log lines
  dlog <name>       Follow logs for a container
  dre  <app>        Restart a compose stack by app name
  ddown <app>       Bring down a compose stack by app name
  dccd-down <app>   Bring down via dccd (server-aware, applies overrides)
  ddeploy <app>     Force-redeploy a single app via dccd
  dstats            Show resource usage of all containers
  dprune            Prune all unused images

DCCD:
  dccd-all          Force-deploy all apps
  dccd-graceful     Graceful deploy (only restart changed)
  dccd-app <apps>   Force-deploy one or more apps in one run (space or comma separated)
  dccd-decrypt      Decrypt all SOPS env files (no deploy)
  dccd-logs         View recent dccd cron job logs

Destroy (TrueNAS, per-item confirmation):
  destroy-app [--dry-run] [--purge] <app>   Wipe an app's data; --purge also removes dataset/account

DNS:
  dns-diag [names]  Read-only AdGuard/Unbound/Redis diagnostics (paste the output)

Storage:
  storage-report [opts]  Read-only pool/dataset/snapshot/Docker usage; --growth, --du PATH, -h

SOPS:
  sops-rekey [dir]  Regenerate .sops.yaml and re-encrypt all secrets

Cleaning (confirmation-gated):
  dclean-stopped    Remove all stopped/exited containers
  dclean-orphans    Remove containers with no matching services/ directory
  dclean-images     Remove dangling (unreferenced) images
  dclean-volumes    Remove dangling (unreferenced) volumes
  dclean-networks   Remove unused custom networks
  dclean-all        Run all cleaning steps in sequence

Help:
  halp              Show this help message
EOF
}
