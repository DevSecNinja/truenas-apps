#!/usr/bin/env bash
# CI: check that an Open Archiver image runs as UID 3132 offline, loads
# sqlite3, and ships the start and migration artifacts.
#
# Usage: gha-open-archiver-runtime-check.sh [--pull] IMAGE
set -euo pipefail

pull_args=()
if [[ "${1:-}" == "--pull" ]]; then
    pull_args=(--pull always --platform linux/amd64)
    shift
fi
image="${1:?Usage: gha-open-archiver-runtime-check.sh [--pull] IMAGE}"

# shellcheck disable=SC2016 # JavaScript, not shell expansion.
check='const fs=require("fs"); if(process.getuid()!==3132) throw Error("Unexpected UID"); require("/app/packages/backend/node_modules/sqlite3"); for(const p of ["/usr/local/bin/open-archiver-start.mjs","/app/packages/backend/dist/database/migrate.js","/app/packages/backend/src/database/migrations/meta/_journal.json"]) fs.accessSync(p,fs.constants.R_OK);'

docker run --rm "${pull_args[@]}" --network none --read-only --cap-drop ALL \
    --security-opt no-new-privileges --entrypoint node \
    "${image}" -e "${check}"
