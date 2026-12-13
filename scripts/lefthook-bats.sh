#!/usr/bin/env bash
# Pre-commit helper: run only the BATS directories relevant to the staged files.
# Shared scripts, shared test helpers/setup and unknown paths fall back to the
# full unit suite. CI always runs the full suite (scripts/gha-run-bats.sh).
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
    tests/openclaw
)
# Checks every tracked Compose file against the image scanners.
compose_discovery=tests/dccd/unit/compose_image_discovery.bats

print_only=false
if [[ "${1:-}" == "--print" ]]; then
    print_only=true
    shift
fi

declare -A selected=()

pick() {
    selected[$1]=1
}

# A test that reads another service's Compose file (Traefik networks, AdGuard
# reload labels) names its directory. Select every unit directory whose tests
# or helpers mention services/<name>/, so the list can't fall out of date.
pick_compose_readers() {
    local service_dir="$1" dir
    for dir in "${full_suite[@]}"; do
        if grep -rqF --include='*.bats' --include='*.bash' -- "${service_dir}" "${dir}"; then
            pick "${dir}"
        fi
    done
}
full=false
compose_changed=false

for file in "$@"; do
    case "${file##*/}" in
    compose*.yaml | compose*.yml | docker-compose*.yaml | docker-compose*.yml)
        compose_changed=true
        if [[ "${file}" == services/*/* ]]; then
            pick_compose_readers "${file%/*}/"
        fi
        ;;
    *) ;;
    esac

    case "${file}" in
    scripts/lefthook-bats.sh | tests/workflows/*) ;; # covered by the workflow-pin-tests hook
    # Shared helpers and setup can be loaded from any test directory.
    tests/setup_libs.sh | tests/*/helpers/*) full=true ;;
    scripts/dccd.sh | tests/dccd/*) pick "tests/dccd/unit" ;;
    scripts/generate-sops-secrets.sh | scripts/validate-sops-secrets.sh | scripts/check-sops-encryption.sh | tests/sops-secrets/*) pick "tests/sops-secrets/unit" ;;
    services/immich/* | tests/immich/*) pick "tests/immich" ;;
    services/pocket-id/* | tests/pocket-id/*) pick "tests/pocket-id" ;;
    services/traefik-forward-auth/* | tests/traefik-forward-auth/*) pick "tests/traefik-forward-auth" ;;
    services/openclaw/* | scripts/openclaw-ha-* | scripts/lib/openclaw-ha-token.py | tests/openclaw/*) pick "tests/openclaw" ;;
    services/karakeep/compose.yaml | services/changedetection/compose.yaml | services/open-archiver/compose.yaml) pick "tests/dccd/unit" ;;
    services/*/compose*.yaml | services/*/compose*.yml | services/*/docker-compose*.yaml | services/*/docker-compose*.yml) ;; # compose discovery only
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
        elif [[ "${dir}" == "tests/dccd/unit" && "${compose_changed}" == true ]]; then
            dirs+=("${compose_discovery}")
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
exec timeout 300 mise exec -- bats "${dirs[@]}"
