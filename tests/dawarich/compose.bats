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
@test "the api-dawarich network is internal, pinned and shared only by Dawarich and Traefik" {
    local bootstrap="${REPO_ROOT}/services/_bootstrap/compose.yaml"
    local traefik="${REPO_ROOT}/services/traefik/compose.yaml"
    run yq -o=json -I=0 '.networks."api-dawarich"' "${bootstrap}"
    assert_output '{"name":"api-dawarich","driver":"bridge","internal":true,"enable_ipv6":false,"ipam":{"config":[{"subnet":"172.30.100.56/29","ip_range":"172.30.100.56/30"}]}}'
    # The two Dawarich containers fill the /30 dynamic pool, so the bootstrap
    # endpoint needs a static address outside it.
    run yq -o=json -I=0 '.services."arr-egress-init".networks."api-dawarich"' "${bootstrap}"
    assert_output '{"ipv4_address":"172.30.100.61"}'
    run yq -o=json -I=0 '.services.traefik.networks."api-dawarich"' "${traefik}"
    assert_output '{"ipv4_address":"172.30.100.62","aliases":["trek.internal-api"]}'
    run yq -o=json -I=0 '.networks."api-dawarich"' "${COMPOSE}"
    assert_output '{"name":"api-dawarich","external":true}'
    run grep -rlE '^[[:space:]]+- api-dawarich([[:space:]]|$)|^[[:space:]]+api-dawarich:[[:space:]]*$' \
        --include='compose*.yaml' "${REPO_ROOT}/services"
    run sort <<<"${output}"
    assert_output "${REPO_ROOT}/services/_bootstrap/compose.yaml
${REPO_ROOT}/services/dawarich/compose.yaml
${REPO_ROOT}/services/traefik/compose.yaml"
    run yq -r '.http.middlewares."internal-api-ipallowlist".ipAllowList.sourceRange[]' \
        "${REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
    assert_line '172.30.100.56/29'
}

@test "only the web app and Sidekiq join api-dawarich" {
    run yq -r '.services | to_entries | map(select(.value.networks // [] | contains(["api-dawarich"])) | .key) | join(",")' "${COMPOSE}"
    assert_output 'dawarich,dawarich-sidekiq'
}

@test "the TREK router for Dawarich is GET-only on the two trip paths from api-dawarich" {
    local trek="${REPO_ROOT}/services/trek/compose.yaml"
    local prefix='traefik.http.routers.trek-api-dawarich.'
    run yq -r ".services.trek.labels[] | select(test(\"^${prefix}\"))" "${trek}"
    assert_output "${prefix}rule=Host(\`trek.internal-api\`) && ClientIP(\`172.30.100.56/29\`) && Method(\`GET\`) && (Path(\`/api/v1/trips\`) || PathRegexp(\`^/api/v1/trips/[0-9]+\$\`))
${prefix}entrypoints=internal-api
${prefix}middlewares=chain-internal-api-trek@file
${prefix}service=trek
${prefix}observability.accesslogs=true
${prefix}observability.metrics=true"
}

@test "Dawarich runs self-hosted without an outbound proxy, so its URL guard accepts the gateway" {
    # Dawarich 1.24 blocks RFC1918 integration URLs only when SELF_HOSTED is
    # false, and Net::HTTP would send trek.internal-api to an HTTP(S)_PROXY.
    assert_equal "$(env_value SELF_HOSTED)" "true"
    run bash -c "yq -r 'explode(.) | .services.dawarich, .services.\"dawarich-sidekiq\" | .environment | keys | .[]' '${COMPOSE}' | tr '[:upper:]' '[:lower:]'"
    assert_success
    assert_line 'self_hosted'
    refute_line --regexp '^(https?|all|no)_proxy$'
    run grep -ciE '^(https?|all|no)_proxy=' "${REPO_ROOT}/services/dawarich/secret.sops.env"
    assert_output 0
}
