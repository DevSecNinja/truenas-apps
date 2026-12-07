#!/bin/sh
# Validates the OpenClaw mobile proxy header settings before the gateway starts.
# Runs in the busybox openclaw-init container, which reads the decrypted .env.
# The Traefik openclaw-mobile-rtr rule only matches requests whose header equals
# OPENCLAW_MOBILE_PROXY_TOKEN, so an empty or malformed value must fail closed.
# Never print the token value.
set -eu

header="${OPENCLAW_MOBILE_PROXY_HEADER:-X-OpenClaw-Proxy-Token}"
token="${OPENCLAW_MOBILE_PROXY_TOKEN:-}"
min_length=32

fail() {
    echo "ERROR: ${1}" >&2
    exit 1
}

case "${header}" in
"" | -* | *[!A-Za-z0-9-]*)
    fail "OPENCLAW_MOBILE_PROXY_HEADER must contain only letters, digits and hyphens"
    ;;
*) ;;
esac

# Headers that the iOS app, Traefik, forward-auth, or the WebSocket handshake
# own. The app overwrites Authorization on resource requests, and Traefik
# rewrites or strips forwarded and identity headers. User-Agent and Content-Type
# are kept in the Traefik access log (services/traefik/config/traefik.yml), so a
# token in either would be logged for rejected requests; keep these aligned.
lower_header="$(printf '%s' "${header}" | tr '[:upper:]' '[:lower:]')"
case "${lower_header}" in
authorization | cookie | connection | content-length | host | proxy-connection | upgrade | \
    sec-websocket-* | x-forwarded-* | x-real-ip | remote-user | user-agent | content-type)
    fail "OPENCLAW_MOBILE_PROXY_HEADER uses a reserved header name"
    ;;
*) ;;
esac

case "${token}" in
"" | CHANGE_ME | GENERATE)
    fail "OPENCLAW_MOBILE_PROXY_TOKEN is empty or an unresolved sentinel; add it to secret.sops.env"
    ;;
*[!A-Za-z0-9._~+/=-]*)
    fail "OPENCLAW_MOBILE_PROXY_TOKEN may contain only A-Z, a-z, 0-9 and ._~+/=-"
    ;;
*) ;;
esac

if [ "${#token}" -lt "${min_length}" ]; then
    fail "OPENCLAW_MOBILE_PROXY_TOKEN must be at least ${min_length} characters"
fi

echo "OpenClaw mobile proxy header settings are valid"
