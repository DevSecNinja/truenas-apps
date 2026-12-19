#!/usr/bin/env bash
# CI: best-effort Docker cleanup after a test job. Never fails the job.
#
# Usage: gha-docker-cleanup.sh [--compose-down] [--network NAME]... [CONTAINER]...
set -uo pipefail

compose_down=false
networks=()
containers=()
while (($# > 0)); do
    case "$1" in
    --compose-down) compose_down=true ;;
    --network)
        networks+=("${2:?--network needs a name}")
        shift
        ;;
    *) containers+=("$1") ;;
    esac
    shift
done

if [[ "${compose_down}" == true ]]; then
    docker compose down --remove-orphans 2>/dev/null || true
fi
if ((${#containers[@]} > 0)); then
    docker rm -f "${containers[@]}" 2>/dev/null || true
fi
for network in "${networks[@]}"; do
    docker network rm "${network}" 2>/dev/null || true
done
docker system prune -f 2>/dev/null || true
exit 0
