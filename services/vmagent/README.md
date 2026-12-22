# vmagent

[vmagent](https://docs.victoriametrics.com/victoriametrics/vmagent/) and
[node_exporter](https://github.com/prometheus/node_exporter) collect the
svlnas metrics and write them to the local [VictoriaMetrics](victoria.md).
They replace Grafana Alloy's metrics pipeline on svlnas: host metrics,
Traefik, the five PostgreSQL exporters and the local stores. vmagent is the
metrics counterpart of [Vector](vector.md), which took over the svlnas logs.
svlazext keeps Alloy for its metrics; see [Alloy](alloy.md). Tracked in
[#1612](https://github.com/DevSecNinja/truenas-apps/issues/1612), part of
[#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523).

## Why

- **One collector per signal.** Vector ships the svlnas logs. With vmagent
    shipping the metrics, Alloy on svlnas ships nothing and can be retired in
    a follow-up change.
- **Data stays at home.** svlnas metrics go only to the local
    VictoriaMetrics, over an internal network. The owner's agent queries them
    there through the read-only Victoria MCP servers planned in the
    [Victoria roadmap](victoria.md#roadmap).
- **Same series.** node_exporter is the library that Alloy's
    `prometheus.exporter.unix` embeds. vmagent scrapes the same targets with
    the same `host`, `instance` and `job` labels, so existing queries and
    dashboards keep working. See [Parity With Alloy](#parity-with-alloy).
- **Owner decisions:**
    - Per-table and per-index PostgreSQL statistics stay (2026-12-21). No
        metric is dropped.
    - The GitHub repository statistics (Alloy's `prometheus.exporter.github`)
        are dropped and not ported.
    - 2026-12-22, 09:40: "Exception approved to use the image now." See
        [Soak Waiver](#soak-waiver).

## Compose Files

- `services/vmagent/compose.yaml`: init, vmagent and node_exporter.
- `services/vmagent/config/scrape.yml`: the scrape jobs, mounted read-only.
- `services/vmagent/secret.sops.env`: encrypted `DOMAINNAME`.
- `services/traefik/compose.yaml`: Traefik joins `vmagent-frontend`.
- `services/traefik/config/rules/middlewares.yml`: `metrics-ipallowlist`
    admits `vmagent-frontend` (`172.30.100.144/29`) next to `alloy-frontend`
    (`172.30.100.8/29`).
- `services/alloy/config/config.alloy`, `services/alloy/config/metrics.alloy`,
    `services/alloy/compose.yaml` and `services/alloy/compose.svlazext.yaml`:
    the Alloy metrics pipeline moves to `metrics.alloy` and loads on svlazext
    only; see [Alloy](alloy.md).
- `truenas-apps.json`: registry key `vmagent` (account `svc-app-vmagent`,
    UID/GID 3149, `admin_group_member: false`).
- `tests/vmagent/config.bats` and the updated Alloy, AirTrail, warehouse,
    workflow and registry tests: see [Tests](#tests).

## Access

| Surface  | Configuration                                                                                                                                       |
| -------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| UI       | None. Query the metrics in the VictoriaMetrics UI at `https://victoria-metrics.${DOMAINNAME}/vmui/` (Forward Auth), part of [Victoria](victoria.md) |
| Ports    | None published                                                                                                                                      |
| DNS      | No record. Gatus reaches the monitor router through Traefik's monitoring IP with a `Host: vmagent.${DOMAINNAME}` header                             |
| Homepage | No tile                                                                                                                                             |
| Gatus    | `GET /health` (vmagent on `:8429`) through router `vmagent-monitor` on the `monitoring` entrypoint; alerts by email and the custom provider         |

node_exporter has no router and no Gatus endpoint. Its health shows in
`up{job="integrations/node_exporter"}`.

Example queries in the VictoriaMetrics UI:

```text
up{host="svlnas"}
count by (job) ({host="svlnas"})
node_filesystem_avail_bytes{host="svlnas", job="integrations/node_exporter"}
```

## Architecture

```mermaid
flowchart TD
    Init["vmagent-init: check DOMAINNAME, prepare ./data/vmagent"] -->|completed successfully| Agent["vmagent :8429"]
    Agent -->|"vmagent-backend"| Node["node-exporter :9100"]
    Agent -->|"vmagent-frontend"| Traefik["traefik :8082 (metrics)"]
    Agent -->|"app backend networks"| PG["five db-exporters :9187"]
    Agent -->|"victoria-backend, remote write"| VM["victoria-metrics :8428"]
    Gatus["Gatus via Traefik monitoring"] -->|"GET /health"| Agent
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container       | Image                                             | Role                                                                                                                                                                                                                                                        |
| --------------- | ------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `node-exporter` | `dhi.io/node-exporter:1.13.1-debian13`            | Docker Hardened Image (multi-arch index); runs as `3149:3149`; reads the host `/`, `/proc` and `/sys` read-only; serves `:9100` on `vmagent-backend` only                                                                                                   |
| `vmagent`       | `dhi.io/victoriametrics-vmagent:1.158.0-debian13` | Docker Hardened Image (multi-arch index); runs as `3149:3149`; scrapes the jobs in `config/scrape.yml` and writes to `http://victoria-metrics:8428/api/v1/write`; HTTP server on `127.0.0.1:8429` and `172.30.100.146:8429` only, see [Listener](#listener) |
| `vmagent-init`  | `docker.io/library/busybox:1.38.0`                | One-shot, `network_mode: none`, only `CHOWN`. Fails when `DOMAINNAME` is empty, `GENERATE` or `CHANGE_ME`, then creates `./data/vmagent` and chowns it to `3149:3149`; never `./config`                                                                     |

Every container sets `no-new-privileges`, `cap_drop: ALL`, a read-only root
filesystem, a memory limit and `pids_limit: 100`. vmagent adds a `/tmp`
tmpfs. `vmagent-init` mounts only `./data`.

node_exporter starts with `--collector.disable-defaults` and enables exactly
the 23 collectors of Alloy's `prometheus.exporter.unix`: `conntrack`, `cpu`,
`diskstats`, `edac`, `filefd`, `filesystem`, `hwmon`, `loadavg`, `meminfo`,
`netdev`, `netstat`, `nvme`, `os`, `pressure`, `sockstat`, `softnet`, `stat`,
`thermal_zone`, `time`, `timex`, `uname`, `vmstat` and `zfs`. The filesystem
type, mount point and network device excludes are copied from
`metrics.alloy`.

Both DHI images have no shell and no probe tool, so their Docker health
checks are disabled. dccd treats a running container without a health check
as healthy. Gatus probes vmagent's `/health`, and vmagent's `up` series shows
whether node_exporter answers. The `config.sha256` label recreates vmagent
when `./config` changes; see
[Config-Change Container Recreation](../ARCHITECTURE.md#config-change-container-recreation).

| Container       | Memory limit                       |
| --------------- | ---------------------------------- |
| `node-exporter` | `${NODE_EXPORTER_MEM_LIMIT:-128m}` |
| `vmagent`       | `${VMAGENT_MEM_LIMIT:-256m}`       |
| `vmagent-init`  | `64m`                              |

### Networks

| Network                                                                                          | Members                                              | Access                                                                                                                                                                                                                                                         |
| ------------------------------------------------------------------------------------------------ | ---------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `vmagent-frontend`                                                                               | `vmagent` (reserved `172.30.100.146`), Traefik       | IPv4-only bridge owned by this stack, pinned to `172.30.100.144/29` with Docker's dynamic range limited to `172.30.100.148/30`, so no other container can take `.146`. vmagent scrapes Traefik's `:8082` metrics entrypoint; Traefik serves the monitor router |
| `vmagent-backend`                                                                                | `vmagent`, `node-exporter`                           | Internal IPv4-only bridge owned by this stack; the only path to node_exporter                                                                                                                                                                                  |
| `victoria-backend`                                                                               | `victoria-metrics`, `victoria-logs`, vmagent, Vector | Internal network owned by the [Victoria](victoria.md) stack; vmagent's write path and its scrape path to VictoriaLogs and `vector-syslog`                                                                                                                      |
| `airtrail-backend`, `dawarich-backend`, `immich-backend`, `outline-backend`, `warehouse-backend` | `vmagent` and each app's `<app>-db-exporter`         | External internal networks next to each database; vmagent scrapes the exporter on `:9187`                                                                                                                                                                      |
| None                                                                                             | `vmagent-init`                                       | `network_mode: none`                                                                                                                                                                                                                                           |

The `vmagent-frontend` subnet is pinned so that Traefik's
`metrics-ipallowlist` admits only the collectors to `:8082`; see
[Metrics Scrape Entrypoint](../ARCHITECTURE.md#metrics-scrape-entrypoint).

**Parity with Alloy.** vmagent joins the same five app backend networks that
Alloy joined on svlnas. Alloy on svlnas now leaves all five and
`victoria-backend`, so the set of collectors that can reach the database
networks does not grow. At the network level vmagent can also reach each
database port, but it holds no database credentials: each exporter carries
its own.

`_bootstrap` creates `dawarich-backend` and `warehouse-backend`. The
AirTrail, Immich and Outline stacks create their own backend networks, and the
Victoria stack creates `victoria-backend`. dccd retries vmagent after the
other apps when an external network does not exist yet. Traefik joining the
new `vmagent-frontend` needs no DCCD pause: only a change to an existing
network does (see
[Changing an Existing Docker Network](../CONTRIBUTING.md#changing-an-existing-docker-network)).
See the
[vmagent network and access model](../ARCHITECTURE.md#vmagent-network-and-access-model).

### Listener

vmagent's HTTP server serves `/health` and its own `/metrics`, and it also
accepts pushed samples on `/api/v1/write`, `/api/v1/import` and the other
ingestion paths, without authentication. Anything that can reach it could
write samples into VictoriaMetrics through vmagent's remote write. vmagent
therefore listens only on `127.0.0.1:8429`, for its own `vmagent` scrape
job, and on `172.30.100.146:8429`, an address reserved for it on
`vmagent-frontend` outside the network's dynamic range (`ip_range`
`172.30.100.148/30`), where Traefik's monitor router forwards Gatus's
`GET /health`. It does not listen on `victoria-backend` or the five app
backend networks, so the databases, apps and exporters there cannot reach
it. `config.bats` pins the bind and the reserved address. A runtime check on
2026-12-22 confirmed it: a push from `warehouse-backend` and from
`victoria-backend` got "Connection refused", `/health` answered on
`172.30.100.146`, the self-scrape reported `up=1`, and no pushed sample
reached VictoriaMetrics.

### Volumes

| Host path        | Container path                    | Mode                | Owner       |
| ---------------- | --------------------------------- | ------------------- | ----------- |
| `./config`       | `/etc/vmagent` in `vmagent`       | Read-only           | Git         |
| `./data`         | `/data` in `vmagent-init`         | Read-write          | Root        |
| `./data/vmagent` | `/var/lib/vmagent` in `vmagent`   | Read-write          | `3149:3149` |
| `/`              | `/host/rootfs` in `node-exporter` | Read-only, `rslave` | Host        |
| `/proc`          | `/host/proc` in `node-exporter`   | Read-only           | Host        |
| `/sys`           | `/host/sys` in `node-exporter`    | Read-only           | Host        |

## Scrape Jobs

`config/scrape.yml` scrapes every job every 60 seconds with a 10-second
timeout. The external label `host=svlnas` is added to every series. vmagent
writes to VictoriaMetrics with a disk-backed queue in `/var/lib/vmagent`
(`-remoteWrite.tmpDataPath`), capped at 1 GiB
(`-remoteWrite.maxDiskUsagePerURL=1GiB`), so a VictoriaMetrics restart or
outage does not lose samples until the queue is full.

| Job                          | Target                       | `instance`      | Network             |
| ---------------------------- | ---------------------------- | --------------- | ------------------- |
| `integrations/node_exporter` | `node-exporter:9100`         | `svlnas`        | `vmagent-backend`   |
| `traefik`                    | `traefik:8082`               | `svlnas`        | `vmagent-frontend`  |
| `postgres_airtrail`          | `airtrail-db-exporter:9187`  | `airtrail-db`   | `airtrail-backend`  |
| `postgres_dawarich`          | `dawarich-db-exporter:9187`  | `dawarich-db`   | `dawarich-backend`  |
| `postgres_immich`            | `immich-db-exporter:9187`    | `immich-db`     | `immich-backend`    |
| `postgres_outline`           | `outline-db-exporter:9187`   | `outline-db`    | `outline-backend`   |
| `postgres_warehouse`         | `warehouse-db-exporter:9187` | `warehouse-db`  | `warehouse-backend` |
| `victoria-logs`              | `victoria-logs:9428`         | `victoria-logs` | `victoria-backend`  |
| `vector-syslog`              | `vector-syslog:9598`         | `vector-syslog` | `victoria-backend`  |
| `vmagent`                    | `localhost:8429`             | `vmagent`       | None (self)         |

`vector-syslog` serves one counter, `truenas_syslog_received_lines_total`,
for the Gatus TrueNAS syslog freshness check; see
[Vector](vector.md#truenas-syslog-pipeline).

VictoriaMetrics is not in the list: it scrapes itself
(`-selfScrapeInterval=60s` in the Victoria stack, `job="victoria-metrics"`,
`instance="self"`), so a vmagent job would store each of its series twice.

No job has a `metric_relabel_configs` block, so no metric is dropped. The
PostgreSQL exporters run with `--web.disable-exporter-metrics` and export
`pg_*` and scrape-status series. Their per-table and per-index statistics
carry schema, table and index names as labels, never row values. Dawarich's
Rails exporter stays disabled; only `postgres_dawarich` is scraped.

## Parity With Alloy

Validated on 2026-12-22:

- `docker-compose config --quiet` is clean for vmagent, Traefik, Alloy and
    Alloy with the svlazext override.
- `grafana/alloy:v1.18.1 validate` passes for svlnas (`config.alloy` alone)
    and svlazext (the `/etc/alloy` directory).
- A runtime test in rootless Podman, with VictoriaMetrics v1.159.0 and
    VictoriaLogs v1.56.0:
    - `up` was `1` for `integrations/node_exporter`, `victoria-logs` and
        `vmagent` (and for a `victoria-metrics` job, since dropped as a
        duplicate of VictoriaMetrics' self-scrape). The PostgreSQL and Traefik targets were
        `0` only because those services did not exist in the sandbox.
    - node_exporter series carried `host=svlnas`, `instance=svlnas` and
        `job=integrations/node_exporter`.
    - All 23 collectors reported success.
    - The queue directory was writable as UID 3149.
- Metric names were compared against Alloy's `metrics.alloy`, run side by
    side on the same host. The core CPU, memory, filesystem, network and disk
    series are identical.

| Difference                                 | Series                                                                                                                                                                                                                                                                           |
| ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Added by node_exporter 1.13.1              | `node_boot_time_seconds`, `node_cpu_guest_seconds_total`, `node_filesystem_mount_info`, `node_filesystem_purgeable_bytes`, `node_netstat_TcpExt_TCPOFOQueue`, `node_netstat_TcpExt_TCPRcvQDrop`, `node_network_receive_nohandler_total`, `node_os_support_end_timestamp_seconds` |
| Added: node_exporter's own process metrics | `go_*`, `process_*`, `promhttp_*`                                                                                                                                                                                                                                                |
| Only in Alloy's older embedded library     | `node_memory_Balloon`, `node_memory_FileHugePages`, `node_memory_FilePmdMapped`, `node_memory_Hugetlb`, `node_memory_KReclaimable`, `node_memory_SecPageTables`, `node_memory_Unaccepted` (see [Known Limitations](#known-limitations))                                          |

## Known Limitations

- **Network interfaces show the container, not the host.** node_exporter runs
    on a bridge network, not in the host network namespace. `node_network_*`
    reads `/proc/net/dev` of its own namespace and reports the container's
    interface instead of the host NICs. Alloy had the same limitation, so
    parity is kept. A follow-up issue decides between `network_mode: host`,
    which needs a different Traefik and scrape path, and another way to read
    the host's network devices.
- **No udev device properties.** `/run/udev` is not mounted, so the
    `diskstats` collector logs "Failed to open directory, disabling udev
    device properties" and the disk series have no udev labels. Alloy had the
    same limitation.
- **Seven `node_memory_*` fields are gone.** node_exporter 1.13.1 does not
    export `Balloon`, `FileHugePages`, `FilePmdMapped`, `Hugetlb`,
    `KReclaimable`, `SecPageTables` and `Unaccepted`, which Alloy's older
    embedded library did. A query or dashboard that uses them returns no
    data for svlnas.

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. It holds one value.

| Variable     | Source                       | Purpose                                                                                                                                      |
| ------------ | ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `DOMAINNAME` | User-supplied (shared value) | Host name in the `vmagent-monitor` router rule and the Gatus `Host` header. `vmagent-init` fails when it is empty, `GENERATE` or `CHANGE_ME` |

The ciphertext is copied from `services/vector/secret.sops.env`. Both paths
match the default `secret\.sops\.env$` creation rule in `.sops.yaml` with the
same two recipients, so the copy decrypts wherever Vector's does. This was
checked without decrypting. To change the value later, edit it from a
worktree on a Windows workstation with the PowerShell DotfilesHelpers module,
then commit the encrypted file signed:

```powershell
mise install
Invoke-SopsOp -File services/vmagent/secret.sops.env -Variable DOMAINNAME
```

Never commit the value in plaintext.

## Persistent State

| Host path        | Container path                  | Classification          | Coverage                                   |
| ---------------- | ------------------------------- | ----------------------- | ------------------------------------------ |
| `./data/vmagent` | `/var/lib/vmagent` in `vmagent` | **Regeneratable cache** | vm-pool 3-layer; host verification pending |

`./data/vmagent` is vmagent's remote-write queue. It holds only samples that
are not yet written to VictoriaMetrics. Losing it loses at most that unsent
backlog; vmagent starts a new queue and keeps scraping. There is no database
and no backup sidecar. `./config` is Git-tracked and mounted read-only. The
stack has no `./backups`. The dataset is the app's child dataset that
`truenas-prep-app.sh vmagent` provisions; see the
[vmagent dataset](../INFRASTRUCTURE.md#vmagent-dataset). The path is also
listed in the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

## Upstream Dependency Maintenance

Reviewed **2026-12-22** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image                                             | Flag            | Confidence  | HIGH/CRITICAL                                             | Decision                                              |
| ------------------------------------------------- | --------------- | ----------- | --------------------------------------------------------- | ----------------------------------------------------- |
| `dhi.io/victoriametrics-vmagent:1.158.0-debian13` | well maintained | medium-high | Trivy: 0 of any severity. govulncheck: no vulnerabilities | Approved under the [soak waiver](#soak-waiver)        |
| `dhi.io/node-exporter:1.13.1-debian13`            | well maintained | high        | Trivy: 0 of any severity. govulncheck: no vulnerabilities | Approved under the [soak waiver](#soak-waiver)        |
| `docker.io/library/busybox:1.38.0`                | n/a             | n/a         | n/a                                                       | Reused; shared pin, see [BusyBox Init](#busybox-init) |

No finding needs an exception, so there is no `.trivyignore.yaml` entry for
this stack.

### vmagent Image

- **Artifact:**
    `dhi.io/victoriametrics-vmagent:1.158.0-debian13@sha256:4011d7ec31dbb4da4ea05411e4a5888f5cc4465ec26a402b0ca829de3dc22fd8`,
    a multi-arch index for `linux/amd64` and `linux/arm64`, built
    2026-12-19 at 15:33Z.
- **Source:** a
    [Docker Hardened Image](https://hub.docker.com/hardened-images/catalog)
    of vmagent on Debian 13. DHI rebuilds it on upstream releases and Debian
    security updates.
- **Release cadence:**
    [VictoriaMetrics](https://github.com/VictoriaMetrics/VictoriaMetrics/releases)
    releases about every two weeks: v1.157.0 on 2026-11-23, v1.158.0 on
    2026-12-07 and v1.159.0 on 2026-12-21. Renovate offers 1.159 once DHI
    publishes it.
- **Published policies:** the project has a
    [SECURITY.md](https://github.com/VictoriaMetrics/VictoriaMetrics/blob/master/SECURITY.md).
- **Dependency tracking:**
    [Dependabot](https://github.com/VictoriaMetrics/VictoriaMetrics/blob/master/.github/dependabot.yml)
    covers mostly GitHub Actions: 4 bot pull requests among the last 200
    merged. The maintainers update Go modules in their release commits, and
    the Go toolchain is current: v1.158.0 is built with go1.27.5.
- **Trivy:** the repository's mise-pinned Trivy on the exact amd64 artifact
    found Debian 13.8 OS packages and **0 vulnerabilities of any severity**.
    Trivy did not inventory the Go binary.
- **govulncheck:** the latest `govulncheck -mode=binary` on the binary
    extracted from the image: "No vulnerabilities found".
- **Gaps:** only the amd64 artifact was scanned. svlnas is amd64, and
    vmagent does not run on svlazext.
- **Flag:** **well maintained**, confidence **medium-high**: releases and
    toolchain are current, but Go module updates rely on the maintainers
    rather than a bot.

### node_exporter Image

- **Artifact:**
    `dhi.io/node-exporter:1.13.1-debian13@sha256:969a68e3c2973173791f3b9e822d1a14ad2e38f6ee1d4d20a06076545b3e660a`,
    a multi-arch index for `linux/amd64` and `linux/arm64`, built
    2026-12-19 at 09:18Z.
- **Source:** a
    [Docker Hardened Image](https://hub.docker.com/hardened-images/catalog)
    of node_exporter on Debian 13. DHI rebuilds it on upstream releases and
    Debian security updates.
- **Release cadence:**
    [node_exporter](https://github.com/prometheus/node_exporter/releases)
    v1.13.0 on 2026-11-18 and v1.13.1 on 2026-11-19.
- **Published policies:** the project has a
    [SECURITY.md](https://github.com/prometheus/node_exporter/blob/master/SECURITY.md).
- **Dependency tracking:**
    [Dependabot](https://github.com/prometheus/node_exporter/blob/master/.github/dependabot.yml)
    is active: 81 bot pull requests among the last 200 merged, the latest on
    2026-11-18.
- **Trivy:** the repository's mise-pinned Trivy on the exact amd64 artifact
    found Debian 13.8 OS packages and **0 vulnerabilities of any severity**.
    Trivy did not inventory the Go binary.
- **govulncheck:** the latest `govulncheck -mode=binary` on the binary
    (v1.13.1, built with go1.26.12) extracted from the image: "No
    vulnerabilities found".
- **Gaps:** only the amd64 artifact was scanned. svlnas is amd64.
- **Flag:** **well maintained**, confidence **high**.

### BusyBox Init

`vmagent-init` uses the same pinned `docker.io/library/busybox:1.38.0` digest
and init pattern as the other busybox init containers in this repository, for
example [Vector](vector.md#busybox-init). No new review was done for this
change.

### Soak Waiver

Both DHI digests were built on 2026-12-19, so the repository's 14-day soak
would end on 2027-01-02. The DHI catalog offers no older digest of either
image.

The owner granted a one-time waiver on **2026-12-22 at 09:40**: "Exception
approved to use the image now." It covers exactly these two digests:

```text
dhi.io/victoriametrics-vmagent:1.158.0-debian13@sha256:4011d7ec31dbb4da4ea05411e4a5888f5cc4465ec26a402b0ca829de3dc22fd8
dhi.io/node-exporter:1.13.1-debian13@sha256:969a68e3c2973173791f3b9e822d1a14ad2e38f6ee1d4d20a06076545b3e660a
```

The waiver does not relax the vulnerability gate and does not apply to later
digests. Later Renovate updates soak for the normal 14 days.

## Tests

| Test                                                                      | What it checks                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| ------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `tests/vmagent/config.bats`                                               | Offline static checks, 11 tests: hardening and no published ports, digest-pinned DHI images, the UID from `truenas-apps.json` with only the queue writable, node_exporter's read-only host mounts and `vmagent-backend` isolation, the collectors and filters equal to `metrics.alloy`, the write path to VictoriaMetrics, the pinned subnet in `metrics-ipallowlist`, the jobs and labels, the listener bound to loopback and the reserved frontend address, the Postgres networks, and the monitor router |
| `tests/alloy/metrics_destination.bats`, `tests/alloy/series_budget.bats`  | Updated for `metrics.alloy` loading on svlazext only                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| `tests/airtrail/integration/compose.bats`, `tests/warehouse/compose.bats` | Updated: the exporter is scraped by vmagent instead of Alloy                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `tests/workflows/lefthook_bats_scope.bats`                                | Updated for the new `vmagent-tests` hook and the collector config globs                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `tests/truenas-prep-app/integration/app_registry.bats`                    | Expects the `vmagent` registry entry (`3149`, not an admin group member)                                                                                                                                                                                                                                                                                                                                                                                                                                    |

The `vmagent-tests` pre-commit hook runs `tests/vmagent`. It also runs when
`metrics.alloy`, the Victoria or Traefik Compose files, `middlewares.yml` or
`truenas-apps.json` change.

## First-Run Rollout

`DOMAINNAME` is already set (see [Secrets](#secrets)). On `svlnas`, the
aliases must already be sourced from `/mnt/vm-pool/apps/scripts/aliases.sh`.
vmagent joins `airtrail-backend`, which the AirTrail stack creates, so the
AirTrail Custom App must be running, as it had to be for Alloy.

1. Pull the merged changes and decrypt secrets for this app only:

    ```sh
    dccd-app vmagent
    ```

    dccd reports that the TrueNAS app config directory for `vmagent` is
    missing and skips the app. This is expected. Do not run `dccd-all` first:
    Traefik already references `vmagent-frontend`, which the Custom App
    creates.
2. Provision the registry-declared account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh vmagent
    ```

3. In the TrueNAS UI, create a **Custom App named `vmagent`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/vmagent/compose.yaml
    services: {}
    ```

4. Run the final deployment:

    ```sh
    dccd-all
    ```

    The new Custom App created `vmagent-frontend`. `dccd-all` redeploys
    Traefik so it joins that network, and redeploys Alloy without its svlnas
    metrics pipeline. Deploying vmagent and the Alloy change in the same run
    switches svlnas metrics over in one step. The only gap is the time
    between Alloy's restart and vmagent's first scrape.
5. Verify:
    - Gatus shows the vmagent monitor healthy.
    - In the VictoriaMetrics UI, `up{host="svlnas"}` returns `1` for
        `integrations/node_exporter`, `traefik`, `postgres_airtrail`,
        `postgres_dawarich`, `postgres_immich`, `postgres_outline`,
        `postgres_warehouse`, `victoria-logs`, `vector-syslog` and `vmagent`.
    - `count by (job) ({host="svlnas"})` returns series for each of those
        jobs.

After the rollout, Alloy on svlnas ships no metrics and no logs. It keeps
running until its retirement change.

See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and the [vmagent dataset](../INFRASTRUCTURE.md#vmagent-dataset).

## Upgrade Notes

- **Image updates:** every new tag or digest needs a fresh exact-artifact
    review and the normal 14-day soak before it merges. The
    [soak waiver](#soak-waiver) covers only the two current digests. Trivy does not
    inventory the Go binaries in these images; run `govulncheck -mode=binary`
    on the extracted binaries as well.
- **Collectors:** while svlazext runs Alloy's `metrics.alloy`, keep the
    node_exporter collectors and filters equal to its
    `prometheus.exporter.unix` block. `config.bats` enforces it.
- **Subnet:** `vmagent-frontend` is now an existing network. Changing its
    subnet needs the matching `metrics-ipallowlist` change and the DCCD pause
    in [Changing an Existing Docker Network](../CONTRIBUTING.md#changing-an-existing-docker-network).
- **New PostgreSQL exporter:** add a `postgres_<app>` job with
    `instance: <app>-db`, join vmagent to the app's backend network as an
    external network, and extend `config.bats`.
