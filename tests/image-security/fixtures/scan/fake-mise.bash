#!/bin/bash
# Fake mise for tests/image-security/trivy_scan.bats. Logs each call as
# "<GITHUB_TOKEN or none> | <args>" to FAKE_MISE_LOG. An image scan fails with
# FAKE_TRIVY_ERROR when set, or with a registry rate limit for its first
# FAKE_TRIVY_RATE_LIMITS calls (default 0); otherwise it writes an empty SARIF
# run to its --output file. Other calls (the VEX download) succeed.
set -euo pipefail

printf '%s | %s\n' "${GITHUB_TOKEN:-none}" "$*" >>"${FAKE_MISE_LOG}"

args=("$@")
output=""
scan=false
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
  image) scan=true ;;
  --output) output="${args[i + 1]}" ;;
  *) ;;
  esac
done
[[ "${scan}" == true ]] || exit 0

if [[ -n "${FAKE_TRIVY_ERROR:-}" ]]; then
  echo "FATAL ${FAKE_TRIVY_ERROR}" >&2
  exit 1
fi
scans="$(grep -c ' image ' "${FAKE_MISE_LOG}")"
if ((scans <= ${FAKE_TRIVY_RATE_LIMITS:-0})); then
  echo "remote error: GET https://ghcr.io/v2/example/app/manifests/sha256:0: TOOMANYREQUESTS: retry-after: 1ms" >&2
  exit 1
fi
printf '{"version":"2.1.0","runs":[{"tool":{"driver":{"name":"Trivy","rules":[]}},"results":[]}]}\n' >"${output}"
