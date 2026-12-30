#!/usr/bin/env bats
# Static checks for services/sure/compose.yaml: hardening, Pocket ID sign-in,
# Traefik routing and the secret guard. Offline: no daemon, pulls or secrets.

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
    COMPOSE="${REPO_ROOT}/services/sure/compose.yaml"
}

# Prints one key of the shared web/worker environment anchor.
env_value() {
    yq -r ".\"x-sure-environment\".\"$1\"" "${COMPOSE}"
}

# Prints the value of one sure service label.
label() {
    yq -r '.services.sure.labels[]' "${COMPOSE}" |
        awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

# Runs the secret checks of sure-init (everything before the chown).
run_init_secret_check() {
    local script
    script="$(yq -r '.services."sure-init".command[2]' "${COMPOSE}" |
        sed -e 's/\$\$/$/g' -e '/^chown -R/,$d')"
    run env -i "$@" sh -c "${script}"
}

valid_init_env() {
    local name
    for name in DOMAINNAME SURE_SECRET_KEY_BASE SURE_DB_PASSWORD \
        SURE_AR_ENCRYPTION_PRIMARY_KEY SURE_AR_ENCRYPTION_DETERMINISTIC_KEY \
        SURE_AR_ENCRYPTION_KEY_DERIVATION_SALT SURE_OIDC_CLIENT_ID \
        SURE_OIDC_CLIENT_SECRET; do
        printf '%s=set\n' "${name}"
    done
    printf 'SURE_REDIS_PASSWORD=0123abcd\n'
}

@test "web and worker run the same pinned image as svc-app-sure with a read-only root" {
    local service web_image
    web_image="$(yq -r '.services.sure.image' "${COMPOSE}")"
    assert_regex "${web_image}" '^ghcr\.io/we-promise/sure:[0-9.]+@sha256:[0-9a-f]{64}$'
    for service in sure sure-worker; do
        assert_equal "$(yq -r ".services.\"${service}\".image" "${COMPOSE}")" "${web_image}"
        assert_equal "$(yq -r ".services.\"${service}\".user" "${COMPOSE}")" "3151:3151"
        assert_equal "$(yq -r ".services.\"${service}\".read_only" "${COMPOSE}")" "true"
        assert_equal "$(yq -r ".services.\"${service}\".cap_drop | join(\",\")" "${COMPOSE}")" "ALL"
        assert_equal "$(yq -r ".services.\"${service}\".cap_add // \"none\"" "${COMPOSE}")" "none"
        assert_equal "$(yq -r ".services.\"${service}\".volumes | join(\",\")" "${COMPOSE}")" \
            "./data/storage:/rails/storage"
    done
}

@test "svc-app-sure is registered with the UID the stack uses" {
    run yq -p json -o json -I=0 '.apps.sure' "${REPO_ROOT}/truenas-apps.json"
    assert_output '{"account_name":"svc-app-sure","account_id":3151,"admin_group_member":false}'
    run grep -c '3151:3151' "${COMPOSE}"
    assert_output 3
}

@test "only the web app joins the Traefik network, and no Sure network reaches the internet" {
    run yq -r '.services | to_entries | map(select(.value.networks // [] | contains(["sure-frontend"])) | .key) | join(",")' "${COMPOSE}"
    assert_output 'sure'
    run yq -o=json -I=0 '.networks' "${COMPOSE}"
    assert_output '{"sure-frontend":{"name":"sure-frontend","enable_ipv6":false,"driver":"bridge","internal":true},"sure-backend":{"name":"sure-backend","enable_ipv6":false,"internal":true}}'
    run yq -o=json -I=0 '.services.traefik.networks."sure-frontend"' "${REPO_ROOT}/services/traefik/compose.yaml"
    assert_output '{"aliases":["id.${DOMAINNAME}"]}'
}

@test "Pocket ID is the only sign-in and onboarding is invite-only" {
    assert_equal "$(env_value OIDC_ISSUER)" 'https://id.${DOMAINNAME}'
    assert_equal "$(env_value OIDC_REDIRECT_URI)" \
        'https://sure.${DOMAINNAME}/auth/openid_connect/callback'
    assert_equal "$(env_value OIDC_CLIENT_ID)" '${SURE_OIDC_CLIENT_ID:-}'
    assert_equal "$(env_value OIDC_CLIENT_SECRET)" '${SURE_OIDC_CLIENT_SECRET:-}'
    assert_equal "$(env_value AUTH_LOCAL_LOGIN_ENABLED)" "false"
    assert_equal "$(env_value AUTH_LOCAL_ADMIN_OVERRIDE_ENABLED)" "false"
    assert_equal "$(env_value ONBOARDING_STATE)" "invite_only"
}

