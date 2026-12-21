# Vector

[Vector](https://vector.dev/) log collector for svlnas. It ships the Docker
container logs of every svlnas container to the local
[VictoriaLogs](victoria.md) and replaces Grafana Alloy's Docker log pipeline
on that host. Tracked in
[#1605](https://github.com/DevSecNinja/truenas-apps/issues/1605), part of
[#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523). This is the
first collector change of a series; see [Roadmap](#roadmap).

## Why

- **Alloy cannot read the svlnas journal.** The collector spike on 2026-12-21
    found that the DHI Alloy image cannot read zstd-compressed journal entries
    (it has no libzstd), and the svlnas journal pipeline is stalled. Alloy's
    in-process journal reader also crashed with SIGBUS. The spike recommended
    Vector for logs.
- **Owner decisions, 2026-12-21:**
    - 18:10: "Agreed on vector!" Vector handles logs and replaces Grafana
        Alloy.
    - 18:23: "You can strip out alloy for svlazext too and fully replace it
        with alternatives such as Vector."
    - 18:24: "Exception to approve Vector logs for now. We can also take a 14
        day old image btw." See [Soak Waiver](#soak-waiver).
    - 17:11 (earlier): keep the warehouse, SQL and exec privacy drops on the
        local VictoriaLogs path too.
- **Scope of this change.** Only svlnas Docker container logs move. The svlnas
    journal still goes through Alloy to Grafana Cloud, and svlazext keeps Alloy
    for everything, until the follow-up changes in the [Roadmap](#roadmap).

## Compose Files

- `services/vector/compose.yaml`: init, Vector and its Docker socket proxy.
- `services/vector/config/vector.yaml`: the log pipeline, mounted read-only.
- `services/vector/secret.sops.env`: encrypted `DOMAINNAME`.
- `services/traefik/compose.yaml`: Traefik joins `vector-frontend`.
- `services/victoria/compose.yaml`: `victoria-logs` joins `victoria-backend`,
    Vector's push path.
- `services/alloy/config/config.alloy`: `discovery.relabel "containers"` drops
    every target on svlnas; see
    [Container Logs on svlnas](alloy.md#container-logs-on-svlnas).
- `tests/vector/config.bats` and `tests/vector/docker.vector-test.yaml`: see
    [Tests](#tests).

## Access

| Surface  | Configuration                                                                                                                                 |
| -------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| UI       | None. Read the logs in the VictoriaLogs UI at `https://victoria-logs.${DOMAINNAME}/select/vmui/` (Forward Auth)                               |
| Ports    | None published                                                                                                                                |
| DNS      | No record. Gatus reaches the monitor router through Traefik's monitoring IP with a `Host: vector.${DOMAINNAME}` header                        |
| Homepage | No tile                                                                                                                                       |
| Gatus    | `GET /health` (Vector API on `:8686`) through router `vector-monitor` on the `monitoring` entrypoint; alerts by email and the custom provider |

Example query in the VictoriaLogs UI:

```text
{host="svlnas", job="docker", compose_service="dozzle"}
```

## Architecture

```mermaid
flowchart TD
    Init["vector-init: check DOMAINNAME, prepare ./data/vector"] -->|completed successfully| Vector["vector :8686"]
    Proxy["vector-docker-proxy (read-only socket)"] -->|healthy| Vector
    Traefik["Traefik monitoring entrypoint"] -->|"GET /health"| Vector
    Vector -->|"Elasticsearch bulk API"| VL["victoria-logs :9428"]
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container             | Image                                                 | Role                                                                                                                                                                        |
| --------------------- | ----------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `vector`              | `dhi.io/vector:0.64.0-debian13`                       | Docker Hardened Image (multi-arch index, `linux/amd64` and `linux/arm64`); runs as `3146:3146`; reads Docker logs through the proxy and pushes them to `victoria-logs:9428` |
| `vector-docker-proxy` | `docker.io/linuxserver/socket-proxy:version-3.4.9-r0` | Read-only Docker API on the internal `vector-backend` network; same digest as `alloy-docker-proxy`                                                                          |
| `vector-init`         | `docker.io/library/busybox:1.38.0`                    | One-shot, `network_mode: none`, only `CHOWN`. Fails when `DOMAINNAME` is empty, `GENERATE` or `CHANGE_ME`, then creates `./data/vector` as `3146:3146`                      |

`vector` and `vector-init` set `no-new-privileges`, `cap_drop: ALL`, a
read-only root filesystem, a memory limit and `pids_limit: 100`. `vector`
adds a `/tmp` tmpfs. `vector-init` mounts only `./data` and never touches
`./config`.

`vector-docker-proxy` runs as root by design, because it needs the Docker
socket. `cap_drop: ALL` is therefore omitted, as on every other socket proxy
in this repository. It still sets `no-new-privileges`, a read-only root
filesystem with a `/run` tmpfs, a memory limit and `pids_limit: 100`. It mounts
`/var/run/docker.sock` read-only and allows only these API sections:

| Variable     | Value | Reason                                                                    |
| ------------ | ----- | ------------------------------------------------------------------------- |
| `ALLOW_LOGS` | `1`   | `docker_logs` reads `/containers/{id}/logs`; socket-proxy 3.4.3+ needs it |
| `CONTAINERS` | `1`   | List and inspect containers                                               |
| `EVENTS`     | `1`   | Follow container start and stop events                                    |
| `INFO`       | `1`   | Docker engine info at source start-up                                     |
| `PING`       | `1`   | The proxy's own health check                                              |
| `POST`       | `0`   | No write operations                                                       |
| `VERSION`    | `1`   | Docker API version negotiation                                            |

The Docker health check on `vector` is disabled: the image has no shell. dccd
treats a running container without a health check as healthy, and Gatus
probes `/health` instead. The proxy keeps its `wget` health check, and
`vector` waits for it.

| Container             | Memory limit                     |
| --------------------- | -------------------------------- |
| `vector`              | `${VECTOR_MEM_LIMIT:-256m}`      |
| `vector-docker-proxy` | `${SOCKET_PROXY_MEM_LIMIT:-50m}` |
| `vector-init`         | `64m`                            |

### Networks

| Network            | Members                                            | Access                                                                          |
| ------------------ | -------------------------------------------------- | ------------------------------------------------------------------------------- |
| `vector-backend`   | `vector`, `vector-docker-proxy`                    | Internal IPv4-only bridge owned by this stack; the only path to the Docker API  |
| `vector-frontend`  | `vector`, Traefik                                  | IPv4-only bridge owned by this stack; monitoring only, no UI router             |
| `victoria-backend` | `victoria-metrics`, `victoria-logs`, Alloy, Vector | Internal network owned by the [Victoria](victoria.md) stack; Vector's push path |
| None               | `vector-init`                                      | `network_mode: none`                                                            |

Vector joins `victoria-backend` as an external network. dccd retries Vector
after the Victoria stack when the network does not exist yet. See the
[Vector network and access model](../ARCHITECTURE.md#vector-network-and-access-model).

### Volumes

| Host path       | Container path                | Mode       | Owner       |
| --------------- | ----------------------------- | ---------- | ----------- |
| `./config`      | `/etc/vector` in `vector`     | Read-only  | Git         |
| `./data`        | `/data` in `vector-init`      | Read-write | Root        |
| `./data/vector` | `/var/lib/vector` in `vector` | Read-write | `3146:3146` |

## Pipeline and Filters

`config/vector.yaml` defines one pipeline. The labels and drops match what
Alloy's Docker pipeline did on svlnas.

```mermaid
flowchart LR
    Proxy["vector-docker-proxy"] --> Src["docker (docker_logs)"]
    Src --> Shape["docker_shape (remap)"]
    Shape --> Filter["docker_filter"]
    Filter --> Out["docker_out (remap)"]
    Out --> Sink["victorialogs (elasticsearch)"]
    Sink --> VL["victoria-logs :9428"]
```

| Component       | Type            | What it does                                                                                                                                                                          |
| --------------- | --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `docker`        | `docker_logs`   | Reads container logs from `http://vector-docker-proxy:2375`; `retry_backoff_secs: 60` (see below)                                                                                     |
| `docker_shape`  | `remap`         | Sets `host` from `HOSTNAME_OVERRIDE` (`svlnas`), `job=docker`, `container`, `compose_project` and `compose_service`; removes the raw label map, `container_name` and `source_type`    |
| `docker_filter` | `filter`        | Applies the drops in the next table                                                                                                                                                   |
| `docker_out`    | `remap`         | Removes the internal `opt_out` field                                                                                                                                                  |
| `victorialogs`  | `elasticsearch` | Bulk API v8 to `http://victoria-logs:9428/insert/elasticsearch/`; stream fields `host,job,container,compose_project,compose_service`; gzip; 256 MiB disk buffer that blocks when full |

Other `docker_logs` fields, such as `container_id`, `image` and `stream`, stay
on each record as regular fields.

| Drop                                             | Reason                                                                                                                                    |
| ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------- |
| Containers labelled `alloy.logs=false`           | They log with Docker's `none` driver; `tests/alloy/logging.bats` requires the label on every such service                                 |
| Compose project `ix-warehouse` or `warehouse`    | PostgreSQL can quote row values, and agents read VictoriaLogs (owner decision 2026-12-21). `ix-warehouse-docs` and similar names are kept |
| Lines older than 167 hours                       | Same limit as Alloy, so a re-read of a long-lived container's log after a restart cannot flood the store                                  |
| Vector's own error for a `none`-driver container | Vector logs it once a minute per such container (see below); other Vector errors are kept                                                 |

The sink's own health check is disabled. The disk buffer keeps lines across
VictoriaLogs restarts and short outages; 256 MiB is Vector's minimum disk
buffer size.

### Retry Backoff

Pocket ID and TREK use Docker's `none` logging driver, which has no log reader.
`docker_logs` cannot skip them by label before it tries to tail them. With the
default 2-second retry, Vector called the proxy about 120 times a minute for
each such container (measured). With `retry_backoff_secs: 60` it made 2 log
requests in 2 minutes.

Other containers resume from their last timestamp after an error, so the
longer backoff can delay logs but does not lose them. Name-based
`exclude_containers` was rejected: it matches name prefixes, so `trek` would
also exclude `trek-export`.

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. It holds one value.

| Variable     | Source                       | Purpose                                                                                                                                    |
| ------------ | ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `DOMAINNAME` | User-supplied (shared value) | Host name in the `vector-monitor` router rule and the Gatus `Host` header. `vector-init` fails when it is empty, `GENERATE` or `CHANGE_ME` |

The value is empty in the committed file. The owner sets it before the first
deploy; see [Rollout After Merge](#rollout-after-merge). Never commit the
value in plaintext.

## Persistent State

| Host path       | Container path                | Classification          | Coverage                                   |
| --------------- | ----------------------------- | ----------------------- | ------------------------------------------ |
| `./data/vector` | `/var/lib/vector` in `vector` | **Regeneratable cache** | vm-pool 3-layer; host verification pending |

`./data/vector` holds the `docker_logs` checkpoints and the sink's disk
buffer. Losing it at most re-reads or drops a few minutes of buffered log
lines; Docker keeps the source logs. There is no database and no backup
sidecar. `./config` is Git-tracked and mounted read-only. The stack has no
`./backups`. The path is also listed in the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

## Upstream Dependency Maintenance

Reviewed **2026-12-21** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image                                                 | Flag            | Confidence | HIGH/CRITICAL                                                       | Decision                                              |
| ----------------------------------------------------- | --------------- | ---------- | ------------------------------------------------------------------- | ----------------------------------------------------- |
| `dhi.io/vector:0.64.0-debian13`                       | well maintained | high       | Trivy: none. Docker Scout: 24 HIGH, none fixable (no fixed version) | Approved under the [soak waiver](#soak-waiver)        |
| `docker.io/library/busybox:1.38.0`                    | n/a             | n/a        | n/a                                                                 | Reused; shared pin, see [BusyBox Init](#busybox-init) |
| `docker.io/linuxserver/socket-proxy:version-3.4.9-r0` | n/a             | n/a        | n/a                                                                 | Reused; see [Socket Proxy](#socket-proxy)             |

### Vector

- **Artifact:**
    `dhi.io/vector:0.64.0-debian13@sha256:ca9125009683649bc4a7bef9f3eeef202b9432aa9f5b6b4c3bfa23d286225120`,
    a multi-arch index for `linux/amd64` and `linux/arm64`. Its
    `com.docker.dhi.created` label dates the build to 2026-12-16 02:16Z.
- **Source:** a [Docker Hardened Image](https://hub.docker.com/hardened-images/catalog)
    of Vector, licensed MPL-2.0.
- **Release cadence:** Vector releases about every two weeks: 0.60 on
    2026-10-19 to 0.64 on 2026-12-14.
- **Trivy:** Trivy 0.77.0 on 2026-12-21, during the collector spike, scanned
    the amd64 build of this tag: 0 HIGH/CRITICAL.
- **Docker Scout:** the DHI catalog lists 24 HIGH findings, all in the
    `vector` package itself. They are Rust dependency advisories, such as
    CVE-2026-123587 and CVE-2026-123605, and all are marked "Awaiting upstream
    fix". No fixed version exists, so none is fixable today. The repository
    gate blocks only fixable HIGH/CRITICAL findings.
- **Gaps:** no arm64 scan is recorded. Recheck the Scout findings when a
    Vector release fixes them.
- **Flag:** **well maintained**, confidence **high**.
- **Decision:** **approved** under the owner's
    [soak waiver](#soak-waiver).

### Socket Proxy

`vector-docker-proxy` uses the same pinned
`docker.io/linuxserver/socket-proxy:version-3.4.9-r0` digest as the Alloy,
Dozzle, Gatus, Homepage and Traefik proxies. It is already adopted in this
repository; no new review was done for this change.

### BusyBox Init

`vector-init` uses the same pinned `docker.io/library/busybox:1.38.0` digest
as the other busybox init containers in this repository, for example
[Warehouse](warehouse.md#image-review). No new review was done for this
change.

### Soak Waiver

No DHI Vector digest at least 14 days old exists. The catalog offers only
0.64.x, built 2026-12-16, so the normal soak would end on 2026-12-30.

The owner granted a one-time waiver on **2026-12-21 at 18:24**: "Exception to
approve Vector logs for now. We can also take a 14 day old image btw." It
covers exactly this digest:

```text
dhi.io/vector:0.64.0-debian13@sha256:ca9125009683649bc4a7bef9f3eeef202b9432aa9f5b6b4c3bfa23d286225120
```

The waiver does not relax the vulnerability gate and does not apply to later
digests. Later Renovate updates soak for the normal 14 days.

## Tests

| Test                                   | What it checks                                                                                                                                                 |
| -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `tests/alloy/logging.bats`             | svlnas Alloy drops every Docker target, and Vector sets `HOSTNAME_OVERRIDE=svlnas`                                                                             |
| `tests/vector/config.bats`             | Hardening, digest-pinned images, the UID from `truenas-apps.json`, only the proxy sees the Docker socket (read-only, `POST=0`), networks and the Gatus monitor |
| `tests/vector/docker.vector-test.yaml` | Vector's own unit tests, 11 cases: labels, the opt-out label, both warehouse project names, the 167-hour limit and the `none`-driver error drop                |

`config.bats` runs the unit tests with `vector test` in
`docker.io/timberio/vector:0.64.0-distroless-libc`, the same Vector release,
which needs no dhi.io login. It needs docker or podman, so it runs in CI and
skips on a workstation without either. The `vector-tests` pre-commit hook runs
`tests/vector`.

A runtime test with podman on 2026-12-21 ran Vector 0.64.0 as UID 3146 with a
read-only root and `cap_drop: ALL`, the pinned socket proxy with these flags,
and VictoriaLogs v1.56.0. Application lines arrived with the five stream
fields. Warehouse containers and `alloy.logs=false` containers sent 0 lines.
`/health` returned 200.

## Grafana Cloud

svlnas Docker container logs no longer reach Grafana Cloud. Query them in the
VictoriaLogs UI at `https://victoria-logs.${DOMAINNAME}/select/vmui/`, for
example `{host="svlnas", job="docker", compose_service="dozzle"}`. The svlnas
journal and all svlazext logs still go to Grafana Cloud through Alloy.

## Rollout After Merge

### Before Merge: Set DOMAINNAME

`DOMAINNAME` is still empty. On a Windows workstation with the PowerShell
DotfilesHelpers module, set it from a worktree of this branch, then commit the
encrypted file signed. Replace `<worktree path>` with the local path of that
worktree:

```powershell
Set-Location <worktree path>
mise install
Invoke-SopsOp -File services/vector/secret.sops.env -Variable DOMAINNAME
```

### On svlnas

The aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`.

1. Pull the merged changes and decrypt secrets for this app only:

    ```sh
    dccd-app vector
    ```

    dccd reports that the TrueNAS app config directory for `vector` is missing
    and skips the app. This is expected. Do not run `dccd-all` first: Traefik
    already references `vector-frontend`, which the Custom App creates.
2. Provision the registry-declared account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh vector
    ```

3. In the TrueNAS UI, create a **Custom App named `vector`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/vector/compose.yaml
    services: {}
    ```

4. Run the full deployment. It also redeploys Alloy with the svlnas drop rule
    and Victoria with `victoria-logs` on `victoria-backend`:

    ```sh
    dccd-all
    ```

5. First-run checks:
    - Gatus shows `docker_vector` healthy.
    - In the VictoriaLogs UI, `{host="svlnas", job="docker"}` returns recent
        container lines.
    - `{compose_project=~"ix-warehouse|warehouse"}` returns nothing.
    - `docker logs alloy` shows no Docker tail errors.

See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and the [Vector dataset](../INFRASTRUCTURE.md#vector-dataset).

## Roadmap

<!-- dprint-ignore -->
!!! note "Not yet implemented"
    The items below are planned follow-up changes. None of them is part of
    this stack yet.

1. **svlnas journal:** move the journal from Alloy to Vector, with the upstream
    `timberio/vector` Debian image and `journalctl`. The SQL and exec privacy
    drops move with it (owner decision 2026-12-21, 17:11).
2. **Metrics:** move svlnas metrics from Alloy to vmagent and node_exporter.
3. **svlazext:** replace Alloy there with Vector and the same alternatives.
4. **Retire Alloy** once nothing depends on it.

## Upgrade Notes

- **Image updates:** every new tag or digest needs a fresh exact-artifact
    review and the normal 14-day soak before it merges. The
    [soak waiver](#soak-waiver) covers only the current digest.
- **Test image:** keep `VECTOR_TEST_IMAGE` in `tests/vector/config.bats` on
    the same Vector release as the deployed DHI image.
- **`none` logging driver:** a new service with `logging.driver: none` needs
    the `alloy.logs=false` label. `tests/alloy/logging.bats` enforces it, and
    Vector drops the service's error line.
- **Retry backoff:** keep `retry_backoff_secs: 60` while any service uses the
    `none` driver; see [Retry Backoff](#retry-backoff).
