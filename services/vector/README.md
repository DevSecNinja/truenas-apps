# Vector

[Vector](https://vector.dev/) log collector for svlnas. It ships the Docker
container logs of every svlnas container, the svlnas systemd journal and the
TrueNAS middleware and audit logs to the local [VictoriaLogs](victoria.md).
Grafana Alloy no longer collects svlnas logs; svlazext keeps Alloy and Grafana
Cloud for its logs. Tracked in
[#1605](https://github.com/DevSecNinja/truenas-apps/issues/1605) (Docker
logs), [#1609](https://github.com/DevSecNinja/truenas-apps/issues/1609)
(journal) and [#1630](https://github.com/DevSecNinja/truenas-apps/issues/1630)
(TrueNAS syslog), part of
[#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523). See
[Roadmap](#roadmap) for the remaining collector changes.

## Why

- **Alloy cannot read the svlnas journal.** The collector spike on 2026-12-21
    found that the DHI Alloy image cannot read zstd-compressed journal entries
    (it has no libzstd), so Alloy's svlnas `loki.source.journal` was stalled
    and no svlnas journal data reached any store. Alloy's in-process journal
    reader also crashed with SIGBUS. The spike recommended Vector for logs.
- **The DHI Vector image has no `journalctl`.** Vector's `journald` source
    runs `journalctl`, so `vector-journal` uses the upstream `timberio/vector`
    Debian image. Its systemd 257 `journalctl` reads zstd-compressed entries.
    See [Upstream Debian Image](#upstream-debian-image).
- **Owner decisions, 2026-12-21:**
    - 18:10: "Agreed on vector!", answering "Vector for logs? 'Yes' also
        approves the narrow exception for the upstream Vector image that
        reads the journal." Vector handles logs and replaces Grafana Alloy.
        See [Accepted Exception](#accepted-exception).
    - 18:23: "You can strip out alloy for svlazext too and fully replace it
        with alternatives such as Vector."
    - 18:24: "Exception to approve Vector logs for now. We can also take a 14
        day old image btw." See [Soak Waiver](#soak-waiver).
    - 17:11 (earlier): keep the warehouse, SQL and exec privacy drops on the
        local VictoriaLogs path too.
- **Scope.**
    - The first change (#1605) added svlnas Docker container logs to
        VictoriaLogs, while Alloy kept shipping them to Grafana Cloud. It did
        not drop Alloy's svlnas Docker tail: a scheduled DCCD run after merge
        could disable that tail before the Vector Custom App was provisioned.
    - The second change (#1609) added `vector-journal` for the svlnas
        journal. Alloy on svlnas stopped tailing Docker containers and
        stopped reading the journal, which ended the parity period. svlazext
        keeps Alloy for everything until the follow-up changes in the
        [Roadmap](#roadmap).
    - This change (#1630) adds `vector-syslog` for the TrueNAS middleware
        and audit logs, which never reach the journal. See
        [TrueNAS Syslog Pipeline](#truenas-syslog-pipeline).

## Compose Files

- `services/vector/compose.yaml`: init, Vector, its Docker socket proxy,
    `vector-journal` and `vector-syslog`.
- `services/vector/config/vector.yaml`: the Docker log pipeline, mounted
    read-only.
- `services/vector/config/journal.yaml`: the journal pipeline, mounted
    read-only.
- `services/vector/config/syslog.yaml`: the TrueNAS syslog pipeline, mounted
    read-only.
- `services/vector/secret.sops.env`: encrypted `DOMAINNAME`.
- `services/traefik/compose.yaml`: Traefik joins `vector-frontend`.
- `services/victoria/compose.yaml`: `victoria-logs` joins `victoria-backend`,
    Vector's push path.
- `services/alloy/config/config.alloy`, `services/alloy/config/journal.alloy`,
    `services/alloy/compose.yaml` and `services/alloy/compose.svlazext.yaml`:
    Alloy stops collecting svlnas logs and reads the journal on svlazext only;
    see [Alloy](alloy.md).
- `tests/vector/config.bats`, `tests/vector/e2e/` (`helpers.bash`,
    `pipeline.bats`, `replay.bats`), `tests/vector/docker.vector-test.yaml`,
    `tests/vector/journal.vector-test.yaml`,
    `tests/vector/syslog.vector-test.yaml` and `tests/alloy/logging.bats`:
    see [Tests](#tests).

## Access

| Surface  | Configuration                                                                                                                                                                                                                                                                                                                                                                   |
| -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| UI       | None. Read the logs in the VictoriaLogs UI at `https://victoria-logs.${DOMAINNAME}/select/vmui/` (Forward Auth)                                                                                                                                                                                                                                                                 |
| Ports    | `127.0.0.1:5514/tcp` on `vector-syslog`, loopback only, for TrueNAS syslog. Nothing on the LAN can reach it                                                                                                                                                                                                                                                                     |
| DNS      | No record. Gatus reaches the monitor routers through Traefik's monitoring IP with a `Host: vector.${DOMAINNAME}`, `Host: vector-journal.${DOMAINNAME}` or `Host: vector-syslog.${DOMAINNAME}` header                                                                                                                                                                            |
| Homepage | No tile                                                                                                                                                                                                                                                                                                                                                                         |
| Gatus    | `GET /health` (Vector API on `:8686`) through routers `vector-monitor`, `vector-journal-monitor` and `vector-syslog-monitor` on the `monitoring` entrypoint; alerts by email and the custom provider. The static endpoint `TrueNAS syslog - freshness` checks that TrueNAS still sends syslog, through VictoriaMetrics; see [TrueNAS Syslog Pipeline](#truenas-syslog-pipeline) |

Example queries in the VictoriaLogs UI:

```text
{host="svlnas", job="docker", compose_service="dozzle"}
{host="svlnas", job="journal", identifier="dccd"}
{host="svlnas", job="journal"} unit:="ssh.service"
{job="truenas", identifier="MIDDLEWARE"} level:err
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"}
{job="truenas", identifier="APP_LIFECYCLE"}
```

## Architecture

```mermaid
flowchart TD
    Init["vector-init: check DOMAINNAME, prepare ./data/vector, ./data/vector-journal and ./data/vector-syslog"] -->|completed successfully| Vector["vector :8686"]
    Init -->|completed successfully| Journal["vector-journal :8686"]
    Init -->|completed successfully| Syslog["vector-syslog :8686, :5514"]
    Proxy["vector-docker-proxy (read-only socket)"] -->|healthy| Vector
    Host["host journal, read-only"] --> Journal
    TrueNAS["TrueNAS syslog-ng"] -->|"TCP 127.0.0.1:5514"| Syslog
    Traefik["Traefik monitoring entrypoint"] -->|"GET /health"| Vector
    Traefik -->|"GET /health"| Journal
    Traefik -->|"GET /health"| Syslog
    VMA["vmagent"] -->|"scrape :9598"| Syslog
    Vector -->|"Elasticsearch bulk API"| VL["victoria-logs :9428"]
    Journal -->|"Elasticsearch bulk API"| VL
    Syslog -->|"Elasticsearch bulk API"| VL
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container             | Image                                                 | Role                                                                                                                                                                                                                      |
| --------------------- | ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `vector`              | `dhi.io/vector:0.64.0-debian13`                       | Docker Hardened Image (multi-arch index, `linux/amd64` and `linux/arm64`); runs as `3146:3146`; reads Docker logs through the proxy and pushes them to `victoria-logs:9428`                                               |
| `vector-docker-proxy` | `docker.io/linuxserver/socket-proxy:version-3.4.9-r0` | Read-only Docker API on the internal `vector-backend` network; same digest as `alloy-docker-proxy`                                                                                                                        |
| `vector-init`         | `docker.io/library/busybox:1.38.0`                    | One-shot, `network_mode: none`, only `CHOWN`. Fails when `DOMAINNAME` is empty, `GENERATE` or `CHANGE_ME`, then creates `./data/vector`, `./data/vector-journal` and `./data/vector-syslog` as `3146:3146`                |
| `vector-journal`      | `docker.io/timberio/vector:0.64.0-debian`             | Upstream Debian image (multi-arch index) with `journalctl`; runs as `3146:3146` with the supplementary group `102` (`systemd-journal` on svlnas); reads the host journal read-only and pushes it to `victoria-logs:9428`  |
| `vector-syslog`       | `dhi.io/vector:0.64.0-debian13`                       | Same image and digest as `vector`; runs as `3146:3146`; receives TrueNAS remote syslog on `127.0.0.1:5514/tcp` and pushes the kept lines to `victoria-logs:9428`; serves the freshness counter on `:9598` (not published) |

`vector`, `vector-journal`, `vector-syslog` and `vector-init` set
`no-new-privileges`, `cap_drop: ALL`, a read-only root filesystem, a memory
limit and `pids_limit: 100`. `vector`, `vector-journal` and `vector-syslog`
add a `/tmp` tmpfs. `vector` sets `hostname: vector` (see
[Own Logs](#own-logs)), `vector-journal` sets `hostname: vector-journal` and
`vector-syslog` sets `hostname: vector-syslog`. `vector-init` mounts only
`./data` and never touches `./config`.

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

The Docker health check on `vector` and `vector-syslog` is disabled: the DHI
image has no shell. dccd treats a running container without a health check as
healthy, and Gatus probes `/health` instead. The proxy keeps its `wget` health
check, and `vector` waits for it.

`vector-journal` has a real Docker health check. The upstream image has bash
but no curl or wget, so the check opens a connection to the API on
`127.0.0.1:8686` with bash's `/dev/tcp`, sends `GET /health` and expects
`"ok":true`. Gatus also probes its `/health`.

| Container             | Memory limit                        |
| --------------------- | ----------------------------------- |
| `vector`              | `${VECTOR_MEM_LIMIT:-256m}`         |
| `vector-docker-proxy` | `${SOCKET_PROXY_MEM_LIMIT:-50m}`    |
| `vector-init`         | `64m`                               |
| `vector-journal`      | `${VECTOR_JOURNAL_MEM_LIMIT:-256m}` |
| `vector-syslog`       | `${VECTOR_SYSLOG_MEM_LIMIT:-128m}`  |

### Networks

| Network            | Members                                                                                     | Access                                                                                                                            |
| ------------------ | ------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `vector-backend`   | `vector`, `vector-docker-proxy`                                                             | Internal IPv4-only bridge owned by this stack; the only path to the Docker API                                                    |
| `vector-frontend`  | `vector`, `vector-journal`, `vector-syslog`, Traefik                                        | IPv4-only bridge owned by this stack; monitoring only, no UI router                                                               |
| `victoria-backend` | `victoria-metrics`, `victoria-logs`, `vmagent`, `vector`, `vector-journal`, `vector-syslog` | Internal network owned by the [Victoria](victoria.md) stack; Vector's push path and vmagent's scrape path to `vector-syslog:9598` |
| None               | `vector-init`                                                                               | `network_mode: none`                                                                                                              |

`vector`, `vector-journal` and `vector-syslog` join `victoria-backend` as an
external network. dccd retries Vector after the Victoria stack when the
network does not exist yet. `vector-journal` and `vector-syslog` do not join
`vector-backend`, so they have no path to the Docker API. `vector-syslog`
publishes `127.0.0.1:5514/tcp`, the only published port in the app, on
loopback only. `scripts/image-exposure.sh` ignores loopback ports, so the
exposure tier is unchanged. Its freshness exporter on `:9598` is not
published: only members of `victoria-backend` and `vector-frontend` can reach
it, and it serves one tagless counter. See the
[Vector network and access model](../ARCHITECTURE.md#vector-network-and-access-model).

### Volumes

| Host path               | Container path                                                  | Mode       | Owner                                     |
| ----------------------- | --------------------------------------------------------------- | ---------- | ----------------------------------------- |
| `./config`              | `/etc/vector` in `vector`, `vector-journal` and `vector-syslog` | Read-only  | Git                                       |
| `./data`                | `/data` in `vector-init`                                        | Read-write | Root                                      |
| `./data/vector`         | `/var/lib/vector` in `vector`                                   | Read-write | `3146:3146`                               |
| `./data/vector-journal` | `/var/lib/vector` in `vector-journal`                           | Read-write | `3146:3146`                               |
| `./data/vector-syslog`  | `/var/lib/vector` in `vector-syslog`                            | Read-write | `3146:3146`                               |
| `/etc/machine-id`       | `/etc/machine-id` in `vector-journal`                           | Read-only  | Host                                      |
| `/var/log/journal`      | `/var/log/journal` in `vector-journal`                          | Read-only  | Host; files `0640` `root:systemd-journal` |

`./data/vector-journal` holds the journal reader's cursor checkpoint and the
sink's disk buffer. `./data/vector-syslog` holds only the sink's disk buffer.
`vector-syslog` mounts neither the journal nor the Docker socket.

## Pipeline and Filters

`config/vector.yaml` defines the Docker log pipeline, which runs in `vector`.
The labels, the opt-out drop and the warehouse drop match Alloy's Docker
pipeline. The journal pipeline in `config/journal.yaml` runs in
`vector-journal`; see [Journal Pipeline](#journal-pipeline). The TrueNAS
syslog pipeline in `config/syslog.yaml` runs in `vector-syslog`; see
[TrueNAS Syslog Pipeline](#truenas-syslog-pipeline).

```mermaid
flowchart LR
    Proxy["vector-docker-proxy"] --> Src["docker (docker_logs)"]
    Src --> Shape["docker_shape (remap)"]
    Shape --> Filter["docker_filter"]
    Filter --> Dedupe["docker_dedupe (dedupe)"]
    Dedupe --> Out["docker_out (remap)"]
    Out --> Sink["victorialogs (elasticsearch)"]
    Sink --> VL["victoria-logs :9428"]
```

| Component       | Type            | What it does                                                                                                                                                                                                       |
| --------------- | --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `docker`        | `docker_logs`   | Reads container logs from `http://vector-docker-proxy:2375`; `retry_backoff_secs: 60` (see below)                                                                                                                  |
| `docker_shape`  | `remap`         | Sets `host` from `HOSTNAME_OVERRIDE` (`svlnas`), `job=docker`, `container`, `compose_project` and `compose_service`; adds the internal `dedupe_key`; removes the raw label map, `container_name` and `source_type` |
| `docker_filter` | `filter`        | Applies the drops in the next table                                                                                                                                                                                |
| `docker_dedupe` | `dedupe`        | Drops a line whose `dedupe_key` was seen in the last 20 minutes; cache of 200,000 keys (see [Replays After Stream Errors](#replays-after-stream-errors))                                                           |
| `docker_out`    | `remap`         | Removes the internal `opt_out` and `dedupe_key` fields, so neither is shipped                                                                                                                                      |
| `victorialogs`  | `elasticsearch` | Bulk API v8 to `http://victoria-logs:9428/insert/elasticsearch/`; stream fields `host,job,container,compose_project,compose_service`; gzip; 256 MiB disk buffer that blocks when full                              |

Other `docker_logs` fields, such as `container_id`, `image` and `stream`, stay
on each record as regular fields.

| Drop                                             | Reason                                                                                                                                                                                                              |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Containers labelled `alloy.logs=false`           | They log with Docker's `none` driver; `tests/alloy/logging.bats` requires the label on every such service                                                                                                           |
| Compose project `ix-warehouse` or `warehouse`    | PostgreSQL can quote row values, and agents read VictoriaLogs (owner decision 2026-12-21). `ix-warehouse-docs` and similar names are kept                                                                           |
| Lines more than 15 minutes old                   | A replay after a log stream error; see [Replays After Stream Errors](#replays-after-stream-errors)                                                                                                                  |
| Vector's own error for a `none`-driver container | Docker's "does not support reading" (once per container start) and Podman's "'none' log driver" (once a minute per such container; see below). Only lines from the `vector` container; other Vector errors are kept |

The sink's own health check is disabled. The disk buffer keeps events that
Vector has already collected across a VictoriaLogs outage or a Vector
restart; 256 MiB is Vector's minimum disk buffer size.

### Own Logs

`docker_logs` skips the container whose ID starts with Vector's hostname.
Docker's default hostname is the container ID, which hid Vector's own logs,
including sink errors. `vector` therefore sets `hostname: vector`. A podman
test on 2026-12-21 confirmed that Vector's own lines now reach VictoriaLogs.

### Retry Backoff

Pocket ID and TREK use Docker's `none` logging driver, which has no log reader.
`docker_logs` cannot skip them by label before it tries to tail them.

- **Docker** answers with HTTP 501 "configured logging driver does not
    support reading". Vector treats that as permanent: it logs the error once
    per container start and does not retry.
- **Podman** answers with HTTP 500 "this container is using the 'none' log
    driver". Vector retries it. With the default 2-second retry, Vector called
    the proxy about 120 times a minute for each such container (measured in
    podman). With `retry_backoff_secs: 60` it made 2 log requests in 2
    minutes.

The backoff also delays re-tailing a container after a proxy restart or an
idle cut. Lines that the container writes during that wait are still
collected: the next tail re-reads the container, and the
[replay defences](#replays-after-stream-errors) keep each line once. Across
Vector restarts nothing is replayed; see
[Restarts and Gaps](#restarts-and-gaps). Name-based `exclude_containers` was
rejected: it matches name prefixes, so `trek` would also exclude
`trek-export`.

### Replays After Stream Errors

After any Docker log stream error, Vector 0.64's `docker_logs` re-reads that
container from Vector's own start time, not from the last line it shipped.
Without a defence, every line the container wrote since Vector started is
shipped again. In the v0.64.0 source (`src/sources/docker_logs/mod.rs`),
`EventStreamBuilder::start` builds a new `ContainerLogInfo` from
`core.now_timestamp` after a stream error and drops `last_log`. As of
2026-12-21 the behaviour is unchanged on upstream master, and no upstream
issue exists yet.

Two triggers break a log stream:

- **Socket proxy restart:** every open log stream fails.
- **Idle timeout:** the socket proxy's HAProxy closes a log stream that has
    been idle for its timeout (default 10 minutes). This is the more common
    trigger: a quiet container would be re-read every 10 minutes.

Measured on 2026-12-21 in podman:

- Restarting only the proxy 20 seconds after Vector started produced 63
    lines, of which 44 were unique: every line from before the restart was
    shipped again.
- With a 1-minute HAProxy timeout, a quiet container's 3 lines were replayed
    after every idle cut.

Three defences remove the replay:

- **15-minute age window:** `docker_filter` drops lines more than 900
    seconds old. `docker_logs` reads only from Vector's own start time, so an
    older line can only be a replay. Normal lines arrive within seconds, and
    lines written during the 60-second retry wait are younger than 15 minutes
    and are kept.
- **20-minute dedupe:** `docker_shape` sets `dedupe_key` to a base64
    SHA-512/256 hash of the container ID, the line's nanosecond Docker
    timestamp, the stream and the message. `docker_dedupe` drops a line whose
    key it has seen in the last 20 minutes (`max_age_ms: 1200000`), longer
    than the age window plus the retry wait. Its cache of 200,000 keys holds
    20 minutes at about 165 lines a second, above the about 115 lines a second
    implied by the 2 GB/day upper estimate. `docker_out` removes the key, so
    it is never shipped.
- **One-day proxy idle timeout:** `vector-docker-proxy` sets
    `TIMEOUT_CLIENT=1440` and `TIMEOUT_SERVER=1440` (minutes), so quiet
    containers are not re-read every 10 minutes. The pipeline drops the
    replay either way.

**Trade-off:** the sink's 256 MiB disk buffer blocks when full. If it fills
during a long VictoriaLogs outage (roughly 3 hours at the 2 GB/day upper
estimate) and the source stalls for more than 15 minutes, the lines read late
are older than the age window and are dropped. The dedupe cache is also
bounded: a burst of more than 200,000 lines within 20 minutes evicts keys
early, so a replay right after such a burst can ship some lines twice.

`tests/vector/e2e/replay.bats` proves the fix. It runs the real pipeline,
with the sink swapped for stdout, against the real socket proxy image. It
restarts the proxy and uses a 1-minute HAProxy timeout to force an idle cut.
It checks that Vector re-watched the log streams after the restart and the
quiet container again after the idle cut, then that every line is shipped
exactly once with no gaps. With `docker_dedupe` bypassed, it fails on duplicated lines; without
the short timeout, the idle-cut check fails. See [Tests](#tests).

### Journal Pipeline

`config/journal.yaml` runs in `vector-journal` and ships the svlnas systemd
journal. It replaces Alloy's svlnas `loki.source.journal`, which shipped no
svlnas journal data (see [Why](#why)).

```mermaid
flowchart LR
    Host["host journal, read-only"] --> Src["journal (journald)"]
    Src --> Shape["journal_shape (remap)"]
    Shape --> Filter["journal_filter"]
    Filter --> Sink["victorialogs (elasticsearch)"]
    Sink --> VL["victoria-logs :9428"]
```

| Component        | Type            | What it does                                                                                                                                                               |
| ---------------- | --------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `journal`        | `journald`      | Runs the image's `journalctl` on `/var/log/journal`; `current_boot_only: true`, `since_now: true` (see below)                                                              |
| `journal_shape`  | `remap`         | Sets the fields in the next table; replaces each complete sudo `runenv` and `submitenv` JSON array with `"<redacted>"`; keeps only those fields, `message` and `timestamp` |
| `journal_filter` | `filter`        | Applies the drops below                                                                                                                                                    |
| `victorialogs`   | `elasticsearch` | Bulk API v8 to `http://victoria-logs:9428/insert/elasticsearch/`; stream fields `host,job,identifier`; gzip; 256 MiB disk buffer that blocks when full                     |

| Field        | Value                                                                                                                                            |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| `host`       | `HOSTNAME_OVERRIDE` (`svlnas`)                                                                                                                   |
| `job`        | `journal`                                                                                                                                        |
| `unit`       | `_SYSTEMD_UNIT` only; left out when the entry has none (kernel, some syslog senders). Cron-run `logger -t dccd` lines get `unit=session-N.scope` |
| `identifier` | `SYSLOG_IDENTIFIER`, the syslog tag; left out when absent. Cron-run `logger -t dccd` lines get `identifier=dccd`                                 |
| `transport`  | `_TRANSPORT`                                                                                                                                     |
| `level`      | From `PRIORITY` (`emerg` to `debug`; `info` when missing)                                                                                        |
| `pid`        | `_PID`                                                                                                                                           |

`journal_filter` drops, in this order:

| Drop                                                                                                       | Reason                                                                                                         |
| ---------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| sudo audit records (`identifier=sudo`)                                                                     | They carry each command's argv                                                                                 |
| Any line whose `runenv` or `submitenv` is still not a string                                               | Fails closed when the redaction did not match, for example on a truncated array                                |
| `dccd` lines with a secret-looking assignment                                                              | A name containing `PASSWORD`, `PASSPHRASE`, `SECRET`, `TOKEN` or `API_KEY`, followed by `=` (case-insensitive) |
| SQL clients (`psql`, `pg_dump`, `pg_dumpall`, `pg_restore`) and every `docker` or `podman` `exec` or `run` | Warehouse privacy (owner decision 2026-12-21); the same regexes as Alloy's `cloud_filter`                      |
| PAM session open and close from `CRON` and `systemd-logind`                                                | High-volume noise without operational value                                                                    |
| Lines older than 167 hours                                                                                 | As Alloy did                                                                                                   |

**Start position.** `since_now: true` makes the first start, without a
checkpoint, begin at now instead of reading the whole boot. Later starts
resume after the cursor checkpointed in `./data/vector-journal`.
`current_boot_only: true` reads only the running boot; older boots stay in
the host journal. Do not add `--since` to `extra_args`: `journalctl` rejects
`--since` next to `--after-cursor`. The runtime test found this: the reader
stopped after a restart.

**Differences from Alloy's journal pipeline:**

- `job=journal` instead of `job=integrations/node_exporter`. Alloy used that
    job to match Grafana Cloud's "Linux Server" dashboard; there is no such
    dashboard to match here.
- The extra drop of `dccd` lines with a secret-looking assignment.
- Alloy applies the SQL and exec drops in `cloud_filter`, on the way to
    Grafana Cloud; Vector applies them in `journal_filter`.

Alloy still runs its journal pipeline on svlazext; see [Alloy](alloy.md).

### TrueNAS Syslog Pipeline

`config/syslog.yaml` runs in `vector-syslog` and ships the TrueNAS
middleware and audit logs, which never reach the systemd journal.

**Why.** TrueNAS SCALE 25.10's middleware writes its log lines to a
syslog-ng unix socket (`/var/run/syslog-ng/middleware.sock`). syslog-ng
writes them to `/var/log/middlewared.log`, `app_lifecycle.log`,
`app_migrations.log`, `docker_image.log`, `zettarepl.log`, `failover.log`,
`netdata_api.log` and `truenas_connect.log`, and writes audit events to the
SQLite audit databases in `/audit`. None of this is in the journal, so
`vector-journal` never sees it. TrueNAS's remote syslog forwards it. Sources,
checked 2026-12-22:
[`logger.py`](https://github.com/truenas/middleware/blob/TS-25.10.0/src/middlewared/middlewared/logger.py),
[`syslog-ng.conf.mako`](https://github.com/truenas/middleware/blob/TS-25.10.0/src/middlewared/middlewared/etc_files/syslog-ng/syslog-ng.conf.mako)
and
[`conf.d/tnfilters.conf.mako`](https://github.com/truenas/middleware/blob/TS-25.10.0/src/middlewared/middlewared/etc_files/syslog-ng/conf.d/tnfilters.conf.mako).

**Why Vector, not VictoriaLogs' syslog listener.** VictoriaLogs v1.56 has a
native `-syslog.listenAddr.tcp` listener, but it cannot drop or redact lines.
TrueNAS's remote stream always includes syslog-ng's `system()` source, which
is the whole journal again. With **Include Audit Logs** it also carries sudo
JSON records with `runenv`. Vector applies the same drops as
`vector-journal`. A source in the existing `vector` container was rejected
too: that container sits on `vector-backend`, next to the Docker API proxy.

```mermaid
flowchart LR
    TrueNAS["TrueNAS syslog-ng"] -->|"TCP 127.0.0.1:5514"| Src["truenas (syslog)"]
    Src --> Shape["truenas_shape (remap)"]
    Shape --> Filter["truenas_filter"]
    Filter --> Sink["victorialogs (elasticsearch)"]
    Sink --> VL["victoria-logs :9428"]
    Src --> Count["truenas_received (log_to_metric)"]
    Count --> Exp["freshness (prometheus_exporter :9598)"]
    Shape --> RejF["truenas_audit_rejects (filter)"]
    RejF --> Rej["truenas_audit_rejected (log_to_metric)"]
    Rej --> Exp
    VMA["vmagent"] -->|"scrape"| Exp
```

| Component                | Type                  | What it does                                                                                                                                                                                                                                                                                                                                                                                              |
| ------------------------ | --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `truenas`                | `syslog`              | `mode: tcp` on `0.0.0.0:5514`, `connection_limit: 4`. Reads syslog-ng's `syslog()` driver output: RFC 5424 with octet-counted framing over TCP (`ip-protocol(6)`). Compose publishes the port on `127.0.0.1` only                                                                                                                                                                                         |
| `truenas_shape`          | `remap`               | Sets the fields in the next table; replaces each complete `runenv` and `submitenv` JSON array with `"<redacted>"`, like `journal_shape`; redacts secret-named JSON keys and `credentials_data` (see below); keeps only those fields, `message` and `timestamp`. Turns audit records into allowlisted `audit_*` fields and a summary message, or marks them rejected (see [Audit records](#audit-records)) |
| `truenas_filter`         | `filter`              | Keeps only TrueNAS's own programs, then applies the drops below                                                                                                                                                                                                                                                                                                                                           |
| `truenas_received`       | `log_to_metric`       | Counts every line from `truenas`, before `truenas_filter`, in one counter `truenas_syslog_received_lines_total` with no tags                                                                                                                                                                                                                                                                              |
| `truenas_audit_rejects`  | `filter`              | Passes only the audit records `truenas_shape` rejected. `log_to_metric` treats a missing field as an error, so normal lines must not reach the counter                                                                                                                                                                                                                                                    |
| `truenas_audit_rejected` | `log_to_metric`       | Counts the audit records `truenas_shape` rejected, in one counter `truenas_syslog_audit_rejected_total` with no tags. The series appears with the first rejected record                                                                                                                                                                                                                                   |
| `freshness`              | `prometheus_exporter` | Serves only those two counters on `0.0.0.0:9598`, with `flush_period_secs: 0` so the counters never expire and restart between lines. Not published; vmagent scrapes it over `victoria-backend`                                                                                                                                                                                                           |
| `victorialogs`           | `elasticsearch`       | Bulk API v8 to `http://victoria-logs:9428/insert/elasticsearch/`; stream fields `host,job,identifier`; gzip; 256 MiB disk buffer with `when_full: block`, so a full buffer blocks the TCP reads and syslog-ng queues                                                                                                                                                                                      |

| Field        | Value                                                                                                                                                                                                         |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `host`       | `HOSTNAME_OVERRIDE` (`svlnas`)                                                                                                                                                                                |
| `job`        | `truenas`                                                                                                                                                                                                     |
| `identifier` | The syslog tag (`appname`) as sent, not lowercased, for example `MIDDLEWARE` or `TNAUDIT_MIDDLEWARE`. Syslog carries no systemd unit, so there is no `unit` field                                             |
| `level`      | Journal-style severity keyword (`emerg` to `debug`). The syslog decoder's `emergency`, `critical`, `error` and `warn` become `emerg`, `crit`, `err` and `warning`; anything missing or unknown becomes `info` |
| `facility`   | The syslog facility                                                                                                                                                                                           |
| `pid`        | The syslog `procid`                                                                                                                                                                                           |

The other fields of the syslog source, such as `hostname`, `source_ip`,
`msgid` and `version`, are dropped.

`truenas_filter` applies these rules in this order:

| Rule                                                                                                                                                                                        | Reason                                                                                                                                                                                                                                                                                                               |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Keep only `identifier` in `APP_LIFECYCLE`, `APP_MIGRATION`, `DOCKER_IMAGE`, `FAILOVER`, `MIDDLEWARE`, `NETDATA_API`, `TNAUDIT_MIDDLEWARE`, `TNAUDIT_SMB`, `TRUENAS_CONNECT` and `ZETTAREPL` | Every other program in the stream is the journal again, which `vector-journal` already ships                                                                                                                                                                                                                         |
| `sudo` and `TNAUDIT_SYSTEM` (Linux auditd, STIG mode) are never kept                                                                                                                        | Both can carry command lines                                                                                                                                                                                                                                                                                         |
| Drop any audit record that `truenas_shape` rejected                                                                                                                                         | Fails closed: a `TNAUDIT_MIDDLEWARE` or `TNAUDIT_SMB` line that does not parse or validate is never stored, not even its raw text. `truenas_audit_rejected` counts it                                                                                                                                                |
| Drop any line whose `runenv` or `submitenv` is still not a string                                                                                                                           | Fails closed when the redaction did not match, for example on a truncated array                                                                                                                                                                                                                                      |
| Drop any line where a secret-named JSON key or `credentials_data` still holds anything but `"<redacted>"`, `null` or `"********"`                                                           | Fails closed when the redaction did not match, for example an object or array under a key named `secrets`. Member names are matched whole and escape-aware, so an escaped quote inside a name cannot end it early, and each encoding is checked on its own copy so a safe pair in one cannot hide a key in the other |
| Drop any line with a `\u` escape of a printable ASCII character (`\u0020` to `\u007e`)                                                                                                      | TrueNAS's `json.dumps` never writes one, and it could spell a secret name such as `pass\u0077ord`. Fails closed in both encodings; non-ASCII escapes such as `\u00e9` are kept                                                                                                                                       |
| Drop any line with a secret-looking assignment                                                                                                                                              | A name containing `PASSWORD`, `PASSPHRASE`, `SECRET`, `TOKEN` or `API_KEY`, followed by `=` (case-insensitive). Applies to every program, not only `dccd` as in `journal_filter`                                                                                                                                     |
| Drop SQL clients (`psql`, `pg_dump`, `pg_dumpall`, `pg_restore`) and every `docker` or `podman` `exec` or `run`                                                                             | Warehouse privacy (owner decision 2026-12-21); the same regexes as `journal_filter`                                                                                                                                                                                                                                  |

There is no age limit.

#### Audit Records

For `TNAUDIT_MIDDLEWARE` and `TNAUDIT_SMB`, an allowlist is the control, not
the regexes in the filter ([#1646](https://github.com/DevSecNinja/truenas-apps/issues/1646)).
Both programs write `@cee:{"TNAUDIT": {...}}`, with `svc_data` and
`event_data` as JSON strings inside the JSON: middlewared's
[`main.py`](https://github.com/truenas/middleware/blob/TS-25.10.0/src/middlewared/middlewared/main.py)
and Samba's
[`vfs_truenas_audit_utils.c`](https://github.com/truenas/samba/blob/TS-25.10.0/source3/modules/vfs_truenas_audit_utils.c)
and
[`auth_log.c`](https://github.com/truenas/samba/blob/TS-25.10.0/auth/auth_log.c),
checked 2026-12-22. `truenas_shape` parses the record and both nested
strings with `parse_json` and keeps only these fields. Empty or missing
values are left out.

| Field               | From                                                                                                                                                                                                                  | Validation                                                     |
| ------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------- |
| `audit_service`     | `svc`                                                                                                                                                                                                                 | `MIDDLEWARE` for `TNAUDIT_MIDDLEWARE`, `SMB` for `TNAUDIT_SMB` |
| `audit_event`       | `event`, for example `METHOD_CALL`, `AUTHENTICATION` or `CONNECT`                                                                                                                                                     | Upper-case letters and `_`                                     |
| `audit_method`      | `event_data.method`, for `METHOD_CALL` only                                                                                                                                                                           | Letters, digits, `_` and `.`; required for `METHOD_CALL`       |
| `audit_user`        | `user`                                                                                                                                                                                                                | A string, cut at 256 characters                                |
| `audit_address`     | `addr`                                                                                                                                                                                                                | A string, cut at 128 characters                                |
| `audit_success`     | `success`                                                                                                                                                                                                             | A boolean                                                      |
| `audit_protocol`    | `svc_data.protocol` (middleware: `WEBSOCKET` or `REST`)                                                                                                                                                               | Upper-case letters                                             |
| `audit_credentials` | The credential type only: `svc_data.credentials.credentials`; for an `AUTHENTICATION` event, the attempted `event_data.credentials.credentials` wins, so a failed API-key login on a password session stays `API_KEY` | Upper-case letters, digits and `_`, for example `API_KEY`      |
| `audit_session`     | `sess`                                                                                                                                                                                                                | A string, cut at 128 characters                                |
| `audit_time`        | `time`, TrueNAS's own timestamp                                                                                                                                                                                       | A string, cut at 64 characters                                 |

`_msg` becomes a summary of those fields, for example
`METHOD_CALL auth.generate_token by truenas_admin from 192.0.2.4 (success)`.
The stream fields stay `host,job,identifier`; the `audit_*` fields are
regular fields.

Never stored: the raw record, `aid`, the rest of `svc_data` (the origin with
its port, the SMB share name and session GUID) and the rest of `event_data`
(method `params`, `description`, which TrueNAS builds from the params,
`credentials_data`, login error texts, and SMB file names, hosts and
`unix_token`). A record fails when it does not start with `@cee:`, when the
record, `svc_data` or `event_data` is not a JSON object, or when a field does
not validate. `truenas_filter` then drops it and `truenas_audit_rejected`
counts it; nothing of it reaches VictoriaLogs.

`audit_user` is TrueNAS's own `user` field. For middleware it is the session
identity, not the account a login attempt targeted: `main.py` takes it from
`audit_username_from_session`, which gives `.UNAUTHENTICATED` when there is
no session and `.UNKNOWN` or `.TRUENAS_NODE` for other session types
([`audit.py`](https://github.com/truenas/middleware/blob/TS-25.10.0/src/middlewared/middlewared/utils/audit.py)).
The attempted username is in `credentials_data`, which is never stored. To
investigate failed logins, use `audit_address`, `audit_credentials` and the
time, not `audit_user`.

LogsQL examples:

```text
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_event:="AUTHENTICATION" audit_success:=false
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_method:="auth.generate_token"
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_credentials:="API_KEY" | stats by (audit_user, audit_address) count()
{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_user:="truenas_admin" | stats by (audit_method) count()
{job="truenas", identifier="TNAUDIT_SMB"} audit_event:="CONNECT" | stats by (audit_user) count()
```

In VMUI, `truenas_syslog_audit_rejected_total` has no series until the first
rejected record. An increase means TrueNAS sent a record the allowlist does
not accept, for example after a release changed the format; check
[Upgrade Notes](#upgrade-notes).

**Include Audit Logs.** The owner decides in the TrueNAS UI. With the
allowlist in place, the method parameters of each middleware call are no
longer stored.

**Secret-named JSON keys.** When TrueNAS rejects an API-key login, it logs
an `AUTHENTICATION` audit event whose `credentials_data` holds the full key
as presented (`plugins/auth/login.py`, "Invalid API key"). TrueNAS masks
Secret-typed method params itself, but not this. `truenas_shape` therefore
replaces `credentials_data` wholesale (one nesting level; string values may
contain braces), and the value of every key whose name contains `password`,
`passphrase`, `secret`, `token`, `api_key` or `private_key`, punctuation such
as `client-secret` or `db.password` included (strings, numbers and
booleans), with
`"<redacted>"`. Audit records carry `event_data` and `svc_data` as JSON
strings inside the JSON, so each rule has a plain and an escaped form.
Tracked in [#1641](https://github.com/DevSecNinja/truenas-apps/issues/1641).
Audit records no longer depend on this redaction: the
[allowlist](#audit-records) never stores `event_data` or `svc_data`. The
redaction stays as defense in depth for the other programs.

**nginx.** TrueNAS 25.10.0 does not forward its nginx log files through
syslog-ng. `TNAUDIT_MIDDLEWARE` `AUTHENTICATION` events cover web UI logins.

**Freshness.** `docker_vector-syslog` only checks the Vector API, not whether
TrueNAS still sends (#1638). `truenas_received` counts lines before
`truenas_filter`, so the journal part of the stream keeps the counter moving.
The exporter holds no log content and no tags. vmagent scrapes it as job
`vector-syslog`. The static Gatus endpoint `TrueNAS syslog - freshness`
queries `sum(increase(truenas_syslog_received_lines_total[30m]))` every
5 minutes through the `victoria-metrics-query-monitor` router (see
[Victoria](victoria.md#read-only-path-allowlist)) and expects a result above
0. It fails when no line arrived for 30 minutes or the series is missing.
With the default failure threshold of 5, the alert follows about 25 minutes
after the window empties. A TCP check on `5514` is not possible: the port is
published on `127.0.0.1` only, and Gatus has no network path to
`vector-syslog`. The freshness check covers the listener end to end.

### Restarts and Gaps

The three pipelines behave differently across restarts.

**Docker logs.** `docker_logs` starts each tail at Vector's own start time
and keeps its positions in memory only. It does not persist checkpoints. Logs
that containers write while Vector is stopped are never collected.

- **Measured:** on 2026-12-21 in podman, Vector was stopped for 20 seconds
    while an app logged one line per second. Exactly those 21 lines (26 to
    46) never arrived; every line before and after did.
- **Vector redeploy:** loses a few seconds of logs.
- **Host reboot:** loses what containers log before Vector is up.
- **Mitigation:** Docker keeps the source logs on the host (`docker logs`,
    Dozzle). Alloy no longer ships svlnas container logs to Grafana Cloud.

**Accepted gap.** Accepted by the owner on 2026-12-21 (19:14): "1606 accepted
that Vector misses container logs written when its down."

**Journal.** The `journald` source keeps a cursor checkpoint in
`./data/vector-journal`, so `vector-journal` resumes after the last entry it
read. Within one boot there is no restart gap for the journal. The sink has
`acknowledgements` enabled, so the checkpoint moves only after a batch is in
the disk buffer; a crash or OOM cannot skip entries that were still in
memory.

- **Measured:** on 2026-12-21 in podman, a marker logged while
    `vector-journal` was stopped arrived exactly once after it started again.
- **Host reboot:** `current_boot_only` reads only the running boot. Entries
    from the previous boot that `vector-journal` had not read before the
    reboot are not shipped. The host journal keeps them; read them on svlnas
    with `journalctl -b -1`.
- **Lost checkpoint:** without `./data/vector-journal`, the next start
    begins at now, so lines logged while it was down are skipped. The host
    journal still has them.

**TrueNAS syslog.** syslog-ng has no disk buffer for the remote destination.
While `vector-syslog` is down, syslog-ng queues lines in memory and
reconnects (`time-reopen`, 60 seconds by default). Lines beyond its memory
queue are lost. The source files in `/var/log` and the audit database
(**System → Audit**) keep them. This was not measured on svlnas.

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. It holds one value.

| Variable     | Source                       | Purpose                                                                                                                                                                                            |
| ------------ | ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DOMAINNAME` | User-supplied (shared value) | Host name in the `vector-monitor`, `vector-journal-monitor` and `vector-syslog-monitor` router rules and the Gatus `Host` headers. `vector-init` fails when it is empty, `GENERATE` or `CHANGE_ME` |

The owner set the value on 2026-12-21; it is committed encrypted. To change it
later, edit it from a worktree on a Windows workstation with the PowerShell
DotfilesHelpers module, then commit the encrypted file signed:

```powershell
mise install
Invoke-SopsOp -File services/vector/secret.sops.env -Variable DOMAINNAME
```

Never commit the value in plaintext.

## Persistent State

| Host path               | Container path                        | Classification          | Coverage                                   |
| ----------------------- | ------------------------------------- | ----------------------- | ------------------------------------------ |
| `./data/vector`         | `/var/lib/vector` in `vector`         | **Regeneratable cache** | vm-pool 3-layer; host verification pending |
| `./data/vector-journal` | `/var/lib/vector` in `vector-journal` | **Regeneratable cache** | vm-pool 3-layer; host verification pending |
| `./data/vector-syslog`  | `/var/lib/vector` in `vector-syslog`  | **Regeneratable cache** | vm-pool 3-layer; host verification pending |

`./data/vector` holds only the sink's disk buffer. `docker_logs` keeps no
checkpoints there (see [Restarts and Gaps](#restarts-and-gaps)). Losing the
directory drops only events still waiting in the buffer; Docker keeps the
source logs. `./data/vector-journal` holds the journal cursor checkpoint and
the sink's disk buffer. Losing it makes the next start begin at now, so lines
logged while `vector-journal` was down are skipped; the host journal still
has them. `./data/vector-syslog` holds only the sink's disk buffer. Losing it
drops lines still buffered; the TrueNAS log files and audit database keep
them. There is no database and no backup sidecar. `./config` is
Git-tracked and mounted read-only. The stack has no `./backups`. The paths
are also listed in the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

## Upstream Dependency Maintenance

Reviewed **2026-12-21** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image                                                 | Flag            | Confidence | HIGH/CRITICAL                                                       | Decision                                                                                           |
| ----------------------------------------------------- | --------------- | ---------- | ------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| `dhi.io/vector:0.64.0-debian13`                       | well maintained | medium     | Trivy: none. Docker Scout: 24 HIGH, none fixable (no fixed version) | Approved under the [soak waiver](#soak-waiver); used by `vector` and `vector-syslog` (same digest) |
| `docker.io/timberio/vector:0.64.0-debian`             | well maintained | medium     | Trivy: 5 fixable HIGH in 3 CVEs (Debian base), no CRITICAL          | Approved under the [accepted exception](#accepted-exception) and the [soak waiver](#soak-waiver)   |
| `docker.io/library/busybox:1.38.0`                    | n/a             | n/a        | n/a                                                                 | Reused; shared pin, see [BusyBox Init](#busybox-init)                                              |
| `docker.io/linuxserver/socket-proxy:version-3.4.9-r0` | n/a             | n/a        | n/a                                                                 | Reused; see [Socket Proxy](#socket-proxy)                                                          |

### Vector

- **Artifact:**
    `dhi.io/vector:0.64.0-debian13@sha256:ca9125009683649bc4a7bef9f3eeef202b9432aa9f5b6b4c3bfa23d286225120`,
    a manifest list for `linux/amd64` and `linux/arm64`. The amd64 manifest
    is
    `sha256:0eb2176c8516e709d3bbec925f63015bebd306afad4c1d6d62cc86f757a20fd1`.
    Its `com.docker.dhi.created` label dates the build to 2026-12-16 02:16Z.
- **Source:** a [Docker Hardened Image](https://hub.docker.com/hardened-images/catalog)
    of Vector, licensed MPL-2.0. DHI publishes an SBOM and SLSA provenance
    attestations for it. The catalog's package inventory lists 31 packages:
    the Debian 13 base (`base-files`, `ca-certificates`, glibc) and the
    `vector` package.
- **Release cadence:** Vector releases about every two weeks: 0.60 on
    2026-10-19 to 0.64 on 2026-12-14. The next release, 0.65.0, is expected
    around 2026-12-28. Renovate proposes it after its 14-day soak.
- **Published policies:**
    [SECURITY.md](https://github.com/vectordotdev/vector/blob/master/SECURITY.md)
    describes the vulnerability reporting process, signed commits, protected
    branches and required reviews.
- **Dependency tracking:**
    [Dependabot](https://github.com/vectordotdev/vector/blob/master/.github/dependabot.yml)
    runs monthly for `cargo`, `docker` and `github-actions`.
    [`cargo deny`](https://github.com/vectordotdev/vector/blob/master/.github/workflows/deny.yml)
    checks dependencies against RustSec advisories daily at 05:00 UTC and on
    pull requests, configured in `deny.toml`.
- **Effective delivery:** the fixes merged after the v0.64.0 release
    (2026-12-14) have not reached this artifact. They explain why Docker Scout
    marks its HIGH findings as "Awaiting upstream fix". Recent merged
    dependency fixes in `vectordotdev/vector`:
    - [#27463](https://github.com/vectordotdev/vector/pull/27463),
        2026-12-07: VRL bump.
    - [#27547](https://github.com/vectordotdev/vector/pull/27547),
        2026-12-11: VRL SHA.
    - [#27592](https://github.com/vectordotdev/vector/pull/27592),
        2026-12-17: Quinn lockfile.
    - [#27616](https://github.com/vectordotdev/vector/pull/27616),
        2026-12-18: legacy zstd 0.13.4.
    - [#27621](https://github.com/vectordotdev/vector/pull/27621),
        2026-12-21: OpenID Connect for Pulsar.
- **Trivy:** Trivy 0.77.0 on 2026-12-21, during the collector spike, scanned
    the amd64 build: 0 HIGH/CRITICAL.
- **Docker Scout:** the DHI catalog lists 0 critical, 24 high, 13 medium and
    5 low findings. All 24 HIGH findings are in the `vector` package itself.
    They are Rust dependency advisories, such as CVE-2026-123587 and
    CVE-2026-123605, and all are marked "Awaiting upstream fix". No fixed
    version exists, so none is fixable today. The repository gate blocks only
    fixable HIGH/CRITICAL findings.
- **Gaps:** the arm64 build was not scanned, because this environment has no
    dhi.io login. svlnas is amd64. svlazext (arm64) does not use this image
    until a later change, which must scan arm64 first. Recheck the Scout
    findings when a Vector release fixes them.
- **Flag:** **well maintained**, confidence **medium**: arm64 is unscanned,
    and the Scout HIGH findings await an upstream release.
- **Decision:** **approved** under the owner's
    [soak waiver](#soak-waiver) for this exact digest. No HIGH/CRITICAL
    finding is fixable.
- **Containers:** `vector` and `vector-syslog` run this exact digest.
    `vector-syslog` (#1630) added no new image, soak or exception.

### Upstream Debian Image

`vector-journal` uses the upstream image because the DHI image has no
`journalctl`, which the `journald` source runs.

- **Artifact:**
    `docker.io/timberio/vector:0.64.0-debian@sha256:7082f74b3b403057f75fdde4233a61e91c665b3c94106cd1792b86c2a5042a63`,
    a multi-arch index. The `linux/amd64` manifest is
    `sha256:505ae9239405e3ce0b0016671cc6dd5b488a69c18addc98339f352903942992c`.
    Debian 13.8 base with systemd 257 `journalctl`, built 2026-12-14.
- **Source:** the Vector project's own image on Docker Hub
    (`timberio/vector`), the same Vector release as the DHI image. The
    release cadence, published policies, dependency tracking and effective
    delivery under [Vector](#vector) apply unchanged.
- **Debian base:** fixed Debian packages reach this image only when upstream
    rebuilds it. The next upstream image (Vector 0.65, expected around
    2026-12-28) ships the fixed packages for the findings below, and Renovate
    bumps the digest.
- **Trivy:** on 2026-12-21, for `linux/amd64`: 5 fixable HIGH findings in 3
    CVEs, all in the Debian base, and no CRITICAL. With the
    `.trivyignore.yaml` entries, Trivy reports 0 HIGH/CRITICAL for this
    digest.
- **Alternative rejected:** the older, soaked upstream `0.63.0-debian` has 12
    fixable HIGH findings against 5 here.
- **Gaps:** only `linux/amd64` was scanned. svlnas is amd64.
- **Flag:** **well maintained** (the same upstream project as
    [Vector](#vector)), confidence **medium**: the Debian base lags until the
    next upstream rebuild.
- **Decision:** **approved** under the
    [accepted exception](#accepted-exception) below and the owner's
    [soak waiver](#soak-waiver) for this exact digest.

#### Accepted Exception

The owner approved the exception in chat on 2026-12-21 at 18:10, verbatim:

> "Agreed on vector!"

That answered: "Vector for logs? 'Yes' also approves the narrow exception for
the upstream Vector image that reads the journal." The agent proposed the
exception. The approval fields record the owner's chat decision; an agent
filled them in at the owner's direction.

```text
Status:            ACCEPTED BY OWNER 2026-12-21 (chat decision)
Image:             docker.io/timberio/vector:0.64.0-debian@sha256:7082f74b3b403057f75fdde4233a61e91c665b3c94106cd1792b86c2a5042a63
                   (linux/amd64 sha256:505ae9239405e3ce0b0016671cc6dd5b488a69c18addc98339f352903942992c),
                   as vector-journal only
Covers:            all 5 fixable HIGH findings in 3 CVEs (no CRITICAL), Trivy 2026-12-21, linux/amd64,
                   as 3 entries in .trivyignore.yaml: glibc CVE-2026-136270 (libc6, libc-bin),
                   zstd CVE-2026-124851 (libzstd1), shadow CVE-2026-150246 (login.defs, passwd)
Scope:             each entry pinned through purls to the exact Debian 13.8 package versions, so a
                   rebuilt image or a new finding is reported again
Compensating:      svlnas only, no published port; UID 3146, read-only root, cap_drop ALL,
                   no-new-privileges, 256m memory, 100 PIDs; journal and machine-id mounted read-only;
                   output only to the local VictoriaLogs over the internal victoria-backend network
Impact:            glibc: privilege escalation through a setuid program; zstd: disclosure of up to
                   64 KiB of a buffer; shadow: usermod prefix symlink race to root
Exposure:          isolated (scripts/image-exposure.sh); no client router or published port, only the
                   Gatus health check router on the internal monitoring entrypoint
Reachability:      glibc and shadow: not reachable (no setuid program or account tool runs; setuid bits
                   are inert under no-new-privileges). zstd: very low (the only zstd input is the host
                   journal, written by journald as root)
Exploitation:      Not in CISA KEV; EPSS 0.00238 glibc, 0.00711 zstd, 0.00469 shadow (2026-12-21)
                   (KEV catalog 2026.12.18)
Likelihood:        low; isolated tier, not reachable or very low reachability
Risk:              low for all three CVEs
Expiry:            2027-03-21 or the next upstream image, whichever is first
Approved by:       owner (chat decision, recorded by agent)
Approval date:     2026-12-21
Review date:
```

| CVE             | Packages                                                       | Impact                                                                 | Likelihood here                                                                                                                |
| --------------- | -------------------------------------------------------------- | ---------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| CVE-2026-124851 | `libzstd1` 1.5.7+dfsg-1; fixed in 1.5.7+dfsg-1+deb13u1         | Crafted zstd data discloses up to 64 KiB of a buffer                   | Very low. The only zstd input is the host journal, written by journald as root; the output goes only to the local VictoriaLogs |
| CVE-2026-136270 | `libc6`, `libc-bin` 2.41-12+deb13u5; fixed in 2.41-12+deb13u6  | glibc passes `OUTPUT_CHARSET` to setuid programs: privilege escalation | Not reachable. No setuid program runs, and `no-new-privileges` makes setuid bits inert                                         |
| CVE-2026-150246 | `login.defs`, `passwd` 1:4.17.4-2; fixed in 1:4.17.5-0+deb13u1 | `usermod` prefix symlink race: root                                    | Not reachable. No account management runs; UID 3146, read-only root                                                            |

The entries expire on 2027-03-21. Trivy then reports the findings again;
re-scan, then renew or drop each entry. Remediation stays upstream, per the
[adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership):
the next upstream image rebuild ships the fixed packages, and Renovate bumps
the digest.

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
0.64.x, built 2026-12-16, so the normal soak would end on 2026-12-30. The
upstream Debian digest for `vector-journal` was built 2026-12-14, so its soak
would end on 2026-12-28. The older, soaked upstream `0.63.0-debian` was
rejected: it has 12 fixable HIGH findings against 5 in this digest.

The owner granted a one-time waiver on **2026-12-21 at 18:24**: "Exception to
approve Vector logs for now. We can also take a 14 day old image btw." It
covers exactly these two digests:

```text
dhi.io/vector:0.64.0-debian13@sha256:ca9125009683649bc4a7bef9f3eeef202b9432aa9f5b6b4c3bfa23d286225120
docker.io/timberio/vector:0.64.0-debian@sha256:7082f74b3b403057f75fdde4233a61e91c665b3c94106cd1792b86c2a5042a63
```

The waiver does not relax the vulnerability gate and does not apply to later
digests. It covers each digest, not a container: `vector-syslog` runs the
waived DHI digest and needs no separate waiver. Later Renovate updates soak
for the normal 14 days.

## Tests

| Test                                    | What it checks                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| --------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `tests/vector/config.bats`              | Offline static checks, 11 tests: hardening (only `vector-syslog` publishes a port, and only on loopback), digest-pinned images (`vector-syslog` on the same digest as `vector`), the UID from `truenas-apps.json`, only the proxy sees the Docker socket (read-only, `POST=0`), `vector-journal` (its mounts, the `systemd-journal` group, a real health check, its config and the `vector-init` chown of all three data directories), `vector-syslog` (only its config and buffer, its networks, the syslog source, the program allowlist without `sudo` or `TNAUDIT_SYSTEM`, and its sink), the freshness exporter (one tagless counter fed from the source before the filter, served on `0.0.0.0:9598`, not published, with expiry disabled (`flush_period_secs: 0`), and scraped by the vmagent job `vector-syslog` over `victoria-backend`), the audit allowlist (only `TNAUDIT_MIDDLEWARE` and `TNAUDIT_SMB` parsed with `parse_json`, nothing merged wholesale, rejected records dropped, passed through the `truenas_audit_rejects` filter and counted by a tagless `truenas_audit_rejected` counter that the exporter also serves), networks, replays deduplicated before the sink (with the proxy timeouts) and the Gatus monitors of `vector`, `vector-journal` and `vector-syslog`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `tests/vector/e2e/helpers.bash`         | Shared by the E2E tests: the pinned test image `VECTOR_TEST_IMAGE` and the opt-in check                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| `tests/vector/e2e/pipeline.bats`        | Opt-in E2E: runs `vector test` with the unit tests below against all three pipelines and expects every case to pass: 14 for `config/vector.yaml`, 11 for `config/journal.yaml` and 45 for `config/syslog.yaml`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `tests/vector/e2e/replay.bats`          | Opt-in E2E: runs the real pipeline (sink swapped for stdout) against the real socket proxy image, restarts the proxy and uses a 1-minute HAProxy timeout to force an idle cut, checks that Vector re-watched the streams after the restart and the quiet container again after the idle cut, then checks that every line is shipped exactly once with no gaps. Fails on duplicated lines when `docker_dedupe` is bypassed                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `tests/vector/docker.vector-test.yaml`  | Vector's own unit tests, 14 cases: labels, the opt-out label, both warehouse project names, the 15-minute replay window and the retry-gap keep, the dedupe key, the Docker and Podman `none`-driver errors as separate cases, the `none`-driver wording from another container (kept) and other Vector errors (kept)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| `tests/vector/journal.vector-test.yaml` | Vector's own unit tests for the journal pipeline, 11 cases: `unit` and `identifier` for `dccd`, `stdout` and `CRON` lines, both left out when absent, the sudo drop, `runenv` and `submitenv` redaction under another tag, the fail-closed truncated array, the `dccd` secret drop, SQL clients and `docker`/`podman` `exec` or `run`, PAM session noise and the 167-hour limit. With the filter forced to `true`, the 6 drop tests fail                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `tests/vector/syslog.vector-test.yaml`  | Vector's own unit tests for the TrueNAS syslog pipeline, 45 cases, because `vector test` passes a condition when any output event matches it: the labels and dropped fields; a middleware and an SMB audit record reduced to the allowlisted `audit_*` fields and a summary message (no params, description, `aid`, origin port, share name, session GUID, host or `unix_token`); an "Invalid API key" `AUTHENTICATION` record keeps only the credential type, never the key, `credentials_data` or the error text; one rejection case per allowlist check, each changing one field of a base record that a positive case shows is accepted (a truncated record, no `@cee:` prefix, `svc_data` or `event_data` that is not JSON or not an object, a `svc` that does not match the program, an event name, method, credential type or protocol with other characters, a non-boolean `success`, and an object or number as `user`, `addr`, `sess` or `time`), all dropped, and a rejected record counted while a normal line and an accepted record never reach the reject filter; a failed API-key login on a password session keeps the attempted `API_KEY` type; app lifecycle and zettarepl lines kept, with the `info` fallback; the decoder's `emergency`, `critical` and `warn` severities mapped to `emerg`, `crit` and `warning`; the journal part of the stream dropped (`sshd`, `dccd`, `kernel`, no program); `sudo` and `TNAUDIT_SYSTEM` dropped; `runenv` and `submitenv` redaction; a truncated `runenv` fails closed; a secret assignment, an SQL client and `docker exec` dropped; secret-named JSON keys redacted in a session's nested `credentials_data`, nested `event_data` params (escaped quotes in values), a plain JSON line, a `}` inside a `credentials_data` value and key names with punctuation (`client-secret`, `db.password`, `X-Auth-Token`); an object under a secret-named key fails closed, as do an object and an array under a key with an escaped quote in its name, in plain JSON and in nested `event_data`; an escaped safe pair inside a plain member name and a `\u0077`-style escape (plain, inside `event_data` and in the outer string) fail closed, while a non-ASCII escape such as `\u00e9` is kept. The redaction cases run as `MIDDLEWARE` lines, where the regexes remain the control. With `truenas_filter` forced to `true`, the 25 drop cases fail; without the secret-name redaction, the 5 redaction cases fail; with every audit record accepted, the 17 rejection and counter cases fail. Replacing any single allowlist check with `true` fails exactly its own rejection case. The parse-error checks are the exception: a value that does not parse is null, so the object checks and the `svc` check reject it too |
| `tests/alloy/logging.bats`              | Also checks that Alloy drops every svlnas Docker target after setting the `host` label                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |

The `vector-tests` pre-commit hook runs `config.bats`. `pipeline.bats` and
`replay.bats` run on GitHub Actions in the existing E2E job, whose test
directories include `tests/vector/e2e`, or locally with `VECTOR_E2E=1`. They
need docker or podman and pull the public upstream image
`docker.io/timberio/vector:0.64.0-distroless-libc`, the same Vector release as
the deployed image. They never pull the DHI image, so they need no dhi.io
login. `replay.bats` also pulls the socket-proxy and busybox images pinned in
`compose.yaml`.

A runtime test with podman on 2026-12-21 ran Vector 0.64.0 as UID 3146 with a
read-only root and `cap_drop: ALL`, the pinned socket proxy with these flags,
and VictoriaLogs v1.56.0. Application lines arrived with the five stream
fields. Warehouse containers and `alloy.logs=false` containers sent 0 lines.
`/health` returned 200.

A second runtime test on 2026-12-21 ran `vector-journal` in rootful podman in
the podman machine, against the machine's real zstd-compressed journal, as
UID 3146 with the `systemd-journal` group, a read-only root and
`cap_drop: ALL`, with VictoriaLogs v1.56.0:

- The Docker health check passed.
- A `logger -t dccd` marker arrived once, with `unit=dccd` and
    `level=notice`. The tag has since moved to `identifier=dccd`, and `unit`
    now holds the systemd unit.
- A secret assignment line and a `docker exec ... psql` line were dropped.
- A marker logged while `vector-journal` was stopped arrived exactly once
    after it started again (see [Restarts and Gaps](#restarts-and-gaps)).
- Vector logged no warnings.

A third runtime test on 2026-12-22 ran the TrueNAS syslog pipeline in
rootless podman. Vector 0.64.0 (upstream `distroless-libc`, the same release
as the DHI image) ran as UID 3146 with a read-only root and `cap_drop: ALL`,
with the port published on `127.0.0.1:5514`, next to VictoriaLogs v1.56.0. A
real syslog-ng 4.8.3 on the host network sent to it with TrueNAS's exact
destination stanza,
`syslog("127.0.0.1" port(5514) ip-protocol(6) transport(tcp))`:

- `MIDDLEWARE` and `TNAUDIT_MIDDLEWARE` lines arrived as the streams
    one stream per program with `host="svlnas"` and `job="truenas"`. The
    stream field was called `app` then; it is `identifier` now.
- The `sshd` and `sudo` lines were dropped.
- A `runenv` array arrived as `"<redacted>"`.

A fourth runtime test on 2026-12-22 in podman checked the freshness signal.
After 3 TCP lines, the Vector 0.64.0 pipeline exposed
`truenas_syslog_received_lines_total 3`. VictoriaMetrics v1.159.0 returned
`"18"` for a rising counter, `"0"` for a flat counter with 60 minutes of
history, and an empty result for a missing series.

## Grafana Cloud

After this change, Grafana Cloud no longer receives svlnas logs. Alloy on
svlnas drops every Docker target and no longer reads the journal, so svlnas
Docker container logs and the svlnas journal reach only the local
VictoriaLogs. svlazext keeps Alloy and Grafana Cloud for its Docker logs and
its journal. svlnas metrics already go to the local VictoriaMetrics since
[#1559](https://github.com/DevSecNinja/truenas-apps/issues/1559); since
[#1612](https://github.com/DevSecNinja/truenas-apps/issues/1612)
[vmagent](vmagent.md) scrapes them instead of Alloy.

Query svlnas logs in the VictoriaLogs UI at
`https://victoria-logs.${DOMAINNAME}/select/vmui/`, for example
`{host="svlnas", job="docker", compose_service="dozzle"}` or
`{host="svlnas", job="journal", identifier="dccd"}`.

## Rollout After Merge

### First Rollout

`DOMAINNAME` is already set (see [Secrets](#secrets)). On `svlnas`, the
aliases must already be sourced from `/mnt/vm-pool/apps/scripts/aliases.sh`.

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

4. Run the final deployment:

    ```sh
    dccd-all
    ```

    The new Custom App created `vector-frontend`. `dccd-all` then redeploys
    Traefik so it attaches to that network, and deploys VictoriaLogs on
    `victoria-backend` alongside Vector. It runs in the normal order, with the
    backup freshness check, as in the brand-new Custom App rollout linked
    below.

5. First-run checks:
    - Gatus shows `docker_vector` healthy.
    - In the VictoriaLogs UI, `{host="svlnas", job="docker"}` returns recent
        container lines.
    - `{compose_project=~"ix-warehouse|warehouse"}` returns nothing.
    - `{host="svlnas", container="vector"}` returns Vector's own lines.
    - Grafana Cloud still receives `{host="svlnas", job="docker"}` from Alloy.

See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and the [Vector dataset](../INFRASTRUCTURE.md#vector-dataset).

### Journal Change

The journal change (#1609) needs no new Custom App, account or dataset:
`vector-journal` runs in the existing `vector` app as UID 3146, and
`vector-init` creates `./data/vector-journal`.

**Prerequisite:** the [first rollout](#first-rollout) is done and Vector
delivers Docker logs: `{host="svlnas", job="docker"}` shows fresh lines in
the VictoriaLogs UI. This change stops Alloy's svlnas Docker tail. Merged
before Vector runs, it would leave svlnas container logs only in Docker on
the host until the first rollout is done. The journal has no such risk:
Alloy's svlnas journal reader is already stalled.

The next scheduled DCCD run deploys the change. Post-deploy checks:

- Gatus shows `docker_vector-journal` healthy.
- In the VictoriaLogs UI, `{host="svlnas", job="journal", identifier="dccd"}`
    shows recent dccd lines.
- `{host="svlnas", job="journal"} psql` returns nothing.
- Grafana Cloud no longer receives `{host="svlnas"}` logs, while
    `{host="svlazext"}` logs (Docker and journal) continue.

### TrueNAS Syslog Change

The TrueNAS syslog change (#1630) needs no new Custom App, account, dataset,
network, subnet or DNS record. `vector-syslog` runs in the existing `vector`
app as UID 3146, and `vector-init` creates `./data/vector-syslog`. Adding
members to existing networks is not a network config change, so no DCCD pause
is needed. The freshness check (#1638) changes no network either: vmagent
and `vector-syslog` already share `victoria-backend`.

1. The next scheduled DCCD run deploys `vector-syslog`.
2. On svlnas, check the port binding and the TrueNAS version:

    ```sh
    sudo docker port vector-syslog
    cat /etc/version
    ```

    The first command must show only `5514/tcp -> 127.0.0.1:5514`. The second must show
    `25.10.x`; on another release, check the program allowlist first (see
    [Upgrade Notes](#upgrade-notes)).
3. In the TrueNAS UI, open **System → Advanced Settings → Syslog →
    Configure** and set:

    | Setting              | Value                                                                                                                                                                                  |
    | -------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
    | Syslog Level         | `Info`                                                                                                                                                                                 |
    | Syslog Server        | `127.0.0.1:5514`                                                                                                                                                                       |
    | Syslog Transport     | `TCP`                                                                                                                                                                                  |
    | Include Audit Logs   | The owner's choice. Turning it on adds `TNAUDIT_MIDDLEWARE` and `TNAUDIT_SMB` (see the audit warning in [TrueNAS Syslog Pipeline](#truenas-syslog-pipeline)). `sudo` is always dropped |
    | Use FQDN for Logging | Off                                                                                                                                                                                    |

    Saving the form logs middleware lines and, when audit logs are included,
    a `TNAUDIT_MIDDLEWARE` `system.advanced.update` event.
4. Post-deploy checks:
    - Gatus shows `docker_vector-syslog` healthy.
    - Gatus shows `TrueNAS syslog - freshness` healthy.
    - In the VictoriaLogs UI, `{host="svlnas", job="truenas"} _time:15m`
        returns lines.
    - When audit logs are included,
        `{job="truenas", identifier="TNAUDIT_MIDDLEWARE"}` shows the syslog form
        save.
    - `{job="truenas", identifier="sudo"}` returns nothing.
    - `{job="truenas"} runenv` returns nothing except `<redacted>` values.
5. After 48 hours, check the volume per program:

    ```text
    _time:1d {job="truenas"} | stats by (identifier) count() rows, sum_len(_msg) bytes
    ```

**Rollback:** clear the **Syslog Server** field in TrueNAS.

### Audit Allowlist Change

The audit allowlist (#1646) changes only `config/syslog.yaml`: no network,
port, account, secret or DNS record, so no DCCD pause is needed.

1. The next scheduled DCCD run deploys it.
2. With **Include Audit Logs** still off, check that Gatus shows
    `TrueNAS syslog - freshness` healthy.
3. The owner decides whether to tick **Include Audit Logs** in **System →
    Advanced Settings → Syslog → Configure**. Saving the form logs a
    `system.advanced.update` call. When it is ticked:
    - `{job="truenas", identifier="TNAUDIT_MIDDLEWARE"} audit_method:="system.advanced.update"`
        returns the save, with a summary `_msg`.
    - `{job="truenas"} _time:15m "@cee:"` returns nothing. Raw records
        stored before this change stay until the 30-day retention removes
        them.
    - In VMUI, `truenas_syslog_audit_rejected_total` has no series, or does
        not rise.

## Roadmap

<!-- dprint-ignore -->
!!! note "Partly implemented"
    Items 1 to 3 are done; item 3 is this change. Items 4 to 6 are planned
    follow-up changes and are not part of this stack yet.

1. **svlnas journal (done, #1609):** the journal moved from Alloy to
    `vector-journal`, with the upstream `timberio/vector` Debian image and
    `journalctl`. The SQL and exec privacy drops moved with it (owner
    decision 2026-12-21, 17:11), and Alloy's svlnas Docker tail was dropped
    in the same change. See [Journal Pipeline](#journal-pipeline).
2. **Metrics (done, #1612):** svlnas metrics moved from Alloy to
    [vmagent](vmagent.md) and node_exporter.
3. **TrueNAS syslog (done, #1630):** `vector-syslog` receives TrueNAS's
    remote syslog on loopback and ships the middleware and audit logs that
    bypass the journal. See [TrueNAS Syslog Pipeline](#truenas-syslog-pipeline).
4. **UniFi syslog (next, [#1631](https://github.com/DevSecNinja/truenas-apps/issues/1631)):**
    UniFi syslog over UDP into `vector-syslog`.
5. **svlazext:** replace Alloy there with Vector and the same alternatives.
6. **Retire Alloy** once nothing depends on it.

## Upgrade Notes

- **Image updates:** every new tag or digest needs a fresh exact-artifact
    review and the normal 14-day soak before it merges. The
    [soak waiver](#soak-waiver) covers only the two current digests.
- **Journal image:** keep `vector-journal` on the same Vector release as
    `vector`. Its `.trivyignore.yaml` entries are pinned to the current
    Debian 13.8 package versions; drop them once a new digest ships the fixed
    packages. Do not add `--since` to the journal source's `extra_args` (see
    [Journal Pipeline](#journal-pipeline)).
- **Syslog image:** keep `vector-syslog` on the same digest as `vector`;
    `config.bats` checks it.
- **TrueNAS upgrades:** the program allowlist in `truenas_filter` must follow
    `ALL_LOG_FILES` in TrueNAS's `middlewared/logger.py`. After a TrueNAS
    upgrade, compare the two and update the allowlist and
    `tests/vector/syslog.vector-test.yaml` when a program was added or
    renamed.
- **Test image:** keep `VECTOR_TEST_IMAGE` in `tests/vector/e2e/helpers.bash`
    on the same Vector release as the deployed DHI image.
- **`none` logging driver:** a new service with `logging.driver: none` needs
    the `alloy.logs=false` label. `tests/alloy/logging.bats` enforces it, and
    Vector drops the service's error line.
- **Retry backoff:** keep `retry_backoff_secs: 60`. Docker does not retry
    `none`-driver containers, but Podman does, once per backoff. The backoff
    is also the wait before re-tailing after a proxy restart or idle cut, and
    the dedupe window must stay longer than the age window plus this wait
    (`config.bats` checks it). See [Retry Backoff](#retry-backoff) and
    [Replays After Stream Errors](#replays-after-stream-errors).
- **Replay defences:** revisit the dedupe cache (200,000 keys) and the
    15-minute age window if svlnas log volume grows well beyond about 165
    lines a second. If upstream fixes the replay, simplify the defences.
