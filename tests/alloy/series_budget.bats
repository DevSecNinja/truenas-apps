#!/usr/bin/env bats
# Series trimmed for Grafana Cloud Free's 10k active-series budget are dropped
# only on svlazext, which still writes to Grafana Cloud. svlnas writes to its
# local VictoriaMetrics and keeps them (issue #1523). The simulator applies
# every `action = "drop"` rule of each prometheus.relabel block in order, with
# the `host` label the block sets first.
#
# Python's re.fullmatch matches these RE2-compatible patterns the same way as
# Alloy's anchored Go regexp.

setup_file() {
    command -v python3 >/dev/null || {
        printf 'Required tool missing: python3\n' >&2
        return 1
    }
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'

    CONFIG="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)/services/alloy/config/config.alloy"
}

# Prints "<block> <host> <series> DROPPED|KEPT" for each
# "<block> <metric> [<label>=<value> ...]" on stdin, for both hosts. <series>
# is the metric name, followed by {label=value,...} when labels are given.
_relabel() {
    python3 /dev/fd/3 "${CONFIG}" 3<<'PY'
import json
import re
import sys

config = open(sys.argv[1], encoding="utf-8").read()
blocks = {
    name: body
    for name, body in re.findall(r'(?ms)^prometheus\.relabel "([^"]+)" \{(.*?)^\}', config)
}
rules = {}
for name, body in blocks.items():
    parsed = []
    for rule in re.findall(r"(?ms)rule \{(.*?)\n\t\}", body):
        if not re.search(r'action\s*=\s*"drop"', rule):
            continue
        labels = json.loads(re.search(r"source_labels\s*=\s*(\[[^\]]*\])", rule).group(1))
        sep = re.search(r'separator\s*=\s*("[^"]*")', rule)
        regex = json.loads(re.search(r'regex\s*=\s*(".*")', rule).group(1))
        parsed.append((labels, json.loads(sep.group(1)) if sep else ";", regex))
    rules[name] = parsed

for record in sys.stdin.read().split("\n"):
    if not record.strip():
        continue
    block, metric, *extra = record.split()
    labels_given = dict(pair.split("=", 1) for pair in extra)
    shown = metric + ("{" + ",".join(extra) + "}" if extra else "")
    for host in ("svlnas", "svlazext"):
        series = {**labels_given, "host": host, "__name__": metric}
        dropped = any(
            re.fullmatch(regex, sep.join(series.get(label, "") for label in labels))
            for labels, sep, regex in rules[block]
        )
        print(block, host, shown, "DROPPED" if dropped else "KEPT")
PY
}

@test "svlnas keeps the series trimmed for Grafana Cloud; svlazext still drops them" {
    run _relabel <<'EOF'
alloy_self go_goroutines
alloy_self process_resident_memory_bytes
traefik traefik_router_request_duration_seconds_bucket
EOF
    assert_success
    local metric
    for metric in go_goroutines process_resident_memory_bytes \
        traefik_router_request_duration_seconds_bucket; do
        assert_line --regexp "^[a-z_]+ svlnas ${metric} KEPT$"
        assert_line --regexp "^[a-z_]+ svlazext ${metric} DROPPED$"
    done
}

@test "core series and Postgres per-table statistics are kept on both hosts" {
    run _relabel <<'EOF'
host node_cpu_seconds_total
alloy_self up
traefik traefik_router_request_duration_seconds_count
postgres_warehouse pg_stat_user_tables_n_live_tup
postgres_immich pg_statio_user_tables_heap_blks_hit
postgres_airtrail pg_stat_user_indexes_idx_scan
EOF
    assert_success
    refute_output --partial DROPPED
}

@test "internal Alloy histograms stay dropped on both hosts" {
    run _relabel <<<'alloy_self prometheus_fanout_latency_bucket'
    assert_success
    assert_line 'alloy_self svlnas prometheus_fanout_latency_bucket DROPPED'
    assert_line 'alloy_self svlazext prometheus_fanout_latency_bucket DROPPED'
}

@test "every collector svlnas added is enabled and trimmed again on svlazext" {
    local collector
    for collector in conntrack edac filefd netstat nvme os pressure softnet thermal_zone timex; do
        grep -qE "^\s+\"${collector}\",$" "${CONFIG}" || fail "collector ${collector} is not enabled"
    done
    run _relabel <<'EOF'
host node_nf_conntrack_entries
host node_edac_correctable_errors_total
host node_filefd_allocated
host node_netstat_Tcp_RetransSegs
host node_nvme_info
host node_os_info
host node_pressure_cpu_waiting_seconds_total
host node_softnet_processed_total
host node_thermal_zone_temp
host node_timex_offset_seconds
EOF
    assert_success
    [ "$(grep -c ' svlnas .* KEPT$' <<<"${output}")" -eq 10 ] || fail "svlnas must keep all 10: ${output}"
    [ "$(grep -c ' svlazext .* DROPPED$' <<<"${output}")" -eq 10 ] || fail "svlazext must drop all 10: ${output}"
}

@test "health series of the added collectors are trimmed on svlazext; the original ones stay" {
    local input="" collector
    for collector in conntrack edac filefd netstat nvme os pressure softnet thermal_zone timex cpu zfs; do
        input+="host node_scrape_collector_success collector=${collector}"$'\n'
        input+="host node_scrape_collector_duration_seconds collector=${collector}"$'\n'
    done
    run _relabel <<<"${input}"
    assert_success
    [ "$(grep -c ' svlnas .* KEPT$' <<<"${output}")" -eq 24 ] || fail "svlnas must keep all 24: ${output}"
    [ "$(grep -c ' svlazext .* DROPPED$' <<<"${output}")" -eq 20 ] || fail "svlazext must drop exactly 20: ${output}"
    assert_line 'host svlazext node_scrape_collector_success{collector=cpu} KEPT'
    assert_line 'host svlazext node_scrape_collector_duration_seconds{collector=zfs} KEPT'
    assert_line 'host svlazext node_scrape_collector_success{collector=netstat} DROPPED'
}