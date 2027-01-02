#!/usr/bin/env bats
# Vector stack (issue #1523): hardening, the read-only Docker proxy, networks,
# and the Docker log pipeline's configuration. Offline: reads tracked files
# only. The pipeline's behaviour is tested by tests/vector/e2e (vector test).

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
    COMPOSE="${REPO_ROOT}/services/vector/compose.yaml"
    CONFIG="${REPO_ROOT}/services/vector/config/vector.yaml"
}

q() { yq -r "$1" "${COMPOSE}"; }

@test "every container is hardened" {
    local service
    for service in $(q '.services | keys | .[]'); do
        [ "$(q ".services.\"${service}\".security_opt[0]")" = "no-new-privileges=true" ]
        [ "$(q ".services.\"${service}\".read_only")" = "true" ]
        [ "$(q ".services.\"${service}\".mem_limit")" != "null" ]
        [ "$(q ".services.\"${service}\".pids_limit")" = "100" ]
    done
    # Only vector-syslog publishes a port, and only on loopback.
    [ "$(q '[.services[] | select(.ports != null)] | length')" = "1" ]
    [ "$(q '.services."vector-syslog".ports | join(",")')" = "127.0.0.1:5514:5514/tcp" ]
    [ "$(q '.services.vector.cap_drop | join(",")')" = "ALL" ]
    [ "$(q '.services."vector-init".cap_drop | join(",")')" = "ALL" ]
    [ "$(q '.services."vector-init".cap_add | join(",")')" = "CHOWN" ]
    [ "$(q '.services.vector.cap_add')" = "null" ]
    [ "$(q '.services."vector-journal".cap_drop | join(",")')" = "ALL" ]
    [ "$(q '.services."vector-journal".cap_add')" = "null" ]
    [ "$(q '.services."vector-syslog".cap_drop | join(",")')" = "ALL" ]
    [ "$(q '.services."vector-syslog".cap_add')" = "null" ]
}

@test "every image has a registry prefix and a digest, and Vector is the DHI image" {
    local image
    while IFS= read -r image; do
        [[ "${image}" =~ ^[a-z0-9.-]+\.[a-z]+/[^@]+:[^@]+@sha256:[0-9a-f]{64}$ ]] || fail "unpinned image: ${image}"
    done < <(q '.services[].image')
    [[ "$(q '.services.vector.image')" == dhi.io/vector:*@sha256:* ]]
    # journalctl is not in the DHI image; the upstream Debian variant has it.
    [[ "$(q '.services."vector-journal".image')" == docker.io/timberio/vector:*-debian@sha256:* ]]
    # vector-syslog reuses the adopted DHI digest: no new image to soak.
    [ "$(q '.services."vector-syslog".image')" = "$(q '.services.vector.image')" ]
}

@test "Vector runs as the registered service account with only ./data writable" {
    local id
    id="$(yq -r '.apps.vector.account_id' "${REPO_ROOT}/truenas-apps.json")"
    [ "$(yq -r '.apps.vector.account_name' "${REPO_ROOT}/truenas-apps.json")" = "svc-app-vector" ]
    [ "$(q '.services.vector.user')" = "${id}:${id}" ]
    run q '.services.vector.volumes[]'
    assert_line './config:/etc/vector:ro'
    assert_line './data/vector:/var/lib/vector'
    assert_line '/sys/fs/cgroup:/host/sys/fs/cgroup:ro'
    [ "${#lines[@]}" -eq 3 ]
    [ "$(q '.services."vector-init".network_mode')" = "none" ]
    [ "$(q '.services."vector-init".volumes | join(",")')" = "./data:/data" ]
    run q '.services."vector-init".command[2]'
    assert_output --partial "chown ${id}:${id} /data/vector"
    assert_output --partial '""|GENERATE|CHANGE_ME)'
}

