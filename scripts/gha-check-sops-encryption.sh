#!/usr/bin/env bash
# CI entry point: run the content-silent SOPS structural check on every
# tracked *.sops.env file. Nothing is decrypted.
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "${repo_root}"

mapfile -d '' -t files < <(git ls-files -z -- '*.sops.env')
if ((${#files[@]} == 0)); then
    printf '%s\n' 'No tracked SOPS dotenv files found'
    exit 0
fi

bash scripts/check-sops-encryption.sh "${files[@]}"
