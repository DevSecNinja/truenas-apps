# Alerting

[Prometheus Alertmanager](https://github.com/prometheus/alertmanager) groups,
silences, inhibits and routes alerts for svlnas. It sends them by email and
to a Home Assistant webhook. Two
[vmalert](https://docs.victoriametrics.com/victoriametrics/vmalert/)
instances evaluate the alert rules against VictoriaMetrics and VictoriaLogs.
Tracked in [#1652](https://github.com/DevSecNinja/truenas-apps/issues/1652);
Alertmanager came with
[#1659](https://github.com/DevSecNinja/truenas-apps/issues/1659) and vmalert
with [#1655](https://github.com/DevSecNinja/truenas-apps/issues/1655).

## Why

- **Gatus keeps its role.** [Gatus](gatus.md) stays the "is it up, is it
    flowing" layer and the status page.
- **Rules move to vmalert.** Alert rules over the metrics and logs in
    [Victoria](victoria.md) move to vmalert, which sends the alerts to
    Alertmanager. Alertmanager owns grouping, silences, inhibition and
    routing.
- **A first rule set.** vmalert watches host memory and disk space, the
    TrueNAS syslog feed, the monitoring pipeline, the Victoria stores, the
    database backup logs, container restarts and the dccd backup check; see
    [Rules](#rules). `Watchdog` always fires and goes to a Gatus heartbeat;
    see [Gatus Heartbeat](#gatus-heartbeat).

<!-- dprint-ignore -->
!!! note "Follow-up change"
    After the 7-day overlap,
    [#1657](https://github.com/DevSecNinja/truenas-apps/issues/1657) removes
    the Gatus `TrueNAS syslog - freshness` check, which `TrueNASSyslogSilent`
    replaces. Tracked in
    [#1652](https://github.com/DevSecNinja/truenas-apps/issues/1652).

## Compose Files

- `services/alerting/compose.yaml`: init, Alertmanager, `vmalert-metrics`
    and `vmalert-logs`.
- `services/alerting/config/alertmanager.yml`: the routing template, mounted
    read-only into `alerting-init`, which renders it; see
    [Config Rendering](#config-rendering).
- `services/alerting/config/rules/metrics/*.yml` and
    `services/alerting/config/rules/logs/*.yml`: the vmalert rules, mounted
    read-only; `services/alerting/config/rules/tests/rules_test.yml`: their
    unit tests. See [Rules](#rules).
- `services/vmagent/compose.yaml` and `services/vmagent/config/scrape.yml`:
    vmagent joins `alerting-backend` and scrapes the jobs `vmalert` and
    `alertmanager`; see [vmagent](vmagent.md#scrape-jobs).
- `services/alerting/secret.sops.env`: encrypted; see [Secrets](#secrets).
- `services/traefik/compose.yaml`: Traefik joins `alerting-frontend`.
- `services/adguard/config/unbound/conf.d/a-records.conf`: A record for
    `alertmanager.${DOMAINNAME}` pointing to `${IP_SVLNAS}`.
- `truenas-apps.json`: registry key `alerting` (account `svc-app-alerting`,
    UID/GID 3150, `admin_group_member: false`).
- `tests/truenas-prep-app/integration/app_registry.bats`: expects the
    `alerting` registry entry.
- `tests/alerting/compose.bats`: offline checks, including the two vmalert
    instances, their monitor routers, the `Watchdog` route and the vmagent
    scrape. `tests/vmagent/config.bats` expects the two new jobs.
- `tests/alerting/rules.bats`: offline checks of the rule files; see
    [Rule Tests](#rule-tests).
- `scripts/dccd.sh` (`export_node_metrics`) and the node-exporter textfile
    collector in `services/vmagent/compose.yaml`: the source of the `dccd`
    rule group; see [Rule Set](#rule-set).

## Access

| Surface | Configuration |
| - | - |
| UI | `https://alertmanager.${DOMAINNAME}`; Forward Auth (`chain-auth@file`) on the `https` entrypoint, with Entra ID or Pocket ID through the portal |
| Ports | None published; Traefik reaches Alertmanager over `alerting-frontend` |
| DNS | A record `alertmanager.${DOMAINNAME}` to `${IP_SVLNAS}` |
| Homepage | `Alertmanager` tile (`alertmanager.svg`) in the Infrastructure group |
| Gatus | ``Host(`alertmanager.${DOMAINNAME}`) && Path(`/-/healthy`) && Method(`GET`)`` through router `alertmanager-monitor` on the `monitoring` entrypoint |

Gatus also probes `GET /health` on each vmalert through the routers
`vmalert-metrics-monitor` and `vmalert-logs-monitor`, with a
`Host: vmalert-metrics.${DOMAINNAME}` or `Host: vmalert-logs.${DOMAINNAME}`
header, so they need no DNS record. vmalert has no router of its own: its
rule and alert pages open through VMUI at
`https://victoria-metrics.${DOMAINNAME}/vmalert/` and through the
VictoriaLogs UI at `https://victoria-logs.${DOMAINNAME}/select/vmalert/`,
both behind Forward Auth (see
[Victoria](victoria.md#read-only-path-allowlist)). `-external.url` points each
vmalert's alert links at those pages. Gatus alerts on all three monitors by
email and through the custom provider; see [Gatus alerting](gatus.md#alerting).

Alertmanager has no native OIDC. It supports only basic auth and TLS on its
web server. Forward Auth is the outer gate for the UI and the API, which
satisfies the outer-gate rule (see
[Exposure Tiers and Likelihood](../ARCHITECTURE.md#exposure-tiers-and-likelihood)),
and no exception is needed.

## Architecture

```mermaid
flowchart LR
    Init["alerting-init: check secrets, render config"] -->|completed successfully| AM["alertmanager :9093"]
    User["Browser"] --> FA["Traefik https: chain-auth"]
    FA -->|"alerting-frontend"| AM
    Gatus["Gatus"] -->|"Traefik monitoring: GET /-/healthy"| AM
    VS["victoria-metrics, victoria-logs"] -->|"victoria-backend: queries"| VMM["vmalert-metrics :8880"]
    VS -->|"victoria-backend: queries"| VML["vmalert-logs :8880"]
    VMM -->|"alerting-backend"| AM
    VML -->|"alerting-backend"| AM
    AM -->|"alerting-egress"| Out["SMTP relay, Home Assistant webhook, Gatus heartbeat"]
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container | Image | Role |
| - | - | - |
| `alerting-init` | `docker.io/library/busybox:1.38.0` | One-shot, `network_mode: none`, only `CHOWN`. Fails when a required secret is empty, `GENERATE` or `CHANGE_ME`, renders the template to `./data/config/alertmanager.yml` (`root:3150`, `0440`, directory `0750`) and creates `./data/alertmanager` as `3150:3150`, mode `0700`. Never touches `./config` |
| `alertmanager` | `dhi.io/alertmanager:0.35.1-debian13` | Docker Hardened Image (multi-arch index, amd64 and arm64); runs as `3150:3150`; serves `:9093`. Clustering is off: `--cluster.listen-address=` is empty, so there is no gossip port `9094` |
| `vmalert-logs` | `dhi.io/victoriametrics-vmalert:1.156.0-debian13` | Docker Hardened Image (multi-arch index, no shell); runs as `3150:3150`; serves `:8880`; evaluates `config/rules/logs/*.yml` against VictoriaLogs. Starts after Alertmanager is healthy |
| `vmalert-metrics` | `dhi.io/victoriametrics-vmalert:1.156.0-debian13` | Same image and identity; evaluates `config/rules/metrics/*.yml` against VictoriaMetrics. Starts after Alertmanager is healthy |

Every container sets `no-new-privileges`, `cap_drop: ALL`, a read-only root
filesystem, a memory limit and `pids_limit: 100`. Alertmanager adds a `/tmp`
tmpfs.

The hardened image has no shell. The health check runs
`amtool --alertmanager.url=http://127.0.0.1:9093 silence query --quiet`,
which fails when the API does not answer. Each vmalert's health check runs
`/usr/local/bin/vmalert -healthcheck -httpListenAddr=:8880`: the binary dials
its own listen address and exits before any rule or datasource setup, so it
needs no shell or probe tool, and dccd's `--wait` waits until the listener
accepts connections. Gatus also probes `/health`. The `config.sha256` label recreates Alertmanager and both
vmalerts when `./config` changes; see
[Config-Change Container Recreation](../ARCHITECTURE.md#config-change-container-recreation). A secret
change recreates `alerting-init`, which re-renders
`./data/config/alertmanager.yml`; `restart: true` on Alertmanager's
dependency then restarts Alertmanager so it reads the new file.

| Container | Memory limit |
| - | - |
| `alerting-init` | `64m` |
| `alertmanager` | `${ALERTMANAGER_MEM_LIMIT:-128m}` |
| `vmalert-logs` | `${VMALERT_MEM_LIMIT:-128m}` |
| `vmalert-metrics` | `${VMALERT_MEM_LIMIT:-128m}` |

### Config Rendering

Alertmanager does not expand environment variables in its config file.
`alerting-init` therefore renders the Git-tracked template:

1. It checks that `DOMAINNAME`, the six `NOTIFICATIONS_EMAIL_*` values,
    `HA_ALERTMANAGER_WEBHOOK_ID` and `GATUS_ALERTMANAGER_TOKEN` are set, and
    are not `GENERATE` or `CHANGE_ME`.
2. It replaces every `${NAME}` placeholder with the value from the
    environment. Each placeholder sits inside a single-quoted YAML scalar,
    and the renderer doubles any single quote in a value. An unknown
    placeholder fails the render.
3. It writes a temporary file, sets `root:3150` and `0440`, and moves it over
    `./data/config/alertmanager.yml`.

Values are read from the environment, never passed on the command line. The
rendered file is readable only by root and group `3150`. Alertmanager's status
API and UI show secret fields as `<secret>`.

### Networks

| Network | Members | Access |
| - | - | - |
| `alerting-frontend` | `alertmanager`, both vmalerts, Traefik | Internal IPv4-only bridge owned by this stack; the Alertmanager UI router and the three monitor routers |
| `alerting-backend` | `alertmanager`, both vmalerts, vmagent | Internal IPv4-only bridge owned by this stack; the vmalert notifier path and vmagent's scrape. No Traefik |
| `alerting-egress` | `alertmanager` | IPv4-only bridge with an internet route, owned by this stack; the SMTP relay, the Home Assistant webhook and the Gatus heartbeat |
| `victoria-backend` | Both vmalerts, `victoria-metrics`, `victoria-logs`, vmagent, Vector | Internal, owned by the [Victoria](victoria.md) stack; vmalert's queries, remote write and remote read |
| None | `alerting-init` | `network_mode: none` |

Alertmanager is the only container in the stack with an internet route; the
vmalerts never join `alerting-egress`. Alertmanager never joins
`victoria-backend`: anything on that network can call VictoriaMetrics'
unauthenticated write and delete API. Its own API on `alerting-backend` has
no authentication either, so only the two vmalerts and vmagent join that
network.

The stack joins the external `victoria-backend`, and vmagent joins the
external `alerting-backend`. dccd retries an app after the others when an
external network does not exist yet.

No network pins a subnet. Nothing depends on the addresses (no `ClientIP`
rule, `ipAllowList` or static address), so no `172.30.100.x` block is
allocated. This was checked on 2026-12-22 against `main` and the open pull
requests #1619, #1624, #1633, #1634, #1649 and #1650. Traefik, vmagent and
the vmalerts only join networks, which needs no DCCD pause; only a change to
an existing network does (see
[Changing an Existing Docker Network](../CONTRIBUTING.md#changing-an-existing-docker-network)).
See the
[Alerting network and access model](../ARCHITECTURE.md#alerting-network-and-access-model).

### Volumes

| Host path | Container path | Mode | Owner |
| - | - | - | - |
| `./config` | `/template` in `alerting-init` | Read-only | Git |
| `./config/rules` | `/etc/vmalert/rules` in both vmalerts | Read-only | Git |
| `./data` | `/data` in `alerting-init` | Read-write | Root |
| `./data/config` | `/etc/alertmanager` in `alertmanager` | Read-only | `root:3150`, `0750`; file `0440` |
| `./data/alertmanager` | `/alertmanager` in `alertmanager` | Read-write | `3150:3150`, `0700` |

## Rules

One vmalert instance takes exactly one `-datasource.url`, so the stack runs
two:

| Instance | Datasource | Rules | Extra flags |
| - | - | - | - |
| `vmalert-metrics` | `http://victoria-metrics:8428` | `config/rules/metrics/*.yml` (MetricsQL) | None |
| `vmalert-logs` | `http://victoria-logs:9428` | `config/rules/logs/*.yml` (LogsQL) | `-rule.defaultRuleType=vlogs`, `-rule.evalDelay=10s` |

Both evaluate every minute (`-evaluationInterval=1m`), add
`host=svlnas` (`-external.label`) and send to `http://alertmanager:9093`.
Both remote-write and remote-read `victoria-metrics`: alert state is stored
as the `ALERTS` and `ALERTS_FOR_STATE` series and restored after a restart,
so vmalert keeps no local state and has no `./data` path.

`config/rules/metrics/watchdog.yml` holds the first rule: `Watchdog` in group
`meta`, `expr: vector(1)`, `severity: none`. It always fires, which makes it
a dead man's switch for the whole vmalert to Alertmanager to Gatus path; see
[Gatus Heartbeat](#gatus-heartbeat).

### Rule Set

Tracked in [#1654](https://github.com/DevSecNinja/truenas-apps/issues/1654)
and [#1772](https://github.com/DevSecNinja/truenas-apps/issues/1772).
Groups `host`, `node`, `traefik`, `postgres`, `truenas`, `pipeline`,
`backups`, `journal` and `socket-proxy` run every minute; `storage` and
`dccd` every 5 minutes; `log-volume` every 15 minutes.

| Group | Alert | Fires when | For | Severity |
| - | - | - | - | - |
| `host` | `EdacUncorrectableErrors` | `node_edac_uncorrectable_errors_total` increased in 10 minutes | None | critical |
| `host` | `EdacCorrectableErrors` | `node_edac_correctable_errors_total` increased in 24 hours | None | warning |
| `host` | `FilesystemAlmostFull` | Less than 10% (warning) or 5% (critical) free on a writable mount | 30m | warning or critical |
| `host` | `FilesystemFillsIn24h` | `predict_linear` over 6 hours reaches 0 within 24 hours, with less than 25% free, on a writable mount | 1h | warning |
| `truenas` | `TrueNASSyslogSilent` | No TrueNAS syslog line in 30 minutes, or the counter is missing | 10m | critical |
| `pipeline` | `ScrapeTargetDown` | `up == 0` | 10m | warning |
| `pipeline` | `VmagentRemoteWriteBacklog` | More than 100 MB queued for VictoriaMetrics | 15m | warning |
| `pipeline` | `VmalertRuleErrors` | Rule evaluation errors in 15 minutes | None | warning |
| `pipeline` | `VmalertNotifyErrors` | Failed sends to Alertmanager in 15 minutes | None | warning |
| `pipeline` | `AlertmanagerNotificationsFailing` | Failed notifications in 15 minutes, per integration | None | warning |
| `storage` | `VictoriaLogsNearDiskCap` | Above 90% of the 20 GiB `VL_MAX_DISK` cap | 1h | warning |
| `storage` | `VictoriaMetricsReadOnlyIn7d` | `predict_linear` of `vm_free_disk_space_bytes` over 1 day drops below the 50 GiB `VM_MIN_FREE_DISK` read-only threshold within 7 days | 1h | warning |
| `backups` | `DbBackupErrors` | A `*-db-backup` container logged a line with the word `error` or `failed` (any case) in the last 5 minutes | None | critical |
| `dccd` | `ContainerRestarting` | `increase(dccd_container_restarts_total[1h]) > 2` for a container | None | warning |
| `dccd` | `DbBackupCheckFailed` | `dccd_backup_check_success == 0` after the last full `dccd.sh -B` run | None | critical |
| `node` | `NodeCollectorFailing` | `node_scrape_collector_success == 0` for a collector | 30m | warning |
| `node` | `ZpoolNotOnline` | A ZFS pool is in any state but `online` | 5m | critical |
| `node` | `HostMemoryPressure` | Memory PSI (some) above 10% | 15m | warning |
| `node` | `HostCpuPressure` | CPU PSI (some) above 50% | 30m | warning |
| `node` | `HostTemperatureHigh` | A hwmon sensor above 75 °C | 15m | warning |
| `traefik` | `TraefikCertExpiring` | The newest certificate for a name expires within 14 days (warning) or 3 days (critical) | None | warning or critical |
| `traefik` | `TraefikService5xx` | More than 5% of a service's requests return 5xx, at more than 0.05 requests a second | 10m | warning |
| `postgres` | `PostgresDown` | `pg_up == 0`: the exporter answers but cannot reach its database | 5m | critical |
| `journal` | `ProcessCoreDumped` | `systemd-coredump` logged `dumped core` in the last 5 minutes, per process and UID | None | warning |
| `journal` | `DccdDeployFailed` | dccd logged `<app> deployment failed` at level `err` in the last 5 minutes, per app | None | warning |
| `journal` | `KernelOomKill` | The kernel logged an `oom-kill` line in the last 5 minutes, per task | None | warning |
| `log-volume` | `LogFlood` | A Compose project wrote more than 100,000 Docker log lines in the last hour | None | warning |
| `socket-proxy` | `SocketProxyDenied` | A `*-docker-proxy` logged an HAProxy status 403 in the last 5 minutes, per proxy | None | warning |

- **`EdacUncorrectableErrors`** also fires on the spurious `ie31200_edac`
    bursts after a cold boot
    ([#1643](https://github.com/DevSecNinja/truenas-apps/issues/1643)). That
    is intended: it is the signal to apply the documented `memtest=1` fix.
- **`FilesystemAlmostFull`** uses one alert name for both levels, so the
    critical inhibits the warning. The inhibit rule matches only `alertname`
    and `host`, so a critical on one mount also mutes warnings on other
    mounts.
- **`TrueNASSyslogSilent`** overlaps the Gatus `TrueNAS syslog - freshness`
    check for 7 days; then
    [#1657](https://github.com/DevSecNinja/truenas-apps/issues/1657) removes
    the Gatus check.
- **`AlertmanagerNotificationsFailing`** may not arrive on the failing
    channel; the Gatus `Alerts firing` check shows it.
- **`DbBackupErrors`** runs on `vmalert-logs`. LogsQL matches whole words, so
    `0 errors` does not match. Without a `_time` filter vmalert would query
    only the last evaluation interval, so a line Vector delivers late could
    fall between two windows. The rule runs every minute over an explicit
    `_time:5m`, so each error line is counted for 5 minutes. The Gatus
    `docker-compose-cd` heartbeat stays: it says whether dccd ran, and this
    rule says which backup failed. See
    [Backup](../BACKUP.md#how-they-run).
- **`VictoriaMetricsReadOnlyIn7d`** hardcodes the 50 GiB threshold;
    `tests/alerting/rules.bats` keeps it in sync with the `VM_MIN_FREE_DISK`
    default. Once VictoriaMetrics is read-only it stores no new samples, so
    the alert must fire before the threshold; see
    [Free Disk Space](victoria.md#free-disk-space). On the shared pool,
    `FilesystemAlmostFull` (10% and 5% free) also fires before 50 GiB.
- **`VictoriaLogsNearDiskCap`** hardcodes the 20 GiB cap;
    `tests/alerting/rules.bats` keeps it in sync with the `VL_MAX_DISK`
    default in `services/victoria/compose.yaml`.
- **`ContainerRestarting`** and **`DbBackupCheckFailed`** read the metrics
    that `dccd.sh` writes for node_exporter's textfile collector after each
    TrueNAS-mode run (see
    [Node Metrics](../INFRASTRUCTURE.md#node-metrics-from-dccd)). dccd runs
    every 15 minutes, so detection lags up to one run. A recreated container
    starts again at 0, which `increase()` treats as a counter reset. The
    Gatus `docker-compose-cd` heartbeat still reports a failed backup check
    through the dccd exit status; `DbBackupCheckFailed` adds an Alertmanager
    notification and the status in VictoriaMetrics. This route was chosen
    because there is no cAdvisor, and Docker engine metrics would need a
    `daemon.json` change that the TrueNAS middleware owns.
- **`NodeCollectorFailing`** needs every evaluation in 30 minutes to see a
    failed scrape (`for: 30m`). A range function such as
    `max_over_time(...[30m])` would fire on the first failure after a scrape
    gap or a restart. The `zfs` collector fails a single scrape now and
    then; that stays quiet. While the `zfs` collector fails,
    `ZpoolNotOnline` reads stale data, which is why the collector alert
    exists.
- **`HostMemoryPressure`** uses pressure stall information, not
    `MemAvailable`. The ZFS ARC holds about half the RAM and `MemAvailable`
    does not count it as free, so "memory used" looks high while nothing
    waits for memory.
- **`HostTemperatureHigh`** uses one fixed threshold per sensor. The
    driver-reported `crit` and `max` limits are unusable here (0 on some
    sensors, 65261 on the NVMe). The hottest sensor in the week to
    2026-12-28 was the NVMe at 72 °C for a moment; no sensor stayed above
    60 °C for 15 minutes.
- **`TraefikCertExpiring`** takes the newest certificate per common name,
    so an old copy loaded next to a renewed one does not fire. ACME renews
    30 days ahead, so the warning means renewal has failed for two weeks.
- **`PostgresDown`** covers an exporter that answers while its database
    does not. An exporter that does not answer at all fires
    `ScrapeTargetDown` instead and has no `pg_up` series.
- **`ProcessCoreDumped`**, **`DccdDeployFailed`** and **`KernelOomKill`**
    read the journal in VictoriaLogs and follow the `DbBackupErrors` window:
    every minute over `_time:5m`. `DccdDeployFailed` matches the line dccd
    logs once per app whose Compose deploy failed, so a mistyped
    `dccd-app` name does not fire it. `KernelOomKill` matches the
    `oom-kill:constraint=` line the kernel logs once per kill, for the host
    and for a container at its `mem_limit` alike.
- **`LogFlood`** counts Docker lines per `compose_project` over the last
    hour, every 15 minutes. In the week to 2026-12-28 it would have fired
    6 times for `ix-openclaw` (70,000 per-file `chown` lines per
    `openclaw-init` run); every other project stayed below 40,000 lines an
    hour.
- **`SocketProxyDenied`** fires when a
    [Docker socket proxy](../ARCHITECTURE.md#docker-socket-proxy) refuses a
    Docker API call that is not on its allow-list (HAProxy logs
    `proxy/<NOSRV>`, status 403, flags `PR--`). The cause is a client that
    needs more access after an update, or one probing the API, so grant the
    endpoint only if the client needs it. The rule extracts the status
    field, so a 403-byte response does not match, and it does not depend on
    the proxies' 2xx lines, which Vector may drop. It runs every minute over
    `_time:5m`, without a `for`, because one denied call is the event. In
    the week to 2026-12-28 it would have fired once:
    `dozzle-docker-proxy` denied `GET /system/df` on 2026-12-27.

Metric names were checked on 2026-12-22 against `/metrics` of VictoriaMetrics
v1.159.0, VictoriaLogs v1.56.0, vmalert v1.159.0 and vmagent 1.158.0. The
LogsQL query was checked against VictoriaLogs v1.56.0 with synthetic lines:
it matched an `ERROR` line from `gatus-db-backup` and ignored `0 errors` from
`outline-db-backup` and lines from containers that are not backups.

The `node`, `traefik`, `postgres`, `journal`, `log-volume` and
`socket-proxy` rules were evaluated on 2026-12-28 against the live svlnas
VictoriaMetrics and VictoriaLogs, over the current values and 7 days of
history. The LogsQL rules also ran in vmalert v1.159.0 against
VictoriaLogs v1.56.0 with synthetic lines: each fired on its positive line
and ignored `invoked oom-killer`, `oom_kill_process`, an unknown-app dccd
error, a project with 99,999 lines and a proxy line with status 200 and
403 bytes.

### Rule Tests

`config/rules/tests/rules_test.yml` holds 22 `vmalert-tool unittest` groups,
which pass. `vmalert -dryRun` validates every rule file. Run the unit tests
from the repository root:

```sh
podman run --rm --tmpfs /tmp -v ./services/alerting/config/rules:/rules:ro -w /rules/tests docker.io/victoriametrics/vmalert-tool:v1.159.0-scratch unittest --files=/rules/tests/rules_test.yml
```

CI does not run `vmalert-tool` yet; that needs a new pinned image in a
workflow. `tests/alerting/rules.bats` runs offline in the `alerting-tests`
hook and checks severities, summaries, the `vlogs` type, a leading `_time`
filter on every LogsQL rule, a unit test for every metrics group and the
VictoriaLogs cap.

## Routing

`config/alertmanager.yml` groups alerts by `alertname` and `host`, with
`group_wait: 30s` and `group_interval: 5m`. The child routes are checked in
order; the first match wins.

| Match | Receiver | Repeat interval |
| - | - | - |
| `alertname="Watchdog"` | `gatus-heartbeat` | 10m (`group_wait: 0s`, `group_interval: 1m`) |
| `severity="critical"` | `email-and-home-assistant` | 4h |
| Anything else | `email` | 24h |

| Receiver | Delivers to |
| - | - |
| `gatus-heartbeat` | `https://status.${DOMAINNAME}/api/v1/endpoints/Webhooks_alertmanager-watchdog/external?success=true` with `Authorization: Bearer ${GATUS_ALERTMANAGER_TOKEN}`; no resolved notifications |
| `email` | `${NOTIFICATIONS_EMAIL_TO}`, with resolved notifications |
| `email-and-home-assistant` | The same email, plus `https://home.${DOMAINNAME}/api/webhook/<id>` with resolved notifications and at most 10 alerts per message |

One inhibit rule applies: a `critical` alert mutes the `warning` alert with
the same `alertname` and `host`.

- **Email** uses the same SMTP relay and addresses as Gatus. STARTTLS is
    required (`smtp_require_tls: true`).
- **Home Assistant** gets its own webhook ID, `HA_ALERTMANAGER_WEBHOOK_ID`.
    The Alertmanager JSON payload differs from the Gatus `custom` body, so
    the automation is separate from the Gatus one.
- **Issue [#1410](https://github.com/DevSecNinja/truenas-apps/issues/1410)**
    (backup sidecars cannot reach SMTP) does not affect Alertmanager, which
    has its own egress network.

### Gatus Heartbeat

Tracked in [#1658](https://github.com/DevSecNinja/truenas-apps/issues/1658).
Two entries in `services/gatus/config/config.yaml` keep the Gatus status page
the single overview; see [Gatus alerting](gatus.md#alerting).

- **`alertmanager-watchdog`** (external endpoint, group `Webhooks`):
    Alertmanager posts `Watchdog` to it every 10 minutes over
    `alerting-egress`, through the public Gatus router at
    `status.${DOMAINNAME}` (`chain-no-auth@file`), which also serves dccd's
    `docker-compose-cd` endpoint. The heartbeat interval is 30 minutes. With
    no post for that long, Gatus sends an email (`failure-threshold: 1`):
    vmalert, Alertmanager or its egress or delivery path to Gatus stopped.
- **`Alerts firing`** (static endpoint, every minute): the instant query
    `count(ALERTS{alertstate="firing",alertname!="Watchdog"}) or vector(0)`
    through the existing `victoria-metrics-query-monitor` router (see
    [Victoria](victoria.md#monitoring-query-router)); green when the value is
    0. It has `alerts: []`, so it shows on the status page only:
    Alertmanager already notifies about each alert.

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. None of the values is
generated in this file: `GATUS_ALERTMANAGER_TOKEN` is generated in the Gatus
secret file and copied here, and the others are user-supplied. They are
currently the encrypted placeholder `CHANGE_ME`, and `alerting-init` fails until the owner sets
them.

| Variable | Source | Purpose |
| - | - | - |
| `DOMAINNAME` | User-supplied (shared value) | Router rules, Homepage link, Gatus `Host` header and the webhook host name |
| `GATUS_ALERTMANAGER_TOKEN` | Generated in the Gatus file (shared value) | Bearer token for the Gatus `alertmanager-watchdog` heartbeat; the same value as in `services/gatus/secret.sops.env` |
| `HA_ALERTMANAGER_WEBHOOK_ID` | User-supplied (new) | Webhook ID of the Home Assistant automation for critical alerts |
| `NOTIFICATIONS_EMAIL_FROM` | User-supplied (shared value) | Sender address |
| `NOTIFICATIONS_EMAIL_HOST` | User-supplied (shared value) | SMTP relay host |
| `NOTIFICATIONS_EMAIL_PASSWORD` | User-supplied (shared value) | SMTP password |
| `NOTIFICATIONS_EMAIL_PORT` | User-supplied (shared value) | SMTP relay port (STARTTLS) |
| `NOTIFICATIONS_EMAIL_TO` | User-supplied (shared value) | Recipient address |
| `NOTIFICATIONS_EMAIL_USERNAME` | User-supplied (shared value) | SMTP user name |

The `NOTIFICATIONS_EMAIL_*` values are the same as in
`services/gatus/secret.sops.env`. The owner creates
`HA_ALERTMANAGER_WEBHOOK_ID` in Home Assistant; see
[First-Run Setup](#first-run-setup). Treat it as a secret: anyone who knows
it can trigger the automation. Set the values from a worktree on a Windows
workstation with the PowerShell DotfilesHelpers module, then commit the
encrypted file signed:

```powershell
mise install
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable DOMAINNAME
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_FROM
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_TO
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_HOST
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_PORT
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_USERNAME
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_PASSWORD
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable HA_ALERTMANAGER_WEBHOOK_ID
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable GATUS_ALERTMANAGER_TOKEN
```

Never commit a value in plaintext.

## Persistent State

| Host path | Container path | Classification | Coverage |
| - | - | - | - |
| `./data/alertmanager` | `/alertmanager` in `alertmanager` | **Critical mutable file state** (silences, notification log) | vm-pool 3-layer; host verification pending |
| `./data/config` | `/etc/alertmanager` in `alertmanager` | Regeneratable (rendered on every deploy) | vm-pool 3-layer; host verification pending |

`./data/alertmanager` is small. Losing it loses the silences, and some
notifications are sent again. `./data/config` is rebuilt from the template
and the secrets on every deploy; it holds the SMTP password, the webhook ID
and the Gatus token in plaintext, readable only by root and group `3150`. There is no
database. `./config` is Git-tracked and mounted read-only. The stack has no
`./backups`. The dataset is the child dataset that
`truenas-prep-app.sh alerting` provisions; see the
[Alerting dataset](../INFRASTRUCTURE.md#alerting-dataset).

## Backup

ZFS snapshots of the app dataset only; there is no backup sidecar. The owner
decided on 2026-12-22, "alerting all yes", accepting the design
recommendation "ZFS snapshots only, no backup sidecar". The decision is also
recorded in the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

To restore, stop the app and roll the child dataset back to a snapshot; see
[Layer 1](../BACKUP.md#layer-1-zfs-periodic-snapshots). Storage-layer
coverage of the child dataset is not yet verified on the host.

## Upstream Dependency Maintenance

Reviewed **2026-12-22** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image | Flag | Confidence | HIGH/CRITICAL | Decision |
| - | - | - | - | - |
| `dhi.io/alertmanager:0.35.1-debian13` | well maintained | high | Trivy: OS packages 0 of any severity; Go binary 0 | Approved; the merge waits for the [soak](#soak) to end on 2027-01-02 |
| `dhi.io/victoriametrics-vmalert:1.156.0-debian13` | well maintained | high | Trivy (`gobinary`): 6 HIGH, all fixable in Go | Blocked until the owner approves the [proposed exception](#vmalert-exception-proposed) or a clean DHI build has soaked |
| `docker.io/library/busybox:1.38.0` | n/a | n/a | n/a | Reused; shared pin, see [BusyBox Init](#busybox-init) |

The vmalert image needs an exception; see
[vmalert Exception (Proposed)](#vmalert-exception-proposed). It is not
approved, and there is no `.trivyignore.yaml` entry for it.

### Alertmanager Image

- **Artifact:**
    `dhi.io/alertmanager:0.35.1-debian13@sha256:ceb24e5fb13139674ee60d649c34aa57d43351bbba7e3abbb8cba9e1a7406a0a`,
    a multi-arch index for `linux/amd64` and `linux/arm64`. DHI rebuilt it on
    2026-12-19 (`com.docker.dhi.created` `2026-12-19T17:28:09Z`).
- **Source:** a
    [Docker Hardened Image](https://hub.docker.com/hardened-images/catalog)
    of Alertmanager on Debian 13. DHI rebuilds it on upstream releases and
    Debian security updates.
- **Release cadence:**
    [Alertmanager](https://github.com/prometheus/alertmanager/releases)
    0.35.0 on 2026-11-09 and 0.35.1 on 2026-11-24.
- **Published policies:** the project has a
    [SECURITY.md](https://github.com/prometheus/alertmanager/blob/main/SECURITY.md).
- **Dependency tracking:** the repository has a `dependabot.yml`, and
    Dependabot pull requests were merged on 2026-12-11, for example upstream
    #5836 (the `golang-org-x` group).
- **Trivy:** Trivy 0.77.0 on the exact amd64 artifact found Debian 13.8 OS
    packages and **0 vulnerabilities of any severity**. The image scan does
    not inventory the Go binary in this DHI image.
- **Go binary:** extracted from the image and scanned separately with Trivy
    as `gobinary`: **0 HIGH/CRITICAL**. It is built with go1.26.12, the
    latest Go 1.26 patch.
- **Gaps:** only the amd64 artifact was scanned. svlnas is amd64.
- **Flag:** **well maintained**, confidence **high**.

### vmalert Image

- **Artifact:**
    `dhi.io/victoriametrics-vmalert:1.156.0-debian13@sha256:c9dd8af5a0660f72c8d60cca4b093f0d8b64bf1389935fa0565557863e7f8010`,
    a multi-arch index for `linux/amd64`
    (`sha256:0c6b23ba6e71f1b0e567ff439ae001b3f5bb70e55f7da356105bf952c86effee`)
    and `linux/arm64`. DHI built it on 2026-11-22 (`org.opencontainers.image.created`
    `2026-11-22T03:21:58Z`). It is the only DHI vmalert build, so it is also
    the newest DHI digest that is at least 14 days old at the 2027-01-04 gate.
- **Decision:** the owner chose DHI on 2026-12-22 at 23:22, verbatim: "D105
    go with DHI". vmalert does not switch back to the upstream image unless
    the owner decides so.
- **Trivy:** Trivy 0.77.0 (DB 2026-12-22) on the exact amd64 artifact found
    Debian 13.8 OS packages with 0 vulnerabilities. The image scan does not
    inventory the Go binary, so it was extracted and scanned as `gobinary`:
    **6 HIGH, all fixable**. The binary is vmalert 1.156.0 built with
    go1.27.3 and `golang.org/x/net` v0.62.0:
    - `golang.org/x/net` CVE-2026-97044, fixed in 0.64.0;
    - stdlib CVE-2026-97044, CVE-2026-97048, CVE-2026-97049 and
        CVE-2026-97053, fixed in go1.26.12 and go1.27.5;
    - stdlib CVE-2026-97050, fixed in go1.27.5.
- **DHI VEX:** the DHI advisories repository has no statement for these
    CVEs in vmalert (checked 2026-12-23), so none is marked `not_affected`.
- **Upstream comparison:** upstream v1.159.0 (go1.27.5) has none of these
    findings; v1.158.0 (go1.27.4) has the same 6.
- **Maintenance:** same project and release train as the adopted
    `victoria-metrics` image; see the
    [Victoria review](victoria.md#victoriametrics). Upstream releases come
    about every two weeks. DHI has not yet rebuilt vmalert on go1.27.5.
- **Flag:** **well maintained** upstream, confidence **high**; the DHI build
    lags upstream by three releases.

### vmalert Exception (Proposed)

```text
Status:            PROPOSED - NOT APPROVED
Image:             dhi.io/victoriametrics-vmalert:1.156.0-debian13@sha256:c9dd8af5a0660f72c8d60cca4b093f0d8b64bf1389935fa0565557863e7f8010 (linux/amd64 sha256:0c6b23ba6e71f1b0e567ff439ae001b3f5bb70e55f7da356105bf952c86effee)
Covers:            CVE-2026-97044 (golang.org/x/net v0.62.0 and stdlib), CVE-2026-97048, CVE-2026-97049, CVE-2026-97050 and CVE-2026-97053 (stdlib go1.27.3), all in /usr/local/bin/vmalert
Does not cover:    Any other finding, any other image or digest, and any finding Trivy reports in a later scan of this digest
Impact:            CVE-2026-97044, -97048, -97049 and -97050 allow excessive CPU or memory use while parsing a crafted hostname, MIME header or JSON input: a denial of service of vmalert, so alert rules stop running. CVE-2026-97053 lets an HTTPS proxy read requests sent through it.
Exposure:          isolated (vmalert-metrics and vmalert-logs on svlnas). Networks alerting-frontend (Traefik monitor routers on the internal monitoring entrypoint, GET /health only), alerting-backend (Alertmanager, vmagent) and victoria-backend; no published port and no egress. From #1662, read-only vmalert pages are also proxied by VictoriaMetrics and VictoriaLogs behind Forward Auth (private).
Reachability:      Low. Request parsing (CVE-2026-97048, -97049) needs a crafted request to vmalert's HTTP server, which only Gatus, vmagent and, from #1662, the VictoriaMetrics and VictoriaLogs proxies for signed-in users reach. JSON decoding (CVE-2026-97050) and hostname conversion (CVE-2026-97044) apply to responses from VictoriaMetrics, VictoriaLogs and Alertmanager and to the fixed hostnames in its flags, all our own services. CVE-2026-97053 needs an https:// proxy; vmalert uses none.
Exploitation:      Not in CISA KEV (catalog 2026.12.22); EPSS 0.0125, 0.0114, 0.0097, 0.0114 and 0.0070 for CVE-2026-97044, -97048, -97049, -97050 and -97053 (2026-12-22)
Likelihood:        low: isolated tier (private through the proxies), no KEV listing, EPSS below 0.1, and only our own services can send the inputs
Risk:              low for both vmalert-metrics and vmalert-logs. The worst case is a crashed or stalled vmalert whose rules stop running. Active from this layer for each instance: the Docker health check (vmalert -healthcheck dials :8880) and the Gatus /health monitor (1-second response limit; email and Home Assistant after five failed checks). CPU or memory exhaustion also slows the HTTP server or gets the container OOM-killed and restarted, which both checks see. Planned, not active in this layer: the Gatus alertmanager-watchdog heartbeat (#1663) reports within 30 minutes when Watchdog stops, but Watchdog runs only in vmalert-metrics; VmalertRuleErrors (#1664) reports evaluation errors on both instances. Remaining gap: a vmalert-logs whose HTTP server still answers while its evaluation loop has stalled is not detected.
Compensating:      Read-only, non-root (3150), cap_drop ALL, no-new-privileges, 128m memory and 100 PIDs limits; no egress. Active: the Docker health check and the Gatus /health monitor on each vmalert. Planned: the Watchdog heartbeat (#1663, vmalert-metrics only) and VmalertRuleErrors (#1664, both)
Proposed expiry:   2027-03-23, or earlier when DHI publishes a vmalert build with go1.27.5 or newer and it has soaked for 14 days
Approved by:
Approval date:
Review date:
```

### BusyBox Init

`alerting-init` uses the same pinned `docker.io/library/busybox:1.38.0`
digest as the other busybox init containers in this repository, for example
[vmagent](vmagent.md#busybox-init). No new review was done for this change.

### Soak

The Alertmanager digest was built on 2026-12-19, so the 14-day soak ends on
**2027-01-02**. The vmalert digest was built on 2026-11-22 and has soaked.
The vmalert layer still stays a draft until the 2027-01-04 gate: a DHI
vmalert build with go1.27.5 or newer that is at least 14 days old by then
replaces this one; otherwise the gate needs the owner's decision on the
[proposed exception](#vmalert-exception-proposed). There is no waiver.

## Runtime Evidence

Tested in Podman with synthetic secrets on 2026-12-22:

- `alerting-init` renders the config and is idempotent on a second run.
- A missing variable fails with
    `alerting requires a populated NOTIFICATIONS_EMAIL_FROM`.
- A password containing `'`, `/`, `&`, `|` and `\` round-trips unchanged.
- `amtool check-config` reports SUCCESS: global, route, 1 inhibit rule and
    3 receivers.
- `amtool config routes test` sends `critical` to
    `email-and-home-assistant`, `warning` to `email` and `Watchdog` to
    `blackhole`, the receiver before #1658.
- The health check command exits 0, and `/-/healthy` returns 200.
- The cluster status is disabled.
- Alertmanager runs as `3150:3150`.
- A silence survives a restart.
- The status API shows secret fields as `<secret>`.

vmalert, tested on 2026-12-22 in Podman with VictoriaMetrics v1.159.0,
VictoriaLogs v1.56.0, Alertmanager and both vmalerts on one network:

- `/health` answers on both vmalerts.
- `Watchdog` reaches Alertmanager with receiver `blackhole` (before #1658)
    and label `host=svlnas`.
- A LogsQL test rule, `level:error | stats count() as n | filter n:>0`,
    fires on an ingested error line and is routed to `email`.
- `count(ALERTS{alertstate="firing"}) by (alertname,host)` in
    VictoriaMetrics returns both alerts.

The same run was repeated on 2026-12-23 with the DHI image
`dhi.io/victoriametrics-vmalert:1.156.0-debian13`, read-only as `3150:3150`
with all capabilities dropped: both instances accept every flag in
`compose.yaml`, answer `/health`, load all rule groups and write their alert
state to VictoriaMetrics, with no notifier errors.

On 2026-12-23 the exec-form health check was also tested with the DHI image,
read-only as `3150:3150` with all capabilities dropped: the container
reports `healthy`, `vmalert -healthcheck -httpListenAddr=:8880` exits 0, and
the same probe against a port with no listener exits 1.

## First-Run Setup

### Before Merge

1. Set the secrets with SOPS; see [Secrets](#secrets).
2. Generate `GATUS_ALERTMANAGER_TOKEN` in the Gatus secret file, then set
    the same value in `services/alerting/secret.sops.env`:

    ```powershell
    Invoke-SopsOp -Mode Generate -File services/gatus/secret.sops.env -Variable GATUS_ALERTMANAGER_TOKEN=32
    ```

    Without it, Gatus gets an empty token for `alertmanager-watchdog` and
    `alerting-init` refuses to start. Coordinate with
    [#1512](https://github.com/DevSecNinja/truenas-apps/issues/1512) (Gatus
    secret rotation), which touches the same Gatus file.
3. In Home Assistant, create an automation with a **Webhook** trigger whose
    ID matches `HA_ALERTMANAGER_WEBHOOK_ID`. The request reaches Home
    Assistant from the svlnas host through Traefik, so the trigger needs no
    change to its local-only setting.

### Rollout After Merge

On `svlnas`, the aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`. Do not use a raw `git pull` or a raw
`dccd.sh`.

1. Pull the merged changes and decrypt secrets for this app only:

    ```sh
    dccd-app alerting
    ```

    dccd reports that the TrueNAS app config directory for `alerting` is
    missing and skips the app. This is expected. Do not run `dccd-all` first:
    Traefik already references `alerting-frontend`, which the Custom App
    creates.
2. Provision the registry-declared account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh alerting
    ```

3. In the TrueNAS UI, create a **Custom App named `alerting`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/alerting/compose.yaml
    services: {}
    ```

4. Run the final deployment:

    ```sh
    dccd-all
    ```

    The new Custom App created `alerting-frontend` and `alerting-backend`.
    `dccd-all` redeploys Traefik and vmagent so they join them. If the
    alerting app already runs, this step alone deploys the vmalerts.
5. Verify:
    - Sign in through Forward Auth at `https://alertmanager.${DOMAINNAME}`.
        The **Status** page shows the loaded config, with secret fields
        shown as `<secret>`, and the alert list shows `Watchdog` with
        receiver `gatus-heartbeat`.
    - Gatus shows the Alertmanager, `vmalert-metrics` and `vmalert-logs`
        monitors healthy. The `alertmanager-watchdog` endpoint turns green
        within 10 minutes, and `Alerts firing` is green.
    - On a healthy host, no alert other than `Watchdog` fires: check the
        alert list in Alertmanager or the vmalert page in VMUI at
        `https://victoria-metrics.${DOMAINNAME}/vmalert/`.
    - Optionally, send a test warning and confirm that the email arrives:

        ```sh
        sudo docker exec alertmanager amtool --alertmanager.url=http://127.0.0.1:9093 alert add Test severity=warning host=svlnas
        ```

    - Then send a critical one and confirm that the email and the Home
        Assistant automation both fire:

        ```sh
        sudo docker exec alertmanager amtool --alertmanager.url=http://127.0.0.1:9093 alert add Test severity=critical host=svlnas
        ```

        The critical alert mutes the warning with the same name and host.

See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and the [Alerting dataset](../INFRASTRUCTURE.md#alerting-dataset).

## Upgrade Notes

- **Image updates:** every new tag or digest needs a fresh exact-artifact
    review. The DHI Alertmanager image goes through the Docker-gated route
    and the 14-day `pr-cooldown` check (see
    [Enforcing the soak without a trusted timestamp](../CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp)).
    The DHI vmalert image takes the same route. Trivy does not inventory the
    Go binary in either DHI image; extract and scan it as well.
- **Template:** keep every placeholder inside a single-quoted scalar. A new
    placeholder needs its variable in `secret.sops.env` and in the
    `alerting-init` check list.
- **Single instance:** clustering is off. A second instance would need the
    gossip port and a network between the peers.
- **Networks:** after the first deploy, the three networks exist. Changing
    one needs the DCCD pause in
    [Changing an Existing Docker Network](../CONTRIBUTING.md#changing-an-existing-docker-network).
