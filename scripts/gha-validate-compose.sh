#!/usr/bin/env bash
# CI: render every Compose file with `docker compose config --quiet`.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

list="$(mktemp)"
trap 'rm -f -- "${list}"' EXIT
# Capture first: a failed discovery must stop the job, not yield a short list.
find . \( -name 'compose.yaml' -o -name 'compose.yml' \
    -o -name 'docker-compose.yaml' -o -name 'docker-compose.yml' \) -print0 >"${list}"
mapfile -d '' -t files <"${list}"
if ((${#files[@]} == 0)); then
    printf '%s\n' 'ERROR: no Compose files found' >&2
    exit 1
fi
for file in "${files[@]}"; do
    printf 'Validating %s...\n' "${file}"
    docker compose -f "${file}" config --quiet
done
