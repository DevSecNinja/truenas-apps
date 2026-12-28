# TREK Airport Buffers

The TREK airport buffers job keeps "At the airport" and "Travel to Schiphol"
bookings in front of every upcoming flight in [TREK](trek.md). It signs in as a
TREK OAuth 2.1 machine client and writes through TREK's MCP endpoint over the
[Internal API gateway](../ARCHITECTURE.md#internal-api-gateway).

**Status, 2026-12-23:** implemented, first deployment pending. The first
deployment runs with `DRY_RUN: "true"`; follow the [rollout](#rollout).

## Why

TREK's day plan shows a flight only at its departure time. Getting to the
airport and waiting there take time the plan should show. The owner booked
these blocks by hand at first; the job keeps them for every flight, moves them
when a flight moves, and removes them when the flight is cancelled.

## Compose Files

- `services/trek-airport-buffers/compose.yaml`: the `trek-airport-buffers` job.
- `services/trek-airport-buffers/config/trek_airport_buffers.py`: the job, Python standard library only.
- `services/trek-airport-buffers/secret.sops.env`: `TREK_MCP_CLIENT_ID` and `TREK_MCP_CLIENT_SECRET`.
- `services/trek/compose.yaml`: labels for router `trek-api-trek-airport-buffers`.
- `services/_bootstrap/compose.yaml`: owns the internal `api-trek-airport-buffers` network.
- `services/traefik/compose.yaml`: joins `api-trek-airport-buffers` with alias `trek.internal-api`.
- `services/traefik/config/rules/middlewares.yml`: `internal-api-ipallowlist` admits `172.30.100.160/29`.

There is no web UI, DNS record, Traefik frontend router, Homepage entry or
Gatus endpoint. The result is visible in TREK and in the container log.

## How It Runs

```mermaid
flowchart TD
    Start["Container start"] --> Creds["Check credentials"]
    Creds -->|"placeholder or no trekcs_ prefix"| Exit["Exit 1, restart loop"]
    Creds --> Auth["Token, scope check, MCP session"]
    Auth --> Plan["Read trips, plan buffers, circuit breaker"]
    Plan --> Write["Write, or log would-* lines in dry run"]
    Write -->|"cycle=ok, heartbeat"| Wait["Sleep 3600 s"]
    Auth -->|"cycle=failed"| Retry["Sleep 300 s"]
    Plan -->|"cycle=failed"| Retry
    Write -->|"cycle=failed"| Retry
```

The container is long-running (`restart: unless-stopped`). It runs one cycle at
start, then one every `INTERVAL_SECONDS`; after a failed cycle it retries after
`RETRY_SECONDS`. DCCD (re)runs one-shot containers only on deployments, and the
`dccd.backup=oneshot` label is meant for backups. A loop is independent of DCCD
timing, turns unhealthy when TREK or authentication breaks, and needs no host
cron. This is not a backup job and has no `dccd.backup` label.

Each cycle:

1. Gets a token at `POST /oauth/token` (`client_credentials`, valid 1 h, no
    refresh token) and fails the cycle if a required scope is missing.
2. Opens an MCP session (`initialize`, `Mcp-Session-Id`).
3. Reads `list_trips`, then `get_trip_summary` for every non-archived trip
    the owner of the machine client owns, whatever its dates (a booked flight
    can fall outside the trip's date range). Trips shared with the owner by
    other users are never read or written. It then calls `get_airport` once
    per airport code per cycle, so changed airport data after a TREK upgrade
    is used from the next cycle on. Only TREK's tool-level "airport not
    found", or an airport without a two-letter country code, makes a flight
    skip as `unknown_airport`; an HTTP or transport failure during a lookup
    fails the cycle, so health reflects the outage.
4. Plans every create, update and delete, then applies the
    [circuit breaker](#idempotency-and-drift).
5. In a live run, before each write, re-reads the trip and then makes a fresh
    plan at the current time (the clock is read after the trip, so a slow read
    cannot approve a write to a buffer that has started meanwhile). The write
    happens only if that plan still contains the exact same action (operation,
    target and payload); otherwise the job logs
    `action=drop ... reason=changed_since_plan` and skips it.
6. Logs `cycle=ok`, writes the heartbeat file and closes the session with
    `DELETE /mcp`.

The healthcheck passes while the heartbeat in `/tmp` is younger than 2 h 15 min
(`start_period: 300s`). A failed cycle never refreshes it.

| Variable | Value | Meaning |
| - | - | - |
| `DRY_RUN` | `"true"` | Any value other than exactly `false` logs planned writes without making them |
| `INTERVAL_SECONDS` | `3600` | Pause after a successful cycle |
| `RETRY_SECONDS` | `300` | Pause after a failed cycle |
| `MAX_WRITES` | `20` (script default) | Circuit breaker: most writes per cycle |
| `MAX_DELETES` | `5` (script default) | Circuit breaker: most deletes per cycle |
| `CYCLE_DEADLINE_SECONDS` | `600` (script default) | Deadline for one whole cycle |
| `MAX_RETRIES` | `4` (script default) | Retries for reads: `429`, `502`, `503`, `504`, Traefik's plain-text `404` and connection errors. Writes: see below |

`400`, `401` and `403` fail the cycle at once, without retries.

A write tool call (`create_transport`, `update_transport`,
`delete_transport`) is never retried. Any failure on a write stops the cycle
with
`cycle=failed reason="POST /mcp: <reason> on a write; not retried, the next cycle reconciles"`.
The next cycle re-plans from a fresh read: if the write was committed after
all, it finds the booking by its marker, so no duplicate is created, and a
resend can never skip the pre-write re-check. Every request, including
reading its response body, ends at the cycle deadline.

## Rules

| Flight | Buffers |
| - | - |
| Every airport of the booking (from, stops, to) is in Schengen | `At the airport (<city>)`, 2 h, ending at the first departure |
| Any airport of the booking is outside Schengen | `At the airport (<city>)`, 3 h, ending at the first departure; ATL→AMS and HAN→AMS get 3 h |
| First departure is AMS | Also `Travel to Schiphol`, 30 min, ending where the airport block starts |
| Stopovers in one booking | One buffer set, before the first departure only |
| Connection | No buffer |

- **Scope:** every upcoming, not cancelled flight booking in every
    non-archived trip that the machine client's owner owns.
- **Connection:** a separate flight booking that departs from the airport where
    another flight of the same trip landed at most 6 h earlier
    (`CONNECTION_WINDOW`, inclusive). The window is real elapsed time (UTC),
    also across a DST change: 00:30 CEST to 06:30 CET on 31 October 2027 is
    7 h, so that is not a connection.
- **Schengen:** a static list of 29 ISO 3166-1 alpha-2 codes (December 2026).
    Cyprus is not a member yet: add `CY` to `SCHENGEN` when it joins.
- **Countries:** from TREK's `get_airport` (OurAirports data). Overseas
    territories such as `RE`, `GP`, `SJ`, `FO` and `GL` count as non-Schengen.
- **Times:** TREK local times of the departure airport. Durations are real
    elapsed time, so they stay correct across a DST change. A time-only
    booking time (`07:40`) takes the date of the booking's trip day. A
    date-only time (for example an imported flight without a clock) is not a
    time: the flight is skipped as `no_departure_time`, and a date-only
    arrival never makes another flight a connection. A skipped booking whose
    arrival time is known still marks the next flight as a connection.
- **Overnight and date-line flights:** departure and arrival are compared as
    real instants (UTC), so a flight that lands on an earlier calendar day
    across the date line is handled. A time-only arrival without its own date
    that would precede the departure lands on the next day (an overnight
    flight). An explicit arrival before the departure is inconsistent and
    never marks a connection.
- **Days:** a block that crosses midnight starts on the previous trip day, or
    on the departure day if the previous day is not in the trip. When neither
    is a trip day, the buffer is created without day ids.

Booking format:

| Field | Value |
| - | - |
| Type and status | `transport_other`, `confirmed`; no price, no endpoints |
| Title | `At the airport (<city>)` (city without a parenthetical, AMS is `Schiphol`) or `Travel to Schiphol`. Set on create only and never rewritten, so the owner may rename it |
| Notes | One summary line, then `[auto-buffer:airport:res-<flight id>]` or `[auto-buffer:travel-ams:res-<flight id>]` |

The six bookings 218 to 223 that the owner made by hand on 23 December 2026 in
trips 53 and 54 use this exact format, so the first run makes no writes for
them. A test covers this.

## Idempotency and Drift

The job matches buffers **only** by marker and type `transport_other`. The
markers in TREK are its whole state.

- **Updates:** times, day ids and notes when the flight changes. Notes are
    managed by the job; edit the title instead.
- **Deletes:** only marker buffers whose flight is cancelled, removed, became a
    connection or no longer needs that block (for example the departure moved
    away from AMS).
- **Duplicates:** duplicate markers keep the lowest id; the others are
    deleted. This runs only after the flight guards: duplicates of a flight
    that is past or cannot be evaluated are left alone, and a duplicate the
    owner set to `cancelled` is never deleted.
- **Never touched:** bookings without the marker, a marker on another type, a
    buffer the owner set to `cancelled` (the per-buffer opt-out), a buffer that
    has already started, past flights, archived trips, trips other users share
    with the owner, and flights with an
    unknown airport, an incomplete route or no departure time (logged as
    `action=skip`).
- **Re-check:** before each write in a live run, the job re-reads the trip,
    makes a fresh plan at the current time and writes only if that plan still
    contains the exact same action (operation, target and payload). Otherwise
    it logs `action=drop` and skips the write. This covers an owner cancelling
    the buffer, the flight being cancelled after planning and the trip being
    archived.
- **Circuit breaker:** more than `MAX_WRITES` (20) planned writes or more than
    `MAX_DELETES` (5) planned deletes in one cycle abort the cycle before the
    first write. Only actions from the original plan are ever written, so the
    limits hold after the re-check.

## Network and Router

```mermaid
flowchart LR
    JOB["trek-airport-buffers"] -->|"api-trek-airport-buffers network"| EP["Traefik :8446 internal-api + ipAllowList"]
    EP --> RTR["trek-api-trek-airport-buffers: ClientIP, token and MCP paths"]
    RTR -->|"X-Forwarded-Proto: https"| TREK["trek: client credentials, scoped token"]
```

| Layer | Control |
| - | - |
| `api-trek-airport-buffers` network | Internal bridge owned by `_bootstrap`, subnet `172.30.100.160/29` (dynamic `172.30.100.160/30`), IPv4-only; joined only by this job and Traefik. TREK does not join it |
| Traefik entrypoint | `internal-api` on `:8446`, not published; `internal-api-ipallowlist@file` admits `172.30.100.160/29`. Traefik has static address `172.30.100.166` and alias `trek.internal-api` |
| Router `trek-api-trek-airport-buffers` | ``Host(`trek.internal-api`)``, ``ClientIP(`172.30.100.160/29`)``, `POST` on `/oauth/token`, `POST` and `DELETE` on `/mcp`; `internal-api` entrypoint only; access logs and metrics enabled |
| Middlewares | `chain-internal-api-trek@file`. TREK checks the token audience (`APP_URL/mcp`, its default when no resource is sent), not `Host`, so there is no Host rewrite |
| TREK | Client credentials on `/oauth/token`; a token with exactly three scopes on `/mcp` |
| Script | Tool allowlist: `list_trips`, `get_trip_summary`, `get_airport` (read); `create_transport`, `update_transport`, `delete_transport` (write) |

The router is internal-api only and is not publicly routed, so no outer gate
(Forward Auth) applies. The controls are the unpublished entrypoint, the
entrypoint allowlist, the `ClientIP` pin, the path and method allowlist, and
TREK's own client authentication and scoped token. TREK's public browser
router does not serve this job. The job has no other egress and no internet
route.

## Security and Runtime

| Setting | Value |
| - | - |
| Image | `dhi.io/python:3.14-debian13`, same digest as the [TREK exporter](trek-export.md) |
| User | Direct `user: "3147:3147"` (`svc-app-trek-airport-buffers`) |
| Hardening | Read-only root, `cap_drop: ALL`, `no-new-privileges`, `mem_limit: 128m`, `pids_limit: 100` |
| Writable paths | `/tmp` tmpfs, 1 MiB, `noexec,nosuid` |
| Mounts | `./config:/app:ro` only |
| Network | `api-trek-airport-buffers` only; no ports |
| Init container | None: there are no writable volumes to prepare |

## Secrets

| Variable | Purpose |
| - | - |
| `TREK_MCP_CLIENT_ID` | Client ID of the TREK OAuth 2.1 machine client |
| `TREK_MCP_CLIENT_SECRET` | Its secret (`trekcs_` prefix), shown once by TREK |

Both are committed as `CHANGE_ME`. Before any request, the job refuses an empty
value, `GENERATE`, `CHANGE_ME` or a secret without the `trekcs_` prefix.

### Create the Machine Client

1. In TREK (desktop layout), open **Settings → Integrations → MCP
    Configuration → OAuth 2.1 Clients → New Client**.
2. Tick **Machine client (no browser login)**.
3. Application Name: `trek-airport-buffers`.
4. Allowed Scopes: `trips:read`, `reservations:write` and `geo:read` only.
5. Click **Register Client**, then copy the client ID and the `trekcs_` secret;
    TREK shows the secret once.

A machine client acts as the owner who created it. Each user can have up to 10
OAuth clients. The job fails every cycle without writing if a scope is missing
and logs a warning if the client has extra scopes.

### Revoke

In TREK, open **Settings → Integrations → MCP Configuration → OAuth 2.1
Clients** and use **Delete Client** or **Rotate Secret**. The next cycle fails
with `401` and writes nothing.

## Upstream Dependency Maintenance

Per [Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image | Flag | Confidence | Evidence | Decision |
| - | - | - | - | - |
| `dhi.io/python:3.14-debian13` | well maintained | medium | Docker Hardened Image, same digest as `trek-export`. See its [dated review](trek-export.md#upstream-dependency-maintenance): 2026-12-13, Python 3.14.11; Trivy 16 HIGH, 0 CRITICAL, none with a fixed version | Does not block |

The job uses the Python standard library only, so there are no third-party
Python packages to track. Only `svlnas` (amd64) runs this stack.

## Persistent State

None. `./config` is git-tracked and mounted read-only; there is no `./data`, no
database and no backup sidecar. The markers in TREK are the state, and TREK's
own [backup](trek.md#backup) covers them. See
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

## Logging

One line per write or skip, plus a cycle summary. Lines carry ids only: no
titles, names, tokens, secrets or domain (a test checks this). TREK also
records every MCP tool call in its own audit log.

```text
event=start dry_run=true interval=3600
action=would-create dry_run=true trip=54 flight=207 kind=airport
action=create dry_run=false trip=54 flight=207 kind=airport buffer=1001
action=update dry_run=false trip=54 flight=207 kind=airport buffer=1001 changed=notes,reservation_end_time,reservation_time
action=delete dry_run=false trip=54 flight=207 kind=airport buffer=1001 reason=flight_cancelled
action=drop trip=54 flight=208 kind=travel-ams reason=changed_since_plan
action=skip trip=54 flight=207 reason=unknown_airport
cycle=ok dry_run=false trips=2 writes=1 deletes=0
cycle=failed reason="..."
```

Delete reasons: `flight_cancelled`, `flight_gone`, `connection`, `not_needed`,
`duplicate`. Skip reasons: `unknown_airport`, `incomplete_route`,
`no_airports`, `no_departure_time`. In the cycle summary, `writes=` and
`deletes=` count the writes and deletes made (or, in a dry run, planned);
dropped actions are not counted. Read the log in Dozzle
(`trek-airport-buffers`).

## Troubleshooting

| Symptom | Cause | Fix |
| - | - | - |
| `ERROR: TREK_MCP_CLIENT_ID and TREK_MCP_CLIENT_SECRET must be populated` or `must be a TREK client secret`, restart loop | Secrets empty, placeholders or not a `trekcs_` secret | [Set the secrets](#secrets) and redeploy |
| `cycle=failed reason="POST /oauth/token: HTTP 401 ..."` | Client deleted, rotated or mistyped | Create a new client and update both secrets |
| `machine client lacks scopes: ...` | A required scope is unticked | Recreate the client with the three scopes |
| `event=retry ... reason=gateway_404` lines, then `cycle=failed` | Router not loaded yet (TREK redeploying), or the gateway network and router are not deployed | Wait for the next retry; check that `_bootstrap`, Traefik and TREK are deployed |
| `circuit breaker: ...` | Many changes at once, for example an imported trip or many cancelled flights | Check TREK first, then raise `MAX_WRITES` or `MAX_DELETES` in `compose.yaml` for one deployment |
| `cycle=failed reason="POST /mcp: ... on a write; not retried, the next cycle reconciles"` | A write failed: TREK or the gateway timed out, failed or rate-limited it | Nothing: the next cycle, 5 minutes later, re-plans and reconciles by marker. Check TREK if it repeats |
| `action=drop ... reason=changed_since_plan` | The trip changed between planning and the write | None needed |
| `action=skip ... reason=unknown_airport` | TREK's airport data lacks the IATA code, or the airport has no two-letter country | Fix the flight's airport in TREK |
| `action=skip ... reason=incomplete_route` | An endpoint of the flight's route has no airport code | Add the missing airport to the flight in TREK |
| Container unhealthy | Last successful cycle older than 2 h 15 min | Read the `cycle=failed` lines |

## Rollout

The gateway network and router (`api-trek-airport-buffers`,
`trek-api-trek-airport-buffers`) are merged in an earlier pull request and must
be deployed first.

1. [Create the machine client](#create-the-machine-client) in TREK.
2. In your checkout of the PR branch, before merge, set both secrets on the
    Windows workstation and commit the change signed:

    ```powershell
    mise install; Invoke-SopsOp -File services/trek-airport-buffers/secret.sops.env -Variable TREK_MCP_CLIENT_ID, TREK_MCP_CLIENT_SECRET
    ```

3. After merge, on `svlnas` with the aliases from
    `/mnt/vm-pool/apps/scripts/aliases.sh` sourced, pull and decrypt the job:

    ```sh
    dccd-app trek-airport-buffers
    ```

    Expected: dccd reports that the TrueNAS app config directory for
    `trek-airport-buffers` is missing and skips deployment.

4. Provision the account and dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh trek-airport-buffers
    ```

5. In the TrueNAS UI, create a Custom App named **`trek-airport-buffers`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/trek-airport-buffers/compose.yaml
    services: {}
    ```

6. Deploy all apps:

    ```sh
    dccd-all
    ```

7. In Dozzle, open `trek-airport-buffers` and check:
    - One `cycle=ok dry_run=true` line.
    - No `would-*` lines for flights 205 to 208, because their six hand-made
        buffers already exist; only flights added since then get lines.
    - The container status is healthy.
8. Open a one-line PR that sets `DRY_RUN: "false"`, merge it and run
    `dccd-all`. Check the next cycle's `action=` lines and the bookings in TREK.

See the [brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and [TREK airport buffers dataset](../INFRASTRUCTURE.md#trek-airport-buffers-dataset).

## Tests

`tests/trek-airport-buffers` runs in the `trek-airport-buffers-tests` lefthook
command (300-second timeout).

| File | Covers |
| - | - |
| `job.bats` | The rules, drift handling, pre-write re-plan, circuit breaker, write failures, the cycle deadline, incomplete routes, the DST connection window, lookup outages, scope and credential checks and log privacy, against an in-memory fake of TREK's token and MCP endpoints (`helpers/`) with synthetic data |
| `compose.bats` | Hardening, dry-run default, healthcheck heartbeat age and the registry entry for UID 3147 |
| `gateway.bats` | The consumer network, Traefik's address and alias, and the router's paths, methods and `ClientIP` pin |

## Upgrade Notes

- **Python image:** Renovate updates `dhi.io/python` (tag and digest) for this
    job and the TREK exporter together.
- **TREK:** after a TREK upgrade, check that the six MCP tools and the
    three scopes still exist and that the next cycle logs `cycle=ok`.
- **Schengen:** update `SCHENGEN` in the script when membership changes.
