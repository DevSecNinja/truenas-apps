#!/usr/bin/env bash
set -euo pipefail

command="${0##*/}"
printf '%s\n' "$*" >>"${MOCK_LOG}/${command}.calls"
bare="${DISCOVERY_IMAGE%%@*}"
title="[${bare}] Stale image detected"

case "${command}" in
crane)
  [[ "$#" == 2 && "$1" == config && "$2" == "${bare}" ]] || exit 97
  printf '{"created":"2033-05-17T00:00:00Z"}\n'
  ;;
date)
  # Deterministic age arithmetic, independent of wall clock/platform date.
  if [[ "$*" == '+%s' ]]; then
    printf '2000000000\n'
  elif [[ "$*" == '-d 2033-05-17T00:00:00Z +%s' ]]; then
    if [[ "${DISCOVERY_STALE}" == 1 ]]; then
      printf '1965440000\n'
    else
      printf '1999913600\n'
    fi
  else
    exit 97
  fi
  ;;
gh)
  case "$*" in
  'issue list --label stale-dependency --state open --json number,title')
    if [[ "${DISCOVERY_OPEN_ISSUE}" == 1 ]]; then
      printf '[{"number":41,"title":"%s"}]\n' "${title}"
    else
      printf '[]\n'
    fi
    ;;
  'issue list --label stale-dependency --state open --json title --jq .[].title')
    if [[ "${DISCOVERY_OPEN_ISSUE}" == 1 ]]; then
      printf '%s\n' "${title}"
    fi
    ;;
  'issue close 41 --comment '*)
    printf '%s\n' "$*" >>"${MOCK_LOG}/gh.close.calls"
    ;;
  *)
    exit 97
    ;;
  esac
  ;;
mise)
  [[ "$#" -ge 3 && "$1" == exec && "$2" == -- ]] || exit 97
  shift 2
  # DHI VEX calls set Trivy's VEX config home for Trivy only.
  if [[ "$1" == env && "$2" == XDG_DATA_HOME=* ]]; then
    vex_home="${2#XDG_DATA_HOME=}"
    [[ -f "${vex_home}/.trivy/vex/repository.yaml" ]] || exit 97
    cp "${vex_home}/.trivy/vex/repository.yaml" "${MOCK_LOG}/vex-repository.yaml"
    printf '%s\n' "${vex_home}" >"${MOCK_LOG}/vex-home"
    printf '%s\n' "${*:3}" >>"${MOCK_LOG}/trivy-vex.calls"
    shift 2
    [[ "$1" == trivy ]] || exit 97
    shift
    if [[ "$*" == 'vex repo download' ]]; then
      [[ "${DISCOVERY_VEX_FAIL:-0}" == 0 ]] || exit 1
      repo="${TRIVY_CACHE_DIR}/vex/repositories/dhi/0.1"
      mkdir -p "${repo}/pkg/oci/dhi.io/redis"
      printf '{"packages":[{"id":"pkg:oci/redis?repository_url=dhi.io","location":"pkg/oci/dhi.io/redis/dhi-redis.vex.json","format":"openvex"}]}\n' >"${repo}/index.json"
      printf '{"statements":[]}\n' >"${repo}/pkg/oci/dhi.io/redis/dhi-redis.vex.json"
      exit 0
    fi
    [[ "$1" == image && "${*: -1}" == dhi.io/* ]] || exit 97
    case "$*" in
    *' --pkg-types library --detection-priority comprehensive --format sarif '*)
      [[ "${DISCOVERY_DHI_LIB_FAIL:-0}" == 0 ]] || exit 1
      # The first DISCOVERY_DHI_LIB_RATE_LIMITS binary passes hit a registry rate limit.
      if (($(grep -cF -- '--pkg-types library --detection-priority comprehensive --format sarif' "${MOCK_LOG}/trivy-vex.calls") <= ${DISCOVERY_DHI_LIB_RATE_LIMITS:-0})); then
        echo "remote error: GET https://dhi.io/v2/redis/manifests/sha256:0: TOOMANYREQUESTS: retry-after: 1ms" >&2
        exit 1
      fi
      cp "${DISCOVERY_DHI_LIB_SARIF}" "${*: -2:1}"
      ;;
    *' --pkg-types library --detection-priority comprehensive --format json '*) cp "${DISCOVERY_DHI_LIB_JSON}" "${*: -2:1}" ;;
    *' --pkg-types os --format sarif '*) cp "${DISCOVERY_DHI_SARIF}" "${*: -2:1}" ;;
    *' --show-suppressed --pkg-types os --format json '*) cp "${DISCOVERY_DHI_JSON}" "${*: -2:1}" ;;
    *) exit 97 ;;
    esac
    exit 0
  fi
  [[ "$1" == trivy ]] || exit 97
  shift
  [[ "${DISCOVERY_TRIVY_FAIL:-0}" == 0 ]] || exit 1
  exec "${MOCK_BIN}/trivy" "$@"
  ;;
trivy)
  [[ "$#" == 13 && "$1" == image && "${13}" == "${DISCOVERY_IMAGE}" ]] || exit 97
  [[ "${*:2:10}" == '--scanners vuln --ignore-unfixed --severity CRITICAL --ignorefile .trivyignore.yaml --format sarif --output' ]] || exit 97
  [[ "${12}" == sarif-tmp/*.sarif ]] || exit 97
  cp "${DISCOVERY_SARIF}" "${12}"
  ;;
logger) ;;
docker)
  [[ "$*" == "login dhi.io --username ${DISCOVERY_DHI_USER:-} --password-stdin" ]] || exit 97
  cat >/dev/null
  ;;
*)
  printf 'Unexpected external call blocked: %s %s\n' "${command}" "$*" >&2
  exit 97
  ;;
esac
