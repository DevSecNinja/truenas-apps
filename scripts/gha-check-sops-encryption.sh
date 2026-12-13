#!/usr/bin/env bash
# CI entry point: run the content-silent SOPS structural check on every
# tracked *.sops.env file. Nothing is decrypted.
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "${repo_root}"

list="$(mktemp)"
trap 'rm -f -- "${list}"' EXIT
# Capture first: a failed discovery must stop the job, not yield a short list.
git ls-files -z -- '*.sops.env' >"${list}"
mapfile -d '' -t files <"${list}"
if ((${#files[@]} == 0)); then
    printf '%s\n' 'No tracked SOPS dotenv files found'
    exit 0
fi

bash scripts/check-sops-encryption.sh "${files[@]}"
