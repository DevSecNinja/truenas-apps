#!/usr/bin/env bats
# Offline checks of services/victoria: hardening, identity, retention and the
# read-only web UI routers. Reads tracked files only; no daemon.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/victoria/compose.yaml"
    export REPO_ROOT COMPOSE
    command -v yq >/dev/null
    command -v python3 >/dev/null
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
}

q() {
    yq -r "$1" "${COMPOSE}"
}

# Prints ALLOW or DENY for each request path on stdin, evaluated against the
# path matchers of the router rule given as $1. The rule must have the form
# Host(...) && (Path(...) || PathPrefix(...) || PathRegexp(...) ...).
_paths() {
    python3 /dev/fd/3 "$1" 3<<'PY'
import re
import sys

rule = sys.argv[1]
if not re.fullmatch(r"Host\(`[^`]+`\) && \((?:(?:Path|PathPrefix|PathRegexp)\(`[^`]+`\)(?: \|\| )?)+\)", rule):
    sys.exit(f"unexpected rule shape: {rule}")
matchers = re.findall(r"(PathRegexp|PathPrefix|Path)\(`([^`]+)`\)", rule)
for path in sys.stdin.read().split():
    ok = any(
        (kind == "Path" and path == value)
        or (kind == "PathPrefix" and path.startswith(value))
        or (kind == "PathRegexp" and re.search(value, path))
        for kind, value in matchers
    )
    print("ALLOW" if ok else "DENY")
PY
}

@test "every container is hardened" {
    local service
    for service in $(q '.services | keys | .[]'); do
        [ "$(q ".services.\"${service}\".security_opt[0]")" = "no-new-privileges=true" ]
        [ "$(q ".services.\"${service}\".cap_drop | join(\",\")")" = "ALL" ]
        [ "$(q ".services.\"${service}\".read_only")" = "true" ]
        [ "$(q ".services.\"${service}\".mem_limit")" != "null" ]
        [ "$(q ".services.\"${service}\".pids_limit")" = "100" ]
    done
    [ "$(q '[.services[] | select(.ports != null)] | length')" = "0" ]
    [ "$(q '[.services[] | select(.cap_add != null)] | length')" = "1" ]
    [ "$(q '.services."victoria-init".cap_add | join(",")')" = "CHOWN" ]
}

@test "every image has a registry prefix and a digest, and metrics uses the scratch variant" {
    local image
    while IFS= read -r image; do
        [[ "${image}" =~ ^[a-z0-9.-]+\.[a-z]+/[^@]+:[^@]+@sha256:[0-9a-f]{64}$ ]] || fail "unpinned image: ${image}"
    done < <(q '.services[].image')
    [[ "$(q '.services."victoria-metrics".image')" == docker.io/victoriametrics/victoria-metrics:*-scratch@* ]]
}

@test "the stores run as the registered service account" {
    local id
    id="$(yq -r '.apps.victoria.account_id' "${REPO_ROOT}/truenas-apps.json")"
    [ "$(yq -r '.apps.victoria.account_name' "${REPO_ROOT}/truenas-apps.json")" = "svc-app-victoria" ]
    [ "$(q '.services."victoria-metrics".user')" = "${id}:${id}" ]
    [ "$(q '.services."victoria-logs".user')" = "${id}:${id}" ]
    run q '.services."victoria-init".command[2]'
    assert_output --partial "chown ${id}:${id} /data/metrics /data/logs"
}

@test "the init container has no network, touches only ./data and fails without DOMAINNAME" {
    [ "$(q '.services."victoria-init".network_mode')" = "none" ]
    [ "$(q '.services."victoria-init".volumes | join(",")')" = "./data:/data" ]
    run q '.services."victoria-init".command[2]'
    assert_output --partial '""|GENERATE|CHANGE_ME)'
    assert_output --partial 'exit 1'
}

