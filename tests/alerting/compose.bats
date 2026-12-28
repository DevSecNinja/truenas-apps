#!/usr/bin/env bats
# Offline checks of services/alerting (issue #1652): hardening, identity,
# networks, routers, the Alertmanager routing template and the alerting-init
# validator and renderer. Reads tracked files only; no daemon, no secrets. The
# renderer and validator run under `env -i` with synthetic values only.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/alerting/compose.yaml"
    TEMPLATE="${REPO_ROOT}/services/alerting/config/alertmanager.yml"
    SECRETS="${REPO_ROOT}/services/alerting/secret.sops.env"
    export REPO_ROOT COMPOSE TEMPLATE SECRETS
    command -v yq >/dev/null
    command -v python3 >/dev/null
    command -v awk >/dev/null
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'

    # A value with a single quote, slash, ampersand, pipe and backslash.
    TRICKY="it's/a&b|c\\d"
    SYNTHETIC_ENV=(
        DOMAINNAME=synthetic-domain
        NOTIFICATIONS_EMAIL_FROM=from@synthetic-domain
        NOTIFICATIONS_EMAIL_TO=to@synthetic-domain
        NOTIFICATIONS_EMAIL_HOST=smtp-relay
        NOTIFICATIONS_EMAIL_PORT=587
        NOTIFICATIONS_EMAIL_USERNAME=synthetic-user
        "NOTIFICATIONS_EMAIL_PASSWORD=${TRICKY}"
        HA_ALERTMANAGER_WEBHOOK_ID=synthetic-webhook-id
        GATUS_ALERTMANAGER_TOKEN=synthetic-token
    )
}

q() {
    yq -r "$1" "${COMPOSE}"
}

# The alerting-init script as the container runs it: Compose turns $$ into $.
_init_script() {
    q '.services."alerting-init".command[2]' | sed 's/\$\$/$/g'
}

# The required-variable loop of alerting-init, from `for name in` to `done`.
_validation_loop() {
    _init_script | python3 /dev/fd/3 3<<'PY'
import re
import sys

match = re.search(r"^for name in .*?^done$", sys.stdin.read(), re.S | re.M)
if not match:
    sys.exit("no required-variable loop in alerting-init")
print(match.group(0))
PY
}

# The variable names the alerting-init loop validates, one per line.
_required_vars() {
    _init_script | python3 /dev/fd/3 3<<'PY'
import re
import sys

match = re.search(r"^for name in (.*?); do$", sys.stdin.read(), re.S | re.M)
if not match:
    sys.exit("no required-variable loop in alerting-init")
print("\n".join(match.group(1).replace("\\\n", " ").split()))
PY
}

# The awk program alerting-init renders the template with.
_render_program() {
    _init_script | python3 /dev/fd/3 3<<'PY'
import re
import sys

match = re.search(r"awk '(.*?)' /template/alertmanager\.yml", sys.stdin.read(), re.S)
if not match:
    sys.exit("no awk renderer in alerting-init")
print(match.group(1))
PY
}

# Every ${NAME} placeholder in the template, one name per line.
_placeholders() {
    grep -oE '\$\{[A-Z_][A-Z0-9_]*\}' "${TEMPLATE}" | sed -E 's/^\$\{(.*)\}$/\1/' | sort -u
}

# The network names a service joins (list or map form), one per line.
_networks_of() {
    yq -o=json ".services.\"$1\".networks // []" "${COMPOSE}" |
        python3 -c 'import json, sys; print("\n".join(json.load(sys.stdin)))'
}

# Password, smarthost and Home Assistant webhook URL of a rendered config.
_rendered_values() {
    yq -r '.global.smtp_auth_password, .global.smtp_smarthost, (.receivers[] | select(.name == "email-and-home-assistant") | .webhook_configs[0].url)' "$1"
}

@test "compose: every container is hardened and only alerting-init adds CHOWN" {
    local service
    for service in $(q '.services | keys | .[]'); do
        [ "$(q ".services.\"${service}\".security_opt | join(\",\")")" = "no-new-privileges=true" ] || fail "${service}: security_opt"
        [ "$(q ".services.\"${service}\".cap_drop | join(\",\")")" = "ALL" ] || fail "${service}: cap_drop"
        [ "$(q ".services.\"${service}\".read_only")" = "true" ] || fail "${service}: read_only"
        [ "$(q ".services.\"${service}\".mem_limit")" != "null" ] || fail "${service}: mem_limit"
        [ "$(q ".services.\"${service}\".pids_limit")" = "100" ] || fail "${service}: pids_limit"
        [ "$(q ".services.\"${service}\".ports")" = "null" ] || fail "${service}: publishes ports"
    done
    assert_equal "$(q '[.services[] | select(.cap_add != null)] | length')" "1"
    assert_equal "$(q '.services."alerting-init".cap_add | join(",")')" "CHOWN"
}