@test "host authorization is on and nothing is sent to external services" {
    assert_equal "$(env_value ALLOWED_HOSTS)" 'sure.${DOMAINNAME}'
    assert_equal "$(env_value APP_DOMAIN)" 'sure.${DOMAINNAME}'
    assert_equal "$(env_value POSTHOG_FEEDBACK_ENABLED)" "false"
    assert_equal "$(env_value OPENAI_ACCESS_TOKEN)" ""
    assert_equal "$(env_value MCP_API_TOKEN)" ""
    run yq -r '."x-sure-environment" | keys | .[]' "${COMPOSE}"
    refute_line --regexp '^(POSTHOG_KEY|ANTHROPIC_API_KEY|PLAID_.*|SIMPLEFIN_.*|ENABLE_BANKING_.*|LUNCHFLOW_.*)$'
}

@test "the UI and OIDC callback routers keep Forward Auth" {
    assert_equal "$(label traefik.http.routers.sure-rtr.rule)" 'Host(`sure.${DOMAINNAME}`)'
    assert_equal "$(label traefik.http.routers.sure-rtr.entrypoints)" "https"
    assert_equal "$(label traefik.http.routers.sure-rtr.middlewares)" "chain-auth@file"
    assert_equal "$(label traefik.http.routers.sure-auth-rtr.rule)" \
        'Host(`sure.${DOMAINNAME}`) && Path(`/auth/openid_connect/callback`)'
    assert_equal "$(label traefik.http.routers.sure-auth-rtr.middlewares)" "chain-auth@file"
    assert_equal "$(label traefik.http.routers.sure-auth-rtr.observability.accesslogs)" "false"
}

@test "no Sure router other than the health monitor skips Forward Auth" {
    run bash -c "yq -r '.services.sure.labels[]' '${COMPOSE}' | grep -E '^traefik\\.http\\.routers\\.[^.]+\\.middlewares='"
    assert_output 'traefik.http.routers.sure-rtr.middlewares=chain-auth@file
traefik.http.routers.sure-auth-rtr.middlewares=chain-auth@file
traefik.http.routers.sure-monitor.middlewares=chain-no-auth@file'
    assert_equal "$(label traefik.http.routers.sure-monitor.entrypoints)" "monitoring"
    assert_equal "$(label traefik.http.routers.sure-monitor.rule)" \
        'Host(`sure.${DOMAINNAME}`) && Path(`/up`) && Method(`GET`)'
}

@test "sure-init accepts populated secrets" {
    local -a env_args
    mapfile -t env_args < <(valid_init_env)
    run_init_secret_check "${env_args[@]}"
    assert_success
}

@test "sure-init rejects an empty, CHANGE_ME or GENERATE secret" {
    local -a base env_args
    local name value
    mapfile -t base < <(valid_init_env)
    for name in SURE_SECRET_KEY_BASE SURE_AR_ENCRYPTION_PRIMARY_KEY SURE_OIDC_CLIENT_SECRET; do
        for value in "" CHANGE_ME GENERATE; do
            env_args=("${base[@]/#${name}=set/${name}=${value}}")
            run_init_secret_check "${env_args[@]}"
            assert_failure 1
            assert_output --partial "empty, CHANGE_ME or GENERATE value"
        done
    done
}

@test "sure-init rejects a Redis password that would break REDIS_URL" {
    local -a env_args
    mapfile -t env_args < <(valid_init_env)
    env_args=("${env_args[@]/#SURE_REDIS_PASSWORD=*/SURE_REDIS_PASSWORD=a@b}")
    run_init_secret_check "${env_args[@]}"
    assert_failure 1
    assert_output --partial "must be alphanumeric"
}

@test "the database stages wait for the secret guard, so a sentinel password never initializes PostgreSQL" {
    local service
    for service in sure-db-upgrade sure-db sure sure-worker; do
        assert_equal "$(yq -r ".services.\"${service}\".depends_on.\"sure-init\".condition" "${COMPOSE}")" \
            "service_completed_successfully"
    done
}

@test "every generated secret is SOPS-encrypted" {
    local name
    for name in SURE_SECRET_KEY_BASE SURE_DB_PASSWORD SURE_REDIS_PASSWORD \
        SURE_AR_ENCRYPTION_PRIMARY_KEY SURE_AR_ENCRYPTION_DETERMINISTIC_KEY \
        SURE_AR_ENCRYPTION_KEY_DERIVATION_SALT; do
        grep -Eq "^${name}=ENC\[AES256_GCM,data:[^]]+\]$" \
            "${REPO_ROOT}/services/sure/secret.sops.env"
    done
}
