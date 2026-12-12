#!/usr/bin/env bash
# CI: lint the shared, unencrypted env files with dotenv-linter.
set -euo pipefail

# renovate: datasource=github-releases depName=dotenv-linter/dotenv-linter extractVersion=^v(?<version>.*)$
DOTENV_LINTER_VERSION="4.0.0"

cd "$(git rev-parse --show-toplevel)"

mapfile -d '' -t files < <(find . -path '*/shared/env/*.env' -not -name '*.sops.env' -print0)
if ((${#files[@]} == 0)); then
    printf '%s\n' 'No shared env files found'
    exit 0
fi

mise exec "aqua:dotenv-linter/dotenv-linter@${DOTENV_LINTER_VERSION}" -- dotenv-linter check "${files[@]}"
