#!/usr/bin/env bats
# Static checks for Dawarich's Pocket ID sign-in and Traefik routing in
# services/dawarich/compose.yaml. Offline: no daemon, pulls or secrets.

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
    COMPOSE="${REPO_ROOT}/services/dawarich/compose.yaml"
    CHAINS="${REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
}

# Prints one key of the shared web/worker environment anchor.
env_value() {
    yq -r ".\"x-dawarich-environment\".\"$1\"" "${COMPOSE}"
}

# Prints the value of one dawarich service label.
label() {
    yq -r '.services.dawarich.labels[]' "${COMPOSE}" |
        awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

# Runs only the secret-validation loop of dawarich-init with the given env.
run_init_secret_check() {
    local script
    script="$(yq -r '.services."dawarich-init".command[2]' "${COMPOSE}" |
        sed -e 's/\$\$/$/g' -e '/^mkdir -p/,$d')"
    run env -i "$@" sh -c "${script}"
}

valid_init_env() {
    local name
    for name in DOMAINNAME DAWARICH_SECRET_KEY_BASE DAWARICH_DB_PASSWORD \
        DAWARICH_REDIS_PASSWORD DAWARICH_OTP_PRIMARY_KEY \
        DAWARICH_OTP_DETERMINISTIC_KEY DAWARICH_OTP_KEY_DERIVATION_SALT \
        DAWARICH_ARCHIVE_ENCRYPTION_KEY DAWARICH_MOBILE_PROXY_TOKEN \
        OIDC_CLIENT_ID OIDC_CLIENT_SECRET NOTIFICATIONS_EMAIL_FROM \
        NOTIFICATIONS_EMAIL_HOST NOTIFICATIONS_EMAIL_DOMAIN \
        NOTIFICATIONS_EMAIL_USERNAME NOTIFICATIONS_EMAIL_PASSWORD \
        NOTIFICATIONS_EMAIL_PORT DB_ENC_PASSPHRASE; do
        printf '%s=set\n' "${name}"
    done
}

@test "Pocket ID OIDC uses the issuer, exact callback, PKCE and no auto-registration" {
    assert_equal "$(env_value OIDC_CLIENT_ID)" '${OIDC_CLIENT_ID:-}'
    assert_equal "$(env_value OIDC_CLIENT_SECRET)" '${OIDC_CLIENT_SECRET:-}'
    assert_equal "$(env_value OIDC_ISSUER)" 'https://id.${DOMAINNAME}'
    assert_equal "$(env_value OIDC_REDIRECT_URI)" \
        'https://dawarich.${DOMAINNAME}/users/auth/openid_connect/callback'
    assert_equal "$(env_value OIDC_PROVIDER_NAME)" "Pocket ID"
    assert_equal "$(env_value OIDC_PKCE_ENABLED)" "true"
    assert_equal "$(env_value OIDC_AUTO_REGISTER)" "false"
    assert_equal "$(env_value ALLOW_EMAIL_PASSWORD_REGISTRATION)" "false"
}

@test "password sign-in stays enabled as the break-glass" {
    assert_equal "$(env_value ALLOW_EMAIL_PASSWORD_LOGIN)" "true"
}

@test "the web app and worker both receive the OIDC environment" {
    local service
    for service in dawarich dawarich-sidekiq; do
        # Resolving the merge key makes yq warn on stderr; compare stdout only.
        assert_equal "$(yq -r ".services.\"${service}\".environment.OIDC_PKCE_ENABLED" "${COMPOSE}" 2>/dev/null)" "true"
    done
}

@test "dawarich-init accepts populated secrets" {
    local -a env_args
    mapfile -t env_args < <(valid_init_env)
    run_init_secret_check "${env_args[@]}"
    assert_success
}

@test "dawarich-init rejects a missing or CHANGE_ME OIDC credential" {
    local -a base env_args
    local name value
    mapfile -t base < <(valid_init_env)
    for name in OIDC_CLIENT_ID OIDC_CLIENT_SECRET; do
        for value in "" CHANGE_ME; do
            env_args=("${base[@]/#${name}=set/${name}=${value}}")
            run_init_secret_check "${env_args[@]}"
            assert_failure 1
            assert_output --partial "empty or CHANGE_ME value"
        done
    done
}

@test "the UI router keeps Forward Auth" {
    assert_equal "$(label traefik.http.routers.dawarich-rtr.middlewares)" "chain-auth-dawarich@file"
}

@test "the OIDC callback and account-link router keeps Forward Auth without access logs" {
    assert_equal "$(label traefik.http.routers.dawarich-auth-rtr.rule)" \
        'Host(`dawarich.${DOMAINNAME}`) && (Path(`/users/auth/openid_connect/callback`) || Path(`/auth/account_link`))'
    assert_equal "$(label traefik.http.routers.dawarich-auth-rtr.entrypoints)" "https"
    assert_equal "$(label traefik.http.routers.dawarich-auth-rtr.middlewares)" "chain-auth-dawarich@file"
    assert_equal "$(label traefik.http.routers.dawarich-auth-rtr.observability.accesslogs)" "false"
    assert_equal "$(label traefik.http.routers.dawarich-auth-rtr.service)" "dawarich"
}

@test "no Forward Auth bypass matches the sign-in or account-link paths" {
    local router rule
    for router in dawarich-mobile-rtr dawarich-ingest-rtr; do
        rule="$(label "traefik.http.routers.${router}.rule")"
        [ -n "${rule}" ]
        # Paths in the rules start after a backtick; /api/v1/users/me is fine.
        [[ "${rule}" != *'`/users'* && "${rule}" != *'`/auth'* ]]
    done
}

@test "chain-auth-dawarich uses the loose rate limit and keeps Forward Auth and headers" {
    run yq -r '.http.middlewares["chain-auth-dawarich"].chain.middlewares | join(",")' "${CHAINS}"
    assert_output "middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit-loose,middlewares-dawarich-secure-headers,middlewares-forward-auth"
}

@test "the OIDC client credentials are SOPS-encrypted" {
    local name
    for name in OIDC_CLIENT_ID OIDC_CLIENT_SECRET; do
        grep -Eq "^${name}=ENC\[AES256_GCM,data:[^]]+\]$" \
            "${REPO_ROOT}/services/dawarich/secret.sops.env"
    done
}