@test "only the proxy sees the Docker socket, read-only and without POST" {
    run yq -r '.services[] | select(.volumes != null) | .volumes[] | select(test("docker.sock"))' "${COMPOSE}"
    assert_output '/var/run/docker.sock:/var/run/docker.sock:ro'
    [ "$(q '[.services[] | select((.volumes // []) | map(test("docker.sock")) | any)] | length')" = "1" ]
    run q '.services."vector-docker-proxy".environment[]'
    assert_line --regexp '^POST=0'
    assert_line --regexp '^ALLOW_LOGS=1'
    refute_line --regexp '^(EXEC|BUILD|COMMIT|SECRETS|SERVICES|SWARM|SYSTEM|VOLUMES|IMAGES|AUTH|PLUGINS|NODES|TASKS|CONFIGS|DISTRIBUTION|SESSION|ALLOW_START|ALLOW_STOP|ALLOW_RESTARTS)=1'
    run yq -r '.sources.docker.docker_host' "${CONFIG}"
    assert_output 'http://vector-docker-proxy:2375'
}

@test "vector-journal reads only the journal, read-only, with the systemd-journal group" {
    local id
    id="$(yq -r '.apps.vector.account_id' "${REPO_ROOT}/truenas-apps.json")"
    [ "$(q '.services."vector-journal".user')" = "${id}:${id}" ]
    [ "$(q '.services."vector-journal".group_add | join(",")')" = "102" ]
    run q '.services."vector-journal".volumes[]'
    assert_line './config:/etc/vector:ro'
    assert_line './data/vector-journal:/var/lib/vector'
    assert_line '/var/log/journal:/var/log/journal:ro'
    assert_line '/etc/machine-id:/etc/machine-id:ro'
    [ "${#lines[@]}" -eq 4 ]
    refute_output --partial 'docker.sock'
    run q '.services."vector-init".command[2]'
    assert_output --partial "chown ${id}:${id} /data/vector /data/vector-journal /data/vector-syslog"
    [ "$(q '.services."vector-journal".command | join(" ")')" = "--config /etc/vector/journal.yaml" ]
    [ "$(q '.services."vector-journal".healthcheck.disable')" != "true" ]
    run yq -r '.sources.journal | [.type, .journal_directory, .current_boot_only] | join(",")' "${REPO_ROOT}/services/vector/config/journal.yaml"
    assert_output 'journald,/var/log/journal,true'
    run yq -r '.sinks.victorialogs.endpoints[]' "${REPO_ROOT}/services/vector/config/journal.yaml"
    assert_output 'http://victoria-logs:9428/insert/elasticsearch/'
    # The checkpoint must not pass events that are not yet in the disk buffer.
    [ "$(yq -r '.sinks.victorialogs.acknowledgements.enabled' "${REPO_ROOT}/services/vector/config/journal.yaml")" = "true" ]
}

@test "journal_filter drops only exact kernel veth churn and keeps its security drops" {
    run yq -r '.transforms.journal_filter.condition' "${REPO_ROOT}/services/vector/config/journal.yaml"
    assert_line --partial 'ident != "sudo" &&'
    assert_line --partial '"(?:runenv|submitenv)"\s*:\s*[^"\s]'
    assert_line --partial '(PASSWORD|PASSPHRASE|SECRET|TOKEN|API_KEY)'
    assert_line --partial '(psql|pg_dump|pg_dumpall|pg_restore)'
    assert_line --partial '(docker|podman)'
    # Kernel lines only, and whole-message matches: other kernel lines stay.
    local kernel
    kernel="$(grep -F '!(ident == "kernel" && match(msg, ' <<<"${output}")"
    [[ "${kernel}" == *"r'^(?:"* && "${kernel}" == *")\$')) &&" ]] || fail "the kernel drop must be anchored: ${kernel}"
}

