#!/bin/bash
# host-init.sh — consolidated host-level boot-time setup for TrueNAS SCALE.
#
# TrueNAS SCALE resets host configuration on updates and reboots, so every
# host tweak required by the containerized services must be re-applied at each
# boot. This single script replaces the individual Init/Shutdown entries:
#
#   - ethtool offload fix for the Intel I219 NIC ("Hardware Unit Hang")
#   - host sysctl tuning (e.g. net.ipv4.igmp_max_memberships for matter-server)
#   - Avahi coexistence fix so matter-server can share mDNS UDP port 5353
#   - Incus dnsmasq port move off 5353
#
# TrueNAS writes /etc/avahi/avahi-daemon.conf only AFTER Post Init scripts run
# and regenerates it later, so the Avahi fix cannot rely on the boot run alone.
# The script arms a transient systemd path unit (host-init-avahi.path) that
# re-runs this script with --avahi-reapply whenever /etc/avahi changes, and a
# transient timer (host-init-avahi-reconcile.timer) that re-checks every 5 min.
#
# Usage in TrueNAS SCALE:
#   System Settings → Advanced → Init/Shutdown Scripts
#   Type: Command  |  Command: bash /home/truenas_admin/host-init/host-init.sh
#   When: Post Init  |  Enabled: Yes
#
# Use Type: Command (NOT Type: Script). The Script file picker only browses
# paths under /mnt, so it cannot select the /home mirror. Type: Command is a
# free-text field with no path restriction. NOTE: I don't know why this works,
# even if you just hardcode the script path with 'Type: Script' it doesn't work,
# so you must use 'Type: Command' and point at the script path as described above.
#
# IMPORTANT — why the command points at /home, not the repo:
# This repo lives on an encrypted dataset (/mnt/vm-pool/apps) that is unlocked
# manually AFTER boot, so the repo copy does NOT exist when Post Init runs.
# dccd.sh mirrors this script (plus lib/log.sh) to the unencrypted, always-
# mounted path /home/truenas_admin/host-init on every TrueNAS deploy, so a copy
# is always present at the next boot. Point the Post Init entry at that mirror.
#
# Replace the legacy Post Init entries (the two ethtool commands and the old
# host-sysctl.sh script) with this single script.
#
# Runs as root under TrueNAS Post Init, so no sudo is needed. When running it
# by hand, invoke with sudo and a clean environment:
#   env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin sudo bash /mnt/vm-pool/apps/scripts/host-init.sh

set -euo pipefail

_HOST_INIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_HOST_INIT_SCRIPT="${_HOST_INIT_DIR}/$(basename "${BASH_SOURCE[0]}")"
# shellcheck source=lib/log.sh disable=SC1091
. "${_HOST_INIT_DIR}/lib/log.sh"
# shellcheck disable=SC2034
LOG_TAG="host-init"

AVAHI_CONF="/etc/avahi/avahi-daemon.conf"
# Transient systemd units (<name>.path + <name>.service) that re-apply the
# Avahi block whenever TrueNAS writes the config. They live until reboot and
# are re-created by the next Post Init run.
AVAHI_WATCH_UNIT="host-init-avahi"
# A path unit stops watching while its service runs (systemd 252), so a rewrite
# that lands during a re-apply is missed. A transient timer re-runs the same
# idempotent re-apply on an interval to close that gap.
AVAHI_RECONCILE_UNIT="host-init-avahi-reconcile"
AVAHI_RECONCILE_INTERVAL="5min"
# Give the TrueNAS middleware time to finish writing the config and starting
# avahi-daemon before the re-apply inspects it.
AVAHI_SETTLE_SECONDS=5
# Serialises the Post Init run, manual runs and watcher-triggered re-applies so
# two edits of the config can never interleave.
AVAHI_LOCK="/run/host-init-avahi.lock"
# Re-apply runs log the "already configured" no-op at debug level so the
# periodic timer does not flood the journal.
AVAHI_NOOP_LOG="log_info"

