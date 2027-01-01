#!/usr/bin/env bats
# Offline checks for the Apprise alert relay: the render script refuses bad
# secrets before it touches /config, the stack keeps its narrow surface, and
# Gatus and changedetection reach the relay only through their own gateway
# pairs.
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

    run render SLACK_BOT_TOKEN="${TOKEN}" SLACK_CHANNEL_ID="${CHANNEL}" \
        APPRISE_GATUS_PASSWORD="${PASSWORD}" APPRISE_ALERTMANAGER_PASSWORD="${PASSWORD}"
    assert_failure
    assert_output --partial "every sender needs its own password"
    refute_output --partial "${TOKEN}"
    refute_output --partial "${PASSWORD}"

    # changedetection posts to #watch, so its key needs that channel ID.
    for channel in "" "#watch" "U0123456789"; do
        run render SLACK_BOT_TOKEN="${TOKEN}" SLACK_CHANNEL_ID="${CHANNEL}" \
            SLACK_WATCH_CHANNEL_ID="${channel}" APPRISE_CHANGEDETECTION_PASSWORD="${PASSWORD}"
        assert_failure
        assert_output --partial "SLACK_WATCH_CHANNEL_ID must be a Slack channel ID"
        refute_output --partial "${PASSWORD}"
    done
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

    run yq -o=json -I=0 '.services.apprise.environment | {"stateless": .APPRISE_STATELESS_MODE, "allow": .APPRISE_ALLOW_SERVICES, "auth": .APPRISE_AUTH_REQUIRED, "lock": .APPRISE_CONFIG_LOCK, "api_only": .APPRISE_API_ONLY, "admin_password": .APPRISE_PASSWORD, "recursion": .APPRISE_RECURSION_MAX, "proxy": .HTTPS_PROXY}' "${COMPOSE}"
    assert_output '{"stateless":"disabled","allow":"slack","auth":"yes","lock":"yes","api_only":"yes","admin_password":null,"recursion":"1","proxy":"http://apprise-egress-proxy:3128"}'

    run yq -o=json -I=0 '[.networks."apprise-frontend".internal, .networks."apprise-egress".internal, .networks."apprise-proxy-out".internal]' "${COMPOSE}"
    assert_output '[true,true,null]'

    run grep -E '^acl apprise_sites ' "${REPO_ROOT}/services/apprise/config/squid/squid.conf"
    assert_output 'acl apprise_sites dstdomain -n slack.com'
}

@test "apprise_compose: the routers are the monitoring health check and one POST-only pair per sender" {
    command -v yq >/dev/null || skip "yq is not installed"

    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.[^.]+\\.entrypoints="))' "${COMPOSE}"
    assert_success
    assert_output - <<'EOF'
traefik.http.routers.apprise-monitor.entrypoints=monitoring
traefik.http.routers.apprise-api-gatus.entrypoints=internal-api
traefik.http.routers.apprise-api-changedetection.entrypoints=internal-api
EOF
    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.apprise-monitor\\.rule="))' "${COMPOSE}"
    assert_output 'traefik.http.routers.apprise-monitor.rule=Host(`apprise.${DOMAINNAME}`) && Path(`/status`) && Method(`GET`)'
    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.apprise-api-gatus\\.(rule|middlewares)="))' "${COMPOSE}"
    assert_output - <<'EOF'
traefik.http.routers.apprise-api-gatus.rule=Host(`apprise.internal-api`) && ClientIP(`172.30.100.184/29`) && Method(`POST`) && Path(`/notify/gatus`)
traefik.http.routers.apprise-api-gatus.middlewares=chain-internal-api-apprise@file
EOF
    run yq -r '.services.apprise.labels[] | select(test("^traefik\\.http\\.routers\\.apprise-api-changedetection\\.(rule|middlewares)="))' "${COMPOSE}"
    assert_output - <<'EOF'
traefik.http.routers.apprise-api-changedetection.rule=Host(`apprise.internal-api`) && ClientIP(`172.30.100.224/29`) && Method(`POST`) && Path(`/notify/changedetection`)
traefik.http.routers.apprise-api-changedetection.middlewares=chain-internal-api-apprise@file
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
    # Exact JSON objects, in both quoting styles the compose files use.
    local missing
    missing="$(grep -h 'gatus.alerts=' "${REPO_ROOT}"/services/*/compose*.yaml | grep email |
        grep -vcF -e '{"type": "n8n"}' -e '{\"type\": \"n8n\"}' || true)"
    assert_equal "${missing}" "0"
}


@test "apprise_changedetection: changedetection reaches Apprise only through api-changedetection" {
    command -v yq >/dev/null || skip "yq is not installed"
    local bootstrap="${REPO_ROOT}/services/_bootstrap/compose.yaml"

    run yq -o=json -I=0 '.networks."api-changedetection" | {"internal": .internal, "ipv6": .enable_ipv6, "ipam": .ipam.config}' "${bootstrap}"
    assert_output '{"internal":true,"ipv6":false,"ipam":[{"subnet":"172.30.100.224/29","ip_range":"172.30.100.224/30"}]}'
    run yq -o=json -I=0 '.services.traefik.networks."api-changedetection"' "${REPO_ROOT}/services/traefik/compose.yaml"
    assert_output '{"ipv4_address":"172.30.100.230","aliases":["apprise.internal-api"]}'
    run grep -F '"172.30.100.224/29" # api-changedetection' "${REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
    assert_success
    run yq -o=json -I=0 '[.services.changedetection.networks[] | select(test("^api-"))]' "${REPO_ROOT}/services/changedetection/compose.yaml"
    assert_output '["api-changedetection"]'
    # changedetection refuses private destinations unless listed; only the relay is.
    run yq -r '.services.changedetection.environment.ALLOW_IANA_PRIVATE_HOSTS' "${REPO_ROOT}/services/changedetection/compose.yaml"
    assert_output 'apprise.internal-api'
    run yq -r '.services.changedetection.environment | [.ALLOW_IANA_RESTRICTED_ADDRESSES, .ALLOW_NOTIFICATION_DESTINATION_IANA_PRIVATE] | map(select(. != null)) | length' "${REPO_ROOT}/services/changedetection/compose.yaml"
    assert_output '0'
    run yq -o=json -I=0 '.services."apprise-config".environment | [.SLACK_WATCH_CHANNEL_ID, .APPRISE_CHANGEDETECTION_PASSWORD]' "${COMPOSE}"
    assert_output '["${SLACK_WATCH_CHANNEL_ID:-}","${APPRISE_CHANGEDETECTION_PASSWORD:-}"]'
}
