#!/usr/bin/env bats
# Offline checks for the Apprise alert relay: the render script refuses bad
# secrets before it touches /config, the stack keeps its narrow surface, and
# Gatus sends every alert to the relay through its own gateway pair.
# No daemon, network or real secrets are used.
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    COMPOSE="${REPO_ROOT}/services/apprise/compose.yaml"
    RENDER="${REPO_ROOT}/services/apprise/config/render_config.py"
    # Built at runtime so the fixture doesn't look like a real Slack token to
    # secret scanners; the shape still passes the renderer's token check.
    TOKEN="$(printf 'xo%s-%s' xb "$(printf '0%.0s' {1..12})-$(printf 'x%.0s' {1..24})")"
    CHANNEL="C0123456789"
    PASSWORD="Abc123Abc123Abc123Abc123Abc123Abc123"
}

render() {
    env -i PATH="${PATH}" "$@" python3 "${RENDER}"
}

@test "apprise_render: rejects a missing or malformed bot token, channel ID or password" {
    command -v python3 >/dev/null || skip "python3 is not installed"

    for token in "" GENERATE "$(printf 'xo%s-%s' xp 0000000000000000000000)" "xoxb-short"; do
        run render SLACK_BOT_TOKEN="${token}" SLACK_CHANNEL_ID="${CHANNEL}"
        assert_failure
        assert_output --partial "SLACK_BOT_TOKEN"
    done

    for channel in "" "#alerts" "alerts" "U0123456789" "c0123456789"; do
        run render SLACK_BOT_TOKEN="${TOKEN}" SLACK_CHANNEL_ID="${channel}"
        assert_failure
        assert_output --partial "SLACK_CHANNEL_ID"
    done

    for password in GENERATE CHANGE_ME short "${PASSWORD}!"; do
        run render SLACK_BOT_TOKEN="${TOKEN}" SLACK_CHANNEL_ID="${CHANNEL}" \
            APPRISE_GATUS_PASSWORD="${password}"
        assert_failure
        assert_output --partial "APPRISE_GATUS_PASSWORD must be empty or 32 to 128 letters and digits"
    done

    run render SLACK_BOT_TOKEN="${TOKEN}" SLACK_CHANNEL_ID="${CHANNEL}" SLACK_HOME_CHANNEL_ID="${CHANNEL}" \
        APPRISE_GATUS_PASSWORD="${PASSWORD}" APPRISE_HOME_PASSWORD="${PASSWORD}"
    assert_failure
    assert_output --partial "every sender needs its own password"
    refute_output --partial "${TOKEN}"
    refute_output --partial "${PASSWORD}"
}

@test "apprise_render: the home sender needs its own channel, a gate token and the HA address" {
    command -v python3 >/dev/null || skip "python3 is not installed"
    local base=(SLACK_BOT_TOKEN="${TOKEN}" SLACK_CHANNEL_ID="${CHANNEL}" APPRISE_HOME_PASSWORD="${PASSWORD}")
    local gate="Gate1Gate1Gate1Gate1Gate1Gate1Gate1Gate1Gate1Gate1"

    run render "${base[@]}"
    assert_failure
    assert_output --partial "SLACK_HOME_CHANNEL_ID"

    for token in "" short "${PASSWORD}"; do
        run render "${base[@]}" SLACK_HOME_CHANNEL_ID=C0HOME0000 APPRISE_HOME_GATE_TOKEN="${token}" HOME_ASSISTANT_IP=192.168.50.10
        assert_failure
        assert_output --partial "APPRISE_HOME_GATE_TOKEN"
    done

    for address in "" "not-an-ip" "8.8.8.8" "192.168.50.10/24"; do
        run render "${base[@]}" SLACK_HOME_CHANNEL_ID=C0HOME0000 APPRISE_HOME_GATE_TOKEN="${gate}" HOME_ASSISTANT_IP="${address}"
        assert_failure
        assert_output --partial "HOME_ASSISTANT_IP"
    done
    refute_output --partial "${gate}"
}

@test "apprise_slack: the Slack app manifest asks for chat:write only" {
    command -v jq >/dev/null || skip "jq is not installed"
    local manifest="${REPO_ROOT}/services/apprise/slack-app-manifest.json"

    run jq -c '.oauth_config.scopes' "${manifest}"
    assert_output '{"bot":["chat:write"]}'
    run jq -c '[(.features | keys), .settings.socket_mode_enabled, .settings.org_deploy_enabled]' "${manifest}"
    assert_output '[["bot_user"],false,false]'
}

