#!/usr/bin/env bash
# CI: render every Compose file with `docker compose config --quiet`.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

mapfile -d '' -t files < <(
    find . \( -name 'compose.yaml' -o -name 'compose.yml' \
        -o -name 'docker-compose.yaml' -o -name 'docker-compose.yml' \) -print0
)
for file in "${files[@]}"; do
    printf 'Validating %s...\n' "${file}"
    docker compose -f "${file}" config --quiet
done
