#!/usr/bin/env bash
# CI: every app listed in servers.yaml or truenas-apps.json must have a
# services/<app>/compose.yaml.
#
# Usage: gha-validate-app-directories.sh servers|truenas
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

case "${1:-}" in
servers)
    source_file="servers.yaml"
    apps="$(mise exec -- yq -r '.servers[].apps // [] | .[]' servers.yaml)"
    ;;
truenas)
    source_file="truenas-apps.json"
    apps="$(jq -er '.apps | keys[]' truenas-apps.json)"
    ;;
*)
    printf '%s\n' 'Usage: gha-validate-app-directories.sh servers|truenas' >&2
    exit 2
    ;;
esac

status=0
while IFS= read -r app; do
    [[ -n "${app}" ]] || continue
    if [[ ! -d "services/${app}" ]]; then
        printf "ERROR: App '%s' in %s has no services/%s/ directory\n" "${app}" "${source_file}" "${app}"
        status=1
    elif [[ ! -f "services/${app}/compose.yaml" ]]; then
        printf "ERROR: App '%s' in %s has no services/%s/compose.yaml\n" "${app}" "${source_file}" "${app}"
        status=1
    fi
done < <(sort -u <<<"${apps}")
exit "${status}"
