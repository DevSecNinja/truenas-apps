#!/usr/bin/env bats
# vmagent stack (issue #1612): hardening, networks, Traefik access and the
# scrape jobs that replaced Alloy's pipeline on svlnas. Offline: reads tracked
# files only.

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
    COMPOSE="${REPO_ROOT}/services/vmagent/compose.yaml"
    SCRAPE="${REPO_ROOT}/services/vmagent/config/scrape.yml"
}

q() { yq -r "$1" "${COMPOSE}"; }
s() { yq -r "$1" "${SCRAPE}"; }

@test "every container is hardened and publishes no ports" {
    local service
    for service in $(q '.services | keys | .[]'); do
        [ "$(q ".services.\"${service}\".security_opt | join(\",\")")" = "no-new-privileges=true" ] || fail "${service}: security_opt"
        [ "$(q ".services.\"${service}\".read_only")" = "true" ] || fail "${service}: read_only"
        [ "$(q ".services.\"${service}\".cap_drop | join(\",\")")" = "ALL" ] || fail "${service}: cap_drop"
        [ "$(q ".services.\"${service}\".mem_limit")" != "null" ] || fail "${service}: mem_limit"
        [ "$(q ".services.\"${service}\".pids_limit")" = "100" ] || fail "${service}: pids_limit"
        [ "$(q ".services.\"${service}\".ports")" = "null" ] || fail "${service}: ports"
    done
    [ "$(q '.services."vmagent-init".cap_add | join(",")')" = "CHOWN" ]
    [ "$(q '.services.vmagent.cap_add')" = "null" ]
    [ "$(q '.services."node-exporter".cap_add')" = "null" ]
}

@test "every image has a registry prefix and a digest; vmagent and node_exporter are DHI" {
    local image
    while IFS= read -r image; do
        [[ "${image}" =~ ^[a-z0-9.-]+\.[a-z]+/[^@]+:[^@]+@sha256:[0-9a-f]{64}$ ]] || fail "unpinned image: ${image}"
    done < <(q '.services[].image')
    [[ "$(q '.services.vmagent.image')" == dhi.io/victoriametrics-vmagent:*@sha256:* ]]
    [[ "$(q '.services."node-exporter".image')" == dhi.io/node-exporter:*@sha256:* ]]
}

@test "both containers run as the registered account with only the queue writable" {
    local registry="${REPO_ROOT}/truenas-apps.json" id
    id="$(yq -r '.apps.vmagent.account_id' "${registry}")"
    [ "$(yq -r '.apps.vmagent.account_name' "${registry}")" = "svc-app-vmagent" ]
    [ "$(q '.services.vmagent.user')" = "${id}:${id}" ]
    [ "$(q '.services."node-exporter".user')" = "${id}:${id}" ]
    run q '.services.vmagent.volumes[]'
    assert_line './config:/etc/vmagent:ro'
    assert_line './data/vmagent:/var/lib/vmagent'
    [ "${#lines[@]}" -eq 2 ]
    run q '.services.vmagent.command[]'
    assert_line -- '-remoteWrite.tmpDataPath=/var/lib/vmagent'
    [ "$(q '.services."vmagent-init".network_mode')" = "none" ]
    [ "$(q '.services."vmagent-init".volumes | join(",")')" = "./data:/data" ]
    run q '.services."vmagent-init".command[2]'
    assert_output --partial "chown ${id}:${id} /data/vmagent"
    assert_output --partial '""|GENERATE|CHANGE_ME)'
}

@test "node_exporter reads the host read-only and is reachable only by vmagent" {
    run q '.services."node-exporter".volumes[]'
    assert_line '/:/host/rootfs:ro,rslave'
    assert_line '/proc:/host/proc:ro'
    assert_line '/sys:/host/sys:ro'
    [ "${#lines[@]}" -eq 3 ]
    [ "$(q '.services."node-exporter".networks | join(",")')" = "vmagent-backend" ]
    [ "$(q '.networks."vmagent-backend".internal')" = "true" ]
}

