# Queries

This page collects the VictoriaLogs and VictoriaMetrics queries used to check
the svlnas log and metric pipelines. VictoriaLogs queries use LogsQL; run them
in the VictoriaLogs UI at `https://victoria-logs.${DOMAINNAME}/select/vmui/`.
VictoriaMetrics queries use PromQL (MetricsQL); run them in VMUI at
`https://victoria-metrics.${DOMAINNAME}/vmui/`. Both UIs sit behind Forward
Auth; see [Victoria § Access](services/victoria.md#access).

Each log pipeline sets its own `job` and stream fields. Stream fields go inside
`{}`. Every other field, such as `unit`, `level` or `audit_method`, takes a
field filter after the braces (`unit:="ssh.service"`).

- `job="docker"`: Docker container logs from `vector`. Stream fields `host`,
    `job`, `container`, `compose_project` and `compose_service`.
- `job="journal"`: the svlnas systemd journal from `vector-journal`. Stream
    fields `host`, `job` and `identifier` (the syslog tag). `unit` (the
    systemd unit) and `level` are regular fields.
- `job="truenas"`: TrueNAS middleware and audit syslog from `vector-syslog`.
    Stream fields `host`, `job` and `identifier`. There is no `unit` field.
    `level` and the `audit_*` fields are regular fields.

Every metric that vmagent scrapes carries `host="svlnas"`, the external label
vmagent adds. VictoriaMetrics' own self-scrape is the exception: it adds only
`job="victoria-metrics"` and `instance`, so leave `host` out of the
[Victoria Self-Monitoring](#victoria-self-monitoring) queries. The scrape jobs
are listed in [vmagent § Scrape Jobs](services/vmagent.md#scrape-jobs).

## TrueNAS Syslog

See [Vector § TrueNAS Syslog Pipeline](services/vector.md#truenas-syslog-pipeline).

Check that TrueNAS still sends syslog; the Gatus endpoint
`TrueNAS syslog - freshness` runs this query and expects a value above 0.

```text
sum(increase(truenas_syslog_received_lines_total[30m]))
```

An empty result means the series is missing, which also fails the check.

Show TrueNAS lines from the last 15 minutes.

```text
{host="svlnas", job="truenas"} _time:15m
```

Show middleware errors.

```text
{job="truenas", identifier="MIDDLEWARE"} level:err
```

Show app lifecycle lines.

```text
{job="truenas", identifier="APP_LIFECYCLE"}
```

Count lines and bytes per program over the last day.

```text
_time:1d {job="truenas"} | stats by (identifier) count() rows, sum_len(_msg) bytes
```

Check that sudo records are dropped; expect no rows.

```text
{job="truenas", identifier="sudo"}
```

Check that `runenv` arrays are redacted; expect only `<redacted>` values.

```text
{job="truenas"} runenv
```

Check that vmagent scrapes the freshness exporter; expect `1`.

```text
up{job="vector-syslog"}
```

## TrueNAS Audit Records

See [Vector § Audit Records](services/vector.md#audit-records). These need
**Include Audit Logs** in the TrueNAS syslog settings.

Show all middleware audit records.

```text
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"}
```

Show failed authentication attempts.

```text
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_event:="AUTHENTICATION" audit_success:=false
```

`audit_user` is the session identity, not the account the login targeted. To
investigate failed logins, use `audit_address`, `audit_credentials` and the
time.

Show API token generation calls.

```text
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_method:="auth.generate_token"
```

Count API key use per user and source address.

```text
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_credentials:="API_KEY" | stats by (audit_user, audit_address) count()
```

Count the methods one user called.

```text
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_user:="truenas_admin" | stats by (audit_method) count()
```

Count SMB connections per user.

```text
{job="truenas", identifier="TNAUDIT_SMB"} audit_event:="CONNECT" | stats by (audit_user) count()
```

Find saves of the advanced settings form, which includes the syslog settings.

```text
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_method:="system.advanced.update"
```

Check that no raw audit record is stored; expect no rows.

```text
{job="truenas"} _time:15m "@cee:"
```

Show the counter of audit records the allowlist rejected.

```text
truenas_syslog_audit_rejected_total
```

Show how many audit records were rejected in the last day.

```text
increase(truenas_syslog_audit_rejected_total[1d])
```

The series does not exist until the first rejected record. An increase means
TrueNAS sent a record the allowlist does not accept, for example after a
release changed the format; see
[Vector § Upgrade Notes](services/vector.md#upgrade-notes).

## Journal

See [Vector § Journal Pipeline](services/vector.md#journal-pipeline).

Show the SSH daemon's lines.

```text
{host="svlnas", job="journal"} unit:="ssh.service"
```

Show journal errors.

```text
{host="svlnas", job="journal"} level:err
```

Count lines and bytes per syslog tag over the last day.

```text
_time:1d {host="svlnas", job="journal"} | stats by (identifier) count() rows, sum_len(_msg) bytes
```

Count lines per systemd unit over the last day.

```text
_time:1d {host="svlnas", job="journal"} | stats by (unit) count() rows
```

`unit` is not a stream field because units such as cron's `session-N.scope`
are a new value per run. Lines without a unit, such as kernel lines, group
under an empty value.

Check that SQL client lines are dropped; expect no rows.

```text
{host="svlnas", job="journal"} psql
```

Show the lines of a repository script by its `LOG_TAG`, here
`scripts/truenas-prep-app.sh`.

```text
{host="svlnas", job="journal", identifier="truenas-prep"}
```

## DCCD

See [Architecture § Shell Script Logging](ARCHITECTURE.md#shell-script-logging).
Cron-run dccd lines carry `identifier="dccd"`; `unit` holds the cron session
scope.

Show all dccd lines.

```text
{host="svlnas", job="journal", identifier="dccd"}
```

Show dccd errors.

```text
{host="svlnas", job="journal", identifier="dccd"} level:err
```

Show the deployment summary of each run.

```text
{host="svlnas", job="journal", identifier="dccd"} "deployed successfully"
```

The line reads `All N app(s) deployed successfully`, or
`N/M app(s) deployed successfully, X failed:` when an app failed.

Show the apps that failed to deploy.

```text
{host="svlnas", job="journal", identifier="dccd"} "FAILED:"
```

## TrueNAS Health Report

See [Infrastructure § TrueNAS Health Report](INFRASTRUCTURE.md#truenas-health-report).
The report runs once a night, so most queries look back one day.

Show all lines of the last run.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"}
```

Check that the report ran; expect `1`.

```text
_time:26h {host="svlnas", job="journal", identifier="truenas-health"} "event=summary" | count()
```

Show runs where a read failed.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=summary" | unpack_logfmt | filter failed_calls:>0
```

Count serious TrueNAS alerts per class and level.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=alert" | unpack_logfmt | filter level:in(CRITICAL, ALERT, EMERGENCY, ERROR) | stats by (klass, level) count()
```

Count warnings per class, without update notices.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=alert" | unpack_logfmt | filter level:=WARNING -klass:in(HasUpdate, AppUpdate) | stats by (klass) count()
```

Show disks with a SMART problem.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=smart" | unpack_logfmt | filter passed:=false or test_passed:=false or pending:>0 or offline_unc:>0 or crit_warning:>0
```

Show SMART counters that grew this week. It compares the first and the last
reading of each disk, so a counter that went down (a pending sector that
cleared) is not reported. `dh:>=0` skips a device name whose power-on hours went
down, which means a replaced disk.

```text
_time:8d {host="svlnas", job="journal", identifier="truenas-health"} "event=smart" | unpack_logfmt | filter standby:=false | stats by (dev) row_min(_time, realloc, pending, crc, media_err, poh) as first_row, row_max(_time, realloc, pending, crc, media_err, poh) as last_row | unpack_json from first_row result_prefix "f_" | unpack_json from last_row result_prefix "l_" | math (l_realloc - f_realloc) as dr, (l_pending - f_pending) as dp, (l_crc - f_crc) as dc, (l_media_err - f_media_err) as dm, (l_poh - f_poh) as dh | filter dh:>=0 (dr:>0 or dp:>0 or dc:>0 or dm:>0)
```

Show spin-ups, head parks and power cycles per ATA disk between the first and
the last reading of the last two days. The report runs once a day, so this
normally compares two reports about 24 hours apart; `dh` is the power-on hours
between them. A disk with only one reading, or whose power-on hours did not go
up (a replaced disk), returns no row. With the archive-pool HDDs set to Always
On and APM 128, `spin_ups` should stay near 0. APM 128 avoids spin-down, but
head parking may still occur, so watch `head_parks`: fast growth means the
drive parks its heads in its own idle states.

```text
_time:2d {host="svlnas", job="journal", identifier="truenas-health"} "event=smart" | unpack_logfmt | filter proto:=ATA standby:=false | stats by (dev) count() as readings, row_min(_time, start_stop, load_cycle, power_cycle, poh) as first_row, row_max(_time, start_stop, load_cycle, power_cycle, poh) as last_row | filter readings:>1 | unpack_json from first_row result_prefix "f_" | unpack_json from last_row result_prefix "l_" | math (l_start_stop - f_start_stop) as spin_ups, (l_load_cycle - f_load_cycle) as head_parks, (l_power_cycle - f_power_cycle) as power_cycles, (l_poh - f_poh) as dh | filter dh:>0 | fields dev, spin_ups, head_parks, power_cycles, dh
```

Show disks whose last self-test is more than 35 days old.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=smart" | unpack_logfmt | filter test_age_h:>840
```

Check for an enabled SMART test cron job; a row means there is none.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=smart_schedule" | unpack_logfmt | filter enabled:=0
```

Show NVMe drives at 80% wear or more.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=smart" | unpack_logfmt | filter pct_used:>=80
```

Show failed tasks.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=task" | unpack_logfmt | filter enabled:=true state:in(ERROR, FAILED, ABORTED)
```

Show why tasks failed.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=task_error" | unpack_logfmt | fields _time, kind, id, job, state, error, source, err_lines, log1, log2, log3, log4, log5
```

Show tasks that have not run for 26 hours.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=task" | unpack_logfmt | filter enabled:=true age_h:>26
```

26 hours suits daily tasks. Raise it for weekly Cloud Sync tasks.

Show pools whose last scrub is more than 35 days old.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=pool_health" | unpack_logfmt | filter scrub_age_d:>35
```

Show pools with errors.

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=pool_health" | unpack_logfmt | filter healthy:=false or scan_errors:>0 or read_err:>0 or write_err:>0 or cksum_err:>0
```

Show apps that were not running two nights in a row.

```text
_time:2d {host="svlnas", job="journal", identifier="truenas-health"} "event=app" | unpack_logfmt | stats by (name) count() runs | filter runs:>=2
```

Show NIC error counters that grew this week.

```text
_time:8d {host="svlnas", job="journal", identifier="truenas-health"} "event=nic" | unpack_logfmt | stats by (if) row_min(_time, rx_errors, rx_crc_errors) as first_row, row_max(_time, rx_errors, rx_crc_errors) as last_row | unpack_json from first_row result_prefix "f_" | unpack_json from last_row result_prefix "l_" | math (l_rx_errors - f_rx_errors) as de, (l_rx_crc_errors - f_rx_crc_errors) as dc | filter de:>0 or dc:>0
```

It compares the first and the last reading. The counters reset at reboot, so a
reboot during the week can hide growth, but a reset never shows as growth.

Map drive temperature chips to devices and pools; match the `hctl` field to the
chip name in [Hardware Temperatures](#hardware-temperatures).

```text
_time:1d {host="svlnas", job="journal", identifier="truenas-health"} "event=disk"
```

## Docker Logs

See [Vector § Pipeline and Filters](services/vector.md#pipeline-and-filters).

Show the logs of one Compose service.

```text
{host="svlnas", job="docker", compose_service="dozzle"}
```

Check that container logs arrive; expect recent lines.

```text
{host="svlnas", job="docker"} _time:15m
```

Show Vector's own lines, including sink errors.

```text
{host="svlnas", container="vector"}
```

Check that the warehouse project is dropped; expect no rows.

```text
{compose_project=~"ix-warehouse|warehouse"}
```

Count lines and bytes per Compose project over the last day.

```text
_time:1d {host="svlnas", job="docker"} | stats by (compose_project) count() rows, sum_len(_msg) bytes
```

Find Gatus alert delivery errors; see
[Gatus § Checking Email Delivery](services/gatus.md#checking-email-delivery).

```text
{host="svlnas", container="gatus"} ~"(?i)alert|email|smtp"
```

The lines are not masked. Check them for the webhook token before sharing.

## Echo Server and Forward Auth

See [Echo Server](services/echo-server.md#architecture) and
[Traefik Forward Auth § Troubleshooting](services/traefik-forward-auth.md#troubleshooting).

Show Echo Server's one-line access log.

```text
{host="svlnas", container="echo-server"}
```

Check that no Forward Auth session cookie reached VictoriaLogs; expect no rows.

```text
{host="svlnas", container="echo-server"} ~"_forward_auth_home_main"
```

Find `failed to ...` errors from Traefik Forward Auth, such as a failed Pocket
ID callback.

```text
{host="svlnas", container="traefik-forward-auth"} "failed to"
```

Count requests through the Echo Server router in the last hour.

```text
increase(traefik_router_requests_total{router="echo-server-rtr@docker"}[1h])
```

## Traefik

See [Architecture § Internal API observability](ARCHITECTURE.md#internal-api-observability)
and [Architecture § Metrics Scrape Entrypoint](ARCHITECTURE.md#metrics-scrape-entrypoint).

Check that vmagent scrapes Traefik; expect `1`.

```text
up{job="traefik"}
```

Count requests on the internal API gateway entrypoint.

```text
traefik_entrypoint_requests_total{entrypoint="internal-api"}
```

Count all calls of one provider and consumer pair, successful and failed.

```text
traefik_router_requests_total{router="dawarich-api-trek@docker"}
```

Count only the successful calls of that pair; Traefik labels the counter with
the response `code`.

```text
traefik_router_requests_total{router="dawarich-api-trek@docker", code=~"2.."}
```

Show denied or failed calls of that pair. Traefik logs only `400-599`
responses, with the router name when a router matched.

```text
{host="svlnas", container="traefik"} "dawarich-api-trek@docker"
```

## Host Metrics

See [vmagent § Access](services/vmagent.md#access) and
[vmagent § Known Limitations](services/vmagent.md#known-limitations).

Check every scrape target; expect `1` per job.

```text
up{host="svlnas"}
```

Count series per job.

```text
count by (job) ({host="svlnas"})
```

Check that node_exporter answers.

```text
up{job="integrations/node_exporter"}
```

Show free space per filesystem.

```text
node_filesystem_avail_bytes{host="svlnas", job="integrations/node_exporter"}
```

Show pools that left the online state this week.

```text
max_over_time(node_zfs_zpool_state{host="svlnas", state!="online"}[7d]) > 0
```

## EDAC Memory Errors

node_exporter runs the `edac` collector; see
[vmagent § Services](services/vmagent.md#services).

Show memory errors the controller corrected in the last day.

```text
increase(node_edac_correctable_errors_total{host="svlnas"}[1d])
```

Check that the `edac` collector ran without error; expect `1`.

```text
node_scrape_collector_success{host="svlnas", collector="edac"}
```

## Hardware Temperatures

See [Infrastructure § TrueNAS Health Report](INFRASTRUCTURE.md#truenas-health-report).
node_exporter's `hwmon` collector exports these temperatures. Drive chips have
no sensor label, so do not join them with `node_hwmon_sensor_label`; filter on
`chip=~"target.*"` instead.

List the drive temperature chips.

```text
node_hwmon_chip_names{host="svlnas", chip_name="drivetemp"}
```

Show drives above 45 °C over the last day.

```text
max_over_time(node_hwmon_temp_celsius{host="svlnas", chip=~"target.*"}[1d]) > 45
```

Show any sensor within 10 °C of its own critical value.

```text
max_over_time(node_hwmon_temp_celsius{host="svlnas"}[1d]) > (node_hwmon_temp_crit_celsius{host="svlnas"} > 0) - 10
```

Show drive sensors stuck at 0 °C. This returns `target3` today.

```text
max_over_time(node_hwmon_temp_celsius{host="svlnas", chip=~"target.*"}[1d]) == 0
```

Show NVMe drives whose composite temperature went above 70 °C.

```text
max_over_time(node_hwmon_temp_celsius{host="svlnas", chip=~"nvme.*", sensor="temp1"}[1d]) > 70
```

Show CPU temperatures above 85 °C.

```text
max_over_time(node_hwmon_temp_celsius{host="svlnas", chip="platform_coretemp_0"}[1d]) > 85
```

## PostgreSQL Exporters

See [vmagent § Scrape Jobs](services/vmagent.md#scrape-jobs).

Check every database exporter; expect `1` per job.

```text
up{job=~"postgres_.*"}
```

Check the warehouse exporter, for example after a restore.

```text
up{job="postgres_warehouse"}
```

## Victoria Self-Monitoring

See [Victoria § Retention](services/victoria.md#retention).

Check that VictoriaMetrics' self-scrape series is present. vmagent emits
`vm_app_version` too, so filter on the store's job.

```text
vm_app_version{job="victoria-metrics"}
```

Show the last stored read-only flag of VictoriaMetrics; `1` means it rejects
writes.

```text
vm_storage_is_read_only{job="victoria-metrics"}
```

Show the last stored read-only flag of VictoriaLogs; `1` means it rejects
writes.

```text
vl_storage_is_read_only{job="victoria-logs"}
```

Both stores turn read-only when free space drops below
`-storage.minFreeDiskSpaceBytes`. `/health` stays `200`, so the Gatus health
checks stay green. A read-only VictoriaMetrics fails the freshness check about
an hour later: its 30-minute window plus five failed checks.

These two queries are not a live check. A read-only VictoriaMetrics stores no
new samples, including its own self-scrape and vmagent's scrape of
VictoriaLogs, so both flags can stay at an old `0` or disappear. For the live
state, read the stores' own `/metrics` on svlnas through `vector-journal`,
which sits on `victoria-backend`:

```sh
sudo docker exec vector-journal bash -c 'for t in victoria-logs:9428 victoria-metrics:8428; do exec 3<>/dev/tcp/${t%:*}/${t#*:} && printf "GET /metrics HTTP/1.0\r\n\r\n" >&3 && grep -E "^v[ml]_storage_is_read_only" <&3; done'
```

Check that vmagent scrapes VictoriaLogs and itself; expect `1` per job.

```text
up{job=~"victoria-logs|vmagent"}
```
