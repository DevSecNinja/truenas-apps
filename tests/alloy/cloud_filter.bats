#!/usr/bin/env bats
# Warehouse data must never reach Grafana Cloud. Every log pipeline goes
# through loki.process "cloud_filter", which drops the warehouse Compose
# project and journal audit records that could carry ad-hoc SQL: SQL clients
# and every docker/podman exec or run (Docker accepts any unique ID prefix, so
# a warehouse target cannot be recognised from argv).
#
# Python's re matches these RE2-compatible patterns the same way as Alloy's Go
# regexp. Verified against Alloy v1.18.1 with the same fixtures on 2026-12-19
# (loki.source.api -> cloud_filter -> loki.echo: all warehouse lines dropped
# and counted as reason="warehouse_offsite", all others forwarded).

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
    # The journal pipeline, loaded only on svlazext.
    JOURNAL_CONFIG="${CONFIG%/*}/journal.alloy"
}

# Prints DROPPED or KEPT for each "<stream labels as JSON>\t<line>" on stdin,
# applying the cloud_filter match stages in order.
_filter() {
    python3 /dev/fd/3 "${CONFIG}" 3<<'PY'
import json
import re
import sys

config = open(sys.argv[1], encoding="utf-8").read()
block = re.search(r'(?ms)^loki\.process "cloud_filter" \{.*?^\}', config).group(0)
stages = []
for raw in re.findall(r'stage\.match \{\s*(?://[^\n]*\n\s*)*selector\s*= (".*")\s*action\s*= "drop"', block):
    selector = json.loads(raw)
    streams, _, line_filter = selector.partition(" |~ ")
    matchers = re.findall(r'(\w+)(=~|=)"((?:[^"\\]|\\.)*)"', streams)
    pattern = json.loads(line_filter) if line_filter else None
    stages.append((matchers, pattern))
if len(stages) != 3:
    sys.exit(f"expected 3 drop stages, found {len(stages)}")

for record in sys.stdin.read().splitlines():
    labels, line = record.split("\t", 1)
    labels = json.loads(labels)
    dropped = False
    for matchers, pattern in stages:
        ok = all(
            re.fullmatch(value, labels.get(name, "")) if op == "=~" else labels.get(name) == value
            for name, op, value in matchers
        )
        if ok and (pattern is None or re.search(pattern, line)):
            dropped = True
            break
    print("DROPPED" if dropped else "KEPT")
PY
}

@test "only cloud_filter forwards to the Grafana Cloud log writer" {
    run grep -c 'loki\.write\.grafana_cloud\.receiver' "${CONFIG}"
    assert_output "1"
    run python3 -c '
import re, sys
config = open(sys.argv[1], encoding="utf-8").read()
block = re.search(r"(?ms)^loki\.process \"cloud_filter\" \{.*?^\}", config).group(0)
print("forward_to = [loki.write.grafana_cloud.receiver]" in block)
' "${CONFIG}"
    assert_output "True"
}

@test "every log pipeline forwards through cloud_filter" {
    run grep -h -A1 -E '^loki\.process "(containers|journal)" \{' "${CONFIG}" "${JOURNAL_CONFIG}"
    assert_success
    [[ $(grep -c 'forward_to = \[loki\.process\.cloud_filter\.receiver\]' <<<"${output}") -eq 2 ]] ||
        fail "containers and journal must forward to cloud_filter: ${output}"
}

@test "cloud_filter drops warehouse container logs and keeps other projects" {
    run _filter <<'LINES'
{"compose_project":"ix-warehouse","job":"docker"}	DETAIL: Key (id)=(synthetic)
{"compose_project":"warehouse","job":"docker"}	loader line
{"compose_project":"ix-dozzle","job":"docker"}	dozzle line
{"compose_project":"ix-warehouse-other","job":"docker"}	similarly named project
{"compose_project":"ix-immich","job":"docker"}	exec into warehouse-db mentioned by another container
LINES
    assert_success
    assert_line --index 0 "DROPPED"
    assert_line --index 1 "DROPPED"
    assert_line --index 2 "KEPT"
    assert_line --index 3 "KEPT"
    assert_line --index 4 "KEPT"
}

@test "cloud_filter drops journal audit records that could carry warehouse SQL" {
    run _filter <<'LINES'
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	@cee:{"sudo":{"accept":{"runargv":["docker","exec","-i","warehouse-db","psql","-c","SELECT 1"]}}}
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	admin : TTY=pts/0 ; COMMAND=/usr/bin/docker exec -it warehouse-db psql
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	admin : COMMAND=/usr/bin/docker compose -p ix-warehouse EXEC warehouse-load sh
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	@cee:{"sudo":{"accept":{"runargv":["docker","compose","-p","ix-warehouse","run","--rm","--no-deps","warehouse-db","sh","-c","echo synthetic"]}}}
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	@cee:{"sudo":{"accept":{"runargv":["docker","exec","-i","3f2a9c1b7d4e","sh","-c","echo synthetic"]}}}
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	@cee:{"sudo":{"accept":{"runargv":["docker","exec","3f2a9c1b7d4e5","sh","-c","echo synthetic"]}}}
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	COMMAND=/usr/bin/docker exec 3f2 sh -c 'echo synthetic'
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	COMMAND=/usr/bin/docker exec -i immich_postgres pg_dump -U postgres immich
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	COMMAND=/usr/bin/podman exec -it dozzle sh
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	@cee:{"sudo":{"accept":{"runargv":["sh","-c","\npsql -c 'SELECT 1'"]}}}
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	@cee:{"sudo":{"accept":{"runargv":["sh","-c","\ndocker exec -i 3f2 sh -c 'echo synthetic'"]}}}
{"job":"integrations/node_exporter","unit":"dccd"}	warehouse-db-backup: successful backup confirmed in logs
{"job":"integrations/node_exporter","unit":"dccd"}	Running deploy for warehouse-db-backup
{"job":"integrations/node_exporter","unit":"dccd"}	exec finished at commit 3ddea0fbd3c77f11da485a81361cdf168674d365
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	COMMAND=/usr/bin/docker logs --tail 50 warehouse-db
{"job":"integrations/node_exporter","syslog_identifier":"sudo"}	@cee:{"sudo":{"accept":{"runargv":["docker","ps","-a"]}}}
LINES
    assert_success
    local i
    for i in 0 1 2 3 4 5 6 7 8 9 10; do
        assert_line --index "${i}" "DROPPED"
    done
    for i in 11 12 13 14 15; do
        assert_line --index "${i}" "KEPT"
    done
}
