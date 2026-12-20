# Victoria

Self-hosted telemetry store for svlnas:
[VictoriaMetrics](https://github.com/VictoriaMetrics/VictoriaMetrics) for
metrics and [VictoriaLogs](https://github.com/VictoriaMetrics/VictoriaLogs) for
logs, each with its own web UI. Tracked in
[#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523). This is the
first change of a series; see [Roadmap](#roadmap).

<!-- dprint-ignore -->
!!! danger "Blocked candidate: do not deploy"
    The VictoriaMetrics image has known fixable HIGH findings. The pull
    request stays in draft, and nothing may be deployed until the
    [adoption gate](#adoption-gate) clears. `DOMAINNAME` is also still empty;
    see [Secrets](#secrets).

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

Alloy writes svlnas metrics to `victoria-metrics` over the internal
`victoria-backend` network. VictoriaLogs stays empty until Alloy writes logs
here in a later change. VictoriaMetrics also scrapes itself every 60 seconds
(`-selfScrapeInterval=60s`).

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

| Surface                   | Configuration                                                                                                            |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| VictoriaMetrics UI (VMUI) | `https://victoria-metrics.${DOMAINNAME}/vmui/`; Forward Auth (`chain-auth@file`) on the `https` entrypoint               |
| VictoriaLogs UI           | `https://victoria-logs.${DOMAINNAME}/select/vmui/`; Forward Auth (`chain-auth@file`) on the `https` entrypoint           |
| Ports                     | None published; Traefik reaches both stores over `victoria-frontend`                                                     |
| Homepage                  | `VictoriaMetrics` (`sh-victoriametrics-light`) and `VictoriaLogs` (`sh-victorialogs`) tiles in the Infrastructure group  |
| Gatus                     | `/health` on each host through the monitoring entrypoint; routers `victoria-metrics-monitor` and `victoria-logs-monitor` |

### Read-Only Path Allowlist

The UI routers match read paths only. Any other path has no router, and
Traefik answers `404`.

| Router                 | Allowed paths                                                                                                                                                                                                                                                                                                                                                                                                                |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `victoria-metrics-rtr` | `/`, `/vmui`, `/vmui/*`; under `/api/v1/`: `query`, `query_range`, `query_exemplars`, `series`, `labels`, `label/<name>/values`, `metadata`, `export`, `export/csv`, `status/tsdb`, `status/top_queries`, `status/active_queries`, `status/buildinfo`, `status/metric_names_stats`; VMUI helpers `/prettify-query`, `/expand-with-exprs`, `/metric-relabel-debug`, `/downsampling-filters-debug`, `/retention-filters-debug` |
| `victoria-logs-rtr`    | `/`, `/select/*`                                                                                                                                                                                                                                                                                                                                                                                                             |

The API and helper paths are exact matches (`PathRegexp` anchored with `^`
and `$`), so `/api/v1/export/native` is not routed. These are never routed:
write, import and insert endpoints, admin delete, snapshots, `/internal/*`,
`/flags`, `/metrics` and `/-/reload`. VMUI's alert explorer (`/vmalert/*`,
no vmalert runs here) and tenant list (`/admin/tenants`, cluster only) are
not routed either. The list was checked against every endpoint the VMUI
source calls at v1.158.0. `tests/victoria/compose.bats` evaluates both rules
against fixtures of allowed and denied paths.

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
| `victoria-metrics` | `docker.io/victoriametrics/victoria-metrics:v1.158.0-scratch` | VictoriaMetrics single-node on `:8428`; scratch image with the binary only; runs as `3142:3142`; storage `./data/metrics:/storage`                                        |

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

| Network             | Members                                      | Access                                                             |
| ------------------- | -------------------------------------------- | ------------------------------------------------------------------ |
| `victoria-frontend` | `victoria-metrics`, `victoria-logs`, Traefik | IPv4-only bridge owned by this stack; Traefik joins it as external |
| `victoria-backend`  | `victoria-metrics`, Alloy                    | Internal IPv4-only bridge owned by this stack; Alloy's write path  |
| None                | `victoria-init`                              | `network_mode: none`                                               |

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

The committed value is still empty. The owner sets it to `<DOMAINNAME>` before
merge, from the worktree on a Windows workstation with the PowerShell
DotfilesHelpers module, then commits the encrypted file signed:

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

Proposed exception, pending owner approval: there is no `db-backup` sidecar. The exception is also
recorded in the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

| Aspect      | Decision                                                                                                                                                                                    |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Scope       | `./data/metrics` and `./data/logs`                                                                                                                                                          |
| Data value  | Telemetry history only. Loss is acceptable but not ideal; Grafana Cloud stays the primary backend until cutover                                                                             |
| Consistency | Both engines are crash-safe, so an atomic ZFS snapshot is a usable recovery point                                                                                                           |
| Coverage    | Dataset `vm-pool/apps/services/victoria` in the normal vm-pool layers: periodic ZFS snapshots, cross-pool replication and client-side encrypted Azure Cloud Sync (Task A)                   |
| Off-site    | **Known gap, owner acceptance needed.** Task A copies live files without a snapshot, so the Azure copy is not a consistent recovery point. It may be unusable after losing both local pools |
| Restore     | Stop the app, then roll the child dataset back to a snapshot; see [Layer 1](../BACKUP.md#layer-1-zfs-periodic-snapshots)                                                                    |
| Alternative | A `vmbackup` one-shot, if metrics history becomes important                                                                                                                                 |

A rollback restores both stores to the same point. Storage-layer coverage of
the child dataset is not yet verified on the host.

The local layers (snapshots and the cross-pool replica) are consistent; the
off-site layer is not. Losing both local pools may therefore lose all
telemetry history. Closing the gap needs an application-consistent copy, such
as a `vmbackup` one-shot and VictoriaLogs partition snapshots written to
`./backups`, which Task A would then upload. The exception stays pending until
the owner accepts the gap or asks for that copy.

## Upstream Dependency Maintenance

Reviewed **2026-12-19** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).
Each image was scanned at its exact pinned digest for `linux/amd64` (svlnas)
and `linux/arm64` (the later svlazext stack) with Trivy 0.77.0, the
repository's mise-pinned version, using the remote image source. Counts are
raw Trivy entries. The vulnerability database timestamp is not recorded in
this review.

| Image                                                         | Flag            | Confidence | HIGH/CRITICAL in the exact artifact | Decision                                              |
| ------------------------------------------------------------- | --------------- | ---------- | ----------------------------------- | ----------------------------------------------------- |
| `docker.io/library/busybox:1.38.0`                            | n/a             | n/a        | n/a                                 | Reused; shared pin, see [BusyBox init](#busybox-init) |
| `docker.io/victoriametrics/victoria-logs:v1.56.0`             | well maintained | high       | None                                | Approved artifact; soak waived for initial adoption   |
| `docker.io/victoriametrics/victoria-metrics:v1.158.0-scratch` | well maintained | high       | 8 HIGH, 0 CRITICAL (Go binary)      | **Blocked candidate**; no exception requested         |

### DHI Catalog

Checked 2026-12-19. The
[DHI catalog](https://hub.docker.com/hardened-images/catalog) has no
single-node VictoriaMetrics and no VictoriaLogs image. It lists `vmagent`,
`vmauth`, `vmalert`, `vminsert`, `vmselect` and `vmstorage`. This stack uses
the upstream official images on Docker Hub.

### VictoriaMetrics

- **Artifact:**
    `docker.io/victoriametrics/victoria-metrics:v1.158.0-scratch@sha256:9f41a91a12e6e71405f6312110a2e1c624be056bc0438de351b86b3a8afaa93d`,
    pushed 2026-12-07
    ([tags](https://hub.docker.com/r/victoriametrics/victoria-metrics/tags)).
    No OS packages; 21 Go packages in `victoria-metrics-prod`.
- **Scan:** 8 HIGH, 0 CRITICAL, all in the Go binary, identical on amd64 and
    arm64:
    - Go stdlib 1.27.4: CVE-2026-97044, CVE-2026-97047, CVE-2026-97048,
        CVE-2026-97049, CVE-2026-97050 and CVE-2026-97053; fixed in Go 1.27.5.
    - `golang.org/x/net` v0.62.0: CVE-2026-97044 and CVE-2026-97047; fixed in
        0.64.0.
- **Variant:** the default Alpine 3.25 variant also carries busybox
    CVE-2026-124747 (HIGH). The `-scratch` variant avoids it.
- **Dependency tracking:** the repository has `.github/dependabot.yml` and
    `renovate.json`.
- **Effective delivery:** go.mod commits on 2026-12-09 ("deployment: update
    Go builder from Go1.27.4 to Go1.27.5") and 2026-12-17 ("make vendor
    update"). The tip of the
    [changelog](https://github.com/VictoriaMetrics/VictoriaMetrics/blob/master/docs/victoriametrics/changelog/CHANGELOG.md)
    lists v1.159.0 (release candidate) with "SECURITY: upgrade Go builder from
    Go1.27.4 to Go1.27.5". v1.159.0 is not yet a published
    [release](https://github.com/VictoriaMetrics/VictoriaMetrics/releases),
    so the pinned v1.158.0 does not contain the fixes.
- **Published policies:**
    [SECURITY.md](https://github.com/VictoriaMetrics/VictoriaMetrics/blob/master/SECURITY.md);
    releases about every two weeks; LTS lines with 12 months of security
    backports are published for enterprise.
- **Gaps:** the published artifact lags the merged fixes by one release. LTS
    lines are enterprise releases, so this stack follows the latest community
    release.
- **Flag:** **well maintained**, confidence **high**. Dependency tooling is
    present and the fixes are merged; the published artifact lags by one
    release.
- **Decision:** **blocked candidate**. Known fixable HIGH findings block
    adoption. No exception is requested, so reachability was not analysed.
    Remediation is upstream: adopt v1.159.0 (`-scratch`) once it is a GA
    release (not the release candidate) and a fresh scan of its exact digest
    is clean. The owner waived the 14-day soak for this initial adoption; see
    [Soak Waiver](#soak-waiver).

### VictoriaLogs

- **Artifact:**
    `docker.io/victoriametrics/victoria-logs:v1.56.0@sha256:66f069eca6c23ac2480e4344df62e70875834d90659d54897ab8ab46380ab673`,
    pushed 2026-12-11
    ([tags](https://hub.docker.com/r/victoriametrics/victoria-logs/tags)).
    Distroless Debian 13.4 with 5 OS packages and 18 Go packages.
- **Scan:** 0 vulnerabilities on amd64 and arm64.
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
covers VictoriaLogs v1.56.0 and VictoriaMetrics v1.159.0 once it is a GA
release. It does not cover release candidates, does not relax the
vulnerability gate, and does not apply to later Renovate updates, which soak
as normal.

### Adoption Gate

The gate clears when all of these hold:

1. VictoriaMetrics v1.159.0 `-scratch` is a GA release and a fresh Trivy scan
    of its exact digest on amd64 and arm64 shows no fixable HIGH or CRITICAL
    findings. This review and the digest pin are updated.
2. `DOMAINNAME` is set in `secret.sops.env`.

Until then the pull request stays in draft. Any other image change needs a
fresh review.

## Rollout After Merge

<!-- dprint-ignore -->
!!! danger "Do not execute until the adoption gate clears"
    These steps are kept for later. Do not run any of them while this stack
    is a blocked candidate; see [Adoption Gate](#adoption-gate).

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

1. **Done: metrics cut-over on svlnas.** Alloy writes svlnas metrics only
    here, over the internal `victoria-backend` network.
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