@test "node_exporter enables exactly the reviewed collectors and filters" {
    # The 23 collectors Alloy's prometheus.exporter.unix ran before vmagent
    # replaced it; the expensive ones (hugetlb, processes, perf, scheduler,
    # cpufreq) stay off.
    local expected ours
    expected="$(printf '%s\n' conntrack cpu diskstats edac filefd filesystem hwmon loadavg meminfo netdev netstat \
        nvme os pressure sockstat softnet stat thermal_zone time timex uname vmstat zfs)"
    ours="$(q '.services."node-exporter".command[]' | sed -n 's/^--collector\.\([a-z_]*\)$/\1/p' | sort)"
    [ "${ours}" = "${expected}" ] || fail "collectors differ: ours=[${ours//$'\n'/ }] expected=[${expected//$'\n'/ }]"
    run q '.services."node-exporter".command[]'
    assert_line -- '--collector.disable-defaults'
    assert_line -- '--collector.filesystem.fs-types-exclude=^(autofs|binfmt_misc|bpf|cgroup2?|configfs|debugfs|devpts|devtmpfs|fusectl|hugetlbfs|iso9660|mqueue|nsfs|overlay|proc|procfs|pstore|rpc_pipefs|securityfs|selinuxfs|squashfs|sysfs|tracefs)$'
    assert_line -- '--collector.filesystem.mount-points-exclude=^/(dev|proc|sys|var/lib/docker/.+|run/.+|host/(proc|sys))($|/)'
    assert_line -- '--collector.netdev.device-exclude=^(veth.*|docker.*|br-.*|lo)$'
}

@test "vmagent writes to the local VictoriaMetrics over the internal victoria-backend" {
    run q '.services.vmagent.command[]'
    assert_line -- '-promscrape.config=/etc/vmagent/scrape.yml'
    assert_line -- '-remoteWrite.url=http://victoria-metrics:8428/api/v1/write'
    local victoria="${REPO_ROOT}/services/victoria/compose.yaml"
    [ "$(yq -r '.networks."victoria-backend".internal' "${victoria}")" = "true" ]
    run yq -r '.services."victoria-metrics".networks[]' "${victoria}"
    assert_line 'victoria-backend'
    run q '.services.vmagent.networks | keys | .[]'
    assert_line 'victoria-backend'
    [ "$(q '.networks."victoria-backend".external')" = "true" ]
}

@test "the frontend subnet is pinned and Traefik admits it on the metrics entrypoint" {
    local subnet traefik="${REPO_ROOT}/services/traefik"
    subnet="$(q '.networks."vmagent-frontend".ipam.config[0].subnet')"
    [ "${subnet}" = "172.30.100.144/29" ]
    run yq -r '.http.middlewares."metrics-ipallowlist".ipAllowList.sourceRange[]' "${traefik}/config/rules/middlewares.yml"
    assert_line "${subnet}"
    run yq -r '.services.traefik.networks | keys | .[]' "${traefik}/compose.yaml"
    assert_line 'vmagent-frontend'
    [ "$(yq -r '.networks."vmagent-frontend".external' "${traefik}/compose.yaml")" = "true" ]
    # svlazext has no vmagent; its Traefik lists its own networks.
    run yq -r '.services.traefik.networks[]' "${traefik}/compose.svlazext.yaml"
    refute_line 'vmagent-frontend'
    run s '.scrape_configs[] | select(.job_name == "traefik") | .static_configs[0].targets[0]'
    assert_output 'traefik:8082'
}