usage() {
    printf 'Usage: %s [--avahi-reapply]\n' "${0##*/}" >&2
    printf '  (no option)       apply every host tweak (TrueNAS Post Init)\n' >&2
    printf '  --avahi-reapply   re-apply only the Avahi block (run by %s.path and %s.timer)\n' \
        "${AVAHI_WATCH_UNIT}" "${AVAHI_RECONCILE_UNIT}" >&2
}

########################################
# Intel NIC offload — "Hardware Unit Hang"
########################################
# The Intel I219 (e1000e driver) periodically resets under load with
# "Detected Hardware Unit Hang" unless TCP/Generic Segmentation Offload are
# disabled. Apply to every candidate interface that is actually present.
apply_nic_offload() {
    local nic
    local -a nic_interfaces=(enp0s31f6 eno1)
    for nic in "${nic_interfaces[@]}"; do
        if [ ! -d "/sys/class/net/${nic}" ]; then
            log_info "Interface ${nic} not present, skipping"
            continue
        fi
        if ethtool -K "${nic}" tso off gso off; then
            log_state "Disabled TSO/GSO offload on ${nic}"
        else
            log_warn "ethtool failed on ${nic}"
        fi
    done
}

########################################
# Host sysctl tuning
########################################
# Matter Server uses Zeroconf (mDNS) for device discovery. The default
# net.ipv4.igmp_max_memberships (20) is too low — Zeroconf tries to join a
# multicast group per interface and fails with:
#   OSError: [Errno 105] No buffer space available
apply_igmp_sysctl() {
    local igmp_key="net.ipv4.igmp_max_memberships"
    local igmp_want=256
    local igmp_current
    igmp_current="$(sysctl -n "${igmp_key}" 2>/dev/null || echo 0)"
    if [ "${igmp_current}" -lt "${igmp_want}" ]; then
        sysctl -w "${igmp_key}=${igmp_want}" >/dev/null
        log_state "Set ${igmp_key}=${igmp_want} (was ${igmp_current})"
    else
        log_info "${igmp_key} already ${igmp_current} (>= ${igmp_want}), skipping"
    fi
}

