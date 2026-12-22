# Warehouse

Personal data warehouse: a single PostgreSQL 18 database, `warehouse`, with one
schema per export source. TripIt travel history is the first source and
Untappd beer check-ins the next; more sources follow later. Data is queried
read-only, from the owner's workstation through a Postgres MCP server and
through dashboards.

**Status:** foundation layer only, pending first deployment. This change adds
the database, its backup, and its metrics. Loaders, read-only roles, and the
workstation route are follow-up changes listed under [Roadmap](#roadmap).

## Why

- Keep personal export history (trips, check-ins) in one queryable place
    instead of scattered export files.
- Query across sources with plain SQL, for example trips joined with
    check-ins by date and location.
- Keep the data local, encrypted at rest in backups, and reachable only
    through explicitly reviewed read-only paths.

## Compose Files

- `services/warehouse/compose.yaml`: init, database, backup, and exporter.
- `services/warehouse/config/initdb/10-warehouse-roles.sql`: first-init role
    bootstrap.
- `services/warehouse/config/postgres/pg_hba.conf`: client authentication.
- `services/warehouse/secret.sops.env`: encrypted secrets.
- `services/_bootstrap/compose.yaml`: owns the internal `warehouse-backend`
    network.
- `services/vmagent/compose.yaml` and `services/vmagent/config/scrape.yml`: the
    `postgres_warehouse` scrape over `warehouse-backend`.

## Access

| Surface       | Configuration                                                                        |
| ------------- | ------------------------------------------------------------------------------------ |
| Web UI        | None; the stack has no web interface                                                 |
| Database port | Not published; `warehouse-db:5432` is reachable only on internal `warehouse-backend` |
| Traefik       | No router; no DNS record, Homepage tile, or Gatus endpoint                           |
| Metrics       | vmagent scrapes `warehouse-db-exporter:9187` as job `postgres_warehouse`             |

[vmagent](vmagent.md) joins `warehouse-backend` to scrape the exporter, with
the same job and `instance=warehouse-db` label Alloy used. It can therefore reach
`warehouse-db:5432` at the network level, but it holds no warehouse
credentials. Workstation access is a later change; see [Roadmap](#roadmap).

## Architecture

```mermaid
flowchart TD
    Init["warehouse-init: validate secrets, prepare ./data/postgres"] -->|completed successfully| DB["warehouse-db: healthy as role warehouse"]
    DB -->|healthy| Backup["warehouse-db-backup: one-shot pg_dump"]
    DB -->|healthy| Exporter["warehouse-db-exporter: role dw_exporter"]
    vmagent["vmagent: job postgres_warehouse"] -->|":9187"| Exporter
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container               | Image                                                   | Role                                                                                                                                 |
| ----------------------- | ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| `warehouse-db`          | `docker.io/library/postgres:18.7-alpine3.25`            | PostgreSQL database `warehouse`; runs as `70:70`, read-only root, `--data-checksums --auth-host=scram-sha-256`                       |
| `warehouse-db-backup`   | `docker.io/nfrastack/db-backup:4.9.2`                   | One-shot `backup01-now now`; GPG-encrypted, ZSTD-compressed `pg_dump` of `warehouse` as role `warehouse`                             |
| `warehouse-db-exporter` | `quay.io/prometheuscommunity/postgres-exporter:v0.21.1` | `postgres_exporter` as `65534:65534` (nobody), connecting as `dw_exporter`; `--web.disable-exporter-metrics`                         |
| `warehouse-init`        | `docker.io/library/busybox:1.38.0`                      | One-shot, `network_mode: none`; rejects empty, `GENERATE`, or `CHANGE_ME` secrets, then creates `./data/postgres` as `70:70`, `0700` |

`warehouse-init` validates the four secrets before it touches any path, so a
deployment fails closed until the owner generates them. It mounts only
`./data` and never changes `./config`.

The `warehouse-db` health check logs in over TCP as `warehouse`, runs
`SELECT 1`, and requires exactly `1`. A missing role bootstrap therefore fails
the deployment rather than passing a plain `pg_isready` probe.

The exporter image is built `FROM scratch` and has no shell or probe tool. Its
Compose health check is disabled; liveness is monitored through vmagent's
`up{job="postgres_warehouse"}`, the same as Outline.

### Networks

| Network             | Members                                 | Access                                    |
| ------------------- | --------------------------------------- | ----------------------------------------- |
| `warehouse-backend` | Database, backup, exporter, and vmagent | `internal: true`; created by `_bootstrap` |
| None                | `warehouse-init`                        | `network_mode: none`                      |

`_bootstrap` creates `warehouse-backend` as an internal network, the same as
`dawarich-backend`, and both this stack and vmagent declare it
`external: true`. vmagent can therefore join it regardless of deploy order.
vmagent runs on svlnas only, like the warehouse, and Alloy no longer joins the
network on either host. See the [vmagent README](vmagent.md).

### Database Roles

PostgreSQL reads `config/initdb/10-warehouse-roles.sql`, mounted read-only at
`/docker-entrypoint-initdb.d/10-warehouse-roles.sql`. Native psql `\getenv`
reads the role passwords from the container environment; no shell wrapper is
used. The hook runs only when `./data/postgres` is empty, so changing the file
or a password later does not modify existing roles.

| Role          | Attributes                                                                                            | Purpose                                                                       |
| ------------- | ----------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------- |
| `dw_exporter` | `LOGIN`, non-superuser, member of `pg_monitor`, connection limit 3, read-only transactions            | Metrics for `warehouse-db-exporter`                                           |
| `postgres`    | Superuser; password `POSTGRES_ADMIN_PASSWORD`                                                         | Local administration over the container's Unix socket only; rejected over TCP |
| `warehouse`   | `LOGIN`, non-superuser, `CREATEROLE`, `NOCREATEDB`, `NOREPLICATION`, `NOBYPASSRLS`; owns the database | Schema owner, backup source, health check                                     |

`CREATEROLE` lets later migrations create the loader and reader roles without
the superuser. PostgreSQL 16 and later limit a `CREATEROLE` role to managing
the roles it created. The hook revokes database access and `CREATE` on schema
`public` from `PUBLIC`, then grants `CONNECT` only to `dw_exporter`.

### Client Authentication

`warehouse-db` starts with `-c hba_file=/etc/postgresql/pg_hba.conf`, which
points at the read-only `config/postgres/pg_hba.conf`. The image's generated
`pg_hba.conf` in the data directory, which allows every role from any address,
is therefore never used.

| Rule                             | Effect                                                                 |
| -------------------------------- | ---------------------------------------------------------------------- |
| `local all all trust`            | Unix socket inside the container, reachable only through `docker exec` |
| `host all postgres all reject`   | The superuser cannot log in over TCP, including loopback               |
| `host all all all scram-sha-256` | Every other role needs its SCRAM password                              |

No rule names the `replication` database, so replication connections are
refused.

PostgreSQL reads the file only at start or reload. `warehouse-db` therefore
carries `config.watch=config/postgres` and `config.sha256=${CONFIG_HASH:-}`, so
DCCD recreates the container whenever `config/postgres` changes; see
[Config-Change Container Recreation](../ARCHITECTURE.md#config-change-container-recreation).

### Identity and Hardening

| Component               | UID:GID       | Mechanism                                                                                             |
| ----------------------- | ------------- | ----------------------------------------------------------------------------------------------------- |
| `./data/postgres`       | `70:70`       | Created and owned by `warehouse-init`; PostgreSQL image identity                                      |
| `warehouse-db`          | `70:70`       | Direct `user:`                                                                                        |
| `warehouse-db-backup`   | `3139:3139`   | Pre-init creates and checks image-local `warehousebackup`; `DBBACKUP_USER`/`DBBACKUP_GROUP` select it |
| `warehouse-db-exporter` | `65534:65534` | Direct `user:` (nobody)                                                                               |

`3139` is the registry account `svc-app-warehouse`; see
[Warehouse Identity](../INFRASTRUCTURE.md#warehouse-identity). PostgreSQL uses
the image identity `70:70`, which needs no TrueNAS account.

Every container sets `no-new-privileges`, drops all capabilities, and has
memory and PID limits. `warehouse-init`, `warehouse-db`, and
`warehouse-db-exporter` use a read-only root. `warehouse-init` adds only
`CHOWN`, `FOWNER`, and `DAC_OVERRIDE`.

`warehouse-db-backup` uses the same approved one-shot s6 exception as
Paperless-ngx and Open Archiver: a writable root, because nfrastack `/init`
rewrites system configuration, plus `CHOWN`, `DAC_OVERRIDE`, `FOWNER`,
`SETUID`, and `SETGID` for path setup and privilege dropping. It runs once per
deployment and exits.

| Setting         | Default                                        |
| --------------- | ---------------------------------------------- |
| Backup memory   | `${BACKUP_MEM_LIMIT:-512m}`                    |
| Database memory | `${DB_MEM_LIMIT:-512m}`; shared memory `128mb` |
| Exporter memory | `${DB_EXPORTER_MEM_LIMIT:-128m}`               |
| Init memory     | `64m`                                          |

### Image Review

Reviewed **2026-12-13** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).
Each image was scanned at its exact pinned index digest for `linux/amd64`
(the svlnas platform) with Trivy **0.76.0**, vulnerability DB updated
**2026-12-13T13:00:50Z**, scans run around **2026-12-13T22:36Z**. Counts are
raw Trivy entries, not deduplicated findings. Reuse in other stacks is not
treated as clearance.

| Image                                                   | Maintenance flag (confidence) | HIGH/CRITICAL in the exact artifact                                                                                | Decision                                                              |
| ------------------------------------------------------- | ----------------------------- | ------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------- |
| `docker.io/library/busybox:1.38.0`                      | well maintained (high)        | None                                                                                                               | Adopt                                                                 |
| `docker.io/library/postgres:18.7-alpine3.25`            | well maintained (high)        | Alpine 3.25.0 packages: none. Bundled `gosu` Go binary (stdlib 1.24.6): 1 CRITICAL, 25 HIGH                        | Adopt; `gosu` is not executed (below)                                 |
| `docker.io/nfrastack/db-backup:4.9.2`                   | unmaintained tag (high)       | Alpine 3.24.1 packages: 4 CRITICAL, 182 HIGH. Bundled `age`, `influx`, `influxd` Go binaries: 4 CRITICAL, 103 HIGH | **Blocked** pending the [owner exception](#proposed-backup-exception) |
| `quay.io/prometheuscommunity/postgres-exporter:v0.21.1` | well maintained (high)        | None (9 UNKNOWN in the Go binary)                                                                                  | Adopt                                                                 |

Evidence:

- **PostgreSQL:** Docker Official Image, rebuilt by the docker-library
    maintainers for PostgreSQL minor releases and Alpine updates; 18.7 is the
    fixed PostgreSQL release for the 2026 client and server advisories listed
    below. The container starts as `user: "70:70"`, and the upstream entrypoint
    calls `gosu` only when it starts as root, so the flagged `gosu` binary is
    never executed in this stack.
- **postgres-exporter:** Prometheus community project;
    [v0.21.1](https://github.com/prometheus-community/postgres_exporter/releases/tag/v0.21.1)
    (2026-11-18) is the latest release. `FROM scratch`, runs as `nobody`.
- **nfrastack 4.9.2:** upstream fixes only the latest release
    ([SECURITY.md](https://github.com/nfrastack/db-backup/blob/5.0.11/SECURITY.md));
    the current release is
    [5.2.0](https://github.com/nfrastack/db-backup/releases/tag/5.2.0)
    (2026-12-13). Version 5 is not a drop-in replacement for the v4 commands,
    logs and restore workflow that DCCD checks; see the
    [v4 compatibility constraint](../BACKUP.md#v4-compatibility-constraint).
    Pocket ID's backup-only exception does not cover this stack.

Saved scan JSON SHA256: busybox
`253298d5919c03c5c98a6c3dfaf62d485de18fab2e35bbec1ac5f105b5bc9f90`, postgres
`d7b9cb91784ba139f6144f736a2251a9d05e807a4b78f978602724af516297a8`, nfrastack
`0602643602e64122039823893c75ad6615aee133da980eaca07609e496a4611f`,
postgres-exporter
`70e2c913870cb356253598b9e897c18fea56f8eba96db47504c72e0eaa9b9895`.

### Proposed Backup Exception

<!-- dprint-ignore -->
!!! danger "Not approved"
    This is a proposed exception for the owner to accept or reject. Until
    @DevSecNinja approves it, `warehouse-db-backup` is not cleared and the
    [rollout](#rollout-after-merge) must not be executed.

**Exact scope:** `docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412`,
`linux/amd64`, as `warehouse-db-backup` only, with the current Compose:

- Manual one-shot job `01`: `pg_dump` of database `warehouse` as the
    non-superuser owner role over `warehouse-backend`, GPG, ZSTD, SHA1,
    2880-minute retention, output only to `./backups/db-backup:/backup`.
- Network `warehouse-backend` only (internal, no egress), no published ports,
    no Docker socket, no other host paths; only `tz.env` and explicit backup
    variables.
- Root s6 with a writable root filesystem, `no-new-privileges`,
    `cap_drop: ALL`, and only `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`,
    `SETGID`; the image-local `warehousebackup` identity is 3139:3139.

**Applicable findings** (exercised by job `01`):

- `postgresql18-client` and `libpq` **18.6-r0**, 38 HIGH entries each, all
    fixed in **18.7-r0**. Most describe server-side code (PL/Perl, PL/Tcl,
    planner, `dblink`) that the client binaries do not run; the server is
    PostgreSQL 18.7. Two concern `pg_dump` output itself:
    **CVE-2026-116318** (improper constraint quoting) and
    **CVE-2026-116330** (predictable restriction key in the restore script).
    Both need an attacker who can already create database objects in
    `warehouse` and fire only when a dump is restored. Only the `warehouse`
    owner role has DDL rights; future loaders insert rows only.
- `openssl`/`libssl3`/`libcrypto3` **3.5.7-r0**, `krb5-libs` **1.22.2-r1** and
    `musl` **1.2.6-r2** (HIGH, fixed) are loaded by `pg_dump`. The server has
    no TLS or Kerberos configured, so those code paths are not negotiated; the
    musl `regcomp` issue was assessed for Pocket ID's job scripts but was not
    separately verified for the pgsql path.

**Not exercised by job `01`:** `perl` (3 CRITICAL), `brotli-libs` (1 CRITICAL),
`mariadb-*`, `sqlite`, `git`, `python3`, `sudo`, `curl`, and the bundled
`age`/`influx`/`influxd` binaries. This rests on inspection of the job
configuration, not on proof that no path reaches them.

**Mitigations:** least-privilege source role (not the superuser), internal
network without egress, run-and-exit lifecycle, encrypted output, and the
restore procedure restores as the non-superuser owner into a fresh directory.

**Residual risk:** a compromised backup container runs as root with
`DAC_OVERRIDE`, can read the owner password and `DB_ENC_PASSPHRASE`, and can
tamper with backup output. A dump taken after an owner-role compromise could
carry SQL that runs on restore. Encryption does not authenticate the dump.

**Review and exit:** expires **2027-01-13** with no automatic renewal.
Exit requires a maintained v4-compatible artifact, or a validated migration to
a supported release, with an exact-digest scan, a synthetic backup/restore and
DCCD `-B` log compatibility. New relevant findings, a digest change or a
broader scope require a fresh review. No other stack, image, platform or
engine is covered.

**Approval:** _pending; to be recorded by @DevSecNinja with the date and the
approving statement. Agents do not fill in this field._

## Secrets

`secret.sops.env` is decrypted to the ignored `.env` by dccd. All four values
are random and app-owned. The committed file holds the literal sentinel
`GENERATE` for each value, so `warehouse-init` fails the deployment until the
owner generates them.

| Variable                  | Purpose                                          | Passed to                                    |
| ------------------------- | ------------------------------------------------ | -------------------------------------------- |
| `DB_ENC_PASSPHRASE`       | GPG backup encryption                            | Init (validation), backup                    |
| `DW_EXPORTER_PASSWORD`    | `dw_exporter` role; embedded in the exporter DSN | Init (validation), database (hook), exporter |
| `POSTGRES_ADMIN_PASSWORD` | `postgres` superuser                             | Init (validation), database                  |
| `WAREHOUSE_DB_PASSWORD`   | `warehouse` owner role                           | Init (validation), database, backup          |

Generate hexadecimal values; they are URL-safe, which matters because the
exporter DSN embeds `DW_EXPORTER_PASSWORD`. Follow the
[sops-secrets skill](https://github.com/DevSecNinja/truenas-apps/blob/main/.github/skills/sops-secrets/SKILL.md)
for the advance disclosure, identity preflight, and Windows invocation. Choose
one path and never run both against the same file.

PowerShell (native Windows):

```powershell
Import-Module .\scripts\SopsSecrets.psm1 -Force

Add-SopsGeneratedEnvSecret `
    -TargetPath 'services/warehouse/secret.sops.env' `
    -AgeKeyReference 'op://<vault>/<item>/<field>' `
    -GeneratedSecrets ([ordered] @{
        POSTGRES_ADMIN_PASSWORD = 32
        WAREHOUSE_DB_PASSWORD = 32
        DW_EXPORTER_PASSWORD = 32
        DB_ENC_PASSPHRASE = 32
    }) `
    -RequiredVariables @('POSTGRES_ADMIN_PASSWORD', 'WAREHOUSE_DB_PASSWORD', 'DW_EXPORTER_PASSWORD', 'DB_ENC_PASSPHRASE')
```

Bash:

```sh
bash scripts/generate-sops-secrets.sh services/warehouse/secret.sops.env POSTGRES_ADMIN_PASSWORD=32 WAREHOUSE_DB_PASSWORD=32 DW_EXPORTER_PASSWORD=32 DB_ENC_PASSPHRASE=32
bash scripts/validate-sops-secrets.sh services/warehouse/secret.sops.env POSTGRES_ADMIN_PASSWORD WAREHOUSE_DB_PASSWORD DW_EXPORTER_PASSWORD DB_ENC_PASSPHRASE
```

The `op://` reference is a placeholder. Both helpers fill only values that are
exactly `GENERATE` and preserve existing values; rotation is manual. Rotating
a role password also requires `ALTER ROLE` in the database, because the hook
does not run again. Store `DB_ENC_PASSPHRASE` recovery access independently of
the NAS.

## Persistent State

| Host path                                | Container path                                | Classification and recovery                                                                                   |
| ---------------------------------------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup`                    | `/backup` in `warehouse-db-backup`            | GPG-encrypted dumps with SHA1 sidecars; 48-hour local retention                                               |
| `./config/initdb/10-warehouse-roles.sql` | `/docker-entrypoint-initdb.d/...` (read-only) | Git-tracked role bootstrap; never chowned                                                                     |
| `./data/postgres`                        | `/var/lib/postgresql`                         | **Database**; covered by `warehouse-db-backup` and the vm-pool ZFS snapshot, replication, and off-site layers |

The database is the source of truth for history. Raw export files that later
loaders ingest are reproducible only while the owner keeps them, so the
database must be backed up regardless. Storage-layer coverage of the child
dataset is not yet verified on the host.

## Database Backup

| Property               | Configuration                                                                                                              |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| Image                  | Digest-pinned `docker.io/nfrastack/db-backup:4.9.2`                                                                        |
| Execution              | `backup01-now now`; `MODE=MANUAL`, `MANUAL_RUN_FOREVER=FALSE`; internal scheduling, monitoring, and notifications disabled |
| Cadence                | Every DCCD deployment that starts the stack; no in-container timer                                                         |
| Source                 | Database `warehouse` via `pg_dump` as role `warehouse` over `warehouse-backend`                                            |
| Compression / checksum | ZSTD / SHA1 sidecar                                                                                                        |
| Encryption             | GPG using `${DB_ENC_PASSPHRASE}`                                                                                           |
| Retention              | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours)                                                                             |
| Output                 | `./backups/db-backup`                                                                                                      |
| Dependency             | Healthy `warehouse-db`                                                                                                     |
| Acceptance             | `dccd.backup-jobs=01`; the default `dccd-all` freshness check requires exactly one successful job `01`                     |

Actual frequency follows the host dccd cron. The dump covers one database. It
does not carry cluster-wide roles, passwords, or database-level grants such as
`GRANT CONNECT ON DATABASE`. On restore, the first-init hook recreates
`warehouse`, `dw_exporter`, and the exporter's `CONNECT` grant in the empty data
directory. Any reader or loader role added later must be created, and granted
`CONNECT`, by re-runnable migrations before the dump is restored.

Follow [Restore Warehouse](../BACKUP.md#restore-warehouse) to recover a dump.
See [Synthetic Restore Evidence](#synthetic-restore-evidence) for the
2026-12-13 test.

## Synthetic Restore Evidence

On **2026-12-13**, a disposable rootless Podman stack (docker-compose v5.4.0
against the Podman socket) ran this Compose file with synthetic secrets. No
production credentials or data were used.

| Check          | Verified outcome                                                                                                                                                                                                   |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Fail closed    | `warehouse-init` refused a `GENERATE` sentinel                                                                                                                                                                     |
| Client auth    | `postgres` was rejected over the network and over loopback TCP by `pg_hba.conf` and worked over the local socket; `warehouse` authenticated with SCRAM over the network and a wrong password was rejected          |
| Role bootstrap | `warehouse-db` (`postgres:18.7-alpine3.25`, digest `160c9d77…`) initialised; `warehouse` is a non-superuser with `CREATEROLE` that owns the database, and `dw_exporter` is a `pg_monitor` member that cannot write |
| Owner workflow | As `warehouse`, without superuser, created a synthetic `tripit` schema, raw JSONB table, typed view, and reader role                                                                                               |
| Metrics        | `warehouse-db-exporter` reported `pg_up 1` as `dw_exporter`                                                                                                                                                        |
| Backup         | `warehouse-db-backup` exited `0` and wrote `pgsql_warehouse_warehouse-db_<timestamp>.sql.zst.gpg` plus `.sha1`, owned `3139:3139`, mode `0600`                                                                     |
| Artifact       | SHA1 sidecar matched; the dump decrypted with `DB_ENC_PASSPHRASE` and decompressed with ZSTD                                                                                                                       |
| Restore        | Restored as `warehouse` into a freshly initialised data directory; rows, the view, and the table and schema grants were reproduced                                                                                 |

**Finding:** a single-database dump does not carry cluster-wide roles or
database-level grants (`GRANT CONNECT ON DATABASE`). The init hook recreates
`warehouse`, `dw_exporter`, and its `CONNECT` grant. Roles added later must come
from re-runnable migrations, applied after the fresh `warehouse-db` is healthy
and before the dump is restored, followed by their `CONNECT` grants. The
[restore procedure](../BACKUP.md#restore-warehouse) includes this step.

Not exercised: a TrueNAS host deployment, DCCD `-B` backup confirmation, and
the metrics scrape (then by Alloy, now by vmagent).

## Upgrade Notes

- **PostgreSQL minor versions:** Renovate bumps the digest-pinned tag; minor
    releases restart on the same data directory.
- **PostgreSQL major versions:** there is no `pgautoupgrade` one-shot, the
    same as Paperless-ngx. Data is already mounted at the parent
    `/var/lib/postgresql`, as the
    [Postgres 18+ volume layout](../DATABASE-UPGRADES.md#volume-mount-layout-postgres-18)
    requires, so the one-time flat-layout migration does not apply. The
    [routine upgrade](../DATABASE-UPGRADES.md#routine-upgrade-eg-18x-19x) assumes
    an upgrade one-shot; a major bump here needs a reviewed change that adds
    one as that section describes, or a dump and restore through
    [Restore Warehouse](../BACKUP.md#restore-warehouse). Take and verify a fresh
    backup first.
- **Backup image:** keep nfrastack on `4.x`; see the
    [v4 compatibility constraint](../BACKUP.md#v4-compatibility-constraint).
- **Role bootstrap:** editing `10-warehouse-roles.sql` affects only a fresh
    data directory. Apply role changes to an existing database through a
    reviewed, re-runnable migration so a restore can recreate them.

## Rollout After Merge

<!-- dprint-ignore -->
!!! warning "Blocked until the backup exception is approved"
    Do not execute this rollout until @DevSecNinja approves the
    [proposed backup exception](#proposed-backup-exception).

<!-- dprint-ignore -->
!!! warning "Generate the secrets before merging"
    The owner must replace the four `GENERATE` sentinels in `secret.sops.env`
    before merging, using the commands under [Secrets](#secrets). Otherwise
    `warehouse-init` fails the deployment.

On `svlnas`, the aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`.

1. Pull the merged changes and decrypt secrets:

    ```sh
    dccd-app warehouse
    ```

    The first run reports that the TrueNAS app config directory is missing
    and skips the app. This is expected.
2. Create the `warehouse-backend` network that the warehouse and vmagent share:

    ```sh
    dccd-app _bootstrap
    ```

3. Provision the registry-declared account, group, and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh warehouse
    ```

4. In the TrueNAS UI, create a **Custom App named `warehouse`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/warehouse/compose.yaml
    services: {}
    ```

5. Run the full deployment:

    ```sh
    dccd-all
    ```

6. First-run checks:
    - `warehouse-db` is healthy.
    - `warehouse-db-backup` exited `0` and the `dccd-all` backup check confirms
        job `01`.
    - `up{job="postgres_warehouse"}` is `1` in Grafana Cloud.

## Roadmap

<!-- dprint-ignore -->
!!! note "Not yet implemented"
    The items below are planned follow-up changes. None of them is part of
    this stack yet.

1. **Generic loader:** a one-shot that loads export files into raw JSONB
    landing tables plus typed SQL views. The owner copies exports to an SMB
    share backed by the warehouse inbox on the NAS. The loader runs with the
    DCCD backups through the `dccd.backup=oneshot` label. TripIt is the first
    source.
2. **Untappd and marts:** the Untappd source, plus cross-source views in a
    `mart` schema.
3. **Workstation access:** a Traefik TCP route on `:5432` with Postgres
    STARTTLS gated by mTLS (client certificate), allowlisted to LAN and
    WireGuard. A local stdio MCP server (Google MCP Toolbox) on the owner's
    workstation connects as a read-only `dw_mcp` role that can read only the
    typed and `mart` views, never the raw landing tables or private views.
4. **Presentation:** deferred. No dashboard or other off-site path is planned
    yet, so warehouse data does not leave the NAS except through the owner's
    own MCP client.