@test "the scrape jobs and labels keep the series names Alloy used on svlnas" {
    run s '.scrape_configs[].job_name'
    assert_output "$(printf '%s\n' integrations/node_exporter traefik gatus \
        postgres_airtrail postgres_dawarich postgres_immich postgres_outline postgres_warehouse \
        victoria-logs vector-syslog vmagent)"
    [ "$(s '.global.external_labels.host')" = "svlnas" ]
    [ "$(s '.global.scrape_interval')" = "60s" ]
    local job
    for job in integrations/node_exporter traefik; do
        [ "$(s ".scrape_configs[] | select(.job_name == \"${job}\") | .relabel_configs[] | select(.target_label == \"instance\") | .replacement")" = "svlnas" ] ||
            fail "${job}: instance must be svlnas"
    done
    # VictoriaMetrics scrapes itself; a second job would duplicate its series.
    run yq -r '.services."victoria-metrics".command[]' "${REPO_ROOT}/services/victoria/compose.yaml"
    assert_line --regexp '^-selfScrapeInterval='
    # No metric is dropped: per-table Postgres statistics stay (owner decision 2026-12-21).
    [ "$(s '[.scrape_configs[] | select(.metric_relabel_configs != null)] | length')" = "0" ]
}

@test "each Postgres job scrapes its app's exporter over a network both containers join" {
    local app services_dir="${REPO_ROOT}/services"
    for app in airtrail dawarich immich outline warehouse; do
        [ "$(s ".scrape_configs[] | select(.job_name == \"postgres_${app}\") | .static_configs[0].targets | join(\",\")")" = "${app}-db-exporter:9187" ] ||
            fail "postgres_${app}: target"
        [ "$(s ".scrape_configs[] | select(.job_name == \"postgres_${app}\") | .static_configs[0].labels.instance")" = "${app}-db" ] ||
            fail "postgres_${app}: instance"
        q '.services.vmagent.networks | keys | .[]' | grep -qx "${app}-backend" || fail "vmagent does not join ${app}-backend"
        [ "$(q ".networks.\"${app}-backend\".external")" = "true" ] || fail "${app}-backend must be external"
        yq -r ".services.\"${app}-db-exporter\".networks[]" "${services_dir}/${app}/compose.yaml" | grep -qx "${app}-backend" ||
            fail "${app}-db-exporter is not on ${app}-backend"
    done
}

@test "Gatus is scraped over an internal network that only Gatus and vmagent join" {
    local gatus="${REPO_ROOT}/services/gatus"
    [ "$(yq -r '.metrics' "${gatus}/config/config.yaml")" = "true" ]
    run s '.scrape_configs[] | select(.job_name == "gatus") | [.static_configs[0].targets[0], .static_configs[0].labels.instance] | join(" ")'
    assert_output 'gatus:8080 gatus'
    run q '.services.vmagent.networks | keys | .[]'
    assert_line 'gatus-metrics'
    [ "$(q '.networks."gatus-metrics".external')" = "true" ]
    # Owned by the Gatus stack: internal and IPv4-only.
    run yq -r '.networks."gatus-metrics" | [.name, .internal, .enable_ipv6] | join(" ")' "${gatus}/compose.yaml"
    assert_output 'gatus-metrics true false'
    # Gatus is the only member there; vmagent does not join gatus-backend,
    # where the database and the Docker socket proxy sit.
    run yq -r '.services | to_entries[] | select((.value.networks // []) | map(. == "gatus-metrics") | any) | .key' "${gatus}/compose.yaml"
    assert_output 'gatus'
    run q '.services.vmagent.networks | keys | .[]'
    refute_line 'gatus-backend'
}

@test "vmagent listens only on loopback and its reserved frontend address" {
    # The HTTP server also accepts pushed samples without authentication, so
    # nothing on the app backend networks may reach it.
    local subnet address
    subnet="$(q '.networks."vmagent-frontend".ipam.config[0].subnet')"
    address="$(q '.services.vmagent.networks."vmagent-frontend".ipv4_address')"
    [ "${address}" = "172.30.100.146" ]
    [[ "${address}" == "${subnet%.*/*}".* ]] || fail "${address} is outside ${subnet}"
    # Docker's dynamic IPAM must not be able to hand the fixed address to a
    # container that joins without one (Traefik), or vmagent cannot start.
    local range
    range="$(q '.networks."vmagent-frontend".ipam.config[0].ip_range')"
    [ "${range}" = "172.30.100.148/30" ]
    python3 -c 'import ipaddress, sys; a, r, n = ipaddress.ip_address(sys.argv[1]), ipaddress.ip_network(sys.argv[2]), ipaddress.ip_network(sys.argv[3]); sys.exit(0 if a in n and r.subnet_of(n) and a not in r else 1)' \
        "${address}" "${range}" "${subnet}" || fail "${address} must be in ${subnet} and outside the dynamic range ${range}"
    run q '[.services.vmagent.command[] | select(test("^-httpListenAddr"))] | join(" ")'
    assert_output "-httpListenAddr=127.0.0.1:8429,${address}:8429"
    run s '.scrape_configs[] | select(.job_name == "vmagent") | .static_configs[0].targets[0]'
    assert_output 'localhost:8429'
    local network
    for network in $(q '.services.vmagent.networks | keys | .[]'); do
        [ "${network}" = "vmagent-frontend" ] && continue
        [ "$(q ".services.vmagent.networks.\"${network}\".ipv4_address // \"\"")" = "" ] || fail "${network}: unexpected address"
    done
}

@test "the monitor router answers only GET /health on the monitoring entrypoint" {
    run q '.services.vmagent.labels[]'
    assert_line 'traefik.http.routers.vmagent-monitor.rule=Host(`vmagent.${DOMAINNAME}`) && Path(`/health`) && Method(`GET`)'
    assert_line 'traefik.http.routers.vmagent-monitor.entrypoints=monitoring'
    assert_line 'traefik.http.services.vmagent-svc.loadbalancer.server.port=8429'
    assert_line 'gatus.url=http://172.30.100.6:8444/health'
    refute_line --regexp '^traefik\.http\.routers\.[a-z-]+\.entrypoints=https'
}
