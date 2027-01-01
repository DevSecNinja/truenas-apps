#!/usr/bin/env bats
# Static checks for Karakeep's Pocket ID sign-in in
# services/karakeep/compose.yaml. Offline: no daemon, pulls or secrets.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/karakeep/compose.yaml"
}

# Prints one key of the karakeep web service environment, without interpolation.
env_value() {
    yq -r ".services.karakeep.environment.\"$1\"" "${COMPOSE}" 2>/dev/null
}

# Runs only the secret-validation loop of karakeep-init with the given env.
run_init_secret_check() {
    local script
    script="$(yq -r '.services."karakeep-init".command[2]' "${COMPOSE}" |
        sed -e 's/\$\$/$/g' -e '/^mkdir -p/,$d')"
    run env -i "$@" sh -ec "${script}"
}

valid_init_env() {
    local name
    for name in DOMAINNAME KARAKEEP_NEXTAUTH_SECRET KARAKEEP_MEILI_MASTER_KEY \
        KARAKEEP_MOBILE_PROXY_TOKEN KARAKEEP_OAUTH_CLIENT_ID \
        KARAKEEP_OAUTH_CLIENT_SECRET DB_ENC_PASSPHRASE; do
        printf '%s=set\n' "${name}"
    done
}

@test "the web app signs in with Pocket ID behind Forward Auth" {
    [ "$(env_value OAUTH_WELLKNOWN_URL)" = 'https://id.${DOMAINNAME}/.well-known/openid-configuration' ]
    [ "$(env_value OAUTH_CLIENT_ID)" = '${KARAKEEP_OAUTH_CLIENT_ID:-}' ]
    [ "$(env_value OAUTH_CLIENT_SECRET)" = '${KARAKEEP_OAUTH_CLIENT_SECRET:-}' ]
    [ "$(env_value OAUTH_PROVIDER_NAME)" = "Pocket ID" ]
    [ "$(env_value DISABLE_PASSWORD_AUTH)" = "false" ]
    run yq -r '.services.karakeep.labels[] | select(test("^traefik.http.routers.karakeep-rtr.middlewares="))' "${COMPOSE}"
    [ "${output}" = "traefik.http.routers.karakeep-rtr.middlewares=chain-auth@file" ]
}

@test "karakeep-init accepts populated secrets" {
    local -a env_args
    mapfile -t env_args < <(valid_init_env)
    run_init_secret_check "${env_args[@]}"
    [ "${status}" -eq 0 ]
}

@test "karakeep-init rejects an empty or sentinel OAuth credential" {
    local -a base env_args
    local name value
    mapfile -t base < <(valid_init_env)
    for name in KARAKEEP_OAUTH_CLIENT_ID KARAKEEP_OAUTH_CLIENT_SECRET; do
        for value in "" CHANGE_ME GENERATE; do
            env_args=("${base[@]/#${name}=set/${name}=${value}}")
            run_init_secret_check "${env_args[@]}"
            [ "${status}" -eq 1 ]
            [[ "${output}" == *"empty or unresolved sentinel value"* ]]
        done
    done
}

@test "the OAuth client credentials are SOPS-encrypted" {
    local name
    for name in KARAKEEP_OAUTH_CLIENT_ID KARAKEEP_OAUTH_CLIENT_SECRET; do
        grep -Eq "^${name}=ENC\[AES256_GCM,data:[^]]+\]$" \
            "${REPO_ROOT}/services/karakeep/secret.sops.env"
    done
}