@test "vector-syslog sees only its config and buffer, and keeps only TrueNAS's own programs" {
    local id syslog
    id="$(yq -r '.apps.vector.account_id' "${REPO_ROOT}/truenas-apps.json")"
    syslog="${REPO_ROOT}/services/vector/config/syslog.yaml"
    [ "$(q '.services."vector-syslog".user')" = "${id}:${id}" ]
    run q '.services."vector-syslog".volumes[]'
    assert_line './config:/etc/vector:ro'
    assert_line './data/vector-syslog:/var/lib/vector'
    [ "${#lines[@]}" -eq 2 ]
    [ "$(q '.services."vector-syslog".networks | join(",")')" = "vector-frontend,victoria-backend" ]
    [ "$(q '.services."vector-syslog".command | join(" ")')" = "--config /etc/vector/syslog.yaml" ]
    run yq -r '.sources.truenas | [.type, .mode, .address] | join(",")' "${syslog}"
    assert_output 'syslog,tcp,0.0.0.0:5514'
    run yq -r '.transforms.truenas_filter.condition' "${syslog}"
    assert_output --partial "match(ident, r'^(MIDDLEWARE|"
    refute_output --partial 'TNAUDIT_SYSTEM'
    refute_output --partial 'sudo'
    # Secret-named JSON keys fail closed when the redaction misses them.
    assert_output --partial '!match(settled_escaped, escaped_key)'
    assert_output --partial '!match(settled_plain, plain_key)'
    # Unicode escapes of printable ASCII can spell a secret name; never kept.
    assert_output --partial '[2-6][0-9a-f]|7[0-9a-e]'
    run yq -r '[.sinks.victorialogs.endpoints[0], .sinks.victorialogs.query._stream_fields, .sinks.victorialogs.inputs[0]] | join(" ")' "${syslog}"
    assert_output 'http://victoria-logs:9428/insert/elasticsearch/ host,job,identifier truenas_filter'
}

@test "vector-syslog's freshness exporter serves one tagless counter that vmagent scrapes" {
    local syslog="${REPO_ROOT}/services/vector/config/syslog.yaml"
    # Counted before the filter, from the source itself.
    run yq -r '.transforms.truenas_received | [.type, (.inputs | join(","))] | join(" ")' "${syslog}"
    assert_output 'log_to_metric truenas'
    run yq -r '.transforms.truenas_received.metrics | length' "${syslog}"
    assert_output '1'
    run yq -r '.transforms.truenas_received.metrics[0] | [.type, .namespace, .name, (.tags // {} | length)] | join(" ")' "${syslog}"
    assert_output 'counter truenas_syslog received_lines_total 0'
    run yq -r '.sinks.freshness | [.type, .address, (.inputs | join(","))] | join(" ")' "${syslog}"
    assert_output 'prometheus_exporter 0.0.0.0:9598 truenas_received,truenas_audit_rejected'
    # A counter that expires between lines would restart at 1 and hide activity.
    [ "$(yq -r '.sinks.freshness.flush_period_secs' "${syslog}")" = "0" ]
    # Never published: vmagent reaches it over victoria-backend.
    run q '.services."vector-syslog".ports[]'
    refute_output --partial '9598'
    run yq -r '.scrape_configs[] | select(.job_name == "vector-syslog") | .static_configs[0].targets[0]' "${REPO_ROOT}/services/vmagent/config/scrape.yml"
    assert_output 'vector-syslog:9598'
    run yq -r '.services.vmagent.networks | keys | .[]' "${REPO_ROOT}/services/vmagent/compose.yaml"
    assert_line 'victoria-backend'
}

@test "vector and vector-journal serve their own pipeline metrics, unpublished, to vmagent" {
    local pair service config inputs scrape="${REPO_ROOT}/services/vmagent/config/scrape.yml"
    for pair in vector:vector.yaml vector-journal:journal.yaml; do
        service="${pair%%:*}"
        config="${REPO_ROOT}/services/vector/config/${pair#*:}"
        inputs='self_metrics'
        [[ "${service}" == "vector" ]] && inputs='self_metrics,container_usage,container_info'
        run yq -r '.sources.self_metrics | [.type, .tags.host_key] | join(",")' "${config}"
        assert_output 'internal_metrics,'
        run yq -r '.sinks.self_metrics_exporter | [.type, .address, (.inputs | join(","))] | join(" ")' "${config}"
        assert_output "prometheus_exporter 0.0.0.0:9598 ${inputs}"
        # Only the logs pipeline feeds the VictoriaLogs sink.
        run yq -r '.sinks.victorialogs.inputs[]' "${config}"
        refute_line 'self_metrics'
        [ "$(q ".services.\"${service}\".ports")" = "null" ] || fail "${service}: published ports"
        run q ".services.\"${service}\".networks[]"
        assert_line 'victoria-backend'
        run yq -r ".scrape_configs[] | select(.job_name == \"${service}\") | [.static_configs[0].targets[0], .static_configs[0].labels.instance] | join(\" \")" "${scrape}"
        assert_output "${service}:9598 ${service}"
    done
}

