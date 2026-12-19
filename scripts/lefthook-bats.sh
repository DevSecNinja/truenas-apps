#!/usr/bin/env bash
# Pre-commit helper: run only the BATS directories relevant to the staged files.
# Shared scripts, helpers and unknown paths fall back to the full unit suite.
# CI always runs the full suite (scripts/gha-run-bats.sh).
#
# Usage: lefthook-bats.sh [--print] <staged file>...
#   --print  print the selected test directories instead of running them

set -euo pipefail

full_suite=(
    tests/dccd/unit
    tests/sops-secrets/unit
    tests/immich
    tests/pocket-id
    tests/traefik-forward-auth
    tests/traefik
    tests/openclaw
    tests/dozzle
    tests/dawarich
    tests/signal
)

print_only=false
if [[ "${1:-}" == "--print" ]]; then
    print_only=true
    shift
fi

declare -A selected=()

pick() {
    selected[$1]=1
}
full=false

for file in "$@"; do
    # Server overrides can drop config-change labels; the guard lives in the dccd unit suite.
    if [[ "${file}" == services/*/compose.*.yaml ]]; then
        pick "tests/dccd/unit"
    fi
    case "${file}" in
    scripts/lefthook-bats.sh | tests/workflows/*) ;; # covered by the workflow-pin-tests hook
    scripts/dccd.sh | tests/dccd/*) pick "tests/dccd/unit" ;;
    scripts/generate-sops-secrets.sh | scripts/validate-sops-secrets.sh | scripts/check-sops-encryption.sh | tests/sops-secrets/*) pick "tests/sops-secrets/unit" ;;
    services/immich/* | tests/immich/*) pick "tests/immich" ;;
    services/pocket-id/* | tests/pocket-id/*) pick "tests/pocket-id" ;;
    services/traefik-forward-auth/* | tests/traefik-forward-auth/*) pick "tests/traefik-forward-auth" ;;
    tests/traefik/*) pick "tests/traefik" ;;
    services/openclaw/* | scripts/openclaw-ha-* | scripts/lib/openclaw-ha-token.py | tests/openclaw/*) pick "tests/openclaw" ;;
    services/dozzle/* | tests/dozzle/*) pick "tests/dozzle" ;;
    services/dawarich/* | tests/dawarich/*) pick "tests/dawarich" ;;
    services/signal/* | tests/signal/*) pick "tests/signal" ;;
    services/karakeep/compose.yaml | services/changedetection/compose.yaml | services/open-archiver/compose.yaml) pick "tests/dccd/unit" ;;
    services/adguard/compose*.yaml | services/alloy/compose*.yaml) pick "tests/dccd/unit" ;;
    *) full=true ;;
    esac
done

if [[ "${full}" == true || $# -eq 0 ]]; then
    dirs=("${full_suite[@]}")
else
    dirs=()
    for dir in "${full_suite[@]}"; do
        if [[ -n "${selected[${dir}]:-}" ]]; then
            dirs+=("${dir}")
        fi
    done
fi

if [[ ${#dirs[@]} -eq 0 ]]; then
    exit 0
fi

if [[ "${print_only}" == true ]]; then
    printf '%s\n' "${dirs[@]}"
    exit 0
fi

export TERM="${TERM:-dumb}"
# The full-suite fallback now takes about 5.5 minutes, so allow 15 by default.
exec timeout "${LEFTHOOK_BATS_TIMEOUT:-900}" mise exec -- bats "${dirs[@]}"
