# Warehouse

Personal data warehouse: a single PostgreSQL 18 database, `warehouse`, with one
schema per export source. TripIt travel history is the first source, Untappd
beer check-ins the second, and certification records the third; more sources
follow later. Data is queried read-only, from the owner's workstation through
a Postgres MCP server and through dashboards.

**Status:** foundation, loader, Untappd, and certifications layers, pending
first deployment. The foundation layer adds the database, its backup, and its
metrics. The loader layer adds `warehouse-load`, a one-shot that lands export
files from an SMB inbox, with TripIt as the first source. The Untappd layer
adds the `untappd` source and its marts. The certifications layer adds the
`certifications` source and the generic `DROP_KEYS_ANY_DEPTH` option. The
workstation route is a follow-up change listed under [Roadmap](#roadmap).

## Why

- Keep personal export history (trips, check-ins, certifications) in one
    queryable place instead of scattered export files.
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
- `services/warehouse/config/loader/`: the one-shot loader, its SQL, and the
    source definitions.

## Access

| Surface       | Configuration                                                                        |
| ------------- | ------------------------------------------------------------------------------------ |
| Web UI        | None; the stack has no web interface                                                 |
| Database port | Not published; `warehouse-db:5432` is reachable only on internal `warehouse-backend` |
| Traefik       | No router; no DNS record, Homepage tile, or Gatus endpoint                           |
| Metrics       | vmagent scrapes `warehouse-db-exporter:9187` as job `postgres_warehouse`             |
| SMB inbox     | Share `warehouse-inbox`; `warehouse-load` mounts it read-only at `/inbox`            |
| Reader roles  | `dw_mcp` and `dw_bi` exist as `NOLOGIN`; later layers enable their logins            |

[vmagent](vmagent.md) joins `warehouse-backend` to scrape the exporter, with
the same job and `instance=warehouse-db` label Alloy used. It can therefore reach
`warehouse-db:5432` at the network level, but it holds no warehouse
credentials. Workstation access is a later change; see [Roadmap](#roadmap).
Until then no login role can read the warehouse from outside the stack. See
[Inbox Share](#inbox-share) for the SMB setup.

## Architecture

```mermaid
flowchart TD
    Init["warehouse-init: validate secrets, prepare ./data/postgres"] -->|completed successfully| DB["warehouse-db: healthy as role warehouse"]
    DB -->|healthy| Exporter["warehouse-db-exporter: role dw_exporter"]
    DB -->|healthy| Load["warehouse-load: one-shot loader"]
    Inbox["SMB inbox: /mnt/vm-pool/warehouse-inbox"] -->|"read-only /inbox"| Load
    Load -->|completed successfully| Backup["warehouse-db-backup: one-shot pg_dump"]
    vmagent["vmagent: job postgres_warehouse"] -->|":9187"| Exporter
```

`warehouse-db-backup` also requires a healthy `warehouse-db`; the diagram
shows only its later dependency on the loader.

### Services

All image references are digest-pinned in `compose.yaml`.

| Container               | Image                                                   | Role                                                                                                                                 |
| ----------------------- | ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| `warehouse-db`          | `docker.io/library/postgres:18.7-alpine3.25`            | PostgreSQL database `warehouse`; runs as `70:70`, read-only root, `--data-checksums --auth-host=scram-sha-256`                       |
| `warehouse-db-backup`   | `docker.io/nfrastack/db-backup:4.9.2`                   | One-shot `backup01-now now` after a successful load; GPG-encrypted, ZSTD-compressed `pg_dump` of `warehouse` as role `warehouse`     |
| `warehouse-db-exporter` | `quay.io/prometheuscommunity/postgres-exporter:v0.21.1` | `postgres_exporter` as `65534:65534` (nobody), connecting as `dw_exporter`; `--web.disable-exporter-metrics`                         |
| `warehouse-init`        | `docker.io/library/busybox:1.38.0`                      | One-shot, `network_mode: none`; rejects empty, `GENERATE`, or `CHANGE_ME` secrets, then creates `./data/postgres` as `70:70`, `0700` |
| `warehouse-load`        | `docker.io/library/postgres:18.7-alpine3.25`            | One-shot `/loader/load.sh` as `3139:3139`, read-only root; migrations, views, roles, inbox load, assertions; `dccd.backup=oneshot`   |

`warehouse-init` validates the five secrets before it touches any path, so a
deployment fails closed until the owner generates them. It mounts only
`./data` and never changes `./config`.

`warehouse-load` starts once `warehouse-db` is healthy, runs one load, and
exits. `warehouse-db-backup` starts only after `warehouse-load` completes
successfully. See [Loader](#loader) and
[Backup Ordering](#backup-ordering).

The `warehouse-db` health check logs in over TCP as `warehouse`, runs
`SELECT 1`, and requires exactly `1`. A missing role bootstrap therefore fails
the deployment rather than passing a plain `pg_isready` probe.

The exporter image is built `FROM scratch` and has no shell or probe tool. Its
Compose health check is disabled; liveness is monitored through vmagent's
`up{job="postgres_warehouse"}`, the same as Outline.

### Networks

| Network             | Members                                         | Access                                    |
| ------------------- | ----------------------------------------------- | ----------------------------------------- |
| `warehouse-backend` | Database, loader, backup, exporter, and vmagent | `internal: true`; created by `_bootstrap` |
| None                | `warehouse-init`                                | `network_mode: none`                      |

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

`CREATEROLE` lets `warehouse` create the loader and reader roles without the
superuser. PostgreSQL 16 and later limit a `CREATEROLE` role to managing the
roles it created. The hook revokes database access and `CREATE` on schema
`public` from `PUBLIC`, then grants `CONNECT` only to `dw_exporter`.

#### Loader-Managed Roles

`config/loader/sql/roles.sql` runs as `warehouse` on every loader run, before
the view rebuild. It creates any missing role below, so a single-database
restore, which carries no roles and, without `--create`, no database grants,
is repaired by the next run. `config/loader/sql/grants.sql` grants the rebuilt
views and load functions inside the rebuild transaction.

| Role              | Attributes                                                                                     | Purpose                                    |
| ----------------- | ---------------------------------------------------------------------------------------------- | ------------------------------------------ |
| `dw_bi`           | Created `NOLOGIN` if missing; member of `dw_read_mart`; `CONNECT`                              | Dashboards; `mart` views only              |
| `dw_loader`       | `LOGIN` (`DW_LOADER_PASSWORD`); limit 2; member of `dw_read_typed`; 15min statement, 1min lock | File loads and their checks                |
| `dw_mcp`          | Created `NOLOGIN` if missing; member of `dw_read_typed`; `CONNECT`                             | MCP server; typed source views plus `mart` |
| `dw_read_mart`    | Group role, `NOLOGIN`                                                                          | `SELECT` on `mart` views                   |
| `dw_read_private` | Group role, `NOLOGIN`; granted to no login role by default                                     | `SELECT` on `*_private` views              |
| `dw_read_typed`   | Group role, `NOLOGIN`; member of `dw_read_mart`                                                | `SELECT` on typed source views             |

The loader owns `dw_loader` and the three group roles, and sets their
attributes on every run. `dw_loader` gets `CONNECT` and `TEMPORARY` on the
database, `USAGE` on `meta`, `SELECT` and `INSERT` on the landing tables,
`UPDATE` only on `raw_record.last_seen_at` and the `import_runs` count
columns, and `EXECUTE` on `meta.load_file`, `meta.record_failure`, and
`meta.strip_keys`. It has no `DELETE` and no DDL. Its connection limit is 2,
`statement_timeout` is 15min, and `lock_timeout` is 1min. It is a member of
`dw_read_typed`, so the assertions that run inside each load transaction can
read the typed views; it gains no private view and no other change.

`dw_mcp` and `dw_bi` belong to the layers that enable their logins. The
workstation route's one-shot `warehouse-db-roles` will own the `dw_mcp`
login, its password `DW_MCP_PASSWORD`, its connection limit, and its
read-only and timeout settings. The presentation layer will own `dw_bi` the
same way. The loader only creates them as `NOLOGIN` when missing, tolerating a
concurrent create, and grants them their group role and `CONNECT`. It never
alters their login, password, limits, or settings, and never drops or
re-creates them. Otherwise each DCCD run would switch the route's login off.

`dw_read_private` lets a separate role read the private views later. A
`CREATEROLE` owner cannot grant `SUPERUSER`, `CREATEDB`, `REPLICATION`, or
`BYPASSRLS`, so these roles keep the defaults; `assert.sql` checks it on every
run. Readers get views only. Views run as their owner `warehouse`, so readers
need no access to `meta`.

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
| `warehouse-load`        | `3139:3139`   | Direct `user:`; the inbox ACL names `svc-app-warehouse` as a reader                                   |

`3139` is the registry account `svc-app-warehouse`; see
[Warehouse Identity](../INFRASTRUCTURE.md#warehouse-identity). PostgreSQL uses
the image identity `70:70`, which needs no TrueNAS account.

Every container sets `no-new-privileges`, drops all capabilities, and has
memory and PID limits. `warehouse-init`, `warehouse-db`,
`warehouse-db-exporter`, and `warehouse-load` use a read-only root.
`warehouse-init` adds only `CHOWN`, `FOWNER`, and `DAC_OVERRIDE`.
`warehouse-load` adds no capability; it writes only to a `16m` `/tmp` tmpfs
mounted `noexec,nosuid`.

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
| Loader memory   | `${LOADER_MEM_LIMIT:-256m}`                    |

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

`warehouse-load` reuses the `warehouse-db` image and digest, so the loader
adds no image to review. It also starts as `3139:3139`, so the bundled `gosu`
binary is not executed there either.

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

## Data Model

Schema `meta` holds every stored record. Source schemas such as `tripit`,
`untappd`, and `certifications`, and schema `mart`, hold only views and helper
functions; the loader drops and recreates them on every run.

```mermaid
flowchart LR
    TripItInbox["inbox/tripit/*.json"] -->|"dw_loader"| Meta["meta: raw_file, raw_record, raw_file_record"]
    UntappdInbox["inbox/untappd/*.json"] -->|"dw_loader"| Meta
    CertInbox["inbox/certifications/*.json"] -->|"dw_loader"| Meta
    Meta --> Current["meta.raw_current"]
    Current --> TripIt["tripit: trip, item, flight_segment, stay"]
    Current --> Untappd["untappd: checkin, beer, brewery, venue"]
    Current --> Certs["certifications: credential, per-kind views, expiring_soon"]
    Current --> Private["tripit and untappd: *_private views"]
    TripIt --> TripDays["mart.trip_days"]
    Untappd --> UntappdMarts["mart.untappd_* views"]
    TripDays --> TripCheckins["mart.trip_checkins"]
    Untappd --> TripCheckins
```

### Landing Schema

| Relation                 | Contents                                                                                                         |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------- |
| `meta.import_runs`       | One row per load attempt: status `loaded` or `failed`, loader version, record counts, fixed error message        |
| `meta.raw_current`       | View: latest version per key, with a `deleted` flag                                                              |
| `meta.raw_file`          | One row per loaded file: SHA-256, name, modification time, import time, record count, full-snapshot flag         |
| `meta.raw_file_record`   | Which record versions each file contained                                                                        |
| `meta.raw_record`        | One row per distinct version of a record, keyed by source, natural key, and the SHA-256 of the canonical `jsonb` |
| `meta.schema_migrations` | Applied migrations with their SHA-256                                                                            |
| `meta.sources`           | One row per registered source: snapshot mode, records path, key expression, dropped keys, `source.conf` hash     |

An unchanged record only moves `last_seen_at`; a changed record adds a
version. History therefore survives the 48-hour dump rotation inside the
database itself.

`meta.raw_current` takes, per key, the version from the newest file that
contains it. Snapshot order is the file modification time, then the import
time, so an older export copied in later does not override a newer one. For a
full-snapshot source, a key missing from the newest snapshot is flagged
`deleted` and keeps its last version.

<!-- dprint-ignore -->
!!! note "Deviation from the approved plan"
    The approved plan had one raw table per source. The implementation uses
    one generic landing in `meta`, keyed by source. The loader needs no
    dynamic DDL, and a new source needs no migration.

### TripIt Schema

| View                    | Grain                                                   | Main columns                                                                                                                     |
| ----------------------- | ------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `tripit.flight_segment` | One row per segment of the owner's own flights          | Airports, cities, countries, coordinates, schedule, airline, flight number, class, seat, `distance_km`, `duration_min`           |
| `tripit.item`           | One row per travel item                                 | `category` (flights, trains, transport, stays, bookings, notes), `kind`, `type`, `title`, dates, times, from and to, `leg_count` |
| `tripit.stay`           | One row per own lodging reservation                     | Name, address, city, country, coordinates, check-in and check-out, `nights`, room type, guests                                   |
| `tripit.trip`           | One row per current trip, including skipped and deleted | TripIt dates, `planned_start_date`, `planned_end_date`, `purpose` (leisure or business), `is_skipped`, `item_count`              |

Every TripIt view has an `is_deleted` flag. Private views, readable only by
`dw_read_private`:

| View                               | Contents                                                                 |
| ---------------------------------- | ------------------------------------------------------------------------ |
| `tripit.booking_reference_private` | Confirmation numbers, booking site, booking date, total cost, notes      |
| `tripit.note_private`              | Note text and URL                                                        |
| `tripit.traveler_private`          | Traveler and Guest names, ticket numbers, loyalty programmes and numbers |
| `tripit.trip_private`              | Description and primary location address                                 |

Helper SQL functions in `tripit` parse the export: `as_array`, `str`,
`iso_date`, `hhmm`, `instant`, `num`, `is_own`, `connects_within_24h`,
`clip`, `place_name`, `flight_number`, `skip_reason`, and `purpose`. TripIt's
export writes a single child as an object and several as an array, and stores
most values as strings.

### TripIt Mapping

The mapping rules are ported from the owner's earlier TripIt-to-TREK importer,
which these views replace. This repository is now their only home; nothing
here depends on the importer.

- Reservations of other travellers (`is_client_traveler` is `"false"`) are
    excluded.
- A trip whose reservations all belong to others, or that lacks dates, is
    skipped. `tripit.trip` keeps it with `is_skipped` and `skip_reason`.
- Connecting flight segments (same airport, under 24 hours) form one journey
    item. Train segments at the same station, under 24 hours, do the same.
- Ground transport, hire cars, and cruises are one item per segment.
- Stays, activities, restaurants, and notes are one item each.
- Planned trip dates widen to cover every item, including the last day of a
    multi-day activity.

The views count trips and items from whatever export is loaded; no count is
hard-coded. The owner's earlier export gave 51 trips and 212 items, the same
as the importer's dry run. The owner's 2026-12-14 export is expected to give
55 trips and 221 items. The synthetic fixture
`tests/warehouse/fixtures/tripit-synthetic-export.json` was copied unchanged
from the importer's tests (same author) and holds no real data.

### Profile Exclusion

Newer TripIt exports, including the owner's 2026-12-14 export, add a
per-trip `additionalData` block with the TripIt account profile. It holds
the private iCal feed URL, which is a secret, plus the birth date and email
addresses. TripIt's `source.conf` sets `DROP_KEYS=additionalData`.

`meta.load_file` removes dropped keys from each record before it hashes the
record, so they never land. A change confined to a dropped key is not a new
version. `sql/assert.sql` fails the run if any landed record still holds a
dropped key. Migration `0002_source_drop_keys` adds `meta.sources.drop_keys`.

No purge or re-key path exists for profile data that already landed, and
none is needed: nothing was deployed before the exclusion.

### Untappd Schema

| View              | Grain                                           | Main columns                                                                                                                                                             |
| ----------------- | ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `untappd.beer`    | One row per beer                                | `beer_key`, `beer_id`, name, style, ABV, IBU, brewery, global ratings, `checkin_count`, `rating_count`, `avg_rating`, first and last check-in                            |
| `untappd.brewery` | One row per brewery                             | `brewery_key`, `brewery_id`, name, city, state, country, `checkin_count`, `beer_count`, `rating_count`, `avg_rating`, first and last check-in                            |
| `untappd.checkin` | One row per current check-in, including deleted | `checkin_id`, `checked_in_at`, `checkin_date`, beer, brewery, and venue attributes, `rating_score`, `flavor_profiles`, `tagged_friend_count`, `has_comment`, `has_photo` |
| `untappd.venue`   | One row per venue                               | `venue_key`, name, city, state, country, coordinates, `checkin_count`, `beer_count`, first and last check-in                                                             |

`untappd.checkin` has an `is_deleted` flag. `untappd.beer`,
`untappd.brewery`, and `untappd.venue` count non-deleted check-ins only and
take names and attributes from the newest check-in, because Untappd renames
beers and breweries over time.

- Times are UTC, as Untappd exports them; `checkin_date` is the UTC calendar
    day.
- `rating_score` is NULL when empty or `0`, because Untappd's smallest real
    rating is 0.25. The global ratings follow the same rule.
- `beer_key` is `bid` (or `beer_id`) and `brewery_key` is `brewery_id`. When
    an id is missing, the key falls back to a hash of the names.
- `venue_key` is always a hash of venue name, city, state, and country,
    because the export has no venue id. Each field keeps its position in the
    hash, so a missing city or state cannot merge two venues. Check-ins without
    a venue have no `venue_key` and are not in `untappd.venue`.
- Tagged friends appear only as `tagged_friend_count`, comments and photos
    only as `has_comment` and `has_photo`; see
    [Untappd Privacy](#untappd-privacy).

Private view, readable only by `dw_read_private`:

| View                      | Contents                                       |
| ------------------------- | ---------------------------------------------- |
| `untappd.checkin_private` | `checkin_id`, comment, photo URL, `is_deleted` |

Helper SQL functions in `untappd` parse the export: `str`, `num`, `id`,
`instant`, and `list`. They accept strings or numbers, treat an empty string
or null as absent, and read a list from a comma-separated string or an array.

### Untappd Export Contract

The source reads the JSON file from Untappd's **Export check-ins**, available
to Insiders and Supporter members on the Untappd website. Owners without
Insiders can use the separate `untappd-exporter` skill in ai-toolkit, which
writes the same shape.

The file is a top-level JSON array of flat objects, one per check-in
(`RECORDS_PATH=strict $[*]`), keyed by `checkin_id`. Strict mode makes a
bare object fail the load; in lax mode it would become a one-record snapshot
and flag every other check-in deleted. Keys:

- **Beer:** `bid`, `beer_name`, `beer_type`, `beer_abv`, `beer_ibu`,
    `beer_url`
- **Brewery:** `brewery_id`, `brewery_name`, `brewery_city`, `brewery_state`,
    `brewery_country`, `brewery_url`
- **Check-in:** `checkin_id`, `created_at`, `checkin_url`, `rating_score`,
    `serving_type`, `purchase_venue`, `flavor_profiles`, `total_toasts`,
    `total_comments`
- **Global ratings:** `global_rating_score`, `global_weighted_rating_score`
- **Personal:** `comment`, `photo_url`, `tagged_friends`
- **Venue:** `venue_name`, `venue_city`, `venue_state`, `venue_country`,
    `venue_lat`, `venue_lng`

Rules:

- **Required:** `checkin_id` (a positive integer), `created_at`,
    `beer_name`, and `brewery_name`. Every other key may be missing, empty, or
    null.
- **Beer id:** the export key is `bid`, not `beer_id`; `beer_id` is accepted
    as well.
- **Values:** strings or numbers; an empty string or null means absent.
- **`created_at`:** `YYYY-MM-DD HH:MM:SS` in UTC, or ISO-8601 with an offset
    or `Z`.
- **Lists:** `flavor_profiles` and `tagged_friends` are a comma-separated
    string or an array.
- **Extra keys:** unknown keys, such as `venue_id` or `timezone_offset`, land
    in `meta.raw_record`; the views ignore them.
- **Full snapshot:** each file must hold the complete history
    (`SNAPSHOT=full`). A check-in missing from the newest file is flagged
    `is_deleted`, so a partial export would mark the rest deleted.

<!-- dprint-ignore -->
!!! warning "Export JSON, not CSV"
    Untappd offers CSV and JSON on the same export page; choose JSON. The
    loader parses each file on the server as JSON, and `FORMAT=json` is the
    only supported format. Accepting CSV would mean changing the shared
    `meta.load_file` and `load.sh`, which every source uses. The
    `untappd-exporter` skill writes JSON as well.

<!-- dprint-ignore -->
!!! note "File size"
    The [32 MiB intake limit](#inbox-intake-rules) applies to each export. At
    roughly 1 KiB per check-in, a history of about 30,000 check-ins approaches
    it. A larger file is rejected.

### Untappd Privacy

`comment`, `photo_url`, and `tagged_friends` are personal. Untappd's
`source.conf` sets no `DROP_KEYS`, so all three land unchanged in
`meta.raw_record` and the history stays complete.

| Field            | Typed views and marts | Private view              | `meta.raw_record` |
| ---------------- | --------------------- | ------------------------- | ----------------- |
| `comment`        | `has_comment`         | `untappd.checkin_private` | Unchanged         |
| `photo_url`      | `has_photo`           | `untappd.checkin_private` | Unchanged         |
| `tagged_friends` | `tagged_friend_count` | None                      | Unchanged         |

`untappd.checkin_private` is granted to `dw_read_private` only, which no login
role holds by default. Friend names appear in no view, only in
`meta.raw_record`, which no reader role can use.

<!-- dprint-ignore -->
!!! question "Owner decision: tagged friend names"
    The default keeps friend names in `meta.raw_record` and shows only a count
    in the views. Setting `DROP_KEYS=tagged_friends` in
    `sources/untappd/source.conf` would stop them from landing. Dropping a key
    changes the record hash, so each check-in that carries it gets a new
    version. Decide before the first Untappd load: `sql/assert.sql` fails
    every run while a landed record still holds a dropped key, and no purge
    path exists.

### Certifications Schema

| View                           | Grain                                             | Main columns                                                                                                          |
| ------------------------------ | ------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| `certifications.certification` | One row per certification                         | `certification_key`, name, organization, `issued_on`, expiry columns, description, `badge_url`                        |
| `certifications.course`        | One row per course                                | `course_key`, name, organization, `completed_on`, expiry columns, description, `badge_url`                            |
| `certifications.credential`    | One row per entry of all four arrays              | `kind`, `credential_key`, name, organization, `achieved_on`, expiry columns, description, `badge_url`                 |
| `certifications.exam`          | One row per exam                                  | `exam_key`, name, `exam_code`, organization, `taken_on`, `certification_name`, description                            |
| `certifications.expiring_soon` | One row per credential expiring within six months | `kind`, `credential_key`, name, organization, `expires_on`, `days_until_expiry`, `badge_url`                          |
| `certifications.training`      | One row per training                              | `training_key`, name, organization, `start_date`, `end_date`, city, country, expiry columns, description, `badge_url` |

The expiry columns are `expires`, `expires_on`, `status`, and
`days_until_expiry`. Every view is granted to `dw_read_typed`, and so readable
by `dw_mcp`, but not by `dw_bi`. The source has no `mart` view and no
`*_private` view; see [Certifications Privacy](#certifications-privacy).

- `kind` is `certification`, `exam`, `training`, or `course`, after the array
    the entry came from.
- `achieved_on` is the issue date of a certification, the exam date, the
    training end date, or the course completion date. The per-kind views name
    it `issued_on`, `taken_on`, `end_date`, and `completed_on`.
- Exams never expire: `expires` is false, and `certifications.exam` has no
    expiry columns.
- `status` is `no_expiry`, `expired`, `expiring_soon` (within six months), or
    `active`. `status` and `days_until_expiry` use the database's
    `current_date`.
- `certifications.expiring_soon` holds credentials whose `expires_on` is from
    today up to six months ahead. Views are unordered; sort by
    `days_until_expiry`. For another window, query `certifications.credential`
    by `expires_on`.
- `credential_key` is the MD5 of a JSON array of kind, organization, name,
    first date (`date`, or `startDate` for trainings), and exam code. It stays
    stable when entries are reordered. `certification_key`, `exam_key`,
    `training_key`, and `course_key` carry the same value.

The internal view `certifications.raw_entry` holds one row per entry with
every field parsed. `grants.sql` grants no `raw_*` view to readers. Helper SQL
functions in `certifications` parse the entries: `str`, `day`, and `flag`.

### Certifications Data Contract

The source reads `data.json` from the owner's private repository
`DevSecNinja/certification-records`, whose shape is defined in
`schema/data-schema.json` in that repository. The file is a JSON object with
four arrays, `certifications`, `exams`, `trainings`, and `courses`, plus a
`$schema` string. Keys:

- **Certifications and courses:** `name`, `organization`, `date`
    (`YYYY-MM-DD`), `expires` (boolean), `expirationDate` (when `expires` is
    true), `description`, `badgeUrl`, `evidenceFilePath`
- **Exams:** `name`, `identifier` (the provider's public exam code),
    `organization`, `date`, `certificationName`, `description`,
    `evidenceFilePath`
- **Trainings:** `name`, `organization`, `startDate`, `endDate`, `city`,
    `country`, `expires`, `expirationDate`, `description`, `badgeUrl`,
    `evidenceFilePath`

The whole document is one record. `RECORDS_PATH` selects the root object only
when all four arrays exist, and `KEY_EXPR` is a constant:

```text
FORMAT=json
FILE_GLOB=*.json
SNAPSHOT=full
RECORDS_PATH=$ ? (@.certifications.type() == "array" && @.exams.type() == "array" && @.trainings.type() == "array" && @.courses.type() == "array")
KEY_EXPR='data.json'
DROP_KEYS_ANY_DEPTH=evidenceFilePath
```

Every distinct version of `data.json` is therefore a version of one key in
`meta.raw_record`, and the history stays complete. The views read each entry
together with the array it came from. The newest file by modification time is
current.

Rules:

- **Shape:** a file without all four arrays, such as the schema file, yields
    no record. The load fails with `no records at ...` instead of replacing
    the current snapshot.
- **Required:** every entry has a `name` and an `organization`.
- **Dates:** every entry has a valid `YYYY-MM-DD` date. A training needs both
    `startDate` and `endDate`.
- **Expiry:** certifications, trainings, and courses need a boolean
    `expires`. When it is true, `expirationDate` must be a valid date.
- **Uniqueness:** no two entries share a `credential_key`, that is the same
    kind, organization, name, first date, and exam code.
- **Extra keys:** the `$schema` string and unknown keys land in
    `meta.raw_record`; the views ignore them.

`sources/certifications/assert.sql` checks every rule except the shape. It
runs inside each load transaction as `dw_loader` and after all files as
`warehouse`, and its messages carry no values. A failing file never becomes
current; see [Validation Before Commit](#validation-before-commit).

### Certifications Privacy

`evidenceFilePath` points to certificate scans (PDF, JPG, or PNG) that carry
the full name, candidate IDs, and sometimes the date of birth. The source sets
`DROP_KEYS_ANY_DEPTH=evidenceFilePath`, so the path is removed from every
entry before hashing and never reaches `meta`. The evidence files are never
copied or read; only `data.json` goes to the inbox.

| Field                 | Typed views                          | `meta.raw_record`                   |
| --------------------- | ------------------------------------ | ----------------------------------- |
| `badgeUrl`            | `badge_url`                          | Unchanged                           |
| `evidenceFilePath`    | None                                 | Dropped at any depth before landing |
| Exam `identifier`     | `exam_code` in `certifications.exam` | Unchanged                           |
| Training `identifier` | None                                 | Unchanged                           |

Badge URLs point to public badge pages, such as Credly or Microsoft Learn.
Only exam identifiers are exposed. A training `identifier`, of which none
exist today, stays in `meta.raw_record`, which no reader role can use. There
is no `*_private` view, because nothing personal remains.

`DROP_KEYS` removes top-level keys only. `DROP_KEYS_ANY_DEPTH` removes the
listed keys at every depth of a record, in nested objects and arrays, before
hashing and landing:

- Migration `0003_source_drop_keys_any_depth` adds
    `meta.sources.drop_keys_any_depth`. It applies automatically on the next
    loader run.
- `meta.strip_keys` removes the keys. `meta.load_file` applies it only when a
    source lists keys, so TripIt and Untappd record hashes are unchanged.
- `load.sh` validates the names as for `DROP_KEYS`: letters, digits, and
    underscores, comma-separated. A newly listed key that landed records of
    the source already hold fails the run with
    `<source>: DROP_KEYS_ANY_DEPTH lists keys stored in N landed records; add a migration that redacts them first`.
- `sql/assert.sql` fails with
    `assertion failed: keys dropped at any depth landed for <source>` if
    stripping any stored record would change it.

### Mart Schema

| View                              | Grain                                               | Use                                                                              |
| --------------------------------- | --------------------------------------------------- | -------------------------------------------------------------------------------- |
| `mart.trip_checkins`              | One row per planned trip with check-ins on its days | Check-ins, unique beers, and average rating, joined on the UTC check-in day      |
| `mart.trip_days`                  | One row per day of each planned, non-deleted trip   | Joins on `day`, such as `mart.trip_checkins`                                     |
| `mart.untappd_checkins_per_month` | One row per UTC month with check-ins                | Check-ins, unique beers, new beers, average rating                               |
| `mart.untappd_ratings_vs_global`  | One row per rated beer with a global rating         | Own average, Untappd's weighted global rating, `rating_delta` (own minus global) |
| `mart.untappd_top_breweries`      | One row per brewery                                 | Check-ins, unique beers, average rating, `checkin_rank`                          |
| `mart.untappd_top_styles`         | One row per beer style; `Unknown` when missing      | Check-ins, unique beers, average rating, `checkin_rank`                          |

The Untappd marts and `mart.trip_checkins` count non-deleted check-ins only.
Months and days are UTC calendar periods. The top views are unordered; sort
by `checkin_rank`.

## Loader

`warehouse-load` runs `config/loader/load.sh` in the PostgreSQL image. It
connects to `warehouse-db` over `warehouse-backend` and mounts `./config/loader`
and the inbox read-only.

### Run Order

1. **Lock:** takes the loader lock; see [One Loader at a Time](#one-loader-at-a-time).
2. **Migrations:** applies each `sql/migrations/NNNN_<name>.sql` as
    `warehouse`, each in one transaction, and records its SHA-256 in
    `meta.schema_migrations`. A changed applied migration fails the run; add a
    new migration instead.
3. **Sources:** registers every `sources/<name>/source.conf` in
    `meta.sources`.
4. **Roles:** applies `sql/roles.sql`; see
    [Loader-Managed Roles](#loader-managed-roles).
5. **Dump gate:** waits for any running `pg_dump` session to finish, because
    the view rebuild would break a dump in progress.
6. **Views:** drops and recreates every source schema, `mart`, and
    `meta.raw_current` with the load functions, then applies `sql/grants.sql`,
    all in one transaction. Readers see either the old views or the new ones,
    each with their grants. Source schemas and `mart` hold only views; all
    data lives in `meta`. The rebuild waits at most
    `REBUILD_LOCK_TIMEOUT_SECONDS` (60) for a lock, so a reader transaction
    left open fails the run with the previous views intact instead of
    hanging the deployment.
7. **Load:** checks every file in `inbox/<source>/` that matches `FILE_GLOB`
    against the [intake rules](#inbox-intake-rules), then loads it as
    `dw_loader` in one transaction per file. A file whose SHA-256 is already
    in `meta.raw_file` is skipped. See
    [Validation Before Commit](#validation-before-commit).
8. **Assertions:** runs `sql/assert.sql` and each source's `assert.sql` once
    more as `warehouse`, after all files.
9. **Summary:** logs one line of counts per source, for example
    `tripit: trips=N skipped=N deleted=N items=N`,
    `untappd: checkins=N deleted=N beers=N breweries=N venues=N`, and
    `certifications: certifications=N exams=N trainings=N courses=N expiring_soon=N expired=N`.

The loader then releases its lock and prints exactly one
`dccd.backup: complete` line, or `dccd.backup: failed` on any error. A fast
success stays up for `MIN_RUNTIME_SECONDS=4` so `compose up --wait` accepts
it.

`sql/assert.sql` checks that:

- every stored file has all its records;
- no landed record holds a key its source drops, at the top level
    (`DROP_KEYS`) or at any depth (`DROP_KEYS_ANY_DEPTH`);
- no reader role can use `meta`;
- `dw_mcp` and `dw_bi` read no `raw_*` or `*_private` relation;
- `dw_bi` reads `mart` only;
- no `dw_` role is privileged.

It checks no login settings. The login, password, limits, and session
settings of `dw_mcp` and `dw_bi` belong to the layers that enable those
logins. `sources/tripit/assert.sql` checks that `tripit.trip` covers every
current trip, that trip and item keys are unique, and that every planned trip
has a valid date range.

`sources/untappd/assert.sql` checks that:

- `untappd.checkin` covers every current check-in;
- every `checkin_id` is a unique positive integer;
- every check-in has `beer_name`, `brewery_name`, and a parseable
    `created_at`;
- `rating_score`, when present, is within 0 to 5;
- `venue_lat`, when present, is within -90 to 90, and `venue_lng` within -180
    to 180.

Every other Untappd field may be empty or null.

`sources/certifications/assert.sql` checks that every entry has a name, an
organization, and a valid date, that expiry fields are consistent, and that
no two entries share a `credential_key`; see
[Certifications Data Contract](#certifications-data-contract).

### Validation Before Commit

`sql/load.sql` loads one file as `dw_loader` in one transaction. Inside that
transaction, after `meta.load_file`, it runs the generic and the source
assertions, and only then commits. A file that fails a check never becomes
current: the landing tables, the current views, and the history of loaded
runs stay unchanged. The loader then writes a separate `failed` row to
`meta.import_runs`.

### One Loader at a Time

The loader holds a session-level advisory lock, key `727500101`, for its whole
run through a dedicated lock session. A second loader logs
`waiting for another warehouse-load run to finish` and waits up to
`LOCK_TIMEOUT_SECONDS` (900) before it fails. `warehouse-db-backup` checks the
same key; see [Backup Ordering](#backup-ordering).

### Source Contract

Each source is a folder `config/loader/sources/<name>/`. The folder name is
also the schema name and the inbox subfolder. It must start with a lowercase
letter, use only lowercase letters, digits, and underscores, and must not be
`meta`, `mart`, `public`, or `pg_*`.

| File          | Contents                                                                  |
| ------------- | ------------------------------------------------------------------------- |
| `assert.sql`  | Optional checks, run inside each load transaction and after all files     |
| `source.conf` | Plain `KEY=VALUE` lines; the loader reads them without executing anything |
| `summary.sql` | Optional query that returns the count line for the log                    |
| `views/*.sql` | Functions and views of the source schema, applied in file-name order      |

| Key                   | Meaning                                                                                      | TripIt             | Untappd                  | Certifications                   |
| --------------------- | -------------------------------------------------------------------------------------------- | ------------------ | ------------------------ | -------------------------------- |
| `DROP_KEYS`           | Optional comma-separated top-level record keys removed before hashing and landing            | `additionalData`   | None                     | None                             |
| `DROP_KEYS_ANY_DEPTH` | Optional comma-separated record keys removed at every depth before hashing and landing       | None               | None                     | `evidenceFilePath`               |
| `FILE_GLOB`           | File pattern within `inbox/<name>/`; case-sensitive                                          | `*.json`           | `*.json`                 | `*.json`                         |
| `FORMAT`              | Input format; only `json` is supported                                                       | `json`             | `json`                   | `json`                           |
| `KEY_EXPR`            | SQL expression over `q.rec` that yields the natural key                                      | `q.rec ->> 'uuid'` | `q.rec ->> 'checkin_id'` | `'data.json'`                    |
| `RECORDS_PATH`        | SQL/JSON path to the records; lax mode unless it starts with `strict`                        | `$.trips[*]`       | `strict $[*]`            | Root object with all four arrays |
| `SNAPSHOT`            | `full`: each file is the complete set, so missing keys are flagged deleted; or `incremental` | `full`             | `full`                   | `full`                           |

Both key lists take names of letters, digits, and underscores, separated by
commas. `DROP_KEYS_ANY_DEPTH` also removes the keys inside nested objects and
arrays. A newly listed key that landed records of the source already hold
fails the run; add a migration that redacts them first. The certifications
`RECORDS_PATH` is shown under
[Certifications Data Contract](#certifications-data-contract).

Inside a load transaction, assertions run as `dw_loader`. They can read only
the `meta` tables granted to it, the typed views, and `mart`, so a source
`assert.sql` must not query `*_private` views.

### Adding a Source

1. Create `config/loader/sources/<name>/source.conf` and `views/*.sql`.
2. List any sensitive top-level keys in `DROP_KEYS`, and sensitive keys
    nested inside objects or arrays in `DROP_KEYS_ANY_DEPTH`.
3. Add `assert.sql` and `summary.sql` for checks and the log line.
4. Add cross-source views under `config/loader/mart/` if needed.
5. Create the folder `<name>` in the inbox share.

No migration is needed, because records land in the generic `meta` tables.
`grants.sql` grants views named `*_private` to `dw_read_private` only, grants
no `raw_*` view to readers, and grants every other view to `dw_read_typed`.

### Inbox Intake Rules

| Inbox entry                                              | Result                           |
| -------------------------------------------------------- | -------------------------------- |
| Hidden name, `~$` Office lock file, `*.tmp`, `*.partial` | Skipped                          |
| Modified less than `SETTLE_SECONDS` (30) ago             | Deferred to the next run         |
| Size or modification time changes while it is read       | Deferred to the next run         |
| Larger than `MAX_FILE_BYTES` (32 MiB)                    | Rejected                         |
| Symbolic link, or not a regular file                     | Rejected                         |
| Source folder such as `tripit/` is a symbolic link       | Rejected                         |
| Source folder the loader account cannot list             | Rejected; never treated as empty |

`meta.load_file` enforces the same 32 MiB ceiling on the server. Windows
Explorer sets the final modification time when a copy completes, so a
finished copy is picked up. Wait about 30 seconds after copying before
running `dccd-all`, or run it again. A rejected file fails the run and stays
in the inbox until it is fixed or removed.

### Failure Handling

- A bad file fails the whole job with `dccd.backup: failed`, and the
    deployment's backup is skipped; see [Backup Ordering](#backup-ordering).
    The file stays in the inbox until the owner fixes or removes it. The
    loader cannot delete it, because the inbox is read-only.
- A file that fails while loading or validating writes nothing to the landing
    tables and records a `failed` row in `meta.import_runs`.
- Other files in the same run still load in their own transactions.
- An empty snapshot (zero records) is refused, because it would mark every key
    deleted.
- Records that are not JSON objects, lack a key, or repeat a key fail the
    file.
- Files saved with a UTF-8 byte order mark are accepted.
- A missing inbox dataset fails the deployment. The bind mount sets
    `create_host_path: false`, so Compose does not create a directory instead.

### Privacy

- Logs carry counts and 12-character file hashes only. Error text never
    contains record values or file names.
- Messages identify files by position, such as `inbox file 3`, never by name.
    Hashing reads the file through stdin with errors discarded, and `base64`
    errors are discarded too.
- File content reaches the server only as a base64 `\copy` payload, and the
    file name only through a temporary table. Neither appears in statement
    text, so a failing statement never logs them.
- `meta.load_file` re-raises every error as a fixed message plus SQLSTATE,
    without `SQLERRM` or `DETAIL`. Both the psql output and the PostgreSQL
    server log could otherwise quote record values, and Vector ships the server
    log to the local VictoriaLogs unredacted.
- psql runs with `VERBOSITY=terse` and `SHOW_CONTEXT=never`.
- Keys listed in `DROP_KEYS` never land; see
    [Profile Exclusion](#profile-exclusion).
- Keys listed in `DROP_KEYS_ANY_DEPTH` never land at any depth. Certification
    evidence paths are dropped this way; see
    [Certifications Privacy](#certifications-privacy).
- Untappd comments, photo URLs, and tagged friends land in `meta` but stay
    out of typed views and marts; see [Untappd Privacy](#untappd-privacy).

### Backup Ordering

`warehouse-db-backup` depends on `warehouse-load` with condition
`service_completed_successfully`. In a deployment it therefore dumps only
after the loader has finished its schema rebuild and loads. A failed load
skips that deployment's backup, and DCCD's `-B` backup check reports the
backup as missing or stale. This is intended: fix the inbox and redeploy.

| Case                                                                | Guard                                                                                          |
| ------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| Backup started on its own (`docker start`, `compose run --no-deps`) | `CONTAINER_INIT_PRE_COMMAND` waits up to 15 minutes while lock `727500101` is held, then fails |
| Loader starts while a dump runs                                     | The loader waits for any `pg_dump` session before it rebuilds the views                        |

A race remains between the loader's dump gate and a `pg_dump` that starts at
the same moment. It can only make a backup fail loudly, not produce an
inconsistent dump.

### DCCD Integration

The service carries `dccd.backup=oneshot`, which DCCD gains in
[#1337](https://github.com/DevSecNinja/truenas-apps/pull/1337). Once
supported, `dccd.sh -B` confirms exit `0`, freshness, and exactly one
`dccd.backup: complete` line. The loader is confirmed separately from the
backup sidecar, which keeps `dccd.backup-jobs=01`; the backup ordering does
not change either label.

<!-- dprint-ignore -->
!!! warning "Merge after #1337"
    Until #1337 merges, the label is inert. The job still runs on every
    deployment, and a failure before the health check passes still fails
    `up --wait`, but `dccd.sh -B` does not confirm completion. This change
    must merge after #1337.

## Inbox Share

Export files reach the loader through the SMB share `warehouse-inbox` on
svlnas. The owner copies each export into a per-source folder such as
`tripit/` or `untappd/`, and the next deployment loads it.

The inbox is its own dataset, `vm-pool/warehouse-inbox`, mounted at
`/mnt/vm-pool/warehouse-inbox`. The apps tree is `0770 truenas_admin`, and SMB
clients must traverse every parent directory. A share under
`/mnt/vm-pool/apps` would require loosening those permissions, which also
protect decrypted `.env` files. Docker resolves bind mounts as the root
daemon, so the container needs no traversal rights on the parents.
`warehouse-load` mounts the dataset read-only.

The steps follow [Historical Archives over SMB](../INFRASTRUCTURE.md#historical-archives-over-smb).
They need `svc-app-warehouse`, created by `truenas-prep-app.sh warehouse` in
the [foundation rollout](#foundation-first-deployment), and a personal,
non-admin local user with SMB access. Do not use `root` or `truenas_admin`
over SMB.

### Create the Inbox Dataset

In **Datasets → vm-pool → Add Dataset**:

| Setting                      | Value                                                               |
| ---------------------------- | ------------------------------------------------------------------- |
| Name / mount path            | `warehouse-inbox` / `/mnt/vm-pool/warehouse-inbox`                  |
| Preset / ACL Type / ACL Mode | SMB / NFSv4 / Restricted                                            |
| Automatic share creation     | Off, if offered                                                     |
| Case Sensitivity             | Preset default (insensitive)                                        |
| Encryption                   | Inherit from `vm-pool` only after verifying it; otherwise enable it |
| Exec                         | Off                                                                 |

Name files in lowercase with a `.json` extension. The dataset is
case-insensitive, but the loader glob `*.json` is case-sensitive, so a file
named `EXPORT.JSON` is ignored.

### Set the Inbox ACL

In **Datasets → warehouse-inbox → Permissions → Edit ACL**, define the ACL on
the new, empty dataset before uploading anything:

| Entry                                    | Permission   | Inheritance        |
| ---------------------------------------- | ------------ | ------------------ |
| `truenas_admin` (owner and admin)        | Full Control | File and directory |
| Personal non-admin SMB user              | Modify       | File and directory |
| `svc-app-warehouse` (named user, `3139`) | Read         | File and directory |

Remove `everyone@`, `builtin_users`, and broad `group@` grants. Leave
recursive application off.

### Create the Share

1. In **Shares → Windows (SMB) → Add**, set name `warehouse-inbox`, path
    `/mnt/vm-pool/warehouse-inbox`, and purpose **Default Share**. Leave
    read-only off and guest access off. If dataset creation already created a
    share, edit it instead of adding a second one.
2. Set the share ACL to the personal user with **CHANGE** only, and remove
    Everyone.
3. Enable per-share SMB3 encryption where the installed version and clients
    support it. Allow access only over the LAN or VPN.

### Create the Source Folder and Verify

From Windows, connect to `\\svlnas\warehouse-inbox` as the personal user and
create the folders `tripit`, `untappd`, and `certifications`. Then, on svlnas:

```sh
sudo -u svc-app-warehouse ls -l /mnt/vm-pool/warehouse-inbox/tripit /mnt/vm-pool/warehouse-inbox/untappd /mnt/vm-pool/warehouse-inbox/certifications
sudo -u svc-app-warehouse touch /mnt/vm-pool/warehouse-inbox/tripit/write-test
sudo -u svc-app-warehouse touch /mnt/vm-pool/warehouse-inbox/untappd/write-test
sudo -u svc-app-warehouse touch /mnt/vm-pool/warehouse-inbox/certifications/write-test
```

The first command must list all three folders. The other three must fail with
`Permission denied`. If any succeeds, delete `write-test` and fix the ACL
before deploying.

### Copy Exports

- Copy each export into its source folder, such as `tripit\` or `untappd\`,
    with a lowercase name ending in `.json`.
- Copy files, not shortcuts or links; the loader rejects symbolic links and
    anything that is not a regular file.
- Keep each file at or below 32 MiB.
- Wait about 30 seconds after the copy completes before running `dccd-all`.
    A newer file is deferred to the next run, so running `dccd-all` again also
    works.
- Hidden files, `~$` Office lock files, and `*.tmp` or `*.partial` files are
    skipped.

A rejected file fails the deployment and stays in the inbox until you fix or
remove it. The loader log names it by position, such as `inbox file 3`, never
by file name. See [Inbox Intake Rules](#inbox-intake-rules).

#### Untappd Export

1. On the Untappd website, as an Insiders or Supporter member, export your
    check-ins and choose **JSON**. CSV is not accepted; see
    [Untappd Export Contract](#untappd-export-contract).
2. Copy the file into `\\svlnas\warehouse-inbox\untappd\` with a lowercase
    name ending in `.json`. Always copy the complete history.
3. Wait about 30 seconds after the copy completes, then run `dccd-all`.
4. Check `sudo docker logs warehouse-load` for a line such as
    `untappd: checkins=N deleted=N beers=N breweries=N venues=N`.

Exports from the `untappd-exporter` skill go into the same folder; follow
steps 2 to 4.

#### Certifications Data

1. From a checkout of the `certification-records` repository, copy only
    `data.json` into `\\svlnas\warehouse-inbox\certifications\`. The previous
    copy can be overwritten or kept: every distinct version is stored by hash,
    and the newest file by modification time is current.
2. Wait about 30 seconds after the copy completes, then run `dccd-all`.
3. Check `sudo docker logs warehouse-load` for a line such as
    `certifications: certifications=N exams=N trainings=N courses=N expiring_soon=N expired=N`.

<!-- dprint-ignore -->
!!! warning "Copy data.json only"
    Never copy the `evidence` folder or the schema file. The evidence scans
    carry the full name, candidate IDs, and sometimes the date of birth. The
    schema file has none of the four arrays, so it fails the load. See
    [Certifications Privacy](#certifications-privacy).

A later feeder needs no loader change. Any job that writes `data.json` into
`/mnt/vm-pool/warehouse-inbox/certifications/` works. It should write
`data.json.partial` and rename it, because the loader skips `*.partial` and
defers files modified in the last 30 seconds. Examples are a job that reads a
Gitea mirror of the repository, or a checkout with a read-only deploy key.
Neither is built; see [Roadmap](#roadmap).

### Inbox Files and Backup

An inbox file is critical only until it is loaded. Afterwards it is
redundant: `meta.raw_record` holds every record, apart from dropped keys, and
the database is covered by `warehouse-db-backup` and the vm-pool ZFS layers.
Whether the vm-pool snapshot task covers the new dataset is not verified.
Keep the original exports elsewhere until a `warehouse-db-backup` dump taken
after the load has succeeded: a successful loader run alone does not prove
that any backup contains its records.

Old exports can stay in the inbox, where they are skipped by hash. Delete one
only after the `dccd-all` backup check confirms a successful job `01` that
ran after the export was loaded.

## Querying

Until the workstation route exists, query on svlnas as the owner:

```sh
sudo docker exec -it warehouse-db psql -U warehouse -d warehouse
```

The owner reads every view, including the `*_private` views. Trips per year:

```sql
SELECT extract(YEAR FROM planned_start_date) AS year, count(*) AS trips
FROM tripit.trip
WHERE NOT is_skipped AND NOT is_deleted
GROUP BY 1
ORDER BY 1;
```

Flight segments and distance by airline:

```sql
SELECT airline, count(*) AS segments, sum(distance_km) AS km
FROM tripit.flight_segment
WHERE NOT is_deleted
GROUP BY airline
ORDER BY segments DESC;
```

Nights per country:

```sql
SELECT country, sum(nights) AS nights
FROM tripit.stay
WHERE NOT is_deleted
GROUP BY country
ORDER BY nights DESC;
```

Top ten beer styles by check-ins:

```sql
SELECT checkin_rank, beer_style, checkins, unique_beers, avg_rating
FROM mart.untappd_top_styles
ORDER BY checkin_rank
LIMIT 10;
```

Check-ins and new beers per month:

```sql
SELECT month, checkins, new_beers, avg_rating
FROM mart.untappd_checkins_per_month
ORDER BY month;
```

Credentials that expire within six months:

```sql
SELECT kind, name, organization, expires_on, days_until_expiry
FROM certifications.expiring_soon
ORDER BY days_until_expiry;
```

Recent loads:

```sql
SELECT run_id, source, left(file_sha256, 12) AS file, status, records_total,
    records_new, records_changed, keys_deleted, finished_at
FROM meta.import_runs
ORDER BY run_id DESC
LIMIT 10;
```

## Secrets

`secret.sops.env` is decrypted to the ignored `.env` by dccd. All five values
are random and app-owned, and the committed file holds all five. The commands
below are for a fresh setup or a rotation; both helpers keep existing values.
`warehouse-init` fails the deployment if any value is empty, `GENERATE`, or
`CHANGE_ME`.

| Variable                  | Purpose                                          | Passed to                                    |
| ------------------------- | ------------------------------------------------ | -------------------------------------------- |
| `DB_ENC_PASSPHRASE`       | GPG backup encryption                            | Init (validation), backup                    |
| `DW_EXPORTER_PASSWORD`    | `dw_exporter` role; embedded in the exporter DSN | Init (validation), database (hook), exporter |
| `DW_LOADER_PASSWORD`      | `dw_loader` role; applied on every loader run    | Init (validation), loader                    |
| `POSTGRES_ADMIN_PASSWORD` | `postgres` superuser                             | Init (validation), database                  |
| `WAREHOUSE_DB_PASSWORD`   | `warehouse` owner role                           | Init (validation), database, backup, loader  |

`warehouse-load` receives `WAREHOUSE_DB_PASSWORD` because migrations, views,
roles, and assertions run as the owner. It never receives the superuser
password or the backup passphrase.

Generate hexadecimal values; they are URL-safe, which matters because the
exporter DSN embeds `DW_EXPORTER_PASSWORD`. Follow the
[sops-secrets skill](https://github.com/DevSecNinja/truenas-apps/blob/main/.github/skills/sops-secrets/SKILL.md)
for the advance disclosure, identity preflight, and Windows invocation. Choose
one path and never run both against the same file.

PowerShell (native Windows). `Add-SopsGeneratedEnvSecret` adds a missing key
as a sentinel before it generates the value:

```powershell
Import-Module .\scripts\SopsSecrets.psm1 -Force

Add-SopsGeneratedEnvSecret `
    -TargetPath 'services/warehouse/secret.sops.env' `
    -AgeKeyReference 'op://<vault>/<item>/<field>' `
    -GeneratedSecrets ([ordered] @{
        POSTGRES_ADMIN_PASSWORD = 32
        WAREHOUSE_DB_PASSWORD = 32
        DW_EXPORTER_PASSWORD = 32
        DW_LOADER_PASSWORD = 32
        DB_ENC_PASSPHRASE = 32
    }) `
    -RequiredVariables @('POSTGRES_ADMIN_PASSWORD', 'WAREHOUSE_DB_PASSWORD', 'DW_EXPORTER_PASSWORD', 'DW_LOADER_PASSWORD', 'DB_ENC_PASSPHRASE')
```

Alternatively, `Invoke-SopsOp` from the owner's dotfiles adds the missing
`GENERATE` sentinel and fills it:

```powershell
Invoke-SopsOp -Mode Generate -File services/warehouse/secret.sops.env -Variable DW_LOADER_PASSWORD=32
```

Bash. `generate-sops-secrets.sh` only fills an existing `GENERATE` sentinel.
For a fresh file, or to rotate one value, set that key to `GENERATE` with
`sops edit` first, as the skill describes; keys that already hold a value are
left unchanged:

```sh
bash scripts/generate-sops-secrets.sh services/warehouse/secret.sops.env POSTGRES_ADMIN_PASSWORD=32 WAREHOUSE_DB_PASSWORD=32 DW_EXPORTER_PASSWORD=32 DW_LOADER_PASSWORD=32 DB_ENC_PASSPHRASE=32
bash scripts/validate-sops-secrets.sh services/warehouse/secret.sops.env POSTGRES_ADMIN_PASSWORD WAREHOUSE_DB_PASSWORD DW_EXPORTER_PASSWORD DW_LOADER_PASSWORD DB_ENC_PASSPHRASE
```

The `op://` reference is a placeholder. Both helpers fill only values that are
exactly `GENERATE` and preserve existing values; rotation is manual. Rotating
a role password also requires `ALTER ROLE` in the database, because the hook
does not run again. `DW_LOADER_PASSWORD` is the exception: the next loader run
applies a rotated value. Store `DB_ENC_PASSPHRASE` recovery access
independently of the NAS.

## Persistent State

| Host path                                | Container path                                | Classification and recovery                                                                                   |
| ---------------------------------------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup`                    | `/backup` in `warehouse-db-backup`            | GPG-encrypted dumps with SHA1 sidecars; 48-hour local retention                                               |
| `./config/initdb/10-warehouse-roles.sql` | `/docker-entrypoint-initdb.d/...` (read-only) | Git-tracked role bootstrap; never chowned                                                                     |
| `./config/loader`                        | `/loader` in `warehouse-load` (read-only)     | Git-tracked loader script, SQL, and source definitions; never chowned                                         |
| `./data/postgres`                        | `/var/lib/postgresql`                         | **Database**; covered by `warehouse-db-backup` and the vm-pool ZFS snapshot, replication, and off-site layers |
| `/mnt/vm-pool/warehouse-inbox`           | `/inbox` in `warehouse-load` (read-only)      | Export files; critical only until loaded, then redundant; snapshot coverage not verified                      |

The database is the source of truth for history: `meta.raw_record` holds
every loaded record version, so the database must be backed up regardless.
See [Inbox Files and Backup](#inbox-files-and-backup) for the inbox.
Storage-layer coverage of the child dataset is not yet verified on the host.

## Database Backup

| Property               | Configuration                                                                                                              |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| Image                  | Digest-pinned `docker.io/nfrastack/db-backup:4.9.2`                                                                        |
| Execution              | `backup01-now now`; `MODE=MANUAL`, `MANUAL_RUN_FOREVER=FALSE`; internal scheduling, monitoring, and notifications disabled |
| Cadence                | Every DCCD deployment that starts the stack and whose loader succeeds; no in-container timer                               |
| Source                 | Database `warehouse` via `pg_dump` as role `warehouse` over `warehouse-backend`                                            |
| Compression / checksum | ZSTD / SHA1 sidecar                                                                                                        |
| Encryption             | GPG using `${DB_ENC_PASSPHRASE}`                                                                                           |
| Retention              | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours)                                                                             |
| Output                 | `./backups/db-backup`                                                                                                      |
| Dependency             | Healthy `warehouse-db` and successfully completed `warehouse-load`; started alone, waits for the loader lock               |
| Health check           | `test -d /backup`, probed every second while starting, so `up --wait` sees it healthy before the one-shot exits            |
| Acceptance             | `dccd.backup-jobs=01`; the default `dccd-all` freshness check requires exactly one successful job `01`                     |

A failed load skips that deployment's backup, and the `-B` check reports it
as missing or stale until the inbox is fixed and the stack redeployed. See
[Backup Ordering](#backup-ordering) for the lock gate.

Actual frequency follows the host dccd cron. The dump covers one database. It
does not carry cluster-wide roles, passwords, or database-level grants such as
`GRANT CONNECT ON DATABASE`. On restore, the first-init hook recreates
`warehouse`, `dw_exporter`, and the exporter's `CONNECT` grant in the empty data
directory. The dump does contain `GRANT` statements to the six loader and
reader roles, so the restore creates them as `NOLOGIN` placeholders first. The
next `warehouse-load` run restores the `dw_loader` login and every grant. The
`dw_mcp` login returns when the workstation route's one-shot runs, once that
layer exists.

Follow [Restore Warehouse](../BACKUP.md#restore-warehouse) to recover a dump.
See [Synthetic Restore Evidence](#synthetic-restore-evidence) for the
2026-12-13 foundation test and [Loader Evidence](#loader-evidence) for the
2026-12-14 loader test.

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
`warehouse`, `dw_exporter`, and its `CONNECT` grant. The loader's `roles.sql`
and `grants.sql` now create the later roles and grants on every run. The
[restore procedure](../BACKUP.md#restore-warehouse) creates `NOLOGIN`
placeholders before the restore so the dump's `GRANT` statements apply.

Not exercised: a TrueNAS host deployment, DCCD `-B` backup confirmation, and
the metrics scrape (then by Alloy, now by vmagent).

## Loader Evidence

On **2026-12-19**, a disposable rootless Podman stack (podman machine) ran
`tests/warehouse/e2e/loader.bats` against this Compose file with synthetic
secrets. All 24 synthetic cases passed under docker-compose v5.8.1, the
version CI uses. The real-export case ran in an earlier run the same day under
v5.4.0:

- **First load:** the synthetic fixture, with an injected `additionalData`
    profile, gave 3 trips (2 planned, 1 skipped) and 15 items (bookings 2,
    flights 6, notes 1, stays 4, trains 1, transport 1). Connecting flights
    became one 2-leg journey, and `mart.trip_days` had 13 rows. The profile
    never landed and never appeared in the output.
- **Rerun:** the same file was skipped by hash.
- **Newer export:** added one version, kept history, and flagged a removed
    trip deleted.
- **Older export:** an older export copied in later did not override the
    newest snapshot.
- **Bad files:** an invalid file and an empty snapshot failed the run with no
    landing writes and a `failed` import run. No file content appeared in the
    loader or database logs.
- **Validation before commit:** a file that failed a check (lodging without a
    `uuid`) left the landing tables and views unchanged.
- **Oversized files:** refused by the loader (with a lowered
    `MAX_FILE_BYTES`) and by the database's 32 MiB ceiling, checked on both the
    encoded and the decoded size.
- **Intake rules:** symbolic links were rejected, and temporary or freshly
    modified files were not loaded.
- **Unreadable file:** failed the run, and its sensitive name never reached
    the loader or database logs.
- **Concurrent loaders:** two loaders started together ran one after the
    other, with exactly one load.
- **Unreachable database:** a loader whose lock session could not connect
    failed with `dccd.backup: failed` instead of hanging.
- **Incremental after full:** a key from a newer incremental file stayed
    current while an older full snapshot lacked it; a key the newest full
    snapshot omits stayed flagged deleted.
- **DROP_KEYS conflict:** adding a dropped key that landed records already
    hold failed the run and left the source registration unchanged.
- **Lost lock session:** a loader whose lock session was terminated while it
    waited for a dump stopped before rebuilding the views.
- **Backup gate probe:** a standalone backup with a wrong password reported a
    failed lock query, not a held lock.
- **Lock timeout:** a loader that could not get the lock failed within its
    `LOCK_TIMEOUT_SECONDS` and printed `dccd.backup: failed`; the server-side
    `lock_timeout` bounds the wait.
- **Reader privileges:** `dw_mcp` read typed and mart views but not private
    views or `meta`, and could not write. `dw_bi` read `mart` only.
- **Readers during a rebuild:** a `dw_mcp` session querying a typed view every
    20 ms throughout a loader run never got an error. Before the grants moved
    into the rebuild transaction, it got `permission denied for schema
    tripit`.
- **Reader transaction left open:** with a transaction holding a lock on a
    typed view, a loader with `REBUILD_LOCK_TIMEOUT_SECONDS=2` failed within
    seconds and printed `dccd.backup: failed`, and the previous views stayed
    readable.
    `dw_loader` could not `DELETE`.
- **Role ownership:** with the `dw_mcp` login, password, connection limit,
    and settings set as the route layer will set them, a loader run left all
    four unchanged.
- **Role repair:** after dropping all loader and reader roles and their
    `CONNECT` grants, as a single-database restore would, the next run
    re-created them.
- **Unlistable folder:** an inbox folder the loader account cannot list failed
    the run instead of looking empty.
- **Moved reservation:** a hotel moved from a deleted trip to another trip,
    with the same `uuid`, kept both versions and passed validation.
- **Lifecycle:** a full `compose up -d --wait` started the backup only after
    the loader finished, and the backup exited `0`. A separately started
    backup waited while the loader lock was held.
- **Real export (local only):** the owner's earlier TripIt export, not copied
    into the repository, reported 51 trips and 212 items, matching the earlier
    importer. Only counts were printed. The 2026-12-14 export, expected to
    give 55 trips and 221 items, is not on the test machine.

The reader case sets the `dw_mcp` and `dw_bi` logins and read-only settings
itself, as the route and presentation layers will. The acceptance case takes
its expected counts from `WAREHOUSE_TRIPIT_TRIPS` and
`WAREHOUSE_TRIPIT_ITEMS`, together with `WAREHOUSE_TRIPIT_EXPORT`.

The offline BATS suite (`tests/warehouse`, 24 cases) passed. The CI e2e job
runs `tests/warehouse/e2e`.

The Untappd layer adds `tests/warehouse/untappd.bats`, which checks offline
the source contract, the privacy rules of the views, and the fixtures. It
also adds Untappd cases to `tests/warehouse/e2e/loader.bats`: landing and
counts, personal fields kept out of typed views, marts, and logs, equal typed
rows across export shapes, deleted check-ins, contract violations that never
become current, and venues that differ only in a missing location field. A
disposable Podman run of the whole e2e file, after merging the loader layer's
2026-12-20 head, passed 31 cases on 2026-12-20 and skipped the 2 local-only
acceptance cases.

The fixtures are synthetic and hold the same five check-ins in three shapes:

- `tests/warehouse/fixtures/untappd-legacy-export.json`: older Insiders
    export; strings, comma-separated lists, and `YYYY-MM-DD HH:MM:SS` in UTC.
- `tests/warehouse/fixtures/untappd-iso-export.json`: newer Insiders export;
    numbers, arrays, ISO-8601 with an offset, and extra keys.
- `tests/warehouse/fixtures/untappd-fallback-export.json`: the
    `untappd-exporter` skill's fallback for accounts without Insiders;
    ISO-8601 with `+00:00`, a `tagged_friends` array, and null for the beer
    type, ABV and IBU, every venue field, the brewery location,
    `flavor_profiles`, and the global ratings.

An optional local case loads a real Untappd export when
`WAREHOUSE_UNTAPPD_EXPORT` points to it and `WAREHOUSE_UNTAPPD_CHECKINS`
holds the expected check-in count. It prints counts only.

The certifications layer adds `tests/warehouse/certifications.bats`, which
checks offline the source contract, the privacy rules, and the synthetic
fixture `tests/warehouse/fixtures/certifications-synthetic-data.json`. It also
adds five cases to `tests/warehouse/e2e/loader.bats`:

- typed views and `certifications.expiring_soon`;
- evidence paths that never land, and `dw_mcp` reading typed views only;
- a newer version that keeps history and strips nested evidence paths;
- invalid files that never become current;
- `DROP_KEYS_ANY_DEPTH` validation and the generic assertion.

These cases use synthetic data only. On **2026-12-22**, the same disposable
rootless Podman stack ran the whole suite under docker-compose v5.4.0: all 36
synthetic cases passed, including the five certifications cases and every
earlier TripIt and Untappd case. The local-only case
`WAREHOUSE_CERTIFICATIONS_DATA` with `WAREHOUSE_CERTIFICATIONS_COUNT` loaded
the owner's real `data.json` with the expected certification count, passed
every assertion, and landed no evidence path. It prints counts only.

Not exercised: a TrueNAS host deployment, the real SMB share and its NFSv4
ACL, and DCCD `-B` confirmation, which needs #1337.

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
    data directory. Loader and group roles live in
    `config/loader/sql/roles.sql`, which every loader run re-applies. Grants on
    rebuilt views and functions live in `config/loader/sql/grants.sql`.
- **Loader migrations:** never edit an applied file under
    `config/loader/sql/migrations/`; the loader refuses a changed checksum.
    Add a new numbered migration instead.
- **Loader views:** source and mart views are rebuilt on every run, so edit
    them in place.

## Rollout After Merge

<!-- dprint-ignore -->
!!! warning "Blocked until the backup exception is approved"
    Do not execute this rollout until @DevSecNinja approves the
    [proposed backup exception](#proposed-backup-exception).

<!-- dprint-ignore -->
!!! note "Secrets are in place"
    `secret.sops.env` holds all five generated secrets. A fresh setup or a
    rotation uses the commands under [Secrets](#secrets); `warehouse-init`
    fails the deployment while any value is missing or a sentinel.

<!-- dprint-ignore -->
!!! warning "Create the inbox before the first full deployment"
    `warehouse-load` mounts `/mnt/vm-pool/warehouse-inbox` without creating
    it, so any deployment fails until the inbox dataset exists. Creating the
    Custom App already starts Compose. If the foundation is not deployed yet,
    run foundation steps 1 to 3, then [Loader Rollout](#loader-rollout) step 1,
    then foundation steps 4 to 6.

On `svlnas`, the aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`.

### Foundation First Deployment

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
    - `warehouse-load` exited `0`; the backup starts only after it.
    - `warehouse-db-backup` exited `0` and the `dccd-all` backup check confirms
        job `01`.
    - `up{job="postgres_warehouse"}` is `1` in Grafana Cloud.

### Loader Rollout

1. Before deploying, create the inbox dataset, its ACL, the share, and the
    `tripit` and `untappd` folders, and verify access, as described under
    [Inbox Share](#inbox-share).
2. Deploy:

    ```sh
    dccd-all
    ```

    `warehouse-load` exits `0` with an empty inbox.
3. Copy the TripIt `export.json` into `\\svlnas\warehouse-inbox\tripit\`. Keep
    the name lowercase with a `.json` extension, and wait about 30 seconds
    after the copy completes; see [Copy Exports](#copy-exports).
4. Deploy again:

    ```sh
    dccd-all
    ```

    If the log reports the file as deferred, run `dccd-all` once more.
5. Check the loader log:

    ```sh
    sudo docker logs warehouse-load
    ```

    It must show one `dccd.backup: complete` line and a count line such as
    `tripit: trips=55 ... items=221`. The counts follow the export and are not
    hard-coded anywhere; 55 and 221 are expected for the owner's 2026-12-14
    export.
6. Run the acceptance query on svlnas:

    ```sh
    sudo docker exec warehouse-db psql -U warehouse -d warehouse -c "SELECT count(*) FILTER (WHERE NOT is_skipped AND NOT is_deleted) AS trips, (SELECT count(*) FROM tripit.item WHERE NOT is_deleted) AS items FROM tripit.trip"
    ```

    The result must match the log line: `trips` 55 and `items` 221 for the
    2026-12-14 export.
7. Confirm the profile was dropped; the query must return `0`:

    ```sh
    sudo docker exec warehouse-db psql -U warehouse -d warehouse -tAc "SELECT count(*) FROM meta.raw_record WHERE record ? 'additionalData'"
    ```

### Untappd Rollout

1. Settle the [tagged friend names decision](#untappd-privacy) before the
    first Untappd load.
2. If the `untappd` folder does not exist yet, create it and verify access as
    described under
    [Create the Source Folder and Verify](#create-the-source-folder-and-verify).
3. Export the check-in history as JSON and copy it into
    `\\svlnas\warehouse-inbox\untappd\`; see [Untappd Export](#untappd-export).
4. Deploy, and run `dccd-all` once more if the file is reported as deferred:

    ```sh
    dccd-all
    ```

5. Check the loader log:

    ```sh
    sudo docker logs warehouse-load
    ```

    It must show one `dccd.backup: complete` line and a count line such as
    `untappd: checkins=N deleted=0 beers=N breweries=N venues=N`, where
    `checkins` is the number of check-ins in the export. The first export
    flags nothing deleted.
6. Run the acceptance query on svlnas; the counts must match the log line:

    ```sh
    sudo docker exec warehouse-db psql -U warehouse -d warehouse -c "SELECT count(*) FILTER (WHERE NOT is_deleted) AS checkins, (SELECT count(*) FROM untappd.beer) AS beers FROM untappd.checkin"
    ```

### Certifications Rollout

Migration `0003_source_drop_keys_any_depth` applies automatically on the
first loader run after the merge.

1. If the `certifications` folder does not exist yet, create it in
    `\\svlnas\warehouse-inbox` and verify access as described under
    [Create the Source Folder and Verify](#create-the-source-folder-and-verify).
2. Copy `data.json` into `\\svlnas\warehouse-inbox\certifications\`; see
    [Certifications Data](#certifications-data). Never copy the `evidence`
    folder or the schema file.
3. Wait about 30 seconds after the copy completes, then deploy. Run
    `dccd-all` once more if the file is reported as deferred:

    ```sh
    dccd-all
    ```

4. Check the loader log:

    ```sh
    sudo docker logs warehouse-load
    ```

    It must show one `dccd.backup: complete` line, a
    `certifications: file <hash> ...` line for the loaded file, and a count
    line such as
    `certifications: certifications=N exams=N trainings=N courses=N expiring_soon=N expired=N`.
    The counts follow `data.json`.
5. Query the credentials that expire within six months as the owner; see
    [Querying](#querying):

    ```sh
    sudo docker exec warehouse-db psql -U warehouse -d warehouse -c "SELECT * FROM certifications.expiring_soon ORDER BY days_until_expiry;"
    ```

## Roadmap

The generic loader and the TripIt, Untappd, and certifications sources are
part of this stack; see [Loader](#loader). The mart views are
`mart.trip_days`, the Untappd marts, and `mart.trip_checkins`, the first
cross-source view.

<!-- dprint-ignore -->
!!! note "Not yet implemented"
    The items below are planned follow-up changes. None of them is part of
    this stack yet.

1. **More marts:** further cross-source views in `mart`, such as check-ins
    matched to trips by location as well as by date.
2. **Workstation access:** a Traefik TCP route on `:5432` with Postgres
    STARTTLS gated by mTLS (client certificate), allowlisted to LAN and
    WireGuard. Its one-shot `warehouse-db-roles` gives `dw_mcp` its login,
    password `DW_MCP_PASSWORD`, connection limit, and read-only and timeout
    settings. A local stdio MCP server (Google MCP Toolbox) on the owner's
    workstation connects as `dw_mcp`, which can read only the typed and `mart`
    views, never the raw landing tables or private views.
3. **Presentation:** deferred. No dashboard or other off-site path is planned
    yet, so warehouse data does not leave the NAS except through the owner's
    own MCP client. A later presentation layer would own the `dw_bi` login and
    settings.
4. **Certifications feeder:** an automated job that writes `data.json` into
    the `certifications` inbox folder, for example from a Gitea mirror of the
    repository ([#1247](https://github.com/DevSecNinja/truenas-apps/pull/1247),
    not merged) or a checkout with a read-only deploy key. It needs no loader
    change; see [Certifications Data](#certifications-data).
5. **Renewal reminder:** a Signal message based on
    `certifications.expiring_soon`.
