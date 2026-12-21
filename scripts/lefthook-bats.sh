#!/usr/bin/env bash
# Pre-commit helper: run only the BATS directories relevant to the staged files.
# Shared scripts, shared test helpers/setup, tool pins (.mise.toml, mise.lock)
# and unknown paths fall back to the full unit suite. CI always runs the full
# suite (scripts/gha-run-bats.sh).
# tests/workflows/lefthook_bats_scope.bats guards this mapping against rot.
#
# Usage: lefthook-bats.sh [--print] <staged file>...
#   --print  print the selected test paths instead of running them

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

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
    tests/airtrail/integration
    tests/host-status
)
# Tests that check every Compose file (image discovery, Traefik router policy,
# networks, egress proxies, exclusive network membership) glob
# services/*/compose*.yaml or *compose*.yaml, or grep --include='compose*.yaml'.
# Any Compose change runs them; finding them by that pattern means a new one is
# picked up automatically.
compose_wide_pattern='services/\*/compose|\*compose\*\.ya?ml|--include=.?compose\*\.ya?ml'

print_only=false
if [[ "${1:-}" == "--print" ]]; then
    print_only=true
    shift
fi

declare -A selected=()

pick() {
    selected[$1]=1
}

# A test can read another service's files (Traefik networks and rules, AdGuard
# reload labels, Forward Auth config). Select every unit directory whose tests
# or helpers mention services/<name>, so the list can't fall out of date.
pick_service_readers() {
    local name="$1" dir
    local -a search
    for dir in "${full_suite[@]}"; do
        search=("${dir}")
        # tests/<area>/unit and tests/<area>/integration load tests/<area>/helpers.
        if [[ "${dir}" == tests/*/* && -d "${dir%/*}/helpers" ]]; then
            search+=("${dir%/*}/helpers")
        fi
        if grep -rqE --include='*.bats' --include='*.bash' -- "services/${name}([^A-Za-z0-9_-]|$)" "${search[@]}"; then
            pick "${dir}"
        fi
    done
}
full=false
compose_changed=false

for file in "$@"; do
    case "${file##*/}" in
    compose*.yaml | compose*.yml | docker-compose*.yaml | docker-compose*.yml) compose_changed=true ;;
    *) ;;
    esac
    if [[ "${file}" == services/*/* ]]; then
        service="${file#services/}"
        pick_service_readers "${service%%/*}"
    fi
    # Server overrides can drop config-change labels; the guard lives in the dccd unit suite.
    if [[ "${file}" == services/*/compose.*.yaml ]]; then
        pick "tests/dccd/unit"
    fi

    case "${file}" in
    scripts/lefthook-bats.sh | tests/workflows/*) ;; # covered by the workflow-pin-tests hook
    # Shared helpers and setup can be loaded from any test directory.
    tests/setup_libs.sh | tests/*/helpers/*) full=true ;;
    scripts/dccd.sh | tests/dccd/*) pick "tests/dccd/unit" ;;
    scripts/generate-sops-secrets.sh | scripts/validate-sops-secrets.sh | scripts/check-sops-encryption.sh | tests/sops-secrets/*) pick "tests/sops-secrets/unit" ;;
    services/immich/* | tests/immich/*) pick "tests/immich" ;;
    services/pocket-id/* | tests/pocket-id/*) pick "tests/pocket-id" ;;
    services/traefik-forward-auth/* | tests/traefik-forward-auth/*) pick "tests/traefik-forward-auth" ;;
    tests/traefik/*) pick "tests/traefik" ;;
    services/openclaw/* | scripts/openclaw-ha-* | scripts/lib/openclaw-ha-token.py | tests/openclaw/*) pick "tests/openclaw" ;;
    services/dozzle/* | tests/dozzle/*) pick "tests/dozzle" ;;
    services/dawarich/* | tests/dawarich/*) pick "tests/dawarich" ;;
    services/host-status/* | scripts/host-status-* | tests/host-status/*) pick "tests/host-status" ;;
    services/airtrail/* | tests/airtrail/*) pick "tests/airtrail/integration" ;;
    services/karakeep/compose.yaml | services/changedetection/compose.yaml | services/open-archiver/compose.yaml) pick "tests/dccd/unit" ;;
    services/adguard/compose*.yaml | services/alloy/compose*.yaml) pick "tests/dccd/unit" ;;
    # Shared DNS records and the Alloy config: only the tests that read them.
    services/adguard/config/unbound/* | services/alloy/config/config.alloy) ;;
    services/*/compose*.yaml | services/*/compose*.yml | services/*/docker-compose*.yaml | services/*/docker-compose*.yml) ;; # readers and Compose-wide tests only
    *) full=true ;;
    esac
done

if [[ "${full}" == true || $# -eq 0 ]]; then
    dirs=("${full_suite[@]}")
else
    dirs=()
    compose_wide=()
    if [[ "${compose_changed}" == true ]]; then
        mapfile -t compose_wide < <(grep -rlE --include='*.bats' -- "${compose_wide_pattern}" "${full_suite[@]}" | sort)
    fi
    for dir in "${full_suite[@]}"; do
        if [[ -n "${selected[${dir}]:-}" ]]; then
            dirs+=("${dir}")
            continue
        fi
        for test_file in "${compose_wide[@]}"; do
            if [[ "${test_file}" == "${dir}"/* ]]; then
                dirs+=("${test_file}")
            fi
        done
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
