#!/usr/bin/env bats
# Static checks for Outline's Pocket ID sign-in in services/outline/compose.yaml.
# Offline: no daemon, pulls or secrets.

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
    COMPOSE="${REPO_ROOT}/services/outline/compose.yaml"
}

# Prints the value of one outline environment entry, or nothing if absent.
env_value() {
    yq -r '.services.outline.environment[]' "${COMPOSE}" |
        awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}

@test "Outline offers Pocket ID through manual endpoints next to Azure" {
    # Issuer discovery is fatal at Outline startup; manual endpoints are not.
    assert_equal "$(env_value OIDC_ISSUER_URL)" ""
    assert_equal "$(env_value OIDC_AUTH_URI)" 'https://id.${DOMAINNAME}/authorize'
    assert_equal "$(env_value OIDC_TOKEN_URI)" 'https://id.${DOMAINNAME}/api/oidc/token'
    assert_equal "$(env_value OIDC_USERINFO_URI)" 'https://id.${DOMAINNAME}/api/oidc/userinfo'
    assert_equal "$(env_value OIDC_LOGOUT_URI)" 'https://id.${DOMAINNAME}/api/oidc/end-session'
    assert_equal "$(env_value OIDC_DISPLAY_NAME)" 'Pocket ID'
    assert_equal "$(env_value AZURE_CLIENT_ID)" '${OUTLINE_AZURE_CLIENT_ID}'
}

@test "Outline uses its own Pocket ID client credentials with an empty fallback" {
    # Empty values keep the OIDC plugin unregistered; never the Forward Auth client.
    assert_equal "$(env_value OIDC_CLIENT_ID)" '${OUTLINE_POCKET_ID_CLIENT_ID:-}'
    assert_equal "$(env_value OIDC_CLIENT_SECRET)" '${OUTLINE_POCKET_ID_CLIENT_SECRET:-}'
}
