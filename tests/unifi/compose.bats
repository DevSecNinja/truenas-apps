#!/usr/bin/env bats
# Static checks for the Traefik routing in services/unifi/compose.yaml.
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
    COMPOSE="${REPO_ROOT}/services/unifi/compose.yaml"
}

# Prints the unifi service labels that start with the given prefix.
labels_with_prefix() {
    yq -r '.services.unifi.labels[]' "${COMPOSE}" |
        awk -v prefix="$1" 'index($0, prefix) == 1'
}

@test "the iOS app workaround rewrites only GET /api/users/self to /api/self" {
    local prefix='traefik.http.routers.unifi-users-self-rtr.'
    run labels_with_prefix "${prefix}"
    assert_output "${prefix}rule=Host(\`unifi.\${DOMAINNAME}\`) && Path(\`/api/users/self\`) && Method(\`GET\`)
${prefix}entrypoints=https
${prefix}priority=110
${prefix}middlewares=chain-no-auth@file,unifi-users-self-path
${prefix}service=unifi"

    run labels_with_prefix 'traefik.http.middlewares.'
    assert_output 'traefik.http.middlewares.unifi-users-self-path.replacepath.path=/api/self'
}

@test "every other controller path stays on the unchanged main router" {
    run labels_with_prefix 'traefik.http.routers.unifi-rtr.'
    assert_output 'traefik.http.routers.unifi-rtr.rule=Host(`unifi.${DOMAINNAME}`)
traefik.http.routers.unifi-rtr.entrypoints=https
traefik.http.routers.unifi-rtr.middlewares=chain-no-auth@file
traefik.http.routers.unifi-rtr.service=unifi'

    # Only the workaround router uses the rewrite.
    run bash -c "yq -r '.services[].labels[]?' '${COMPOSE}' | grep -F 'unifi-users-self-path' | grep -F '.middlewares='"
    assert_output 'traefik.http.routers.unifi-users-self-rtr.middlewares=chain-no-auth@file,unifi-users-self-path'
}