@test "per-container CPU and memory come read-only from the docker cgroups, named via the proxy" {
    # Docker on TrueNAS uses the cgroupfs driver: containers are docker/<id>.
    run yq -r '.sources.containers | [.type, (.collectors | join(",")), .cgroups.base, .cgroups.levels, (.cgroups.groups.includes | join(","))] | join(" ")' "${CONFIG}"
    assert_output 'host_metrics cgroups docker 2 docker/*'
    # SYSFS_ROOT/fs/cgroup must be the read-only mount of the host's tree.
    run q '.services.vector.environment[]'
    assert_line 'SYSFS_ROOT=/host/sys'
    run q '.services.vector.volumes[]'
    assert_line '/sys/fs/cgroup:/host/sys/fs/cgroup:ro'
    # Collected more often than vmagent scrapes, so the exporter's 60-second
    # flush never expires a live series between two collections.
    (($(yq -r '.sources.containers.scrape_interval_secs' "${CONFIG}") < 60))
    (($(yq -r '.sources.container_list.scrape_interval_secs' "${CONFIG}") < 60))
    [ "$(yq -r '.sinks.self_metrics_exporter.flush_period_secs // 60' "${CONFIG}")" = "60" ]
    # Names come through the existing read-only proxy, nothing new.
    run yq -r '.sources.container_list | [.type, .endpoint, (.method // "GET")] | join(" ")' "${CONFIG}"
    assert_output 'http_client http://vector-docker-proxy:2375/containers/json GET'
    # Only the two series per container leave Vector.
    run yq -r '.transforms.container_usage | [.drop_on_abort, .source] | join(" ")' "${CONFIG}"
    assert_output --partial 'true if !includes(["cgroup_cpu_usage_seconds_total", "cgroup_memory_current_bytes"], .name)'
    assert_output --partial '.tags = {"container_id": parts.id}'
}

@test "vector-syslog stores audit records as allowlisted fields only, and counts rejects" {
    local syslog="${REPO_ROOT}/services/vector/config/syslog.yaml"
    run yq -r '.transforms.truenas_shape.source' "${syslog}"
    # Only the two audit programs are parsed, record and nested strings alike.
    assert_output --partial 'if ident == "TNAUDIT_MIDDLEWARE" || ident == "TNAUDIT_SMB" {'
    assert_output --partial 'parse_json(slice!(raw, 5))'
    assert_output --partial 'parse_json(string(a.svc_data) ?? "")'
    assert_output --partial 'parse_json(string(a.event_data) ?? "")'
    # Kept fields are listed one by one; the record itself is never merged.
    refute_output --partial 'merge(., a)'
    refute_output --partial 'merge(., ed)'
    refute_output --partial 'merge(., sd)'
    assert_output --partial '.audit_rejected = true'
    run yq -r '.transforms.truenas_filter.condition' "${syslog}"
    assert_output --partial '!(bool(.audit_rejected) ?? false)'
    run yq -r '.transforms.truenas_audit_rejects | [.type, (.inputs | join(",")), .condition] | join(" ")' "${syslog}"
    assert_output 'filter truenas_shape exists(.audit_rejected)'
    run yq -r '.transforms.truenas_audit_rejected | [.type, (.inputs | join(","))] | join(" ")' "${syslog}"
    assert_output 'log_to_metric truenas_audit_rejects'
    run yq -r '.transforms.truenas_audit_rejected.metrics[0] | [.type, .field, .namespace, .name, (.tags // {} | length)] | join(" ")' "${syslog}"
    assert_output 'counter audit_rejected truenas_syslog audit_rejected_total 0'
}

@test "networks: the proxy is internal-only and Vector pushes over victoria-backend" {
    [ "$(q '.services."vector-docker-proxy".networks | join(",")')" = "vector-backend" ]
    [ "$(q '.networks."vector-backend".internal')" = "true" ]
    [ "$(q '.networks."victoria-backend".external')" = "true" ]
    run q '.services.vector.networks[]'
    assert_line 'victoria-backend'
    run yq -r '.services."victoria-logs".networks[]' "${REPO_ROOT}/services/victoria/compose.yaml"
    assert_line 'victoria-backend'
    run yq -r '.sinks.victorialogs.endpoints[]' "${CONFIG}"
    assert_output 'http://victoria-logs:9428/insert/elasticsearch/'
    run yq -r '.services.traefik.networks | keys | .[]' "${REPO_ROOT}/services/traefik/compose.yaml"
    assert_line 'vector-frontend'
}