@test "retention: metrics 13 months, logs 30 days with a disk cap" {
    run q '.services."victoria-metrics".command[]'
    assert_line -- '-retentionPeriod=${VM_RETENTION:-13}'
    assert_line -- '-storageDataPath=/storage'
    run q '.services."victoria-logs".command[]'
    assert_line -- '-retentionPeriod=${VL_RETENTION:-30d}'
    assert_line -- '-retention.maxDiskSpaceUsageBytes=${VL_MAX_DISK:-20GiB}'
    assert_line -- '-storageDataPath=/vlogs'
}

@test "free disk space: both stores turn read-only with 50 GiB left on the pool" {
    run q '.services."victoria-metrics".command[]'
    assert_line -- '-storage.minFreeDiskSpaceBytes=${VM_MIN_FREE_DISK:-50GiB}'
    run q '.services."victoria-logs".command[]'
    assert_line -- '-storage.minFreeDiskSpaceBytes=${VL_MIN_FREE_DISK:-50GiB}'
    # The writers' disk buffers stay bounded while the stores refuse writes.
    run yq -r '.services.vmagent.command[]' "${REPO_ROOT}/services/vmagent/compose.yaml"
    assert_line -- '-remoteWrite.maxDiskUsagePerURL=1GiB'
}

@test "the VictoriaMetrics UI router serves VMUI and read-only queries only" {
    local rule
    rule="$(q '.services."victoria-metrics".labels[] | select(test("^traefik.http.routers.victoria-metrics-rtr.rule=")) | sub("^[^=]+=", "")')"
    run _paths "${rule}" <<'PATHS'
/
/vmui
/vmui/
/vmui/assets/index.js
/api/v1/query
/api/v1/query_range
/api/v1/series
/api/v1/labels
/api/v1/label/job/values
/api/v1/status/tsdb
/api/v1/status/metric_names_stats
/api/v1/export
/api/v1/export/csv
/prometheus/vmui/
/prometheus/vmui/config.json
/prometheus/vmui/timezone
/prometheus/vmui/custom-dashboards
/prometheus/api/v1/query
/prometheus/api/v1/query_range
/prometheus/api/v1/label/__name__/values
/prometheus/api/v1/status/tsdb
/prometheus/api/v1/status/active_queries
/prometheus/prettify-query
/vmalert/api/v1/rules
/prometheus/vmalert/api/v1/rules
/vmalert/groups
/api/v1/rules
/api/v1/alerts
/prometheus/api/v1/rules
/vmalert
/prometheus/vmalert
/api/v1/write
/api/v1/admin/status/metric_names_stats/reset
/api/v1/import
/api/v1/import/prometheus
/api/v1/admin/tsdb/delete_series
/api/v1/export/native
/api/v1/label/job/values/extra
/snapshot/create
/internal/force_flush
/internal/force_merge
/insert/0/prometheus/api/v1/write
/influx/write
/flags
/metrics
/-/reload
/vmuix
/prometheus/api/v1/write
/prometheus/api/v1/import
/prometheus/api/v1/admin/tsdb/delete_series
/prometheus/api/v1/admin/status/metric_names_stats/reset
/prometheus/admin/tenants
/admin/tenants
/api/v1/rulesx
/vmalertx/api/v1/rules
/vmalertx
/prometheus/downsampling-filters-debug
/prometheus/flags
/prometheus/vmuix
PATHS
    assert_success
    local i
    for i in $(seq 0 30); do assert_line --index "${i}" "ALLOW"; done
    for i in $(seq 31 58); do assert_line --index "${i}" "DENY"; done
}

@test "VictoriaMetrics and VictoriaLogs proxy only to their own vmalert" {
    run q '.services."victoria-metrics".command[]'
    assert_line -- '-vmalert.proxyURL=http://vmalert-metrics:8880'
    run q '.services."victoria-logs".command[]'
    assert_line -- '-vmalert.proxyURL=http://vmalert-logs:8880'
}

