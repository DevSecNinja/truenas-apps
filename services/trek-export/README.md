# TREK Exporter

The TREK exporter keeps an organized, human- and machine-readable copy of every
[TREK](trek.md) trip under `./data/export`. It reads TREK's read-only Public
API v1 through the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway)
and runs as a one-shot backup job on every DCCD deployment.

**Status, 2026-12-13:** implemented, first deployment pending. This change is
stacked on pull request #1278; follow the [rollout](#rollout) after both merge.

## Why

TREK's own recovery path is an encrypted SQLite dump plus uploads
([TREK backup](trek.md#backup)). That restores TREK, but only into a working
TREK of a compatible version. A trip deleted in TREK is gone at once, database
dumps rotate after 48 hours and snapshots expire. The exporter adds a copy
that needs no TREK to read:

- JSON with every field the API returns, for scripts and later imports.
- Markdown itineraries for people.
- GPX waypoints and an ICS calendar for map and calendar tools.
- A tombstone copy of every trip deleted in TREK.

It supplements `trek-db-backup` and does not replace it. The export holds no
users, sessions, uploaded files, budgets or packing lists
([gaps](#gaps-and-other-exports)).

## Compose Files

- `services/trek-export/compose.yaml`: `trek-export-init` and `trek-export`.
- `services/trek-export/config/trek_export.py`: the exporter, Python standard library only.
- `services/trek-export/secret.sops.env`: `TREK_API_KEY`.
- `services/trek/compose.yaml`: labels for router `trek-api-trek-export`.
- `services/_bootstrap/compose.yaml`: owns the internal `api-trek-export` network.
- `services/traefik/compose.yaml`: joins `api-trek-export` with alias `trek.internal-api`.
- `services/traefik/config/rules/middlewares-chains.yml`: `chain-internal-api-trek`.
- `services/traefik/config/rules/middlewares.yml`: `internal-api-ipallowlist` admits `172.30.100.48/29`.
- `scripts/dccd.sh`: `dccd.backup=oneshot` support in the `-B` backup check.

## Access

There is no web UI, DNS record, Traefik frontend router, Homepage entry or Gatus
HTTP endpoint; there is nothing to probe. Read the output on the host. The tree
is owned by `svc-app-trek-export` with private modes, so use `sudo`.

| What       | Path                                                                        |
| ---------- | --------------------------------------------------------------------------- |
| Start page | `services/trek-export/data/export/index.md`                                 |
| One trip   | `services/trek-export/data/export/trips/<YYYY>/<start-date>_<slug>/trip.md` |
| Calendar   | `services/trek-export/data/export/trips.ics`                                |
| Last run   | `services/trek-export/data/state/last-run.json`                             |
| Run result | Backup Job Check section of the `dccd.sh -B` output                         |

## How It Runs

```mermaid
flowchart TD
    Deploy["DCCD deployment: cron or dccd-all"] --> Init["trek-export-init: check key, prepare ./data"]
    Init -->|completed successfully| Export["trek-export: fetch all, then write"]
    Export -->|"exit 0 and marker line"| Check["dccd.sh -B: Backup Job Check"]
    Check -->|failure| Gatus["Gatus docker-compose-cd alert"]
```

DCCD starts the job with the database backup sidecars on every deployment: the
documented 15-minute `dccd.sh -t -f` cron and `dccd-all`. The container has
`restart: "no"` and exits after one run, so its cadence follows the DCCD cron,
like the [database dumps](../BACKUP.md#how-they-run). Compose scheduled jobs
(#1227) remain gated. Once they are approved, the backups and this export can
move to a nightly schedule together.

Each run:

1. `trek-export-init` rejects an empty `TREK_API_KEY`, the `GENERATE` and
    `CHANGE_ME` sentinels, and any value that does not start with `trek_`.
    It then creates `./data/export` and `./data/state` owned by `3137:3137`
    with mode `0700`.
2. The exporter fetches everything before writing anything:
    `GET /api/v1/trips`, then `GET /api/v1/trips/{id}` for each trip (no
    `include` parameter, which returns the whole trip), then
    `GET /api/v1/bucket-list` and `GET /api/v1/stats`. That is N + 3 requests,
    about 35 for 30 trips. A trip that returns `404` between the list and its
    fetch is skipped.
3. Requests are paced 0.6 s apart, under TREK's limit of 120 requests per
    minute per user. `429`, `502`, `503`, `504` and Traefik's plain-text `404`
    (the router is not loaded yet, for example while DCCD redeploys TREK right
    after this job) are retried up to 8 times with backoff, about 2.5 minutes,
    honouring `Retry-After`. A 900-second deadline covers the whole fetch,
    including successful requests and each request's timeout.
4. The run fails closed: `401`, `403`, any other HTTP error, an expired
    deadline or an unexpected payload (including a JSON `null` trip) aborts it
    with no changes on disk.
5. The [empty-list guard](#troubleshooting) runs.
6. Every output file is rendered in memory. A payload that cannot be rendered
    aborts the run here, still with no changes on disk.
7. Deleted and renamed trips are moved, then the changed files are written.
8. The last stdout line is the marker that DCCD checks.

```text
dccd.backup: complete trips=N changed=C moved=M deleted=D
dccd.backup: failed <reason>
```

The key travels only in the `Authorization: Bearer` header, never in a query
string, and is never printed.

`dccd.sh -B` is on by default in `dccd-all` (`DCCD_CHECK_BACKUPS=0` disables
it). It finds the job through its `dccd.backup=oneshot` label and applies the
[labelled one-shot contract](../BACKUP.md#labelled-one-shot-backup-jobs-dccdbackuponeshot):
exit `0`, freshness within 48 hours, exactly one `dccd.backup: complete` line
and no `dccd.backup: failed` line since the latest start. Success prints:

```text
trek-export: successful backup job confirmed in logs (Xm ago)
```

A failure makes `dccd.sh` exit `1`, which DCCD reports to the Gatus
`docker-compose-cd` endpoint (email alert). The per-app `backup-check.sh` hook
was not usable: it skips apps without a running container, and this job has
normally exited by the time the check runs.

`MIN_RUNTIME_SECONDS=4` keeps a fast successful run alive past the first health
probe so `docker compose up --wait` accepts it. An early failure exits first
and fails the deployment.

## Output Layout

```text
data/export/
    index.json
    index.md
    bucket-list.json
    stats.json
    trips.ics
    trips/
        <YYYY>/<start-date>_<slug>/
            trip.json
            trip.md
            trip.gpx
        undated/<slug>/
    _deleted/<original path>/
data/state/
    manifest.json
    last-run.json
```

| File               | Content                                                                                                                                                        |
| ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `index.json`       | One entry per trip: id, title, dates, archived flag, day count, place count, path                                                                              |
| `index.md`         | One table per year, newest year first, `Undated` last; links to each `trip.md`                                                                                 |
| `bucket-list.json` | `GET /api/v1/bucket-list` as returned                                                                                                                          |
| `stats.json`       | `GET /api/v1/stats` as returned; changes daily by design (`next_trip.days_until`)                                                                              |
| `trips.ics`        | All dated trips in one calendar; see [ICS and GPX](#ics-and-gpx-decision)                                                                                      |
| `trip.json`        | Full v1 trip payload with sorted keys                                                                                                                          |
| `trip.md`          | Readable itinerary: facts, description, stays table, per-day notes, places and bookings, unplanned places, unscheduled bookings. User text is Markdown-escaped |
| `trip.gpx`         | GPX 1.1 waypoints from planned places, unplanned places and stays that have coordinates                                                                        |
| `manifest.json`    | Trip id to path map of the last run, for reference only. The exporter rebuilds that map from the `id` in each `trip.json` on disk                              |
| `last-run.json`    | Counts and `finished_at` of the last successful run                                                                                                            |

Path rules:

- The slug is the title folded to ASCII, lowercase words joined by `-`, at most
    60 characters, with `trip-<id>` as the fallback.
- Trips without a valid start date go under `trips/undated/<slug>/`.
- If two trips share a path, the lowest id keeps it and the others get `-<id>`.
    If that name is also taken (another trip's title already ends in it), a
    further `-2`, `-3` suffix keeps every path unique.
- A re-dated or renamed trip is moved to its new path.

Writes are atomic (temporary file, `fsync`, `os.replace`) and are skipped when
the bytes are identical. Unchanged trips keep identical bytes and modification
times, so snapshots and replication carry only real changes; `stats.json` is the
expected daily exception.

## API Coverage

Verified against v5.3.0 source and wiki; live measurement: see below.

| Data                                                                                    | Endpoint                  | Scope            | Export file                                                  |
| --------------------------------------------------------------------------------------- | ------------------------- | ---------------- | ------------------------------------------------------------ |
| Trip list and summary fields                                                            | `GET /api/v1/trips`       | `trips`          | `index.json`, `index.md`, `trip.json`                        |
| Days: date, number, title, notes                                                        | `GET /api/v1/trips/{id}`  | `days`           | `trip.json`, `trip.md`                                       |
| Planned places in order, with coordinates, times, duration, category and transport mode | `GET /api/v1/trips/{id}`  | `places`         | `trip.json`, `trip.md`, `trip.gpx`, `trips.ics` (timed only) |
| Unplanned places                                                                        | `GET /api/v1/trips/{id}`  | `places`         | `trip.json`, `trip.md`, `trip.gpx`                           |
| Timed day notes                                                                         | `GET /api/v1/trips/{id}`  | `notes`          | `trip.json`, `trip.md`                                       |
| Reservations on days and unscheduled                                                    | `GET /api/v1/trips/{id}`  | `reservations`   | `trip.json`, `trip.md`, `trips.ics`                          |
| Accommodations with resolved dates and check-in/check-out                               | `GET /api/v1/trips/{id}`  | `accommodations` | `trip.json`, `trip.md`, `trips.ics`, `trip.gpx`              |
| Travellers by display name                                                              | `GET /api/v1/trips/{id}`  | `travellers`     | `trip.json`, `trip.md`                                       |
| Bucket list                                                                             | `GET /api/v1/bucket-list` | `bucket-list`    | `bucket-list.json`                                           |
| Totals, last trip and next trip                                                         | `GET /api/v1/stats`       | `stats`          | `stats.json`                                                 |

- The `trips` scope is the entry ticket for both trip endpoints. A section
    that is named but not granted returns `403`.
- v1 only ever adds fields. `trip.json` stores the whole payload, so new fields
    appear without an exporter change.
- v1 exposes no internal ids except the trip id.
- v1 has no `?since=` filter and no webhooks, so the exporter polls the full
    set on every run.

### Live measurement (TREK 5.3.0, synthetic data)

Recorded on 2026-12-13 against a disposable TREK 5.3.0 (the digest pinned in
`services/trek/compose.yaml`) with synthetic trips: dated and undated trips,
two trips with the same name and start date, planned and unplanned places, a
timed day note, a flight booking, an unscheduled booking, a stay, a guest
traveller and a bucket-list item. The gateway was a disposable Traefik 3.7.19
loaded with this repository's router rule, allowlist and chain, on networks
with the production subnets.

TREK behaviour:

- Plain HTTP to `/api/v1/*` returns `301` to `APP_URL` when `FORCE_HTTPS=true`.
    With `X-Forwarded-Proto: https` it is served, and `Host: trek.internal-api`
    is accepted.
- No key returns `401` with `{"error":"API token required","code":"API_TOKEN_REQUIRED"}`.
    `Authorization: Bearer` and `X-API-Key` both work.
- A key with all nine scopes returned `200` on all four endpoints. An unknown
    trip id returns `404`.
- A key narrowed to `trips` and `days` returned the trip with the other
    sections left out (`200`), `403` for `?include=places`, and `403` for
    `/api/v1/bucket-list`. The exporter never sends `include`, so a narrowed
    key silently exports less: tick all nine scopes.
- The payload matches the v1 schema field for field. Two details matter for
    the export:
    - A stay created in TREK also appears as a `hotel` booking whose `time` is
        a date only (`2026-06-14`); `trips.ics` turns such bookings into
        all-day events.
    - A trip guest is listed under `travellers` by a synthetic name
        (`guest-<uuid>`), not the display name entered in TREK.
- New trips without dates get seven undated days, which the index counts.
- Minting API keys shares the login rate limiter (5 attempts per window).

Gateway and exporter:

- From `api-trek-export`, `GET` on `/api/v1/trips`, `/api/v1/trips/{id}`,
    `/api/v1/bucket-list` and `/api/v1/stats` returned `200`.
- `POST /api/v1/trips`, `DELETE /api/v1/trips/{id}`, `/api/v1/trips/{id}/days`,
    `/api/trips`, `/api/auth/app-config` and `/api/feed/user/{token}.ics`
    returned `404` (no router).
- A second admitted consumer subnet (a stand-in for another `api-*`
    network) and a network outside the allowlist both got `404`: the
    `ClientIP` matcher keeps other consumers off this router.
- The exporter in `dhi.io/python:3.14-debian13`, as `3137:3137` with a
    read-only root, all capabilities dropped and only the internal network,
    after `trek-export-init` ran with the Compose command, printed
    `dccd.backup: complete trips=3 changed=14 moved=0 deleted=0`. An immediate
    second run printed `changed=0`.

## Gaps and Other Exports

Public API v1 does not cover everything TREK stores:

| Data                                                                      | Where it is available                                               | Worth exporting                |
| ------------------------------------------------------------------------- | ------------------------------------------------------------------- | ------------------------------ |
| Budget items, costs and settlements                                       | MCP `list_budget_items`, `list_settlements`                         | Yes                            |
| Files and booking documents                                               | MCP `list_trip_files`, `read_trip_file`                             | Maybe: binary content and size |
| Packing lists and todos                                                   | MCP                                                                 | Yes, cheap                     |
| Collab notes, polls and chat; journal and journeys                        | MCP                                                                 | Journal yes, chat low          |
| Atlas details, visited regions, Vacay                                     | Outside v1                                                          | Low                            |
| Time zones, booking legs and endpoints, internal ids, guest display names | Not in v1 by design                                                 | Not available                  |
| Tour, hike and recorded GPX tracks                                        | Session-only `export.gpx`; MCP `export_trip_gpx`, `export_tour_gpx` | Yes, for hikers                |
| KML and PDF                                                               | Session only; presentation formats                                  | No                             |

The [MCP supplement](#proposed-mcp-supplement) would close the most useful gaps.

### ICS and GPX Decision

TREK's own ICS adds time zones, per-leg flight events and car pickup and
drop-off events. Its all-trips feed (`/api/feed/user/{token}.ics`) leaves out
archived trips and trips that ended more than 90 days ago, carries its secret
token in the URL path, and stamps `DTSTAMP` with the request time. The per-trip
`.ics` download needs a browser session.

Decision: `trips.ics` is generated from v1. It covers all trips, is
deterministic, and needs no extra secret or route.

- CRLF line endings and RFC 5545 line folding.
- Floating local times, because v1 has no time zones.
- `DTSTAMP` comes from each trip's `updated_at`, so the file changes only when a
    trip changes.
- Events: the trip (all-day), stays (all-day), places with a time (end from
    `end_time` or the duration), bookings on their day (timed, or all-day without
    a time), and unscheduled bookings that carry a full date and time.

TREK's GPX and KML exports need a session or MCP. v1 already returns
coordinates, so `trip.gpx` waypoints are generated locally. Recorded tracks
would need MCP.

## Deleted-Trip Policy

Trips that TREK no longer returns are moved to `_deleted/<original path>/`
instead of being deleted. Nothing under `_deleted/` is purged automatically;
the owner prunes it manually.

Deletion in TREK is permanent, database dumps rotate after 48 hours and
snapshots expire, so the tombstone keeps the last readable copy. When a target
under `_deleted/` already exists, the moved directory gets a `.2`, `.3` suffix.
The exporter decides what is on disk from the `id` in each `trip.json`, not
from a state file, so a lost `./data/state` cannot overwrite a retained copy.
Relocations pass through a `.moving/` staging directory; a trip left there by
an interrupted run is moved to its path again, or to
`_deleted/trips/interrupted/<id>/` if TREK no longer has it.
If a renamed trip's new path is still occupied by an old directory, that
directory is moved to `_deleted/` first.

## Network and Router

```mermaid
flowchart LR
    EXP["trek-export"] -->|"api-trek-export network"| EP["Traefik :8446 internal-api + ipAllowList"]
    EP --> RTR["trek-api-trek-export: ClientIP, GET, four paths"]
    RTR -->|"X-Forwarded-Proto: https"| TREK["trek: API key required"]
```

| Layer                         | Control                                                                                                                                                                                        |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `api-trek-export` network     | Internal bridge owned by `_bootstrap`, subnet `172.30.100.48/29` (dynamic `172.30.100.48/30`); joined only by `trek-export` and Traefik. TREK does not join it                                 |
| Traefik entrypoint            | `internal-api` on `:8446`, not published; `internal-api-ipallowlist@file` admits `172.30.100.48/29`. Traefik has static address `172.30.100.54` and alias `trek.internal-api`                  |
| Router `trek-api-trek-export` | ``Host(`trek.internal-api`)``, ``ClientIP(`172.30.100.48/29`)``, `GET` only, four paths below, `internal-api` entrypoint only; access logs and metrics enabled                                 |
| Middlewares                   | `chain-internal-api-trek@file`: `middlewares-rate-limit` and `middlewares-trek-secure-headers`, which sets `X-Forwarded-Proto: https`. TREK does not check `Host`, so there is no Host rewrite |
| TREK                          | Every request still needs the read-only API key                                                                                                                                                |

Allowed paths: `/api/v1/trips`, `^/api/v1/trips/[0-9]+$` (`PathRegexp`),
`/api/v1/bucket-list` and `/api/v1/stats`. Other paths and methods do not match
the router.

The headers middleware is required: with `FORCE_HTTPS=true`, TREK answers plain
HTTP with a `301` unless `X-Forwarded-Proto` is `https` (see the
[live measurement](#live-measurement-trek-530-synthetic-data)). The router
meets the outer-gate rule from pull request #1280: every `internal-api` router
matches `ClientIP`, `Method` and `Path`.

The exporter has no other egress and no internet route. Denied calls appear in
Traefik's access log; successful calls are counted in
`traefik_router_requests_total{router="trek-api-trek-export@docker"}`. See
[Internal API observability](../ARCHITECTURE.md#internal-api-observability).

## Security and Runtime

| Service            | Image                                                    | Isolation                                                                                                                                     |
| ------------------ | -------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `trek-export`      | `dhi.io/python:3.14-debian13` (Renovate pins the digest) | Direct `user: "3137:3137"`; read-only root; `cap_drop: ALL`; `no-new-privileges`; `/tmp` tmpfs `noexec,nosuid`, 16 MB; only `api-trek-export` |
| `trek-export-init` | `docker.io/library/busybox:1.38.0`                       | Root one-shot; `network_mode: none`; read-only root; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`; touches only `./data`, never `./config`          |

- Memory: init `64m`, exporter `128m`. PID limit `100` for both.
- `./config` is mounted read-only at `/app`; the exporter writes only to
    `/export` (`./data/export`) and `/state` (`./data/state`) with umask `077`.
- The image tag is committed without a digest, per the
    [DHI rule](../ARCHITECTURE.md#image-selection-docker-hardened-images);
    Renovate pins the digest.
- The key is read-only by design and is scoped to the nine sections below. It
    cannot change trips even if it leaks.

## Secrets

| Variable       | Purpose                                                                                                                             |
| -------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| `TREK_API_KEY` | TREK Public API key (`trek_` followed by 48 characters). Committed with the `CHANGE_ME` sentinel; init fails closed until it is set |

Create the key in TREK:

1. Open **Settings → Integrations → API Keys → Create key** in the desktop
    layout. The phone layout has no API Keys section.
2. Name it, for example `trek-export`.
3. Tick all nine scopes: `trips`, `days`, `places`, `notes`, `reservations`,
    `accommodations`, `travellers`, `bucket-list`, `stats`.
4. Copy the key; TREK shows it once.

Each user can have up to ten keys. Delete the key in TREK to revoke it; the
next call returns `401` immediately. API keys and MCP tokens are not
interchangeable.

Set the value on a Windows workstation with the PowerShell DotfilesHelpers
module, then commit the change signed:

```powershell
Invoke-SopsOp -File services/trek-export/secret.sops.env -Variable TREK_API_KEY
```

## Upstream Dependency Maintenance

Per [Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image                              | Flag            | Confidence | Evidence                                                                                                                                                                                                                                                                                                                 | Decision       |
| ---------------------------------- | --------------- | ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------- |
| `dhi.io/python:3.14-debian13`      | well maintained | medium     | Docker Hardened Image. Re-scanned 2026-12-13 for this change: amd64 digest `sha256:380cda1276fb84ea1f5021e15ecd67beae4cbbd10e31a0eb16b678440b70cc9a` (built 2026-12-12), Python 3.14.11, OpenSSL 3.5.10, Debian 13.8; Trivy: 16 HIGH, 0 CRITICAL, none with a fixed version. Matches the #1247 review of the same digest | Does not block |
| `docker.io/library/busybox:1.38.0` | n/a             | n/a        | Same pinned digest as the other init containers in this repository                                                                                                                                                                                                                                                       | Reused         |

The exporter uses the Python standard library only, so there are no
third-party Python packages to track. Only `svlnas` (amd64) runs this stack.

## Persistent State

| Path            | Classification                                                                                                                                      | Coverage        |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- |
| `./data/export` | Derived export: regenerable while the trips still exist in TREK. `_deleted/` tombstones are not regenerable, because TREK no longer has those trips | vm-pool 3-layer |
| `./data/state`  | Informational: `manifest.json` and `last-run.json`. Losing it loses nothing, because the export tree records each trip id                           | vm-pool 3-layer |

There is no database, so there is no `db-backup` sidecar. The dataset
`vm-pool/apps/services/trek-export` is covered by ZFS snapshots,
archive-pool replication and Azure Cloud Sync; see
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

## Troubleshooting

| Symptom                                                            | Cause                                                                                                 | Fix                                                                                       |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| `trek-export-init` exits 1 with an `ERROR: ... TREK_API_KEY` line  | `TREK_API_KEY` is empty, still `CHANGE_ME`, or not a `trek_` key                                      | [Set the key](#secrets) and redeploy                                                      |
| `dccd.backup: failed GET /api/v1/trips: HTTP 401`                  | Key deleted, rotated or mistyped                                                                      | Create a new key and update the secret                                                    |
| `HTTP 403` on `/api/v1/trips`, the bucket list or the stats        | The `trips`, `bucket-list` or `stats` scope is unticked; TREK's response names it in `required_scope` | Recreate the key with all nine scopes                                                     |
| A trip's export lacks places, notes, bookings, stays or travellers | The key was narrowed: unticked sections are silently left out                                         | Recreate the key with all nine scopes                                                     |
| `TREK returned no trips but N were exported before`                | Empty-list guard: TREK returned no trips while the export holds some                                  | Check TREK first. If the trips really are gone, set `EXPORT_ALLOW_EMPTY=true` for one run |
| `retrying GET … (HTTP 429)` lines, then failure                    | TREK's per-user rate limit, which other clients of the same user share                                | Wait and redeploy; the exporter already honours `Retry-After`                             |
| `expected one 'dccd.backup: complete' line …, found 0`             | The run crashed or was killed before printing its marker                                              | Read `docker logs trek-export`                                                            |

Every failure leaves the export unchanged.

## Proposed MCP Supplement

Not built; a follow-up issue only.

- A second router, `trek-mcp-api-trek-export` (`POST` on `/mcp` only, with
    `ClientIP`), or a separate consumer.
- The credential must be an OAuth client with read-only scopes: a static MCP
    token drives every tool, including writes.
- Outputs: `budget.json`, `packing.json`, `todos.json` and a size-capped
    `files/` directory per trip.
- Coordinate with OpenClaw's read-only TREK MCP work (#1276).

## Optional Git Repository Export

Not built. A post-step could commit `data/export` to a private Git repository.
Bot commits conflict with the rule that every commit is signed through the
owner's signing agent (1Password), which a headless job cannot use.

| Option                                                                             | Trade-off                                                  |
| ---------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| (a) Dedicated bot SSH signing key and deploy key in SOPS, signed as the bot        | Needs a documented, explicit exception to the signing rule |
| (b) The job keeps the tree current; the owner commits from the workstation, signed | No new credential or egress; commits happen on demand      |
| (c) Unsigned bot commits in a repository without signature requirements            | Weakest                                                    |

Options (a) and (c) also need a new egress path to GitHub (a per-service Squid
allowlist), which widens the no-egress boundary. Recommendation: (b), or (a)
with an explicit exception.

## Rollout

Run after pull request #1278 and this change merge.

1. Create the key in TREK ([Secrets](#secrets)).
2. On the branch, before merge, set the secret and commit it signed:

    ```powershell
    Invoke-SopsOp -File services/trek-export/secret.sops.env -Variable TREK_API_KEY
    ```

3. On `svlnas`, with the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh`
    sourced, create `api-trek-export` before Traefik redeploys, then apply
    TREK's new router labels before the exporter's first run (DCCD deploys
    `trek-export` before `trek`, because `-` sorts before `/`):

    ```sh
    dccd-app _bootstrap
    dccd-app trek
    ```

    Later deployments need no special order: when TREK is redeployed after the
    exporter, its plain-text gateway `404` or `502` is retried for about 2.5
    minutes.

4. Pull and decrypt the exporter:

    ```sh
    dccd-app trek-export
    ```

    Expected: dccd reports that the TrueNAS app config directory for
    `trek-export` is missing and skips deployment.

5. Provision the `svc-app-trek-export` account and the
    `vm-pool/apps/services/trek-export` dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh trek-export
    ```

6. In the TrueNAS UI, create a Custom App named **`trek-export`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/trek-export/compose.yaml
    services: {}
    ```

7. Deploy all apps:

    ```sh
    dccd-all
    ```

8. Verify:
    - The Backup Job Check shows
        `trek-export: successful backup job confirmed in logs (…)`.
    - `services/trek-export/data/export/index.md` lists the trips.
    - Traefik metrics show requests for router `trek-api-trek-export`.

See the [brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and [TREK exporter dataset](../INFRASTRUCTURE.md#trek-exporter-dataset).

## Upgrade Notes

- **Python image:** Renovate updates the digest of `dhi.io/python:3.14-debian13`.
    A new Python minor version is a manual tag change; the exporter uses only
    the standard library.
- **TREK:** v1 only adds fields, and `trip.json` keeps the whole payload. After
    a TREK upgrade, check that the four paths still match the router and that
    the next run reports `complete`.
- **Router paths:** a new endpoint needs both an exporter change and a new
    `Path` in `trek-api-trek-export`.
