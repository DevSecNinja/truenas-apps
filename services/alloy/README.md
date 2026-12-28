# Grafana Alloy

[Grafana Alloy](https://grafana.com/oss/alloy/) is a unified telemetry collector. On svlazext one agent ships **host metrics**, **Traefik metrics**, **container logs** and the **host journal** to [Grafana Cloud](https://grafana.com/products/cloud/), replacing what would otherwise be separate processes (node_exporter, Promtail). Alloy no longer runs on svlnas ([Removal from svlnas](#removal-from-svlnas)): [Vector](vector.md) ships the svlnas logs and [vmagent](vmagent.md) the svlnas metrics, both to the local [Victoria](victoria.md) stores. Per-container metrics are deferred to a later phase of #15 (see [Out of scope](#out-of-scope) below).

## Why

The lab needs trend-based visibility (per-container CPU/memory over weeks, host disk pressure, ZFS pool health) and centralised logs that survive container restarts. Self-hosting the full Grafana + Prometheus + Loki stack would cost ~500 MB RAM and require ongoing maintenance for zero functional benefit over the Grafana Cloud Free tier.

Alloy collapses what previously required several agents into a single process:

- **Host metrics (svlazext only)** via `prometheus.exporter.unix` in `config/metrics.alloy` (the embedded `node_exporter` library; `/proc`, `/sys`, and the rootfs are bind-mounted from the host by `compose.svlazext.yaml`). Series are labelled `job=integrations/node_exporter` and `instance=$HOSTNAME_OVERRIDE` to match Grafana Cloud's "Linux Server" integration, whose dashboards and alerts query `node_*` series with that exact `job` and use `instance` as the per-host variable. The static `host` label is retained alongside for in-house dashboards. Besides the defaults, the exporter enables the `conntrack`, `edac`, `filefd`, `netstat`, `nvme`, `os`, `pressure` (PSI), `softnet`, `thermal_zone`, and `timex` collectors; svlazext drops their series for Grafana Cloud's series budget (see [Grafana Cloud Series Budget (svlazext)](#grafana-cloud-series-budget-svlazext)). The expensive `hugetlb`, `processes`, `perf`, `scheduler`, and `cpufreq` collectors stay off. svlnas runs node_exporter with the same 23 collectors and filters in the [vmagent](vmagent.md) app instead; `tests/vmagent/config.bats` keeps the two lists equal.
- **Container logs** via `loki.source.docker`, with a `discovery.docker` step that auto-discovers running containers and promotes compose project/service labels. Reaches the Docker socket through a read-only LinuxServer socket-proxy. The proxy sets `ALLOW_LOGS=1` because socket-proxy 3.4.3+ denies `/containers/{id}/logs` without it, even with `CONTAINERS=1`; without that flag `loki.source.docker` discovers containers but cannot tail their logs. A `loki.process` stage drops entries older than 167h before they reach Loki to stay inside Grafana Cloud Free's 7-day ingest window — this is what keeps a post-restart backfill of long-lived containers (immich-db-backup, matter-server) from getting whole batches rejected with HTTP 400. The last rule of `discovery.relabel "containers"` drops every target with `host="svlnas"`, after the rule that sets `host`. Alloy no longer runs on svlnas, so this rule is only a guard. svlnas container logs go to the local VictoriaLogs through [Vector](vector.md). `tests/alloy/logging.bats` checks the rule and its position.
- **Traefik metrics (svlazext only)** via `prometheus.scrape "traefik"` in `config/metrics.alloy`, targeting the local Traefik instance at `traefik:8082/metrics` over the shared `alloy-frontend` Docker network (60s interval, `host` and `job=traefik` labels added via relabeling). Per-router, per-service, and per-entrypoint label cardinality is enabled on the Traefik side. svlazext drops the `traefik_(router|service|entrypoint)_request_duration_seconds_bucket` histogram buckets for Grafana Cloud's series budget and keeps `_count` and `_sum`; svlnas keeps the buckets through vmagent. The `:8082` entrypoint is internal-only and gated by an `ipAllowList` restricted to the pinned collector subnets, `alloy-frontend` (`172.30.100.8/29`) and `vmagent-frontend` (`172.30.100.144/29`); see [Architecture § Metrics Scrape Entrypoint](../ARCHITECTURE.md#metrics-scrape-entrypoint).
- **PostgreSQL exporters (moved to vmagent).** Alloy no longer scrapes the `airtrail`, `dawarich`, `immich`, `outline` and `warehouse` `postgres_exporter` sidecars. [vmagent](vmagent.md#scrape-jobs) scrapes them on svlnas with the same `postgres_<app>` jobs and `instance=<app>-db` labels and joins the five app backend networks that Alloy left.
- **GitHub repo stats (removed).** The `prometheus.exporter.github` component and its scrape are deleted by owner decision and not ported. `GITHUB_API_TOKEN` in `secret.sops.env` is unused and goes away with Alloy's retirement.
- **Host systemd journal (svlazext only)** via `loki.source.journal`, reading `/var/log/journal` directly so host-level signals not visible from container logs (sshd, smartd, kernel/OOM, ZFS events) become searchable in Loki — and so `dccd.sh` deploy logs (already emitted to journald via `logger -t dccd`) land in the same place as everything else. The pipeline lives in `config/journal.alloy`. The base `compose.yaml` runs `/etc/alloy/config.alloy` alone and does not load it. The DHI Alloy image cannot read zstd-compressed journal entries, and the svlnas journal goes to the local VictoriaLogs through `vector-journal` ([Vector § Journal Pipeline](vector.md#journal-pipeline)). `compose.svlazext.yaml` overrides `command` to run the whole `/etc/alloy` directory, so `metrics.alloy` and `journal.alloy` load next to `config.alloy`, and `journal.alloy` forwards to its `loki.process.cloud_filter`. `alloy validate` with `grafana/alloy:v1.18.1` passes on both layouts and fails on `journal.alloy` alone, which proves the cross-file reference. The pipeline is `loki.source.journal.host` → `loki.relabel.journal` → `loki.process.journal` → `loki.process.cloud_filter` → `loki.write.grafana_cloud`. Promoted labels: `unit` (transport-aware: `__journal_syslog_identifier` for entries with `transport=syslog`, otherwise `__journal__systemd_unit` — see below), `syslog_identifier` (from `__journal_syslog_identifier`), `transport` (from `__journal__transport`), and `level` (from `__journal_priority_keyword`), alongside the static `host`, `instance=$HOSTNAME_OVERRIDE`, and `job=integrations/node_exporter`. The transport-aware `unit` rule exists because TrueNAS' cron spawns the user shell inside a transient `session-<N>.scope` unit, so `__journal__systemd_unit` is _not_ empty for `dccd.sh` lines — it's set to a useless scope name. Preferring the syslog identifier when `transport=syslog` makes `dccd` (and any other `logger -t …` producer) appear under its identifier in the Grafana "Linux Server / Logs" dashboard's `unit` variable; real services like `sshd.service` or `smartd.service` continue to use their proper unit names because they don't go through the syslog transport. The `job`/`instance` pair matches the host metrics stream so Grafana Cloud's "Linux Server" integration "Logs" dashboard works against this Alloy without modification (a single dashboard variable drives both panels). `__journal__boot_id` is intentionally **not** promoted — it's bounded but a fresh stream per reboot accumulates over months. Higher-cardinality fields like `_PID` or `_HOSTNAME` stay on the line. Four `loki.process` stages run on the stream, in order: a `stage.replace` replaces every complete `"runenv":[...]` and `"submitenv":[...]` array in sudo audit records with the string `"<redacted>"`; a fail-closed `stage.drop` discards any line where either key is still followed by anything other than a string, such as a truncated array (counted in `loki_process_dropped_lines_total{reason="sudo_env_unredacted"}`); a `match` stage suppresses high-volume, zero-signal `pam_unix .* session (opened|closed)` messages from `CRON` and `systemd-logind`; and a 167h stale-entry `drop` stage matches the docker pipeline's Cloud Free 168h ingest-window protection. `runargv` is shipped unredacted, so host scripts must never put secrets on argv (see [Infrastructure § Sudo Audit Logging and Secret Hygiene](../INFRASTRUCTURE.md#sudo-audit-logging-and-secret-hygiene)). The source itself is capped with `max_age = "12h0m0s"` so a fresh tail (first start, or after losing its cursor) cannot read far enough back to produce rejected batches. Read access comes from `compose.svlazext.yaml`, which mounts `/var/log/journal`, `/run/log/journal`, and `/etc/machine-id` read-only and adds the svlazext `systemd-journal` GID `999` via `group_add`. The base `compose.yaml` has neither the mounts nor the group.
- **Self-observability (svlazext only)** via `prometheus.exporter.self` in `config/metrics.alloy`. svlazext drops Alloy's `go_*` and `process_*` series for Grafana Cloud's series budget. Library-internal histograms and pools (`prometheus_fanout_latency_*`, `prometheus_remote_storage_string_interner_*`, `prometheus_target_*_pool_*`, `net_conntrack_*`) are dropped as noise. Gatus probes `/-/ready` on svlazext through the `alloy-monitor` router.

### Out of scope

**Per-container metrics** (CPU, memory, network per container) are deliberately deferred. Alloy's only built-in option is `prometheus.exporter.cadvisor`, which wraps the embedded cAdvisor library and requires `privileged: true` plus mounts on `/sys`, `/var/lib/docker`, `/dev/disk`, and `/var/run` — conflicting with the hardened-container posture used elsewhere in this repo. Container logs already surface the signals that matter for alerting (restarts, OOM, crashes), so this is a deliberate Phase 2 decision rather than an oversight.

**Destinations.** Metrics come only from svlazext: `config/metrics.alloy` has one `prometheus.remote_write "metrics"` writer, and `compose.svlazext.yaml` points it at Grafana Cloud through `METRICS_WRITE_*`, interpolated from the `GRAFANA_PROM_*` secrets. The base `compose.yaml` runs `config.alloy` alone and sets no `METRICS_WRITE_*`. [vmagent](vmagent.md) writes svlnas metrics to the local [VictoriaMetrics](victoria.md) instead (issue [#1612](https://github.com/DevSecNinja/truenas-apps/issues/1612)). Logs go to **Grafana Cloud Free** (Frankfurt region) from svlazext only: its Docker container logs and its host journal. [Vector](vector.md) ships svlnas Docker container logs and the svlnas journal to the local VictoriaLogs instead (issue [#1609](https://github.com/DevSecNinja/truenas-apps/issues/1609)). Since the cut-over, Grafana Cloud dashboards and alert rules no longer receive svlnas metrics or logs; query VMUI instead (issue [#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523)). Alloy no longer runs on svlnas.

See [issue #15](https://github.com/DevSecNinja/truenas-apps/issues/15) for the full monitoring/IRM rollout plan.

### Grafana Cloud Series Budget (svlazext)

Several series were trimmed in [#297](https://github.com/DevSecNinja/truenas-apps/issues/297) to stay under Grafana Cloud Free's 10k active-series budget. svlnas now collects its metrics with vmagent into VictoriaMetrics, which has no series cap, and keeps all of them. svlazext still writes to Grafana Cloud Free, and each affected `prometheus.relabel` block in `config/metrics.alloy` carries a drop rule with `source_labels = ["host", "__name__"]` and a regex starting with `svlazext;`. The first rule of each block sets `host`, which limits the drop to `host="svlazext"`. Remove the `svlazext;` rules once svlazext has its own store ([#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523)). `tests/alloy/series_budget.bats` simulates the rules for both hosts, which proves each drop stays scoped to svlazext.

| Relabel block | Dropped on svlazext only |
| - | - |
| `alloy_self` | `go_.*`, `process_.*` |
| `host` | `node_*` series from `conntrack`, `edac`, `filefd`, `netstat`, `nvme`, `os`, `pressure`, `softnet`, `thermal_zone`, `timex` |
| `traefik` | `traefik_router_request_duration_seconds_bucket` and the `service` and `entrypoint` equivalents |

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/alloy/compose.yaml): base file, never deployed on its own. It runs `config.alloy` alone, joins only `alloy-frontend` and `alloy-backend`, has no host or journal mounts, and sets only the `traefik.enable=false` and `config.sha256` labels
- [compose.svlazext.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/alloy/compose.svlazext.yaml): per-host override: sets `HOSTNAME_OVERRIDE=svlazext` and `METRICS_WRITE_*`, runs the whole `/etc/alloy` directory (`config.alloy`, `metrics.alloy` and `journal.alloy`), and adds the host filesystem and journal mounts and the `systemd-journal` group (`999`). It replaces the labels with the svlazext Traefik, Homepage and Gatus labels. It no longer needs `networks: !override`, because the base file lists only Alloy's own two networks

## Access

| URL | Description |
| - | - |
| `https://alloy-ext.${DOMAINNAME}` | Alloy debug UI on svlazext (component graph, scrape state), SSO-protected |

## Architecture

- **Image**: [`dhi/alloy`](https://hub.docker.com/hardened-images/catalog/dhi/alloy) (Docker Hardened Image, Debian 13 base) — minimal rootfs, no shell beyond `/bin/sh` (dash), continuously rebuilt against patched bases. Requires the host to be logged in to a DHI-entitled Docker Hub account.
- **User/Group**: `3125:3125` (`svc-app-alloy`)
- **Networks**: `alloy-frontend` (Traefik-facing and outbound Grafana Cloud traffic) and `alloy-backend` (internal Docker socket proxy). Alloy no longer joins `victoria-backend` or the app backend networks (`airtrail-backend`, `dawarich-backend`, `immich-backend`, `outline-backend`, `warehouse-backend`); [vmagent](vmagent.md#networks) joins those on svlnas for the PostgreSQL exporter scrapes
- **Reverse proxy**: svlazext Traefik with `chain-auth@file` (SSO required)

### Services

| Container | Role |
| - | - |
| `alloy-init` | One-shot init: chowns `./data` to `3125:3125` so the Alloy WAL + queue path is writable. Adds `DAC_READ_SEARCH` to `CHOWN` because Alloy creates `./data/data` mode 0700, which root cannot traverse on repeat deployments without it; this grants read and search bypass only, narrower than `DAC_OVERRIDE` |
| `alloy` | Telemetry collector on svlazext: host, Traefik and self metrics from the host `/proc`/`/sys`/rootfs, container logs and the host journal |
| `alloy-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access (`CONTAINERS=1`, `EVENTS=1`, `INFO=1`, `NETWORKS=1`, `PING=1`, `VERSION=1`, `ALLOW_LOGS=1`, `POST=0`) |

### Volumes

- `./config:/etc/alloy:ro`: `config.alloy` (Docker log pipeline and the Grafana Cloud log writer), `metrics.alloy` (host, Traefik and Alloy metrics) and `journal.alloy` (host journal), all git-tracked and read-only. The base file runs `config.alloy` alone; svlazext runs the whole directory. Alloy does not watch these files and only reloads on `SIGHUP` or a `POST` to `/-/reload`, so the `alloy` service carries the `config.sha256=${CONFIG_HASH:-}` label (base and svlazext override). Edits to the config recreate Alloy on the next dccd deploy. See [Config-Change Container Recreation](../ARCHITECTURE.md#config-change-container-recreation).
- `./data:/var/lib/alloy`: Alloy state directory; Alloy creates `data/` (WAL + queue) and `remotecfg/` subdirectories at startup (gitignored, chowned by init container)
- `/:/host/rootfs:ro,rslave`, `/proc:/host/proc:ro`, `/sys:/host/sys:ro`: svlazext only, from `compose.svlazext.yaml`. Host filesystem visibility for `prometheus.exporter.unix`
- `/var/log/journal:/var/log/journal:ro`, `/run/log/journal:/run/log/journal:ro`, `/etc/machine-id:/etc/machine-id:ro`: svlazext only, from `compose.svlazext.yaml`. Host systemd journal access for `loki.source.journal` (read-only; readability granted via `group_add` with the host's `systemd-journal` GID)

### Resource footprint

Target on a host with ~30 containers: **<200 MB RAM, <2% sustained CPU**. Adjust `MEM_LIMIT` in `secret.sops.env` if a host scrapes additional targets.

## Secrets

Managed via `secret.sops.env` (decrypted to `.env` at deploy time):

| Variable | Source |
| - | - |
| `GRAFANA_PROM_URL` | Grafana Cloud → stack details → Prometheus push URL (used on svlazext only) |
| `GRAFANA_PROM_USERNAME` | Numeric instance ID shown next to the push URL |
| `GRAFANA_PROM_PASSWORD` | Access Policy token with `metrics:write` scope |
| `GRAFANA_LOKI_URL` | Grafana Cloud → stack details → Loki push URL |
| `GRAFANA_LOKI_USERNAME` | Numeric instance ID shown next to the Loki URL |
| `GRAFANA_LOKI_PASSWORD` | Same Access Policy token (or a separate one with `logs:write` scope) |
| `GITHUB_API_TOKEN` | Unused since the GitHub exporter was removed; goes away with Alloy's retirement |

`METRICS_WRITE_URL`, `METRICS_WRITE_USERNAME` and `METRICS_WRITE_PASSWORD` need no SOPS entries of their own. Only `compose.svlazext.yaml` sets them; the base `compose.yaml` does not, because it loads no metrics pipeline. On svlazext they are interpolated from the `GRAFANA_PROM_*` secrets, so the resolved values there, including the access token in `METRICS_WRITE_PASSWORD`, are secrets: never print or share the resolved compose config. `tests/alloy/metrics_destination.bats` guards both hosts.

Optional resource overrides: `MEM_LIMIT`, `SOCKET_PROXY_MEM_LIMIT`.

The numeric GID of the host's `systemd-journal` group (needed by the Alloy container to read mode-0640 journal files) is **not** a secret. Only svlazext reads the journal through Alloy, so it is hardcoded via `group_add` in `compose.svlazext.yaml` (svlazext: `999`). The base `compose.yaml` adds no journal group. On svlnas, `vector-journal` uses the svlnas GID (`102`) instead. Verify with `getent group systemd-journal` if rebuilding a host.

### Per-host configuration

The static `host` label injected into every metric and log line is set via the
`HOSTNAME_OVERRIDE` environment variable in
[compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/alloy/compose.yaml)
(default: `svlnas`). The default is never deployed, because svlnas no longer
runs Alloy. For other hosts, override it in a `compose.<server>.yaml`
file — see
[compose.svlazext.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/alloy/compose.svlazext.yaml).
It is **not a secret** and lives in the compose file rather than `secret.sops.env`.

## First-Run Setup

Alloy runs on svlazext only. It needs no TrueNAS dataset or service account there: `alloy-init` chowns `./data` in the svlazext checkout to `3125:3125`.

1. **Create a Grafana Cloud Access Policy token**:
    - Grafana Cloud → "Access Policies" → "Create access policy".
    - Scopes: `metrics:write`, `logs:write`. Realms: limit to your stack.
    - Generate a token; copy the `glc_…` value.
2. **Populate `secret.sops.env`** with the URLs from the stack details page and the token from step 1.
3. **Encrypt the secrets**:

    ```sh
    bash scripts/encrypt-secrets.sh
    ```

4. **Validate the compose files**:

    ```sh
    docker compose -f services/alloy/compose.yaml -f services/alloy/compose.svlazext.yaml config --quiet
    ```

5. **Deploy** on svlazext:

    ```sh
    bash scripts/dccd.sh -d /opt/apps -S svlazext -A alloy
    ```

6. **Verify** in Grafana Cloud Explore:
    - Metrics: `up{job="alloy",host="svlazext"} == 1` (svlnas metrics are in the local VictoriaMetrics through [vmagent](vmagent.md))
    - Logs: `{host="svlazext", job="docker"}` (svlnas logs go to the local VictoriaLogs through [Vector](vector.md))

7. **Verify container log tailing** (also after any socket-proxy upgrade):
    - `docker logs alloy` shows no `loki.source.docker` errors about fetching or tailing logs (for example `403` or `Forbidden`).
    - Grafana Cloud Explore shows fresh container log lines when querying by compose service label, for example `{host="svlazext", compose_service="traefik"}`.

## Removal from svlnas

Alloy no longer runs on svlnas. svlnas Traefik no longer joins `alloy-frontend`, the `alloy.${DOMAINNAME}` DNS record is gone, and the base `compose.yaml` routes nothing. After the change is merged, the owner removes the leftover TrueNAS Custom App on svlnas, with `/mnt/vm-pool/apps/scripts/aliases.sh` sourced:

1. Redeploy, so Traefik is recreated without `alloy-frontend`:

    ```sh
    dccd-all
    ```

2. Review the purge plan (read-only). `alloy` is a protected app in `scripts/truenas-destroy-app.sh`, so `--allow-protected` is required:

    ```sh
    destroy-app --dry-run --purge --allow-protected alloy
    ```

    The recursive vm-pool snapshot tasks usually leave snapshots of `vm-pool/apps/services/alloy`. The helper then lists them and stops without a plan. They hold only Alloy's WAL and queue. After reviewing the list, repeat the dry run with `--recursive`:

    ```sh
    destroy-app --dry-run --purge --recursive --allow-protected alloy
    ```

3. Purge the app. This deletes the TrueNAS Custom App `alloy`, the dataset `vm-pool/apps/services/alloy` and the `svc-app-alloy` user and group (UID/GID `3125`). Add `--recursive` only if step 2 needed it, which also destroys the listed snapshots:

    ```sh
    destroy-app --purge --accept-data-loss --allow-protected alloy
    ```

    ```sh
    destroy-app --purge --accept-data-loss --recursive --allow-protected alloy
    ```

`truenas-apps.json` keeps the `alloy` entry, because `destroy-app` refuses apps that are missing from it. UID/GID `3125` stays reserved and is never reused. svlazext is unaffected and keeps shipping its telemetry to Grafana Cloud.

## Privacy Notes

Container logs from svlazext **leave the network** to Grafana Cloud. svlnas container logs stay on the host and in the local VictoriaLogs. The default `loki.source.docker` config ships everything from every svlazext container; per-service redaction and exclusion rules are added in Phase 2 of #15. Until then, treat this as "everything that goes to stdout/stderr from any svlazext container is in Grafana Cloud (EU region) for 30 days."

If a service must never have its logs leave the network, exclude it temporarily by adding a `discovery.relabel` drop rule against `__meta_docker_container_name` in `config.alloy`.

### `alloy.logs=false` Opt-Out Label

`discovery.relabel "containers"` drops every target whose Docker label `alloy.logs` is `false` (`__meta_docker_container_label_alloy_logs`) before any tail starts. Logs of a labelled container stay on the host and never reach Grafana Cloud.

Any service with Docker `logging.driver: none` (Pocket ID, TREK) must carry `alloy.logs=false` on the same service. That driver has no log reader, so each tail attempt fails with HTTP 501 and Alloy retries every few seconds, about 620 `alloy-docker-proxy` access-log lines per minute. Docker discovery does not expose the logging driver, so the opt-out is a label. `tests/alloy/logging.bats` fails when a service in `services/*/compose*.yaml` sets `logging.driver: none` without the label, and it checks that the drop rule exists. It runs in CI and in the `alloy-logging-tests` pre-commit hook. Vector honours the same label on svlnas.

### Off-Site Filter for Warehouse Data

`loki.process "cloud_filter"` sits between both log pipelines (`loki.process.containers` and, on svlazext, `loki.process.journal` from `journal.alloy`) and `loki.write.grafana_cloud`. It is the only component that forwards to the Cloud writer. Two `stage.match` drop stages keep personal warehouse data out of Grafana Cloud:

- **Warehouse containers**: `{compose_project=~"ix-warehouse|warehouse"}` drops every container of the warehouse Compose project (`ix-warehouse` on TrueNAS, `warehouse` elsewhere), including services added to it later. PostgreSQL can quote row values in error messages, `DETAIL` lines, and logged statements.
- **Journal audit records that could carry SQL**: sudo audit records keep each command's argv in `runargv`, which is shipped unredacted, so ad-hoc SQL such as `docker exec warehouse-db psql -c ...` would carry literal values. Two stages drop host journal lines with any SQL client invocation (`psql`, `pg_dump`, `pg_dumpall`, `pg_restore`) and every `docker` or `podman` `exec` or `run` command, also inside JSON-escaped wrapper scripts such as `sh -c "\npsql ..."`. Docker accepts any unique container ID prefix and the argv is arbitrary, so a warehouse target cannot be recognised reliably, and all of them stay off-site. The local journal keeps these records.

All three stages count drops in `loki_process_dropped_lines_total{reason="warehouse_offsite"}`. Docker still keeps the logs on the host, so Dozzle and `docker logs` show warehouse logs as before. On svlnas, Vector applies the same warehouse container drop on the local VictoriaLogs path, and `vector-journal` applies the same SQL client and `docker`/`podman` `exec` or `run` drops to the svlnas journal (owner decision 2026-12-21).

Every new log pipeline must forward to `loki.process.cloud_filter.receiver`, never to `loki.write.grafana_cloud.receiver` directly. `tests/alloy/cloud_filter.bats` fails when any other component forwards to the Cloud writer or when either pipeline bypasses the filter, and it checks the drop behaviour against fixtures. It runs in CI and in the `alloy-logging-tests` pre-commit hook.

## Reference

- Alloy components: <https://grafana.com/docs/alloy/latest/reference/components/>
- Grafana Cloud free-tier limits: <https://grafana.com/pricing/>
- Issue #15 — full monitoring rollout plan: <https://github.com/DevSecNinja/truenas-apps/issues/15>