@test "compose: every image has a registry prefix, tag and digest; Alertmanager is the DHI image" {
    local image
    while IFS= read -r image; do
        [[ "${image}" =~ ^[a-z0-9.-]+\.[a-z]+/[^@]+:[^@]+@sha256:[0-9a-f]{64}$ ]] || fail "unpinned image: ${image}"
    done < <(q '.services[].image')
    [[ "$(q '.services.alertmanager.image')" == dhi.io/alertmanager:*@sha256:* ]] || fail "alertmanager is not dhi.io/alertmanager"
}

@test "alertmanager: restarts after alerting-init re-renders its config" {
    assert_equal "$(q '.services.alertmanager.depends_on."alerting-init".condition')" "service_completed_successfully"
    assert_equal "$(q '.services.alertmanager.depends_on."alerting-init".restart')" "true"
}

@test "alertmanager: runs as the registered service account that alerting-init hands its state to" {
    local id
    id="$(yq -r '.apps.alerting.account_id' "${REPO_ROOT}/truenas-apps.json")"
    assert_equal "$(yq -r '.apps.alerting.account_name' "${REPO_ROOT}/truenas-apps.json")" "svc-app-alerting"
    assert_equal "$(q '.services.alertmanager.user')" "${id}:${id}"
    run _init_script
    assert_success
    assert_line "chown ${id}:${id} /data/alertmanager"
    assert_line "chown 0:${id} /data/config"
    assert_line "chown 0:${id} /data/config/alertmanager.yml.new"
    assert_line "chmod 0440 /data/config/alertmanager.yml.new"
    assert_line "mv -f /data/config/alertmanager.yml.new /data/config/alertmanager.yml"
}

@test "alerting-init: has no network and mounts only the template and ./data" {
    assert_equal "$(q '.services."alerting-init".network_mode')" "none"
    assert_equal "$(q '.services."alerting-init".networks')" "null"
    assert_equal "$(q '.services."alerting-init".volumes | join(",")')" "./config:/template:ro,./data:/data"
    assert_equal "$(q '.services."alertmanager".volumes | join(",")')" "./data/config:/etc/alertmanager:ro,./data/alertmanager:/alertmanager"
}

@test "alerting-init: rejects an unset, empty, GENERATE or CHANGE_ME value for every template placeholder" {
    local loop sh_bin name bad
    local -a good=()
    loop="$(_validation_loop)"
    sh_bin="$(command -v sh)"
    for name in $(_required_vars); do good+=("${name}=synthetic-value"); done
    [ "${#good[@]}" -gt 0 ] || fail "alerting-init validates no variables"

    run env -i "${good[@]}" "${sh_bin}" -ec "${loop}"
    assert_success
    assert_output ""

    for name in $(_placeholders); do
        for bad in "" GENERATE CHANGE_ME; do
            run env -i "${good[@]}" "${name}=${bad}" "${sh_bin}" -ec "${loop}"
            assert_failure
            assert_output "ERROR: alerting requires a populated ${name}"
        done
        run env -i "${good[@]}" "${sh_bin}" -ec "unset ${name}; ${loop}"
        assert_failure
        assert_output "ERROR: alerting requires a populated ${name}"
    done
}

@test "alerting-init: every required variable is a template placeholder and a secret.sops.env key" {
    local placeholders required keys name
    placeholders="$(_placeholders)"
    required="$(_required_vars)"
    keys="$(grep -oE '^[A-Z_][A-Z0-9_]*=' "${SECRETS}" | sed 's/=$//')"
    [ -n "${required}" ] || fail "alerting-init validates no variables"
    for name in ${required}; do
        grep -qxF "${name}" <<<"${keys}" || fail "${name} is validated but is not a key in secret.sops.env"
        grep -qxF "${name}" <<<"${placeholders}" || fail "${name} is validated but not used in the template"
    done
}

