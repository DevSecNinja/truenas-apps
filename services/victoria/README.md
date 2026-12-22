# Victoria

Self-hosted telemetry store for svlnas:
[VictoriaMetrics](https://github.com/VictoriaMetrics/VictoriaMetrics) for
metrics and [VictoriaLogs](https://github.com/VictoriaMetrics/VictoriaLogs) for
logs, each with its own web UI. Tracked in
[#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523). This is the
first change of a series; see [Roadmap](#roadmap).

## Why

- **Per-host stores.** Decision "option E, per-host stacks": each host runs its
    own store and keeps only its own telemetry. This stack holds svlnas data
    only. svlazext gets its own small stack in a later change. Nothing crosses
    between environments.
- **Privacy.** Once Alloy writes here, svlnas logs stay on the host. That
    includes the warehouse logs that Alloy's
    [off-site filter](alloy.md#off-site-filter-for-warehouse-data) keeps out of
    Grafana Cloud.
- **Agent access.** The main consumer later is the owner's desktop agent,
    through read-only MCP servers added in a later change.
- **Metrics are local on svlnas.** Since the metrics cut-over, svlnas Alloy
    writes its metrics only here. Logs still go to Grafana Cloud until a later
    change, and svlazext keeps Grafana Cloud until it has its own stack.

[vmagent](vmagent.md) writes svlnas metrics to `victoria-metrics` over the
internal `victoria-backend` network and scrapes `victoria-logs`' `/metrics`
over the same network. [Vector](vector.md) writes svlnas Docker container
logs to `victoria-logs` over the same network. VictoriaMetrics scrapes itself
every 60 seconds (`-selfScrapeInterval=60s`), so vmagent does not.

## Compose Files

- `services/victoria/compose.yaml`: init, VictoriaMetrics and VictoriaLogs.
- `services/victoria/secret.sops.env`: encrypted `DOMAINNAME`.
- `services/traefik/compose.yaml`: Traefik joins `victoria-frontend`.
- `services/adguard/config/unbound/conf.d/a-records.conf`: A records for
    `victoria-logs.${DOMAINNAME}` and `victoria-metrics.${DOMAINNAME}`, both
    pointing to `${IP_SVLNAS}`.
- `tests/victoria/compose.bats`: offline checks, run by the `victoria-tests`
    pre-commit hook.

## Access

| Surface                   | Configuration                                                                                                                                                                                                                                                                                |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| VictoriaMetrics UI (VMUI) | `https://victoria-metrics.${DOMAINNAME}/vmui/`; Forward Auth (`chain-auth@file`) on the `https` entrypoint                                                                                                                                                                                   |
| VictoriaLogs UI           | `https://victoria-logs.${DOMAINNAME}/select/vmui/`; Forward Auth (`chain-auth@file`) on the `https` entrypoint                                                                                                                                                                               |
| Ports                     | None published; Traefik reaches both stores over `victoria-frontend`                                                                                                                                                                                                                         |
| Homepage                  | `VictoriaMetrics` (`sh-victoriametrics-light`) and `VictoriaLogs` (`sh-victorialogs`) tiles in the Infrastructure group                                                                                                                                                                      |
| Gatus                     | `/health` on each host through the monitoring entrypoint; routers `victoria-metrics-monitor` and `victoria-logs-monitor`. The `TrueNAS syslog - freshness` endpoint runs one instant query through `victoria-metrics-query-monitor`; see [Monitoring Query Router](#monitoring-query-router) |

### Read-Only Path Allowlist

The UI routers match read paths only. Any other path has no router, and
Traefik answers `404`.

| Router                 | Allowed paths                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `victoria-metrics-rtr` | `/`, `/vmui`, `/vmui/*`; under `/api/v1/`: `query`, `query_range`, `query_exemplars`, `series`, `labels`, `label/<name>/values`, `metadata`, `export`, `export/csv`, `status/tsdb`, `status/top_queries`, `status/active_queries`, `status/buildinfo`, `status/metric_names_stats`; VMUI helpers `/prettify-query`, `/expand-with-exprs`, `/metric-relabel-debug`, `/downsampling-filters-debug`, `/retention-filters-debug`. Every path except `/` and the two enterprise-only helpers `/downsampling-filters-debug` and `/retention-filters-debug` is also allowed under a `/prometheus` prefix, because VMUI opened at `/vmui/` uses `<origin>/prometheus` as its server URL |
| `victoria-logs-rtr`    | `/`, `/select/*`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |

The API and helper paths are exact matches (`PathRegexp` anchored with `^`
and `$`), so `/api/v1/export/native` is not routed. These are never routed,
with or without the `/prometheus` prefix: write, import and insert
endpoints, admin delete, snapshots, `/internal/*`, `/flags`, `/metrics` and
`/-/reload`. VMUI's alert explorer (`/vmalert/*`) is not routed because
`-vmalert.proxyURL` is not set; `/vmui/config.json` reports vmalert as
disabled, and VMUI hides the Alerting menu. The tenant list
(`/admin/tenants`) is not routed because single-node VictoriaMetrics returns
`400` "unsupported path" and VMUI calls it only for cluster
`/select/<tenant>/` URLs. The list was checked against every endpoint the VMUI
source calls at v1.158.0. The check was repeated at v1.159.0: VMUI calls the
same 52 endpoints. Those checks missed that VMUI sends them under its
`/prometheus` server URL, which the prefix now covers. `tests/victoria/compose.bats` evaluates both rules
against fixtures of allowed and denied paths.

#### Monitoring Query Router

`victoria-metrics-query-monitor` serves the Gatus check
`TrueNAS syslog - freshness` (see
[Vector](vector.md#truenas-syslog-pipeline)) on the `monitoring` entrypoint
with `chain-no-auth@file`. Its rule is
``Host(`victoria-metrics.${DOMAINNAME}`) && Path(`/api/v1/query`) && Method(`GET`)``:
GET on the exact instant-query path only. `/api/v1/query_range`,
`/api/v1/export`, the series paths and the admin paths are not routed on
that entrypoint. The monitoring entrypoint admits only the Gatus subnet
(`172.30.100.0/29`).

<!-- dprint-ignore -->
!!! warning "The Gatus subnet can read every metric"
    The router matches the path and the method, not the query string. The
    Gatus subnet can run any PromQL instant query over every metric: host,
    Traefik, PostgreSQL schema and table names, and the Vector and
    VictoriaLogs statistics. It cannot read log content. A VictoriaLogs
    query router was rejected because it would expose all log content,
    audit events included.

    Accepted by the owner on 2026-12-22 at 12:33, verbatim: "Freshness
    option A." Option A is this scope: any PromQL instant query over all
    metrics, no log content. Option B, a Traefik `QueryRegexp` allowlist of
    exactly the Gatus queries, was not chosen.

## Architecture

```mermaid
flowchart TD
    Init["victoria-init: check DOMAINNAME, prepare ./data"] -->|completed successfully| VM["victoria-metrics :8428"]
    Init -->|completed successfully| VL["victoria-logs :9428"]
    Traefik["Traefik on victoria-frontend"] -->|"VMUI and read-only API"| VM
    Traefik -->|"web UI and /select"| VL
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container          | Image                                                         | Role                                                                                                                                                                      |
| ------------------ | ------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `victoria-init`    | `docker.io/library/busybox:1.38.0`                            | One-shot, `network_mode: none`, only `CHOWN`. Fails when `DOMAINNAME` is empty, `GENERATE` or `CHANGE_ME`, then creates `./data/metrics` and `./data/logs` as `3142:3142` |
| `victoria-logs`    | `docker.io/victoriametrics/victoria-logs:v1.56.0`             | VictoriaLogs on `:9428`; distroless Debian 13; runs as `3142:3142`; storage `./data/logs:/vlogs`                                                                          |
| `victoria-metrics` | `docker.io/victoriametrics/victoria-metrics:v1.159.0-scratch` | VictoriaMetrics single-node on `:8428`; scratch image with the binary only; runs as `3142:3142`; storage `./data/metrics:/storage`                                        |

Every container sets `no-new-privileges`, `cap_drop: ALL`, a read-only root
filesystem, a memory limit and `pids_limit: 100`. Both stores add a `/tmp`
tmpfs. `victoria-init` mounts only `./data` and never touches `./config`.

Health checks are disabled on both stores. The scratch image has no shell, and
the distroless image has no probe tool. dccd treats a running container
without a health check as healthy. Gatus probes `/health` on both instead.

| Container          | Memory limit            |
| ------------------ | ----------------------- |
| `victoria-init`    | `64m`                   |
| `victoria-logs`    | `${VL_MEM_LIMIT:-512m}` |
| `victoria-metrics` | `${VM_MEM_LIMIT:-512m}` |

### Networks

| Network             | Members                                            | Access                                                                         |
| ------------------- | -------------------------------------------------- | ------------------------------------------------------------------------------ |
| `victoria-frontend` | `victoria-metrics`, `victoria-logs`, Traefik       | IPv4-only bridge owned by this stack; Traefik joins it as external             |
| `victoria-backend`  | `victoria-metrics`, `victoria-logs`, Alloy, Vector | Internal IPv4-only bridge owned by this stack; Alloy's and Vector's write path |
| None                | `victoria-init`                                    | `network_mode: none`                                                           |

Alloy joins `victoria-backend` as an external network. dccd retries Alloy
after this stack when the network does not exist yet.

### Volumes

| Host path        | Container path                   | Owner       |
| ---------------- | -------------------------------- | ----------- |
| `./data`         | `/data` in `victoria-init`       | Root        |
| `./data/logs`    | `/vlogs` in `victoria-logs`      | `3142:3142` |
| `./data/metrics` | `/storage` in `victoria-metrics` | `3142:3142` |

## Retention

| Store           | Flag                                                      | Default   | Note                                                                    |
| --------------- | --------------------------------------------------------- | --------- | ----------------------------------------------------------------------- |
| VictoriaLogs    | `-retentionPeriod=${VL_RETENTION:-30d}`                   | 30 days   |                                                                         |
| VictoriaLogs    | `-retention.maxDiskSpaceUsageBytes=${VL_MAX_DISK:-20GiB}` | 20 GiB    | The oldest per-day partitions are dropped first once the cap is reached |
| VictoriaMetrics | `-retentionPeriod=${VM_RETENTION:-13}`                    | 13 months | A bare number is months                                                 |

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. It holds one value.

| Variable     | Source        | Purpose                                                                                                                                    |
| ------------ | ------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `DOMAINNAME` | User-supplied | Host names in the router rules, Homepage links and Gatus `Host` headers. `victoria-init` fails when it is empty, `GENERATE` or `CHANGE_ME` |

The owner set the value on 2026-12-21; it is committed encrypted. To change it
later, edit it from a worktree on a Windows workstation with the PowerShell
DotfilesHelpers module, then commit the encrypted file signed:

```powershell
mise install
Invoke-SopsOp -File services/victoria/secret.sops.env -Variable DOMAINNAME
```

Never commit the value in plaintext.

## Persistent State

| Host path        | Container path                   | Classification                      | Coverage                                   |
| ---------------- | -------------------------------- | ----------------------------------- | ------------------------------------------ |
| `./data/logs`    | `/vlogs` in `victoria-logs`      | **Database** (VictoriaLogs storage) | vm-pool 3-layer; host verification pending |
| `./data/metrics` | `/storage` in `victoria-metrics` | **Database** (VictoriaMetrics TSDB) | vm-pool 3-layer; host verification pending |

Both paths hold telemetry history only. The stack has no `./config` and no
`./backups`.

## Backup

Approved exception: there is no `db-backup` or `vmbackup` sidecar. The owner
approved it on 2026-12-20: "Possibly inconsistent metrics backup is acceptable
as an exception too". The same reasoning covers the logs store. The exception
is also recorded in the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

| Aspect      | Decision                                                                                                                                                                                                  |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Scope       | `./data/metrics` and `./data/logs`                                                                                                                                                                        |
| Data value  | Telemetry history only. Since the metrics cut-over this is the only copy of svlnas metrics; logs still reach Grafana Cloud. Loss is acceptable but not ideal                                              |
| Consistency | Both engines are crash-safe, so an atomic ZFS snapshot is a usable recovery point                                                                                                                         |
| Coverage    | Dataset `vm-pool/apps/services/victoria` in the normal vm-pool layers: periodic ZFS snapshots, cross-pool replication and client-side encrypted Azure Cloud Sync (Task A)                                 |
| Off-site    | **Accepted gap** (owner, 2026-12-20). Task A copies live files without a snapshot, so the Azure copy may be torn and is not a consistent recovery point. It may be unusable after losing both local pools |
| Restore     | Stop the app, then roll the child dataset back to a snapshot; see [Layer 1](../BACKUP.md#layer-1-zfs-periodic-snapshots)                                                                                  |
| Alternative | A `vmbackup` one-shot, if metrics history becomes important                                                                                                                                               |

A rollback restores both stores to the same point. Storage-layer coverage of
the child dataset is not yet verified on the host.

The local layers (snapshots and the cross-pool replica) are consistent; the
off-site layer is not. Losing both local pools may therefore lose all
telemetry history. The owner accepted this risk. If telemetry history becomes
important, an application-consistent copy closes the gap: a `vmbackup`
one-shot and VictoriaLogs partition snapshots written to `./backups`, which
Task A would then upload.

## Upstream Dependency Maintenance

Reviewed **2026-12-19**, re-reviewed **2026-12-21** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).
Each image was scanned at its exact pinned digest for `linux/amd64` (svlnas)
and `linux/arm64` (the later svlazext stack) with Trivy 0.77.0, the
repository's mise-pinned version, using the remote image source. The first
scans ran on 2026-12-19. On 2026-12-21 the VictoriaMetrics v1.159.0 digest
was scanned and VictoriaLogs was re-scanned. Counts are
raw Trivy entries. The vulnerability database timestamp is not recorded in
this review.

| Image                                                         | Flag            | Confidence | HIGH/CRITICAL in the exact artifact | Decision                                                                   |
| ------------------------------------------------------------- | --------------- | ---------- | ----------------------------------- | -------------------------------------------------------------------------- |
| `docker.io/library/busybox:1.38.0`                            | n/a             | n/a        | n/a                                 | Reused; shared pin, see [BusyBox init](#busybox-init)                      |
| `docker.io/victoriametrics/victoria-logs:v1.56.0`             | well maintained | high       | None                                | Approved artifact; re-scanned 2026-12-21; soak waived for initial adoption |
| `docker.io/victoriametrics/victoria-metrics:v1.159.0-scratch` | well maintained | high       | None                                | Approved; soak waived for initial adoption                                 |

### DHI Catalog

Checked 2026-12-19. The
[DHI catalog](https://hub.docker.com/hardened-images/catalog) has no
single-node VictoriaMetrics and no VictoriaLogs image. It lists `vmagent`,
`vmauth`, `vmalert`, `vminsert`, `vmselect` and `vmstorage`. This stack uses
the upstream official images on Docker Hub.

### VictoriaMetrics

- **Artifact:**
    `docker.io/victoriametrics/victoria-metrics:v1.159.0-scratch@sha256:82794458c1cee439af233cf9d71f04b30a12c3cb8438df195dd87009fb742402`,
    pushed 2026-12-21
    ([tags](https://hub.docker.com/r/victoriametrics/victoria-metrics/tags)).
    No OS packages; 21 Go packages.
- **Scan:** 0 vulnerabilities on amd64 and arm64.
- **History:** the previously reviewed v1.158.0-scratch had 8 HIGH findings
    in Go stdlib 1.27.4 and `golang.org/x/net` v0.62.0, fixed by Go 1.27.5.
    It was never adopted.
- **Variant:** at v1.158.0 the default Alpine 3.25 variant also carried
    busybox CVE-2026-124747 (HIGH). The `-scratch` variant avoids it.
- **Dependency tracking:** the repository has `.github/dependabot.yml` and
    `renovate.json`.
- **Effective delivery:** the Go 1.27.5 builder update (go.mod commit on
    2026-12-09) landed in the v1.159.0
    [release](https://github.com/VictoriaMetrics/VictoriaMetrics/releases),
    published 2026-12-21. Its notes include "SECURITY: upgrade Go builder from
    Go1.27.4 to Go1.27.5".
- **Published policies:**
    [SECURITY.md](https://github.com/VictoriaMetrics/VictoriaMetrics/blob/master/SECURITY.md);
    releases about every two weeks; LTS lines with 12 months of security
    backports are published for enterprise.
- **Gaps:** LTS lines are enterprise releases, so this stack follows the
    latest community release.
- **Flag:** **well maintained**, confidence **high**. Dependency tooling is
    present, and the Go fix shipped in the next regular release.
- **Decision:** **approved**. Adopted under the owner's soak waiver; see
    [Soak Waiver](#soak-waiver).

### VictoriaLogs

- **Artifact:**
    `docker.io/victoriametrics/victoria-logs:v1.56.0@sha256:66f069eca6c23ac2480e4344df62e70875834d90659d54897ab8ab46380ab673`,
    pushed 2026-12-11
    ([tags](https://hub.docker.com/r/victoriametrics/victoria-logs/tags)).
    Distroless Debian 13.4 with 5 OS packages and 18 Go packages.
- **Scan:** 0 vulnerabilities on amd64 and arm64, on 2026-12-19 and again on
    2026-12-21.
- **Dependency tracking:** the repository has Dependabot and Renovate
    configuration.
- **Effective delivery:** go.mod commit on 2026-12-09 updates the Go builder
    to 1.27.5. See the
    [releases](https://github.com/VictoriaMetrics/VictoriaLogs/releases).
- **Published policies:** `SECURITY.md` in the repository; LTS line v1.52.x
    with 12 months of support
    ([LTS announcement](https://victoriametrics.com/blog/announcing-victorialogs-lts-release/)).
- **Flag:** **well maintained**, confidence **high**.
- **Decision:** approved artifact. It was pushed 2026-12-11; the owner
    waived the 14-day soak for this initial adoption (see
    [Soak Waiver](#soak-waiver)).

### BusyBox Init

`victoria-init` uses the same pinned `docker.io/library/busybox:1.38.0` digest
as the other busybox init containers in this repository, for example
[Warehouse](warehouse.md#image-review). No new review was done for this
change.

### Soak Waiver

The owner waived the 14-day soak for the initial adoption of the Victoria
images on 2026-12-19: "Lets skip the soak for this Victoria one". The waiver
covers VictoriaLogs v1.56.0 and the VictoriaMetrics v1.159.0 GA release. It
does not cover release candidates, does not relax the
vulnerability gate, and does not apply to later Renovate updates, which soak
as normal.

### Adoption Gate

The gate cleared on 2026-12-21:

1. VictoriaMetrics v1.159.0 `-scratch` is a GA release, published
    2026-12-21. A fresh Trivy scan of its exact digest on amd64 and arm64
    shows 0 vulnerabilities. The digest pin and this review are updated.
2. VictoriaLogs v1.56.0, still the latest release, was re-scanned the same
    day with 0 vulnerabilities.
3. The VMUI endpoint check was repeated at v1.159.0. The
    [read-only path allowlist](#read-only-path-allowlist) is unchanged.

The owner approved the [backup exception](#backup) on 2026-12-20.

The owner set `DOMAINNAME` on 2026-12-21. Any other image change needs a
fresh review.

## Rollout After Merge

On `svlnas`, the aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`.

1. Pull the merged changes and decrypt secrets for this app only:

    ```sh
    dccd-app victoria
    ```

    dccd reports that the TrueNAS app config directory for `victoria` is
    missing and skips the app. This is expected. Do not run `dccd-all` first:
    Traefik already references `victoria-frontend`, which the Custom App
    creates.
2. Provision the registry-declared account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh victoria
    ```

3. In the TrueNAS UI, create a **Custom App named `victoria`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/victoria/compose.yaml
    services: {}
    ```

4. Run the full deployment:

    ```sh
    dccd-all
    ```

5. First-run checks:
    - Sign in through Forward Auth at
        `https://victoria-metrics.${DOMAINNAME}/vmui/` and
        `https://victoria-logs.${DOMAINNAME}/select/vmui/`.
    - In VMUI, query `vm_app_version`. The self-scrape series is present.
    - The VictoriaLogs UI loads. It stays empty until Alloy writes logs here.
    - After the Alloy redeploy, `up{host="svlnas"}` returns Alloy's scrape
        targets.
    - Gatus shows both monitors healthy.

See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and the [Victoria dataset](../INFRASTRUCTURE.md#victoria-dataset).

## Roadmap

<!-- dprint-ignore -->
!!! note "Not yet implemented"
    The items below are planned follow-up changes. None of them is part of
    this stack yet.

1. **Done: metrics cut-over on svlnas.** svlnas metrics are written only
    here, over the internal `victoria-backend` network: by Alloy at first, by
    [vmagent](vmagent.md) since #1612.
2. **PR 3, svlazext stack:** a small stack of its own on svlazext.
3. **PR 4, svlazext dual-write:** Alloy on svlazext writes to that stack.
4. **PR 5, read-only MCP servers:** on svlnas, covering both hosts, for the
    owner's desktop agent.
5. **PR 6, cutover:** move off Grafana Cloud after the 7-day parity check.
6. **Later:** a svlazext heartbeat and `vmalert`.

## Upgrade Notes

- **Image updates:** every new tag or digest needs a fresh exact-artifact
    review and the normal 14-day soak before it merges. The initial-adoption
    [soak waiver](#soak-waiver) does not carry over.
- **VictoriaMetrics variant:** keep the `-scratch` variant.
    `tests/victoria/compose.bats` fails on any other variant.
- **Router paths:** a new UI or API path needs a rule change and a matching
    fixture in `tests/victoria/compose.bats`. Never add write, import, delete
    or admin paths.
