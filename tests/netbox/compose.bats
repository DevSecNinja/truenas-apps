#!/usr/bin/env bats
# Static checks for NetBox's isolation, Traefik headers and secret guard in
# services/netbox/compose.yaml. Offline: no daemon, pulls or secrets.

bats_require_minimum_version 1.5.0

setup_file() {
    command -v yq >/dev/null || {
        printf 'Required tool missing: yq\n' >&2
        return 1
    }
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'

    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/netbox/compose.yaml"
    RULES="${REPO_ROOT}/services/traefik/config/rules"
}

# Runs only the secret checks of netbox-init with the given environment.
run_init_secret_check() {
    local script
    script="$(yq -r '.services."netbox-init".command[2]' "${COMPOSE}" |
        sed -e 's/\$\$/$/g' -e '/^touch /,$d')"
    run env -i "$@" sh -c "${script}"
}

valid_init_env() {
    local long
    long="$(printf 'a%.0s' {1..50})"
    printf '%s\n' DOMAINNAME=example.test "NETBOX_SECRET_KEY=${long}" \
        "NETBOX_API_TOKEN_PEPPER=${long}" NETBOX_DB_PASSWORD=x NETBOX_VALKEY_PASSWORD=x \
        NETBOX_OIDC_CLIENT_ID=x NETBOX_OIDC_CLIENT_SECRET=x DB_ENC_PASSPHRASE=x
}

@test "NetBox makes no calls home and reaches Pocket ID only through Traefik" {
    run yq -r '."x-netbox-environment" | [.ISOLATED_DEPLOYMENT, .COPILOT_ENABLED, .REMOTE_AUTH_ENABLED] | join(",")' "${COMPOSE}"
    assert_output 'true,false,false'
    run yq -r '.networks."netbox-frontend".internal' "${COMPOSE}"
    assert_output 'true'
    run yq -r '.services.traefik.networks."netbox-frontend".aliases[]' "${REPO_ROOT}/services/traefik/compose.yaml"
    # shellcheck disable=SC2016 # the literal alias
    assert_output 'id.${DOMAINNAME}'
}

@test "NetBox's headers differ from the shared ones only in allowing same-origin framing" {
    local shared netbox
    shared="$(yq -o=json -I=0 '.http.middlewares["middlewares-secure-headers"].headers' "${RULES}/middlewares.yml")"
    netbox="$(yq -o=json -I=0 '.http.middlewares["middlewares-netbox-secure-headers"].headers' "${RULES}/middlewares.yml")"
    assert_equal "$(sed -e 's/SAMEORIGIN/DENY/' -e "s/frame-ancestors 'self'/frame-ancestors 'none'/" <<<"${netbox}")" "${shared}"
    run yq -r '.http.middlewares["chain-auth-netbox"].chain.middlewares | join(",")' "${RULES}/middlewares-chains.yml"
    assert_output "$(yq -r '.http.middlewares["chain-auth"].chain.middlewares | join(",")' "${RULES}/middlewares-chains.yml" |
        sed 's/middlewares-secure-headers/middlewares-netbox-secure-headers/')"
    # yq warns about the x-netbox merge key on stderr.
    run --separate-stderr yq -r '.services.netbox.labels[] | select(test("routers\.netbox-(auth-)?rtr\.middlewares="))' "${COMPOSE}"
    assert_output $'traefik.http.routers.netbox-rtr.middlewares=chain-auth-netbox@file\ntraefik.http.routers.netbox-auth-rtr.middlewares=chain-auth-netbox@file'
}

@test "netbox-init accepts complete secrets" {
    local -a env_vars
    mapfile -t env_vars < <(valid_init_env)
    run_init_secret_check "${env_vars[@]}"
    assert_success
}

@test "netbox-init refuses an unfilled GENERATE sentinel or a short key" {
    local -a env_vars
    mapfile -t env_vars < <(valid_init_env)
    run_init_secret_check "${env_vars[@]}" NETBOX_DB_PASSWORD=GENERATE
    assert_failure
    assert_output --partial 'empty, CHANGE_ME or GENERATE'
    run_init_secret_check "${env_vars[@]}" NETBOX_API_TOKEN_PEPPER=short
    assert_failure
    assert_output --partial 'at least 50 characters'
}
