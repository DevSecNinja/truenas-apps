#!/bin/sh
# Run before immich-server starts. Never put either configured value in a log.
set -eu
export LC_ALL=C

fail() {
    printf 'ERROR: %s\n' "$1" >&2
    exit 1
}

# Keep credentials out of standard HTTP, proxy identity and Immich auth headers.
header=${IMMICH_MOBILE_PROXY_HEADER:-X-Immich-Proxy-Token}
case "${header}" in
X-Immich-Proxy-[A-Za-z0-9]*)
    case "${header}" in
    *[!A-Za-z0-9-]*) fail 'IMMICH_MOBILE_PROXY_HEADER contains invalid characters' ;;
    *) ;;
    esac
    ;;
*) fail 'IMMICH_MOBILE_PROXY_HEADER must start with X-Immich-Proxy- and an alphanumeric character' ;;
esac

token=${IMMICH_MOBILE_PROXY_TOKEN:-}
case "${token}" in
'')
    printf '%s\n' 'WARNING: IMMICH_MOBILE_PROXY_TOKEN is unset or empty; mobile access is disabled' >&2
    exit 0
    ;;
GENERATE | CHANGE_ME) fail 'Set IMMICH_MOBILE_PROXY_TOKEN in secret.sops.env before deploying' ;;
*[!A-Za-z0-9._~+/=-]*) fail 'IMMICH_MOBILE_PROXY_TOKEN contains invalid characters' ;;
*) ;;
esac

[ "${#token}" -ge 32 ] || fail 'IMMICH_MOBILE_PROXY_TOKEN must be at least 32 characters'