@test "apprise_compose: Apprise is non-root, read-only and reaches only its proxy" {
    command -v yq >/dev/null || skip "yq is not installed"

    run yq -o=json -I=0 '.services.apprise | {"user": .user, "read_only": .read_only, "cap_drop": .cap_drop, "cap_add": .cap_add, "ports": .ports, "networks": .networks, "volumes": .volumes}' "${COMPOSE}"
    assert_success
    assert_output '{"user":"3152:3152","read_only":true,"cap_drop":["ALL"],"cap_add":null,"ports":null,"networks":["apprise-frontend","apprise-egress"],"volumes":["./data/config:/config:ro"]}'

    run yq -o=json -I=0 '.services.apprise.environment | {"stateless": .APPRISE_STATELESS_MODE, "allow": .APPRISE_ALLOW_SERVICES, "auth": .APPRISE_AUTH_REQUIRED, "lock": .APPRISE_CONFIG_LOCK, "api_only": .APPRISE_API_ONLY, "admin_password": .APPRISE_PASSWORD, "proxy": .HTTPS_PROXY}' "${COMPOSE}"
    assert_output '{"stateless":"disabled","allow":"slack","auth":"yes","lock":"yes","api_only":"yes","admin_password":null,"proxy":"http://apprise-egress-proxy:3128"}'

    run yq -o=json -I=0 '[.networks."apprise-frontend".internal, .networks."apprise-egress".internal, .networks."apprise-proxy-out".internal]' "${COMPOSE}"
    assert_output '[true,true,null]'

    run grep -E '^acl apprise_sites ' "${REPO_ROOT}/services/apprise/config/squid/squid.conf"
    assert_output 'acl apprise_sites dstdomain slack.com'
}

@test "apprise_compose: the routers are the monitoring check, POST-only sender pairs and the gated HA route" {
    command -v yq >/dev/null || skip "yq is not installed"

    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.[^.]+\\.entrypoints="))' "${COMPOSE}"
    assert_success
    assert_output - <<'EOF'
traefik.http.routers.apprise-monitor.entrypoints=monitoring
traefik.http.routers.apprise-api-gatus.entrypoints=internal-api
traefik.http.routers.apprise-home-rtr.entrypoints=https
EOF
    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.(routers\\.apprise-home-rtr\\.(rule|middlewares)|middlewares\\.apprise-home-strip\\.)"))' "${COMPOSE}"
    assert_output - <<'EOF'
traefik.http.routers.apprise-home-rtr.rule=Host(`apprise.${DOMAINNAME}`) && ClientIP(`${HOME_ASSISTANT_IP:-0.0.0.0}/32`) && Method(`POST`) && Path(`/notify`) && Header(`X-Apprise-Config-ID`, `home`) && Header(`X-Apprise-Gate`, `${APPRISE_HOME_GATE_TOKEN}`) && HeaderRegexp(`X-Apprise-Gate`, `^[A-Za-z0-9]{48,128}$$`)
traefik.http.routers.apprise-home-rtr.middlewares=chain-internal-api-apprise@file,apprise-home-strip
traefik.http.middlewares.apprise-home-strip.headers.customrequestheaders.X-Apprise-Gate=
EOF
    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.apprise-monitor\\.rule="))' "${COMPOSE}"
    assert_output 'traefik.http.routers.apprise-monitor.rule=Host(`apprise.${DOMAINNAME}`) && Path(`/status`) && Method(`GET`)'
    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.apprise-api-gatus\\.(rule|middlewares)="))' "${COMPOSE}"
    assert_output - <<'EOF'
traefik.http.routers.apprise-api-gatus.rule=Host(`apprise.internal-api`) && ClientIP(`172.30.100.184/29`) && Method(`POST`) && Path(`/notify/gatus`)
traefik.http.routers.apprise-api-gatus.middlewares=chain-internal-api-apprise@file
EOF
}

@test "apprise_gatus: Gatus reaches Apprise only through api-gatus with its own login" {
    command -v yq >/dev/null || skip "yq is not installed"
    local bootstrap="${REPO_ROOT}/services/_bootstrap/compose.yaml"
    local gatus_config="${REPO_ROOT}/services/gatus/config/config.yaml"

    run yq -o=json -I=0 '.networks."api-gatus" | {"internal": .internal, "ipv6": .enable_ipv6, "ipam": .ipam.config}' "${bootstrap}"
    assert_output '{"internal":true,"ipv6":false,"ipam":[{"subnet":"172.30.100.184/29","ip_range":"172.30.100.184/30"}]}'
    run yq -o=json -I=0 '.services.traefik.networks."api-gatus"' "${REPO_ROOT}/services/traefik/compose.yaml"
    assert_output '{"ipv4_address":"172.30.100.190","aliases":["apprise.internal-api"]}'
    run grep -F '"172.30.100.184/29" # api-gatus' "${REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
    assert_success

    run yq -r '.alerting.n8n."webhook-url"' "${gatus_config}"
    assert_output 'http://gatus:${APPRISE_GATUS_PASSWORD}@apprise.internal-api:8446/notify/gatus?tag=alerts&:message=body'
    # Every alert list that notifies by email also goes to the relay.
    # The merge-anchor deprecation warning goes to stderr.
    run --separate-stderr yq -r '[.. | select(tag == "!!map" and has("alerts")) | .alerts | select(map(.type) | contains(["email"])) | select(map(.type) | contains(["n8n"]) | not)] | length' "${gatus_config}"
    assert_output '0'
    run bash -c "grep -h 'gatus.alerts=' '${REPO_ROOT}'/services/*/compose*.yaml | grep email | grep -vc n8n"
    assert_output '0'
}