@test "alerting-init: the renderer keeps quotes, slashes, ampersands, pipes and backslashes intact" {
    local program="${BATS_TEST_TMPDIR}/render.awk" rendered="${BATS_TEST_TMPDIR}/alertmanager.yml"
    local errors="${BATS_TEST_TMPDIR}/render.err" awk_bin
    awk_bin="$(command -v awk)"
    _render_program >"${program}"

    env -i "${SYNTHETIC_ENV[@]}" "${awk_bin}" -f "${program}" "${TEMPLATE}" >"${rendered}" 2>"${errors}" ||
        fail "renderer failed: $(cat "${errors}")"
    assert_equal "$(cat "${errors}")" ""
    assert_equal "$(grep -cF '${' "${rendered}" || true)" "0"
    grep -qF "smtp_auth_password: 'it''s/a&b|c\\d'" "${rendered}" || fail "single quote not doubled in the rendered password"

    run _rendered_values "${rendered}"
    assert_success
    assert_equal "${#lines[@]}" "3"
    assert_line --index 0 "${TRICKY}"
    assert_line --index 1 "smtp-relay:587"
    assert_line --index 2 "https://home.synthetic-domain/api/webhook/synthetic-webhook-id"
}

@test "alerting-init: the renderer fails on an unknown placeholder" {
    local program="${BATS_TEST_TMPDIR}/render.awk" input="${BATS_TEST_TMPDIR}/unknown.yml" awk_bin
    awk_bin="$(command -v awk)"
    _render_program >"${program}"
    printf '%s\n' "known: '\${DOMAINNAME}'" "unknown: '\${NOT_SET_ANYWHERE}'" >"${input}"

    run env -i "${SYNTHETIC_ENV[@]}" "${awk_bin}" -f "${program}" "${input}"
    assert_failure
    assert_output --partial "ERROR: unknown placeholder NOT_SET_ANYWHERE"
}

@test "template: every placeholder sits inside a single-quoted scalar" {
    local line count=0 re="^[[:space:]]*(- )?[a-z_]+: '[^']*'[[:space:]]*\$"
    while IFS= read -r line; do
        count=$((count + 1))
        [[ "${line}" =~ ${re} ]] || fail "placeholder outside a single-quoted scalar: ${line}"
    done < <(grep -F '${' "${TEMPLATE}" | grep -v '^[[:space:]]*#')
    [ "${count}" -gt 0 ] || fail "no placeholders found in ${TEMPLATE}"
}

@test "alertmanager: single instance, and the only container with an internet route" {
    local service
    run q '.services.alertmanager.command[]'
    assert_line -- '--cluster.listen-address='
    assert_line -- '--web.external-url=https://alertmanager.${DOMAINNAME}'
    assert_equal "$(q '.services.alertmanager.healthcheck.test | join(" ")')" \
        "CMD amtool --alertmanager.url=http://127.0.0.1:9093 silence query --quiet"

    assert_equal "$(q '.networks | keys | .[]' | sort | paste -sd, -)" "alerting-backend,alerting-egress,alerting-frontend,victoria-backend"
    assert_equal "$(q '.networks."victoria-backend".external')" "true"
    assert_equal "$(_networks_of alertmanager | paste -sd, -)" "alerting-frontend,alerting-backend,alerting-egress"
    for service in $(q '.services | keys | .[]'); do
        run _networks_of "${service}"
        assert_success
        if [ "${service}" = "alertmanager" ]; then
            grep -qx "alerting-egress" <<<"${output}" || fail "alertmanager lacks alerting-egress"
            ! grep -qx "victoria-backend" <<<"${output}" || fail "alertmanager joins victoria-backend"
        else
            ! grep -qx "alerting-egress" <<<"${output}" || fail "${service} joins alerting-egress"
        fi
    done

    assert_equal "$(q '.networks."alerting-frontend".internal')" "true"
    assert_equal "$(q '.networks."alerting-backend".internal')" "true"
    assert_equal "$(q '.networks."alerting-egress".internal // false')" "false"
    assert_equal "$(q '[.networks[] | select(.external != true and .enable_ipv6 != false)] | length')" "0"
    assert_equal "$(q '[.networks[] | select(has("ipam"))] | length')" "0"
}