@test "replays after a stream error are deduplicated before the sink" {
    run yq -r '[.transforms.docker_proxy_access.inputs[0], .transforms.docker_dedupe.inputs[0], .transforms.docker_out.inputs[0], .sinks.victorialogs.inputs[0]] | join(",")' "${CONFIG}"
    assert_output 'docker_filter,docker_proxy_access,docker_dedupe,docker_out'
    [ "$(yq -r '.transforms.docker_dedupe.fields.match | join(",")' "${CONFIG}")" = "dedupe_key" ]
    # The key must outlive the 900-second age window plus the retry wait.
    (($(yq -r '.transforms.docker_dedupe.time_settings.max_age_ms' "${CONFIG}") > (900 + $(yq -r '.sources.docker.retry_backoff_secs' "${CONFIG}")) * 1000))
    run yq -r '.transforms.docker_filter.condition' "${CONFIG}"
    assert_output --partial '<= 900 &&'
    run q '.services."vector-docker-proxy".environment[]'
    assert_line 'TIMEOUT_CLIENT=1440'
    assert_line 'TIMEOUT_SERVER=1440'
}

@test "Gatus monitors Vector's /health through the monitoring entrypoint" {
    run q '.services.vector.labels[]'
    assert_line 'traefik.http.routers.vector-monitor.rule=Host(`vector.${DOMAINNAME}`) && Path(`/health`) && Method(`GET`)'
    assert_line 'traefik.http.routers.vector-monitor.entrypoints=monitoring'
    assert_line 'gatus.url=http://172.30.100.6:8444/health'
    run q '.services."vector-journal".labels[]'
    assert_line 'traefik.http.routers.vector-journal-monitor.rule=Host(`vector-journal.${DOMAINNAME}`) && Path(`/health`) && Method(`GET`)'
    assert_line 'traefik.http.routers.vector-journal-monitor.entrypoints=monitoring'
    assert_line 'gatus.headers.Host=vector-journal.${DOMAINNAME}'
    run q '.services."vector-syslog".labels[]'
    assert_line 'traefik.http.routers.vector-syslog-monitor.rule=Host(`vector-syslog.${DOMAINNAME}`) && Path(`/health`) && Method(`GET`)'
    assert_line 'traefik.http.routers.vector-syslog-monitor.entrypoints=monitoring'
    assert_line 'gatus.headers.Host=vector-syslog.${DOMAINNAME}'
    local service
    for service in vector vector-journal vector-syslog; do
        run q ".services.\"${service}\".labels[]"
        assert_line --partial 'gatus.alerts='
        refute_line --regexp 'entrypoints=https'
    done
}

@test "every logging-disabled service opts out of Vector's Docker log tail" {
    # Docker's none driver has no log reader, so a tail fails with HTTP 501
    # and Vector retries it. docker_logs cannot see the driver; docker_filter
    # drops on the alloy.logs=false label, named after the collector that
    # introduced it.
    run yq -r '.transforms.docker_shape.source' "${CONFIG}"
    assert_output --partial '.opt_out = .label."alloy.logs"'
    run yq -r '.transforms.docker_filter.condition' "${CONFIG}"
    assert_output --partial '(string(.opt_out) ?? "") != "false"'
    local file service count found=0 missing=()
    local query='.services // {} | to_entries[] | select(.value.logging.driver == "none") | .key + " " + (((.value.labels // []) | map(select(. == "alloy.logs=false")) | length) | tostring)'
    for file in "${REPO_ROOT}"/services/*/compose*.yaml; do
        while read -r service count; do
            [[ -n "${service}" ]] || continue
            found=$((found + 1))
            [[ "${count}" -gt 0 ]] || missing+=("${file#"${REPO_ROOT}"/}:${service}")
        done < <(yq -r "${query}" "${file}")
    done
    [[ "${found}" -gt 0 ]] || fail "no logging.driver: none service found; the guard would be vacuous"
    [[ ${#missing[@]} -eq 0 ]] || fail "missing alloy.logs=false: ${missing[*]}"
}