########################################
# Avahi — allow matter-server mDNS coexistence
########################################
# matter-server runs with network_mode: host and binds its own CHIP mDNS
# responder to UDP 5353. The host's avahi-daemon already owns 5353, so the
# container fails to start with "Address already in use". Setting
# disallow-other-stacks=no lets avahi share the port (SO_REUSEPORT) so both
# mDNS responders coexist.
#
# This block also removes any deny-interfaces line when allow-interfaces is
# set. Avahi ignores deny-interfaces entirely once allow-interfaces is present,
# and TrueNAS auto-populates deny-interfaces with every Docker bridge — that
# list grows unbounded as containers come and go and eventually overflows
# avahi's per-line parse buffer, producing "Missing assignment ... <r-...>"
# and a failed daemon start. Dropping the redundant line is behaviour-neutral
# (the allow-list still governs which interfaces avahi binds) and prevents the
# overflow from recurring.
#
# The config is backed up before editing and the daemon restart is verified:
# if avahi-daemon fails to come back up the original config is restored, so a
# pre-existing config error can never leave avahi dead. The idempotency check
# also requires avahi to be active, so a previously failed restart is retried
# rather than silently skipped.
apply_avahi_coexistence() {
    if [ ! -f "${AVAHI_CONF}" ]; then
        log_info "${AVAHI_CONF} not found yet; ${AVAHI_WATCH_UNIT}.path applies the Avahi fix once TrueNAS writes it"
        return 0
    fi

    # Evaluate config state up front so set -e stays in effect (avoids invoking
    # helpers inside if/&&/! conditions, which would disable errexit — SC2310).
    local avahi_stacks_ok=false
    grep -Eq '^[[:space:]]*disallow-other-stacks=no' "${AVAHI_CONF}" && avahi_stacks_ok=true
    # deny-interfaces is redundant (and overflow-prone) when allow-interfaces is set.
    local avahi_redundant_deny=false
    if grep -Eq '^[[:space:]]*allow-interfaces=' "${AVAHI_CONF}" &&
        grep -Eq '^[[:space:]]*deny-interfaces=' "${AVAHI_CONF}"; then
        avahi_redundant_deny=true
    fi
    local avahi_active=false
    systemctl is-active --quiet avahi-daemon && avahi_active=true

    if [ "${avahi_stacks_ok}" = true ] && [ "${avahi_redundant_deny}" = false ] &&
        [ "${avahi_active}" = true ]; then
        "${AVAHI_NOOP_LOG}" "Avahi already configured (disallow-other-stacks=no, no redundant deny-interfaces) and daemon active, skipping"
        return 0
    fi

    local avahi_backup="${AVAHI_CONF}.host-init.bak"
    cp -p "${AVAHI_CONF}" "${avahi_backup}"
    # Uncomment/replace an existing key, or append it under [server] if absent.
    sed -i 's/^#*disallow-other-stacks=.*/disallow-other-stacks=no/' "${AVAHI_CONF}"
    if ! grep -Eq '^[[:space:]]*disallow-other-stacks=' "${AVAHI_CONF}"; then
        sed -i '/^\[server\]/a disallow-other-stacks=no' "${AVAHI_CONF}"
    fi
    # Strip the redundant deny-interfaces line when an allow-interfaces list
    # is present.
    if [ "${avahi_redundant_deny}" = true ]; then
        sed -i '/^[[:space:]]*deny-interfaces=/d' "${AVAHI_CONF}"
        log_state "Removed redundant deny-interfaces line (allow-interfaces takes precedence)"
    fi
    if systemctl restart avahi-daemon; then
        log_state "Set Avahi disallow-other-stacks=no and restarted avahi-daemon"
        rm -f "${avahi_backup}"
    else
        # Restart failed — restore the pre-edit config and try once more so the
        # host is never left without a working avahi-daemon.
        log_warn "avahi-daemon failed to restart; restoring ${AVAHI_CONF}"
        mv -f "${avahi_backup}" "${AVAHI_CONF}"
        if systemctl restart avahi-daemon; then
            log_warn "Restored avahi-daemon; ${AVAHI_CONF} likely has a pre-existing error — review it manually"
        else
            log_error "avahi-daemon still failing after restore; inspect 'journalctl -u avahi-daemon'"
        fi
    fi
}

# Run the Avahi block under an exclusive lock. flock ships with util-linux,
# which is part of the TrueNAS base system; fall back to an unlocked run so a
# missing flock never blocks the fix.
apply_avahi_locked() {
    if ! command -v flock >/dev/null 2>&1; then
        log_warn "flock not found; applying the Avahi fix without a lock"
        apply_avahi_coexistence
        return 0
    fi
    (
        if ! flock -w 120 9; then
            log_warn "Timed out waiting for ${AVAHI_LOCK}; skipping this Avahi run"
            exit 0
        fi
        apply_avahi_coexistence
    ) 9>"${AVAHI_LOCK}"
}

# TrueNAS middleware writes /etc/avahi/avahi-daemon.conf and starts avahi-daemon
# AFTER Post Init scripts run, and regenerates the file later (network and
# service changes), which silently drops disallow-other-stacks=no. Arm a
# transient systemd path unit that re-runs only the Avahi block on every write,
# plus a transient timer that re-runs it every AVAHI_RECONCILE_INTERVAL.
#
# The watch is on the directory, not the file: a directory watch also fires
# when the file is first created and when it is replaced by an atomic rename,
# both of which a watch on the file itself can miss. Re-runs triggered by
# unrelated files in the directory, or by this script's own edits, find the
# config already fixed and do nothing, so the loop always converges. The timer
# covers writes that land while the path unit's service is running, when
# systemd 252 does not watch the directory.
schedule_avahi_reapply() {
    local watch_dir
    watch_dir="$(dirname "${AVAHI_CONF}")"

    if ! command -v systemd-run >/dev/null 2>&1; then
        log_warn "systemd-run not found; cannot re-apply the Avahi fix when TrueNAS rewrites ${AVAHI_CONF}"
        return 0
    fi
    arm_transient_unit "${AVAHI_WATCH_UNIT}" path \
        "re-applies the Avahi fix whenever ${watch_dir} changes" \
        --path-property="PathChanged=${watch_dir}"
    arm_transient_unit "${AVAHI_RECONCILE_UNIT}" timer \
        "re-checks the Avahi fix every ${AVAHI_RECONCILE_INTERVAL}" \
        --on-active="${AVAHI_RECONCILE_INTERVAL}" \
        --on-unit-active="${AVAHI_RECONCILE_INTERVAL}"
}