@test "vmalert: one instance per datasource, both on the pinned DHI image and the service account" {
    local id svc image
    id="$(yq -r '.apps.alerting.account_id' "${REPO_ROOT}/truenas-apps.json")"
    image="$(q '.services."vmalert-metrics".image')"
    [[ "${image}" == dhi.io/victoriametrics-vmalert:*-debian13@sha256:* ]] || fail "unexpected vmalert image: ${image}"
    assert_equal "$(q '.services."vmalert-logs".image')" "${image}"
    for svc in vmalert-metrics vmalert-logs; do
        assert_equal "$(q ".services.\"${svc}\".user")" "${id}:${id}"
        assert_equal "$(q ".services.\"${svc}\".volumes | join(\",\")")" "./config/rules:/etc/vmalert/rules:ro"
        assert_equal "$(_networks_of "${svc}" | paste -sd, -)" "alerting-frontend,alerting-backend,victoria-backend"
        assert_equal "$(q ".services.\"${svc}\".depends_on.alertmanager.condition")" "service_healthy"
        run q ".services.\"${svc}\".command[]"
        assert_line -- '-remoteWrite.url=http://victoria-metrics:8428'
        assert_line -- '-remoteRead.url=http://victoria-metrics:8428'
        assert_line -- '-notifier.url=http://alertmanager:9093'
        assert_line -- '-external.label=host=svlnas'
    done
    run q '.services."vmalert-metrics".command[]'
    assert_line -- '-rule=/etc/vmalert/rules/metrics/*.yml'
    assert_line -- '-datasource.url=http://victoria-metrics:8428'
    assert_line -- '-external.url=https://victoria-metrics.${DOMAINNAME}'
    run q '.services."vmalert-logs".command[]'
    assert_line -- '-rule=/etc/vmalert/rules/logs/*.yml'
    assert_line -- '-rule.defaultRuleType=vlogs'
    assert_line -- '-datasource.url=http://victoria-logs:9428'
    assert_line -- '-external.url=https://victoria-logs.${DOMAINNAME}/select'
}

@test "vmalert: the health check probes the listener without a shell" {
    local svc
    for svc in vmalert-metrics vmalert-logs; do
        assert_equal "$(q ".services.\"${svc}\".healthcheck.test | join(\" \")")" \
            "CMD /usr/local/bin/vmalert -healthcheck -httpListenAddr=:8880"
        run q ".services.\"${svc}\".command[]"
        assert_line -- '-httpListenAddr=:8880'
    done
}

@test "vmalert: Traefik reaches only GET /health on the monitoring entrypoint" {
    local svc
    for svc in vmalert-metrics vmalert-logs; do
        run q ".services.\"${svc}\".labels[]"
        assert_line "traefik.docker.network=alerting-frontend"
        assert_line "traefik.http.routers.${svc}-monitor.rule=Host(\`${svc}.\${DOMAINNAME}\`) && Path(\`/health\`) && Method(\`GET\`)"
        assert_line "traefik.http.routers.${svc}-monitor.entrypoints=monitoring"
        assert_line "traefik.http.routers.${svc}-monitor.middlewares=chain-no-auth@file"
        assert_equal "$(q "[.services.\"${svc}\".labels[] | select(test(\"^traefik.http.routers.[^.]+.rule=\"))] | length")" "1"
    done
}

@test "rules: the always-firing Watchdog reaches only the Gatus heartbeat" {
    local rules="${REPO_ROOT}/services/alerting/config/rules/metrics/watchdog.yml"
    assert_equal "$(yq -r '.groups[].rules[] | select(.alert == "Watchdog") | .expr' "${rules}")" "vector(1)"
    assert_equal "$(yq -r '.route.routes[0].receiver' "${TEMPLATE}")" "gatus-heartbeat"
    assert_equal "$(yq -r '.route.routes[0].matchers | join(",")' "${TEMPLATE}")" 'alertname="Watchdog"'
}

@test "vmagent scrapes both vmalerts and Alertmanager over alerting-backend" {
    local vmagent="${REPO_ROOT}/services/vmagent"
    assert_equal "$(yq -r '.services.vmagent.networks | has("alerting-backend")' "${vmagent}/compose.yaml")" "true"
    assert_equal "$(yq -r '.networks."alerting-backend".external' "${vmagent}/compose.yaml")" "true"
    run yq -r '.scrape_configs[] | select(.job_name == "vmalert" or .job_name == "alertmanager") | .static_configs[].targets[]' "${vmagent}/config/scrape.yml"
    assert_output "$(printf '%s\n' vmalert-metrics:8880 vmalert-logs:8880 alertmanager:9093)"
}

@test "alertmanager: the UI router uses HTTPS and Forward Auth, the monitor router only GET /-/healthy" {
    run q '.services.alertmanager.labels[]'
    assert_line "traefik.docker.network=alerting-frontend"
    assert_line "traefik.http.routers.alertmanager-rtr.rule=Host(\`alertmanager.\${DOMAINNAME}\`)"
    assert_line "traefik.http.routers.alertmanager-rtr.entrypoints=https"
    assert_line "traefik.http.routers.alertmanager-rtr.middlewares=chain-auth@file"
    assert_line "traefik.http.routers.alertmanager-monitor.rule=Host(\`alertmanager.\${DOMAINNAME}\`) && Path(\`/-/healthy\`) && Method(\`GET\`)"
    assert_line "traefik.http.routers.alertmanager-monitor.entrypoints=monitoring"
    assert_line "traefik.http.routers.alertmanager-monitor.middlewares=chain-no-auth@file"
    assert_equal "$(q '[.services.alertmanager.labels[] | select(test("^traefik.http.routers.[^.]+.rule="))] | length')" "2"
}

