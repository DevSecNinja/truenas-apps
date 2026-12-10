#!/usr/bin/env bats
# Guard: every Traefik-routed service is monitored by Gatus with alerts.
#
# Gatus resolves hostnames through Docker DNS, which lacks internal-only
# records, and gatus-sidecar gives label-less containers no alerts. A routed
# service must therefore probe the internal monitoring entrypoint by IP and
# declare alerts, or opt out explicitly with gatus.enabled=false.

GATUS_MONITORING_URL_PREFIX="http://172.30.100.6:8444"

# <app>/<service> entries exempt from the guard, each with a tracking issue.
GATUS_MONITORING_ALLOWLIST=(
    "open-archiver/open-archiver" # https://github.com/DevSecNinja/truenas-apps/issues/1222
)

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers || return
    local tool
    for tool in yq jq awk; do
        command -v "${tool}" >/dev/null || {
            printf 'Required tool missing: %s\n' "${tool}" >&2
            return 1
        }
    done
}

setup() {
    load '../helpers/common'
}

# Print "<app>/<service><TAB><label>" for every label in a base compose file.
_compose_labels() {
    local compose_file="$1" app json
    local err_file="${BATS_TEST_TMPDIR}/yq.err"
    app="$(basename "$(dirname "${compose_file}")")"
    # yq warns about merge anchors on stderr; only surface it on failure.
    if ! json="$(yq -o=json '.' "${compose_file}" 2>"${err_file}")"; then
        cat "${err_file}" >&2
        return 1
    fi
    jq -r --arg app "${app}" '
        (.services // {}) | to_entries[] | .key as $svc |
        (.value.labels // []) |
        (if type == "object" then to_entries | map("\(.key)=\(.value)") else . end)[] |
        "\($app)/\($svc)\t\(.)"' <<<"${json}"
}

# Print one "<STATUS><TAB><app>/<service>" line per routed service.
_gatus_monitoring_status() {
    awk -F'\t' -v prefix="${GATUS_MONITORING_URL_PREFIX}" '
        { svc = $1; label = $2 }
        label ~ /^traefik\.http\.routers\.[^.=]+\.rule=/ { routed[svc] = 1 }
        label == "gatus.enabled=false" { optout[svc] = 1 }
        index(label, "gatus.url=" prefix) == 1 {
            rest = substr(label, length("gatus.url=" prefix) + 1)
            if (rest == "" || rest ~ /^[\/?]/) { url[svc] = 1 }
        }
        # Require at least one alert object; "[]" and "[ ]" mean no alerts.
        label ~ /^gatus\.alerts=\[[[:space:]]*\{.*\}[[:space:]]*\]$/ { alerts[svc] = 1 }
        END {
            for (svc in routed) {
                if (optout[svc]) { status = "OPTOUT" }
                else if (url[svc] && alerts[svc]) { status = "OK" }
                else { status = "MISSING" }
                print status "\t" svc
            }
        }'
}

_collect_status() {
    local compose_file labels="" file_labels
    for compose_file in "${REPO_ROOT}"/services/*/compose.yaml; do
        file_labels="$(_compose_labels "${compose_file}")" || return 1
        labels+="${file_labels}"$'\n'
    done
    _gatus_monitoring_status <<<"${labels}" | sort
}

_is_allowlisted() {
    local candidate="$1" entry
    for entry in "${GATUS_MONITORING_ALLOWLIST[@]}"; do
        [[ "${entry}" == "${candidate}" ]] && return 0
    done
    return 1
}

@test "gatus: routed services probe the monitoring entrypoint with alerts" {
    run _collect_status
    assert_success
    local statuses="${output}"
    [[ -n "${statuses}" ]] || fail "no routed services discovered"

    local -a offenders=()
    local status svc
    while IFS=$'\t' read -r status svc; do
        [[ "${status}" == "MISSING" ]] || continue
        _is_allowlisted "${svc}" || offenders+=("${svc}")
    done <<<"${statuses}"

    if ((${#offenders[@]} > 0)); then
        fail "$(printf 'Routed services without gatus.url=%s... and gatus.alerts (or gatus.enabled=false):\n' \
            "${GATUS_MONITORING_URL_PREFIX}")$(printf '\n  %s' "${offenders[@]}")"
    fi
}

@test "gatus: monitoring allowlist entries still need the exemption" {
    run _collect_status
    assert_success
    local statuses="${output}"

    local entry
    for entry in "${GATUS_MONITORING_ALLOWLIST[@]}"; do
        if ! grep -qxF "$(printf 'MISSING\t%s' "${entry}")" <<<"${statuses}"; then
            fail "Allowlisted ${entry} is compliant or gone; remove it from GATUS_MONITORING_ALLOWLIST"
        fi
    done
}

@test "gatus: guard flags a routed service without monitoring labels" {
    run _gatus_monitoring_status <<<"$(printf '%s\t%s\n' \
        "demo/web" "traefik.http.routers.web-rtr.rule=Host(\`web.example.invalid\`)" \
        "demo/ok" "traefik.http.routers.ok-rtr.rule=Host(\`ok.example.invalid\`)" \
        "demo/ok" "gatus.url=${GATUS_MONITORING_URL_PREFIX}/healthz" \
        "demo/ok" 'gatus.alerts=[{"type": "email"}]' \
        "demo/spoof" "traefik.http.routers.spoof-rtr.rule=Host(\`spoof.example.invalid\`)" \
        "demo/spoof" "gatus.url=${GATUS_MONITORING_URL_PREFIX}0" \
        "demo/spoof" 'gatus.alerts=[{"type": "email"}]' \
        "demo/noalerts" "traefik.http.routers.noalerts-rtr.rule=Host(\`noalerts.example.invalid\`)" \
        "demo/noalerts" "gatus.url=${GATUS_MONITORING_URL_PREFIX}/healthz" \
        "demo/noalerts" "gatus.alerts=[]" \
        "demo/blankalerts" "traefik.http.routers.blankalerts-rtr.rule=Host(\`blankalerts.example.invalid\`)" \
        "demo/blankalerts" "gatus.url=${GATUS_MONITORING_URL_PREFIX}/healthz" \
        "demo/blankalerts" "gatus.alerts=[ ]" \
        "demo/off" "traefik.http.routers.off-rtr.rule=Host(\`off.example.invalid\`)" \
        "demo/off" "gatus.enabled=false" \
        "demo/norouter" "gatus.alerts=[]")"
    assert_success
    assert_line --partial $'MISSING\tdemo/web'
    assert_line --partial $'OK\tdemo/ok'
    assert_line --partial $'MISSING\tdemo/spoof'
    assert_line --partial $'MISSING\tdemo/noalerts'
    assert_line --partial $'MISSING\tdemo/blankalerts'
    assert_line --partial $'OPTOUT\tdemo/off'
    refute_line --partial 'demo/norouter'
}
