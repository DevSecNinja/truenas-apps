#!/bin/sh
# Entrypoint for the copilot-host service. See services/copilot-host/README.md.
#   bootstrap: owner-only interactive device login and CLI warm-up.
#   serve:     unattended host start; never requests a login.
set -eu
umask 077

marker="${HOME}/.copilot-host-bootstrapped"
startup="${TMPDIR:-/tmp}/copilot-host.startup"

case "${1:-}" in
bootstrap)
    if ! [ -t 0 ] || ! [ -t 1 ]; then
        echo "Owner bootstrap requires an interactive terminal." >&2
        exit 1
    fi
    rm -f "${marker}"
    copilot login --device-code
    echo "Wait for account settings to load in the CLI, then type /exit."
    copilot
    printf '%s\n' 'Owner bootstrap completed; registration happens on service start.' >"${marker}"
    ;;
serve)
    # Clear stale output first so the health check only sees this start.
    : >"${startup}"
    if ! [ -s "${marker}" ]; then
        echo "Not bootstrapped: complete the owner bootstrap in the copilot-host README." >&2
        exit 78
    fi
    exec copilot --host-environment truenas-copilot --host-directory /workspace \
        --host-allow-session-creation </dev/null >"${startup}"
    ;;
*)
    echo "Usage: host.sh bootstrap|serve" >&2
    exit 64
    ;;
esac
