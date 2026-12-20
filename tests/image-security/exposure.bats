#!/usr/bin/env bats
# Tests for scripts/image-exposure.sh: exposure tiers derived from rendered
# Compose files, explicit overrides, and fail-closed registry checks. The
# fixture repository has a private host (home, every app) and a public host
# (edge, three apps).

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPT="${REPO_ROOT}/scripts/image-exposure.sh"
    FIXTURE="$(mktemp -d "${BATS_TMPDIR}/exposure.XXXXXX")"
    cp -R "${BATS_TEST_DIRNAME}/fixtures/repo/." "${FIXTURE}/"
    export IMAGE_EXPOSURE_ROOT="${FIXTURE}"
}

teardown() {
    rm -rf "${FIXTURE}"
}

# Prints "<tier> <egress> <source>" for one container.
entry() {
    jq -r --arg host "$1" --arg service "$2" \
        '.[] | select(.host == $host and .service == $service) | "\(.tier) \(.egress) \(.source)"' \
        "${FIXTURE}/exposure.json"
}

derive() {
    bash "${SCRIPT}" >"${FIXTURE}/exposure.json"
}

@test "a gated router is private on a LAN host and public-gated on a public host" {
    derive
    [ "$(entry home web)" = "private direct derived" ]
    [ "$(entry edge web)" = "public-gated direct derived" ]
}

@test "Forward Auth through nested chains, mTLS and header rules all count as gates" {
    derive
    run jq -r '.[] | select(.host == "edge" and (.service | startswith("portal-"))) | "\(.service) \(.tier) \(.routers[0].gates | join("+"))"' \
        "${FIXTURE}/exposure.json"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"portal-header public-gated header-secret"* ]]
    [[ "${output}" == *"portal-mtls public-gated mtls"* ]]
    run jq -r '.[] | select(.host == "edge" and .service == "web") | .routers | map(.name) | join(",")' \
        "${FIXTURE}/exposure.json"
    [ "${output}" = "web-rtr" ]
}

@test "a header rule counts as a gate only in a plain conjunction" {
    derive
    [ "$(entry edge portal-header)" = "public-gated direct derived" ]
    [ "$(entry edge portal-optional)" = "public-open direct derived" ]
    # "Header(" inside a quoted Path value is not a matcher.
    [ "$(entry edge portal-literal)" = "public-open direct derived" ]
}

@test "client entrypoints come from each host's own Traefik stack" {
    derive
    # home publishes the admin entrypoint on loopback only.
    [ "$(entry home portal-admin)" = "isolated direct derived" ]
    [ "$(entry edge portal-admin)" = "public-open direct derived" ]
}

@test "a shared network namespace is one unit with the routers of every member" {
    derive
    [ "$(entry home web-vpn)" = "private direct derived" ]
    [ "$(entry home web-app)" = "private direct derived" ]
    [ "$(entry edge web-vpn)" = "public-open direct derived" ]
    [ "$(entry edge web-app)" = "public-open direct derived" ]
    run jq -r '.[] | select(.host == "edge" and .service == "web-vpn") | .routers | map(.name) | join(",")' \
        "${FIXTURE}/exposure.json"
    [ "${output}" = "web-app-rtr" ]
}

@test "services behind a Compose profile are included" {
    derive
    [ "$(entry home dns-extra)" = "private direct derived" ]
}

@test "an internal-entrypoint router is not a listener" {
    derive
    run jq -r '[.[] | .routers[].name] | index("web-monitor")' "${FIXTURE}/exposure.json"
    [ "${output}" = "null" ]
}

@test "a published port on a public host is public-open; a loopback port is no listener" {
    derive
    [ "$(entry edge traefik)" = "public-open direct derived" ]
    [ "$(entry home dns)" = "private direct derived" ]
    [ "$(entry home dns-admin)" = "isolated direct derived" ]
}

@test "internal networks, network_mode none and shared namespaces are isolated" {
    derive
    [ "$(entry home web-db)" = "isolated none derived" ]
    [ "$(entry home web-init)" = "isolated none derived" ]
    [ "$(entry home web-flush)" = "isolated none derived" ]
    [ "$(entry home web-fetcher)" = "isolated proxy derived" ]
}

@test "an override applies only on its host" {
    derive
    [ "$(entry edge portal)" = "public-app-auth direct override" ]
    [ "$(entry home portal)" = "private direct derived" ]
}

@test "apps run only on the hosts servers.yaml assigns" {
    derive
    [ -z "$(entry edge dns)" ]
    [ -n "$(entry home dns)" ]
}

@test "an override that matches no container fails" {
    cat >>"${FIXTURE}/image-exposure.yaml" <<'EOF'
  - app: portal
    service: gone
    tier: private
    reason: Stale entry.
EOF
    run bash "${SCRIPT}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"overrides match no container: portal/gone"* ]]
}

@test "a server missing from image-exposure.yaml fails" {
    cat >>"${FIXTURE}/servers.yaml" <<'EOF'
  spare:
    description: "New host"
    age_public_key: ""
    apps:
      - web
EOF
    run bash "${SCRIPT}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"missing from image-exposure.yaml: spare"* ]]
}

@test "the repository derives an exposure for every image the scan covers" {
    unset IMAGE_EXPOSURE_ROOT
    run bash "${SCRIPT}"
    [ "${status}" -eq 0 ]
    printf '%s' "${output}" >"${FIXTURE}/repo-exposure.json"
    run jq -e 'length > 0 and all(.[]; .tier != null and .egress != null)' "${FIXTURE}/repo-exposure.json"
    [ "${status}" -eq 0 ]
    # The same image discovery as scripts/gha-trivy-image-scan.sh.
    scanned="$(cd "${REPO_ROOT}" && grep -rh 'image:' services/*/compose.yaml | grep -v '^[[:space:]]*#' |
        sed 's/.*image:[[:space:]]*//' | tr -d "'" | LC_ALL=C sort -u)"
    derived="$(jq -r '.[].image | select(. != "")' "${FIXTURE}/repo-exposure.json" | LC_ALL=C sort -u)"
    if [ "${scanned}" != "${derived}" ]; then
        diff <(printf '%s\n' "${scanned}") <(printf '%s\n' "${derived}")
        return 1
    fi
}