# arm_transient_unit <name> <path|timer> <description> <systemd-run trigger args...>
# Creates <name>.<kind> and <name>.service running this script with
# --avahi-reapply, unless the trigger unit is already active.
arm_transient_unit() {
    local name="$1" kind="$2" what="$3"
    shift 3
    if systemctl is-active --quiet "${name}.${kind}"; then
        log_info "${name}.${kind} already active, skipping"
        return 0
    fi
    # A failed transient unit keeps its name reserved until it is reset.
    systemctl reset-failed "${name}.${kind}" "${name}.service" >/dev/null 2>&1 || true
    if systemd-run --quiet --unit="${name}" \
        --description="Re-apply host-init Avahi coexistence fix" \
        "$@" \
        /bin/bash "${_HOST_INIT_SCRIPT}" --avahi-reapply; then
        log_state "Armed ${name}.${kind}: ${what}"
    else
        log_warn "Failed to arm ${name}.${kind}; re-run host-init.sh if TrueNAS rewrites ${AVAHI_CONF}"
    fi
}

reapply_avahi() {
    AVAHI_NOOP_LOG="log_debug"
    if [ "${AVAHI_SETTLE_SECONDS}" -gt 0 ]; then
        sleep "${AVAHI_SETTLE_SECONDS}"
    fi
    apply_avahi_locked
}

########################################
# Incus — move dnsmasq off the mDNS port
########################################
# TrueNAS SCALE manages VMs and containers via Incus. The incusbr0 bridge runs
# a dnsmasq instance; pin it to port 5354 so it never contends with the
# matter-server mDNS responder on 5353.
apply_incus_dnsmasq() {
    if ! command -v incus >/dev/null 2>&1; then
        log_info "incus command not found, skipping dnsmasq tuning"
        return 0
    fi
    if ! incus network info incusbr0 >/dev/null 2>&1; then
        log_info "Incus network incusbr0 not found, skipping"
        return 0
    fi
    local incus_dnsmasq=""
    if incus network get incusbr0 raw.dnsmasq >/tmp/host-init-dnsmasq 2>/dev/null; then
        incus_dnsmasq="$(cat /tmp/host-init-dnsmasq)"
    fi
    rm -f /tmp/host-init-dnsmasq
    if grep -Eq '(^|[[:space:]])port=5354([[:space:]]|$)' <<<"${incus_dnsmasq}"; then
        log_info "Incus incusbr0 dnsmasq already on port 5354, skipping"
    elif incus network set incusbr0 raw.dnsmasq="port=5354"; then
        log_state "Set incusbr0 raw.dnsmasq port=5354"
    else
        log_warn "Failed to set incusbr0 raw.dnsmasq port=5354"
    fi
}

main() {
    # TrueNAS Init/Shutdown scripts and some shells run with a minimal PATH that
    # omits /usr/sbin and /sbin, where ethtool, sysctl, and systemctl live.
    # Prepend them so the tooling resolves regardless of how the script is invoked.
    export PATH="/usr/sbin:/sbin:${PATH}"

    case "${1:-}" in
    "") ;;
    --avahi-reapply)
        reapply_avahi
        return 0
        ;;
    -h | --help)
        usage
        return 0
        ;;
    *)
        usage
        return 2
        ;;
    esac

    apply_nic_offload
    apply_igmp_sysctl
    # Arm the watcher before checking the config so a write that lands between
    # the check and the arming cannot be missed.
    schedule_avahi_reapply
    apply_avahi_locked
    apply_incus_dnsmasq

    log_result "Host init complete"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
