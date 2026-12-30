#!/usr/bin/env bats
# Offline checks for the Apprise alert relay: the render script refuses bad
# secrets before it touches /config, and the stack keeps its narrow surface.
# No daemon, network or real secrets are used.
# shellcheck disable=SC2016

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    COMPOSE="${REPO_ROOT}/services/apprise/compose.yaml"
    RENDER="${REPO_ROOT}/services/apprise/config/render_config.py"
    # Built at runtime so the fixture doesn't look like a real bot token to
    # secret scanners; the shape still passes the renderer's token check.
    TOKEN="$(printf '%s:%s' 123456789 "$(printf 'x%.0s' {1..35})")"
    PASSWORD="Abc123Abc123Abc123Abc123Abc123Abc123"
}

render() {
    env -i PATH="${PATH}" "$@" python3 "${RENDER}"
}

@test "apprise_render: rejects a missing or malformed bot token, chat ID or password" {
    command -v python3 >/dev/null || skip "python3 is not installed"

    run render TELEGRAM_CHAT_IDS=42
    assert_failure
    assert_output --partial "TELEGRAM_BOT_TOKEN"

    for chats in "" "abc" "42,,43" "1,2,3,4,5,6,7,8,9,10,11"; do
        run render TELEGRAM_BOT_TOKEN="${TOKEN}" TELEGRAM_CHAT_IDS="${chats}"
        assert_failure
        assert_output --partial "TELEGRAM_CHAT_IDS"
    done

    for password in GENERATE CHANGE_ME short "${PASSWORD}!"; do
        run render TELEGRAM_BOT_TOKEN="${TOKEN}" TELEGRAM_CHAT_IDS="-1001234567890,42" \
            APPRISE_GATUS_PASSWORD="${password}"
        assert_failure
        assert_output --partial "APPRISE_GATUS_PASSWORD must be empty or 32 to 128 letters and digits"
    done

    run render TELEGRAM_BOT_TOKEN="${TOKEN}" TELEGRAM_CHAT_IDS=42 \
        APPRISE_GATUS_PASSWORD="${PASSWORD}" APPRISE_HOME_ASSISTANT_PASSWORD="${PASSWORD}"
    assert_failure
    assert_output --partial "every sender needs its own password"
    refute_output --partial "${TOKEN}"
    refute_output --partial "${PASSWORD}"
}

@test "apprise_compose: Apprise is non-root, read-only and reaches only its proxy" {
    command -v yq >/dev/null || skip "yq is not installed"

    run yq -o=json -I=0 '.services.apprise | {"user": .user, "read_only": .read_only, "cap_drop": .cap_drop, "cap_add": .cap_add, "ports": .ports, "networks": .networks, "volumes": .volumes}' "${COMPOSE}"
    assert_success
    assert_output '{"user":"3152:3152","read_only":true,"cap_drop":["ALL"],"cap_add":null,"ports":null,"networks":["apprise-frontend","apprise-egress"],"volumes":["./data/config:/config:ro"]}'

    run yq -o=json -I=0 '.services.apprise.environment | {"stateless": .APPRISE_STATELESS_MODE, "allow": .APPRISE_ALLOW_SERVICES, "auth": .APPRISE_AUTH_REQUIRED, "lock": .APPRISE_CONFIG_LOCK, "api_only": .APPRISE_API_ONLY, "admin_password": .APPRISE_PASSWORD, "proxy": .HTTPS_PROXY}' "${COMPOSE}"
    assert_output '{"stateless":"disabled","allow":"tgram","auth":"yes","lock":"yes","api_only":"yes","admin_password":null,"proxy":"http://apprise-egress-proxy:3128"}'

    run yq -o=json -I=0 '[.networks."apprise-frontend".internal, .networks."apprise-egress".internal, .networks."apprise-proxy-out".internal]' "${COMPOSE}"
    assert_output '[true,true,null]'

    run grep -E '^acl apprise_sites ' "${REPO_ROOT}/services/apprise/config/squid/squid.conf"
    assert_output 'acl apprise_sites dstdomain api.telegram.org'
}

@test "apprise_compose: the only Traefik router is the monitoring health check" {
    command -v yq >/dev/null || skip "yq is not installed"

    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.[^.]+\\.entrypoints="))' "${COMPOSE}"
    assert_success
    assert_output 'traefik.http.routers.apprise-monitor.entrypoints=monitoring'
    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.apprise-monitor\\.rule="))' "${COMPOSE}"
    assert_output 'traefik.http.routers.apprise-monitor.rule=Host(`apprise.${DOMAINNAME}`) && Path(`/status`) && Method(`GET`)'
}