@test "the VictoriaLogs UI router serves the web UI and /select only" {
    local rule
    rule="$(q '.services."victoria-logs".labels[] | select(test("^traefik.http.routers.victoria-logs-rtr.rule=")) | sub("^[^=]+=", "")')"
    run _paths "${rule}" <<'PATHS'
/
/select/vmui/
/select/logsql/query
/select/logsql/field_names
/insert/jsonline
/insert/loki/api/v1/push
/internal/force_flush
/internal/partition/snapshot/create
/delete/run_task
/flags
/metrics
/selectx
PATHS
    assert_success
    local i
    for i in 0 1 2 3; do assert_line --index "${i}" "ALLOW"; done
    for i in $(seq 4 11); do assert_line --index "${i}" "DENY"; done
}

@test "both UI routers use HTTPS and Forward Auth" {
    local svc
    for svc in victoria-metrics victoria-logs; do
        run q ".services.\"${svc}\".labels[]"
        assert_line "traefik.http.routers.${svc}-rtr.entrypoints=https"
        assert_line "traefik.http.routers.${svc}-monitor.rule=Host(\`${svc}.\${DOMAINNAME}\`) && Path(\`/health\`) && Method(\`GET\`)"
    done
    run q '.services."victoria-metrics".labels[]'
    assert_line "traefik.http.routers.victoria-metrics-rtr.middlewares=chain-auth@file"
    run q '.services."victoria-logs".labels[]'
    assert_line "traefik.http.routers.victoria-logs-rtr.middlewares=chain-auth@file,victoria-logs-vmalert-slash"
}

@test "the VictoriaLogs UI router redirects only the slashless /select/vmalert" {
    local label regex replacement
    label='.services."victoria-logs".labels[] | select(test("^traefik.http.middlewares.victoria-logs-vmalert-slash.redirectregex.%s=")) | sub("^[^=]+=", "")'
    # shellcheck disable=SC2059 # The format string is the yq expression above.
    regex="$(q "$(printf "${label}" regex)" | sed 's/\$\$/$/g')"
    # shellcheck disable=SC2059
    replacement="$(q "$(printf "${label}" replacement)" | sed 's/\$\$/$/g')"
    run python3 - "${regex}" "${replacement}" <<'PY'
import re
import sys

regex, replacement = sys.argv[1], sys.argv[2].replace("${1}", r"\g<1>").replace("${2}", r"\g<2>")
for url in (
    "https://victoria-logs.example/select/vmalert",
    "https://victoria-logs.example/select/vmalert?x=1",
    "https://victoria-logs.example/select/vmalert/",
    "https://victoria-logs.example/select/vmalert/groups",
    "https://victoria-logs.example/select/vmalertx",
):
    m = re.fullmatch(regex, url)
    print(re.sub(regex, replacement, url) if m else "NONE")
PY
    assert_success
    assert_line --index 0 "https://victoria-logs.example/select/vmalert/"
    assert_line --index 1 "https://victoria-logs.example/select/vmalert/?x=1"
    assert_line --index 2 "NONE"
    assert_line --index 3 "NONE"
    assert_line --index 4 "NONE"
}

@test "Traefik joins the frontend network and DNS resolves both hosts to svlnas" {
    [ "$(q '.networks."victoria-frontend".enable_ipv6')" = "false" ]
    [ "$(yq -r '.services.traefik.networks | has("victoria-frontend")' "${REPO_ROOT}/services/traefik/compose.yaml")" = "true" ]
    [ "$(yq -r '.networks."victoria-frontend".external' "${REPO_ROOT}/services/traefik/compose.yaml")" = "true" ]
    local records="${REPO_ROOT}/services/adguard/config/unbound/conf.d/a-records.conf"
    grep -qF 'local-data: "victoria-logs.${DOMAINNAME} A ${IP_SVLNAS}"' "${records}"
    grep -qF 'local-data: "victoria-metrics.${DOMAINNAME} A ${IP_SVLNAS}"' "${records}"
}
