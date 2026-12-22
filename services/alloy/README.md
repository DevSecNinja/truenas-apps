# Grafana Alloy

[Grafana Alloy](https://grafana.com/oss/alloy/) is a unified telemetry collector. One agent ships **host metrics** and **container logs** to [Grafana Cloud](https://grafana.com/products/cloud/) — replacing what would otherwise be two separate processes (node_exporter, Promtail). Per-container metrics are deferred to a later phase of #15 (see [Out of scope](#out-of-scope) below).

## Why

The lab needs trend-based visibility (per-container CPU/memory over weeks, host disk pressure, ZFS pool health) and centralised logs that survive container restarts. Self-hosting the full Grafana + Prometheus + Loki stack would cost ~500 MB RAM and require ongoing maintenance for zero functional benefit over the Grafana Cloud Free tier.

Alloy collapses what previously required several agents into a single process:

- **Host metrics** via `prometheus.exporter.unix` (the embedded `node_exporter` library — `/proc`, `/sys`, and the rootfs are bind-mounted from the host). Series are labelled `job=integrations/node_exporter` and `instance=$HOSTNAME_OVERRIDE` to match Grafana Cloud's "Linux Server" integration, whose dashboards and alerts query `node_*` series with that exact `job` and use `instance` as the per-host variable. The static `host` label is retained alongside for in-house dashboards. Besides the defaults, the exporter enables the `conntrack`, `edac`, `filefd`, `netstat`, `nvme`, `os`, `pressure` (PSI), `softnet`, `thermal_zone`, and `timex` collectors. svlnas keeps their series; svlazext drops them for Grafana Cloud's series budget (see [Grafana Cloud Series Budget (svlazext)](#grafana-cloud-series-budget-svlazext)). The expensive `hugetlb`, `processes`, `perf`, `scheduler`, and `cpufreq` collectors stay off on both hosts.
- **Container logs** via `loki.source.docker`, with a `discovery.docker` step that auto-discovers running containers and promotes compose project/service labels. Reaches the Docker socket through a read-only LinuxServer socket-proxy. The proxy sets `ALLOW_LOGS=1` because socket-proxy 3.4.3+ denies `/containers/{id}/logs` without it, even with `CONTAINERS=1`; without that flag `loki.source.docker` discovers containers but cannot tail their logs. A `loki.process` stage drops entries older than 167h before they reach Loki to stay inside Grafana Cloud Free's 7-day ingest window — this is what keeps a post-restart backfill of long-lived containers (immich-db-backup, matter-server) from getting whole batches rejected with HTTP 400. **svlazext only:** the last rule of `discovery.relabel "containers"` drops every target with `host="svlnas"`, after the rule that sets `host`, so Alloy on svlnas tails no containers. svlnas container logs go to the local VictoriaLogs through [Vector](vector.md). `tests/alloy/logging.bats` checks the rule and its position.
- **Traefik metrics** via `prometheus.scrape "traefik"`, targeting the local Traefik instance at `traefik:8082/metrics` over the shared `alloy-frontend` Docker network (60s interval, `host` and `job=traefik` labels added via relabeling). Per-router, per-service, and per-entrypoint label cardinality is enabled on the Traefik side. svlnas keeps the `traefik_(router|service|entrypoint)_request_duration_seconds_bucket` histogram buckets for p95/p99 latency per router; svlazext drops the buckets for Grafana Cloud's series budget and keeps `_count` and `_sum`. The `:8082` entrypoint is internal-only and gated by an `ipAllowList` restricted to the pinned `alloy-frontend` subnet (`172.30.100.8/29`) — see [Architecture § Alloy Metrics Scrape Entrypoint](../ARCHITECTURE.md#alloy-metrics-scrape-entrypoint).
- **AirTrail Postgres** via `prometheus.scrape "postgres_airtrail"`, targeting `airtrail-db-exporter:9187` over the `airtrail-backend` Docker network (60s interval, `host` and `job=postgres_airtrail` labels added via relabeling). The exporter sidecar lives in `services/airtrail/compose.yaml` and reuses AirTrail's `AIRTRAIL_DB_PASSWORD`. AirTrail is not deployed yet (see its [adoption status](airtrail.md#adoption-status-2026-12-16)). Scoped to svlnas (dropped on svlazext via `compose.svlazext.yaml`).
- **Dawarich Postgres** via `prometheus.scrape "postgres_dawarich"`, targeting `dawarich-db-exporter:9187` over the `dawarich-backend` Docker network (60s interval, `host` and `job=postgres_dawarich` labels added via relabeling). The exporter sidecar lives in `services/dawarich/compose.yaml` and reuses Dawarich's `DAWARICH_DB_PASSWORD`; Alloy does not scrape Dawarich's disabled Rails exporter. Scoped to svlnas (dropped on svlazext via `compose.svlazext.yaml`).
- **Immich Postgres** via `prometheus.scrape "postgres_immich"`, targeting `immich-db-exporter:9187` over the `immich-backend` Docker network (60s interval, `host` and `job=postgres_immich` labels added via relabeling). The exporter sidecar lives in `services/immich/compose.yaml` and reuses Immich's `IMMICH_DB_PASSWORD` — no DB credentials are added to Alloy's `secret.sops.env`. Scoped to svlnas (dropped on svlazext via `compose.svlazext.yaml`).
- **Outline Postgres** via `prometheus.scrape "postgres_outline"`, targeting `outline-db-exporter:9187` over the `outline-backend` Docker network (60s interval, `host` and `job=postgres_outline` labels added via relabeling). The exporter sidecar lives in `services/outline/compose.yaml` and reuses Outline's `OUTLINE_DB_PASSWORD`. Scoped to svlnas (dropped on svlazext via `compose.svlazext.yaml`).
- **Warehouse Postgres** via `prometheus.scrape "postgres_warehouse"`, targeting `warehouse-db-exporter:9187` over the `warehouse-backend` Docker network (60s interval, `host` and `job=postgres_warehouse` labels added via relabeling). The exporter sidecar lives in `services/warehouse/compose.yaml` and connects as the dedicated `pg_monitor` role `dw_exporter`; no credentials are added to Alloy. Scoped to svlnas (dropped on svlazext via `compose.svlazext.yaml`). All five Postgres exporter sidecars run with `--web.disable-exporter-metrics`, so they export `pg_*` and scrape-status metrics but not their own Go runtime and process series. Alloy keeps the per-table and per-index statistics (`pg_stat_user_tables_*`, `pg_stat_user_indexes_*`, `pg_statio_user_*`) from all five, including the warehouse; their labels carry schema, table, and index names, never row values.
- **GitHub repo stats** via `prometheus.exporter.github` polling the GitHub REST API for `DevSecNinja/truenas-apps` and `DevSecNinja/dotfiles` (10m interval, `host` and `job=integrations/github_exporter` labels added via relabeling). Surfaces rate-limit headroom, stars/forks/watchers, open PR/issue counts, and repo size. Authenticates with a fine-grained GitHub PAT (`Metadata` + `Issues` + `Pull requests` read-only on the listed repos) stored as `GITHUB_API_TOKEN` in `secret.sops.env`. **Single-host scrape**: gated to `svlnas` via a `discovery.relabel` keep rule on `HOSTNAME_OVERRIDE` so only one Alloy instance polls the API; on svlazext the target list filters to empty and `prometheus.scrape` is a no-op.
- **Host systemd journal (svlazext only)** via `loki.source.journal`, reading `/var/log/journal` directly so host-level signals not visible from container logs (sshd, smartd, kernel/OOM, ZFS events) become searchable in Loki — and so `dccd.sh` deploy logs (already emitted to journald via `logger -t dccd`) land in the same place as everything else. The pipeline lives in `config/journal.alloy`. `compose.yaml` runs `/etc/alloy/config.alloy` alone, so svlnas never loads it: the DHI Alloy image cannot read zstd-compressed journal entries, and the svlnas journal goes to the local VictoriaLogs through `vector-journal` ([Vector § Journal Pipeline](vector.md#journal-pipeline)). `compose.svlazext.yaml` overrides `command` to run the whole `/etc/alloy` directory, so `journal.alloy` loads next to `config.alloy` and forwards to its `loki.process.cloud_filter`. `alloy validate` with `grafana/alloy:v1.18.1` passes on both layouts and fails on `journal.alloy` alone, which proves the cross-file reference. The pipeline is `loki.source.journal.host` → `loki.relabel.journal` → `loki.process.journal` → `loki.process.cloud_filter` → `loki.write.grafana_cloud`. Promoted labels: `unit` (transport-aware: `__journal_syslog_identifier` for entries with `transport=syslog`, otherwise `__journal__systemd_unit` — see below), `syslog_identifier` (from `__journal_syslog_identifier`), `transport` (from `__journal__transport`), and `level` (from `__journal_priority_keyword`), alongside the static `host`, `instance=$HOSTNAME_OVERRIDE`, and `job=integrations/node_exporter`. The transport-aware `unit` rule exists because TrueNAS' cron spawns the user shell inside a transient `session-<N>.scope` unit, so `__journal__systemd_unit` is _not_ empty for `dccd.sh` lines — it's set to a useless scope name. Preferring the syslog identifier when `transport=syslog` makes `dccd` (and any other `logger -t …` producer) appear under its identifier in the Grafana "Linux Server / Logs" dashboard's `unit` variable; real services like `sshd.service` or `smartd.service` continue to use their proper unit names because they don't go through the syslog transport. The `job`/`instance` pair matches the host metrics stream so Grafana Cloud's "Linux Server" integration "Logs" dashboard works against this Alloy without modification (a single dashboard variable drives both panels). `__journal__boot_id` is intentionally **not** promoted — it's bounded but a fresh stream per reboot accumulates over months. Higher-cardinality fields like `_PID` or `_HOSTNAME` stay on the line. Four `loki.process` stages run on the stream, in order: a `stage.replace` replaces every complete `"runenv":[...]` and `"submitenv":[...]` array in sudo audit records with the string `"<redacted>"`; a fail-closed `stage.drop` discards any line where either key is still followed by anything other than a string, such as a truncated array (counted in `loki_process_dropped_lines_total{reason="sudo_env_unredacted"}`); a `match` stage suppresses high-volume, zero-signal `pam_unix .* session (opened|closed)` messages from `CRON` and `systemd-logind`; and a 167h stale-entry `drop` stage matches the docker pipeline's Cloud Free 168h ingest-window protection. `runargv` is shipped unredacted, so host scripts must never put secrets on argv (see [Infrastructure § Sudo Audit Logging and Secret Hygiene](../INFRASTRUCTURE.md#sudo-audit-logging-and-secret-hygiene)). The source itself is capped with `max_age = "12h0m0s"` so a fresh tail (first start, or after losing its cursor) cannot read far enough back to produce rejected batches. Read access comes from `compose.svlazext.yaml`, which mounts `/var/log/journal`, `/run/log/journal`, and `/etc/machine-id` read-only and adds the svlazext `systemd-journal` GID `999` via `group_add`. The svlnas `compose.yaml` has neither the mounts nor the group.
- **Self-observability** via `prometheus.exporter.self`. svlnas keeps Alloy's `go_*` and `process_*` series (memory, GC, file descriptors); svlazext drops them for Grafana Cloud's series budget. Library-internal histograms and pools (`prometheus_fanout_latency_*`, `prometheus_remote_storage_string_interner_*`, `prometheus_target_*_pool_*`, `net_conntrack_*`) are dropped on every host as noise.

### Out of scope

**Per-container metrics** (CPU, memory, network per container) are deliberately deferred. Alloy's only built-in option is `prometheus.exporter.cadvisor`, which wraps the embedded cAdvisor library and requires `privileged: true` plus mounts on `/sys`, `/var/lib/docker`, `/dev/disk`, and `/var/run` — conflicting with the hardened-container posture used elsewhere in this repo. Container logs already surface the signals that matter for alerting (restarts, OOM, crashes), so this is a deliberate Phase 2 decision rather than an oversight.

**Destinations.** Metrics go to one `prometheus.remote_write "metrics"` writer whose target is set per host. On svlnas it is the local [VictoriaMetrics](victoria.md) at `http://victoria-metrics:8428/api/v1/write` over the internal `victoria-backend` network, without credentials (`compose.yaml`). On svlazext, which has no local store yet, `compose.svlazext.yaml` points it at Grafana Cloud with the `GRAFANA_PROM_*` secrets. Logs go to **Grafana Cloud Free** (Frankfurt region) from svlazext only: its Docker container logs and its host journal. Alloy on svlnas ships no logs. [Vector](vector.md) ships svlnas Docker container logs and the svlnas journal to the local VictoriaLogs instead (issue [#1609](https://github.com/DevSecNinja/truenas-apps/issues/1609)). Since the cut-over, Grafana Cloud dashboards and alert rules no longer receive svlnas metrics or logs; query VMUI instead (issue [#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523)).

See [issue #15](https://github.com/DevSecNinja/truenas-apps/issues/15) for the full monitoring/IRM rollout plan.

### Grafana Cloud Series Budget (svlazext)

Several series were trimmed in [#297](https://github.com/DevSecNinja/truenas-apps/issues/297) to stay under Grafana Cloud Free's 10k active-series budget. svlnas now writes to VictoriaMetrics, which has no series cap, and keeps all of them; expected growth is a few thousand series, mostly Postgres per-table statistics. svlazext still writes to Grafana Cloud Free, and each affected `prometheus.relabel` block carries a drop rule with `source_labels = ["host", "__name__"]` and a regex starting with `svlazext;`. The first rule of each block sets `host`, which limits the drop to `host="svlazext"`. Remove the `svlazext;` rules once svlazext has its own store ([#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523)). `tests/alloy/series_budget.bats` simulates the rules for both hosts.

| Relabel block | Dropped on svlazext only                                                                                                    |
| ------------- | --------------------------------------------------------------------------------------------------------------------------- |
| `alloy_self`  | `go_.*`, `process_.*`                                                                                                       |
| `host`        | `node_*` series from `conntrack`, `edac`, `filefd`, `netstat`, `nvme`, `os`, `pressure`, `softnet`, `thermal_zone`, `timex` |
| `traefik`     | `traefik_router_request_duration_seconds_bucket` and the `service` and `entrypoint` equivalents                             |

The five Postgres blocks need no such rule, because Postgres runs on svlnas only.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/alloy/compose.yaml)
- [compose.svlazext.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/alloy/compose.svlazext.yaml) — per-host override: sets `HOSTNAME_OVERRIDE=svlazext`, runs the whole `/etc/alloy` directory (`config.alloy` plus `journal.alloy`), and adds the journal mounts and the `systemd-journal` group (`999`)

## Access

| URL                               | Description                                                    |
| --------------------------------- | -------------------------------------------------------------- |
| `https://alloy.${DOMAINNAME}`     | Alloy debug UI (component graph, scrape state) — SSO-protected |
| `https://alloy-ext.${DOMAINNAME}` | Same UI on svlazext                                            |

## Architecture

- **Image**: [`dhi/alloy`](https://hub.docker.com/hardened-images/catalog/dhi/alloy) (Docker Hardened Image, Debian 13 base) — minimal rootfs, no shell beyond `/bin/sh` (dash), continuously rebuilt against patched bases. Requires the host to be logged in to a DHI-entitled Docker Hub account.
- **User/Group**: `3125:3125` (`svc-app-alloy`)
- **Networks**: `alloy-frontend` (Traefik-facing and outbound Grafana Cloud traffic), `alloy-backend` (internal Docker socket proxy), and the external app networks `airtrail-backend`, `dawarich-backend`, `immich-backend`, `outline-backend`, and `warehouse-backend` for PostgreSQL exporter scrapes
- **Reverse proxy**: Traefik with `chain-auth@file` (SSO required)

On svlnas, `_bootstrap` creates the internal `dawarich-backend` and
`warehouse-backend` networks before Alloy, Dawarich, and the warehouse deploy.
This lets Alloy join those external networks on a fresh deployment without
depending on the Dawarich or warehouse stack to create them.

`airtrail-backend` is different: the AirTrail stack creates it, not
`_bootstrap`. Alloy can redeploy on svlnas only after the AirTrail Custom App
has started; see the [AirTrail rollout](airtrail.md#rollout-owner-steps).

### Services

| Container            | Role                                                                                                                                                         |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `alloy-init`         | One-shot init: chowns `./data` to `3125:3125` so the Alloy WAL + queue path is writable                                                                      |
| `alloy`              | Telemetry collector — reads host `/proc`/`/sys`/rootfs, polls Docker stats; on svlazext also tails container logs and the host journal                       |
| `alloy-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access (`CONTAINERS=1`, `EVENTS=1`, `INFO=1`, `NETWORKS=1`, `PING=1`, `VERSION=1`, `ALLOW_LOGS=1`, `POST=0`) |

### Volumes

- `./config:/etc/alloy:ro` — `config.alloy` and `journal.alloy` (git-tracked, read-only). svlnas runs `config.alloy` alone; svlazext runs the whole directory. Alloy does not watch these files and only reloads on `SIGHUP` or a `POST` to `/-/reload`, so the `alloy` service carries the `config.sha256=${CONFIG_HASH:-}` label (base and svlazext override). Edits to the config recreate Alloy on the next dccd deploy. See [Config-Change Container Recreation](../ARCHITECTURE.md#config-change-container-recreation).
- `./data:/var/lib/alloy` — Alloy state directory; Alloy creates `data/` (WAL + queue) and `remotecfg/` subdirectories at startup (gitignored, chowned by init container)
- `/:/host/rootfs:ro,rslave`, `/proc:/host/proc:ro`, `/sys:/host/sys:ro` — host filesystem visibility for `prometheus.exporter.unix`
- `/var/log/journal:/var/log/journal:ro`, `/run/log/journal:/run/log/journal:ro`, `/etc/machine-id:/etc/machine-id:ro` — svlazext only, from `compose.svlazext.yaml`: host systemd journal access for `loki.source.journal` (read-only; readability granted via `group_add` with the host's `systemd-journal` GID)

### Resource footprint

Target on a host with ~30 containers: **<200 MB RAM, <2% sustained CPU**. Adjust `MEM_LIMIT` in `secret.sops.env` if a host scrapes additional targets.

## Secrets

Managed via `secret.sops.env` (decrypted to `.env` at deploy time):

| Variable                | Source                                                                               |
| ----------------------- | ------------------------------------------------------------------------------------ |
| `GRAFANA_PROM_URL`      | Grafana Cloud → stack details → Prometheus push URL (used on svlazext only)          |
| `GRAFANA_PROM_USERNAME` | Numeric instance ID shown next to the push URL                                       |
| `GRAFANA_PROM_PASSWORD` | Access Policy token with `metrics:write` scope                                       |
| `GRAFANA_LOKI_URL`      | Grafana Cloud → stack details → Loki push URL                                        |
| `GRAFANA_LOKI_USERNAME` | Numeric instance ID shown next to the Loki URL                                       |
| `GRAFANA_LOKI_PASSWORD` | Same Access Policy token (or a separate one with `logs:write` scope)                 |
| `GITHUB_API_TOKEN`      | Fine-grained GitHub PAT, read-only `Metadata`/`Issues`/`Pull requests` (svlnas only) |

`METRICS_WRITE_URL`, `METRICS_WRITE_USERNAME` and `METRICS_WRITE_PASSWORD` need no SOPS entries of their own. They are set per host in `compose.yaml` (local VictoriaMetrics, empty credentials) and `compose.svlazext.yaml`. On svlazext they are interpolated from the `GRAFANA_PROM_*` secrets, so the resolved values there, including the access token in `METRICS_WRITE_PASSWORD`, are secrets: never print or share the resolved compose config. `tests/alloy/metrics_destination.bats` guards both.

Optional resource overrides: `MEM_LIMIT`, `SOCKET_PROXY_MEM_LIMIT`.

The numeric GID of the host's `systemd-journal` group (needed by the Alloy container to read mode-0640 journal files) is **not** a secret. Only svlazext reads the journal through Alloy, so it is hardcoded via `group_add` in `compose.svlazext.yaml` (svlazext: `999`). The svlnas `compose.yaml` adds no journal group; `vector-journal` uses the svlnas GID (`102`) instead. Verify with `getent group systemd-journal` if rebuilding a host.

### Per-host configuration

The static `host` label injected into every metric and log line is set via the
`HOSTNAME_OVERRIDE` environment variable in
[compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/alloy/compose.yaml)
(default: `svlnas`). For non-default hosts, override it in a `compose.<server>.yaml`
file — see
[compose.svlazext.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/alloy/compose.svlazext.yaml).
It is **not a secret** and lives in the compose file rather than `secret.sops.env`.

## First-Run Setup

1. **Create the dataset**: `vm-pool/apps/services/alloy` on TrueNAS.
2. **Create the TrueNAS service account**: `svc-app-alloy` with UID/GID `3125:3125`.
3. **Create a Grafana Cloud Access Policy token**:
    - Grafana Cloud → "Access Policies" → "Create access policy".
    - Scopes: `metrics:write`, `logs:write`. Realms: limit to your stack.
    - Generate a token; copy the `glc_…` value.
4. **Populate `secret.sops.env`** with the URLs from the stack details page and the token from step 3.
5. **Encrypt the secrets**:

    ```sh
    bash scripts/encrypt-secrets.sh
    ```

6. **Validate the compose file**:

    ```sh
    docker compose -f services/alloy/compose.yaml config --quiet
    ```

7. **Deploy**:

    ```sh
    bash scripts/dccd.sh -d /mnt/vm-pool/apps -t -f             # svlnas: full deploy runs _bootstrap first
    bash scripts/dccd.sh -d /opt/apps -S svlazext -A alloy      # svlazext: app backends are omitted
    ```

8. **Verify** in Grafana Cloud Explore:
    - Metrics: `up{job="alloy",host="svlnas"} == 1`
    - Logs: `{host="svlazext", job="docker"}` (svlnas logs go to the local VictoriaLogs through [Vector](vector.md))

9. **Verify container log tailing** (also after any socket-proxy upgrade):
    - `docker logs alloy` shows no `loki.source.docker` errors about fetching or tailing logs (for example `403` or `Forbidden`).
    - Grafana Cloud Explore shows fresh container log lines when querying by compose service label, for example `{host="svlazext", compose_service="traefik"}`.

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