@test "template: Watchdog goes to the Gatus heartbeat, critical to email and Home Assistant, the rest to email" {
    assert_equal "$(yq -r '.route.receiver' "${TEMPLATE}")" "email"
    assert_equal "$(yq -r '.route.group_by | join(",")' "${TEMPLATE}")" "alertname,host"

    run yq -r '.route.routes[] | [.receiver, (.matchers | join(";")), (.repeat_interval // "")] | join("|")' "${TEMPLATE}"
    assert_success
    assert_equal "${#lines[@]}" "2"
    assert_line --index 0 'gatus-heartbeat|alertname="Watchdog"|10m'
    assert_line --index 1 'email-and-home-assistant|severity="critical"|4h'

    run yq -r '.receivers[].name' "${TEMPLATE}"
    assert_output "$(printf '%s\n' gatus-heartbeat email email-and-home-assistant)"
    run yq -r '.receivers[] | select(.name == "gatus-heartbeat") | .webhook_configs[0] | [.url, .send_resolved, .http_config.authorization.type, .http_config.authorization.credentials] | join("|")' "${TEMPLATE}"
    assert_output "https://status.\${DOMAINNAME}/api/v1/endpoints/Webhooks_alertmanager-watchdog/external?success=true|false|Bearer|\${GATUS_ALERTMANAGER_TOKEN}"
    assert_equal "$(yq -r '.receivers[] | select(.name == "email-and-home-assistant") | keys | join(",")' "${TEMPLATE}")" \
        "name,email_configs,webhook_configs"

    assert_equal "$(yq -r '.inhibit_rules | length' "${TEMPLATE}")" "1"
    assert_equal "$(yq -r '.inhibit_rules[0].source_matchers | join(",")' "${TEMPLATE}")" 'severity="critical"'
    assert_equal "$(yq -r '.inhibit_rules[0].target_matchers | join(",")' "${TEMPLATE}")" 'severity="warning"'
    assert_equal "$(yq -r '.inhibit_rules[0].equal | join(",")' "${TEMPLATE}")" "alertname,host"
}

@test "traefik: joins the external alerting-frontend network and DNS resolves Alertmanager to svlnas" {
    local traefik="${REPO_ROOT}/services/traefik/compose.yaml"
    assert_equal "$(yq -r '.services.traefik.networks | has("alerting-frontend")' "${traefik}")" "true"
    assert_equal "$(yq -r '.networks."alerting-frontend".external' "${traefik}")" "true"
    assert_equal "$(yq -r '.networks."alerting-frontend".name' "${traefik}")" "alerting-frontend"
    grep -qF 'local-data: "alertmanager.${DOMAINNAME} A ${IP_SVLNAS}"' \
        "${REPO_ROOT}/services/adguard/config/unbound/conf.d/a-records.conf" ||
        fail "missing the alertmanager A record"
}

@test "gatus: an external heartbeat endpoint for the Watchdog and a status-only Alerts firing check" {
    local gatus="${REPO_ROOT}/services/gatus/config/config.yaml"
    run yq -r '."external-endpoints"[] | select(.name == "alertmanager-watchdog") | [.group, .token, .heartbeat.interval, (.alerts[0].failure-threshold | tostring)] | join("|")' "${gatus}"
    assert_output 'Webhooks|${GATUS_ALERTMANAGER_TOKEN}|30m|1'
    run yq -r --yaml-fix-merge-anchor-to-spec '.endpoints[] | select(.name == "Alerts firing") | [.url, .headers.Host, (.alerts | length | tostring), (.conditions | join(";"))] | join("|")' "${gatus}"
    assert_output 'http://172.30.100.6:8444/api/v1/query?query=count%28ALERTS%7Balertstate%3D%22firing%22%2Calertname%21%3D%22Watchdog%22%7D%29%20or%20vector%280%29|victoria-metrics.${DOMAINNAME}|0|[STATUS] == 200;[BODY].data.result[0].value[1] == 0'
    python3 -c 'import sys, urllib.parse; q = sys.argv[1].split("query=", 1)[1]; assert urllib.parse.unquote(q) == "count(ALERTS{alertstate=\"firing\",alertname!=\"Watchdog\"}) or vector(0)", urllib.parse.unquote(q)' \
        "$(yq -r '.endpoints[] | select(.name == "Alerts firing") | .url' "${gatus}")"
}