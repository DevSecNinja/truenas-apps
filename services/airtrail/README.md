# AirTrail

[AirTrail](https://github.com/johanohly/AirTrail) is a self-hosted flight log.
It records past and planned flights, shows them on a world map, and keeps
per-user statistics. In this repository it also serves as a read-only flight
source for [TREK](trek.md).

<!-- dprint-ignore -->
!!! warning "Image gate cleared by an owner-accepted exception"
    AirTrail `v3.15.1` has 57 fixable HIGH/CRITICAL findings (scan
    2026-12-16). The owner accepted all 57 on 2026-12-16 (chat instruction),
    and `.trivyignore.yaml` scopes each one to its exact in-image path and
    package version until 2027-03-16. The owner still fills in the approval
    fields of the [accepted exception](#accepted-exception) personally, and
    still has to decide on the
    [`nfrastack/db-backup` 4.9.2 sidecar](#open-decision-db-backup-sidecar).
    See [Adoption Status](#adoption-status-2026-12-16).

## Why

- Keep a personal flight history on TrueNAS instead of a hosted service.
- Let TREK import flights into trips through the
    [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway), read-only,
    without placing TREK behind Forward Auth.
- Supersedes the stale draft PR
    [#489](https://github.com/DevSecNinja/truenas-apps/pull/489).

## Adoption Status (2026-12-16)

### Image Scan

Trivy `0.76.0` scanned the pinned image
`docker.io/johly/airtrail:v3.15.1@sha256:0d81f5f09affe6ece156cdd504a9dc573cac45014ddf73555a5ef1da65c4654b`
on `linux/amd64`
(`sha256:ae3173e842799f4b70be04e7f6358b552316ace7aa56824fbbf375d487142e60`),
HIGH and CRITICAL with a fixed version only. It reported **57 findings**.

| Layer                                                            | Rows | Packages and CVEs                                                                                                                                                                                                                                                                                                                                                                       | Applicability                                                                                                                          |
| ---------------------------------------------------------------- | ---- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| Debian 12.15 base (`node:22-slim`)                               | 18   | util-linux family CVE-2026-53613 (`bsdutils`, `libblkid1`, `libmount1`, `libsmartcols1`, `libuuid1`, `mount`, `util-linux`, `util-linux-extra`); glibc CVE-2026-136270 (`libc6`, `libc-bin`); PAM CVE-2025-6020 (`libpam0g`, `libpam-modules`, `libpam-modules-bin`, `libpam-runtime`); shadow CVE-2026-150246 (`login`, `passwd`); `zlib1g` CVE-2026-85091; `libzstd1` CVE-2026-124851 | Node loads glibc; it bundles its own zlib 1.4 and zstd 1.6.0, so `zlib1g` and `libzstd1` are not loaded. The rest are unused CLI tools |
| npm bundled in the base image (`usr/local/lib/node_modules/npm`) | 35   | `tar` 7.5.22 (22 CVEs, CVE-2026-140118 to CVE-2026-140252); `brace-expansion` 2.0.2 (5); `cross-spawn` 7.0.6 (CVE-2026-137197 and CVE-2026-137198 HIGH, CVE-2026-137199 CRITICAL); `pacote` 19.0.2/20.0.1 (CVE-2026-9496); `sigstore` 3.1.0 (CVE-2026-48815); `picomatch` 4.0.3 (CVE-2026-33671); `ip-address` 10.1.0 (CVE-2026-69192)                                                  | The entrypoint never runs npm                                                                                                          |
| App `node_modules`                                               | 4    | 4 CVEs: `cross-spawn` 7.0.6 (CVE-2026-137199 CRITICAL, CVE-2026-137198, CVE-2026-137197) and `body-parser` 2.3.0 (CVE-2026-111181), both transitive through `@modelcontextprotocol/sdk` 1.32.2                                                                                                                                                                                          | No static import path from the AirTrail build (below)                                                                                  |

Static reachability evidence for the app layer: the AirTrail build imports only
`@modelcontextprotocol/sdk/server/mcp.js` and
`server/webStandardStreamableHttp.js`. Their 18-module static import graph
never reaches `cross-spawn`, `express`, `body-parser` or `client/stdio`.
`cross-spawn` is required only by the SDK's `client/stdio.js`, and
`body-parser` only by `express`. A runtime check agrees: importing both entry
modules in the pinned image loads 136 CommonJS modules, none of them
`express`, `body-parser` or `cross-spawn`.

Runtime linkage of the base libraries, checked in the pinned image: `ldd` on
`/usr/local/bin/node` lists `libc.so.6`, `libm`, `libdl`, `libpthread`,
`libstdc++` and `libgcc_s` only. `process.versions` reports the bundled
`zlib` `1.4-02826db` and `zstd` `1.6.0`, and no native module under
`node_modules` links the system `libz` or `libzstd`. The earlier note that
Node loads the system zlib and zstd was wrong.

An upstream rebuild alone does not clear the gate. A fresh `node:22-slim`
(2026-12-09) still gives 18 + 35 findings, and `node:24-trixie-slim` gives
5 + 22.

### Upstream Maintenance (2026-12-16)

**Verdict: partial. Confidence: medium.**

| Area                  | Evidence                                                                                                                                                                                                                                                                                    |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Releases              | 25 releases in 2026, from v3.4.0 (2026-01-08) to v3.15.1 (2026-12-15) ([releases](https://github.com/johanohly/AirTrail/releases))                                                                                                                                                          |
| Security reporting    | `SECURITY.md` with private GitHub advisories. Three published advisories, all fixed: GHSA-x3jj-qfj3-6rv8 (medium, stored XSS, fixed in 3.15.0), GHSA-vwj8-562r-m3qw (low), GHSA-w7fj-fm46-r3fc (low) ([advisories](https://github.com/johanohly/AirTrail/security/advisories))              |
| Dependency automation | [`renovate.json`](https://github.com/johanohly/AirTrail/blob/v3.15.1/renovate.json) disables routine updates for all packages (`matchPackageNames: ["*"]`), leaving security alerts only. The newest merged Renovate PR is johanohly/AirTrail#209 (2025-04-07); there are no Dependabot PRs |
| Base images           | `node:22-slim` and `oven/bun:debian` are referenced by tag only in the [Dockerfile](https://github.com/johanohly/AirTrail/blob/v3.15.1/docker/Dockerfile)                                                                                                                                   |

Releases and advisory handling are active. Routine dependency and base-image
updates are not automated, which is consistent with the findings above.

### Owner Decisions

- Build the stack now and hold the pull request (earlier decision).
- No upstream issue is filed (owner decision).
- 2026-12-16, chat instruction: accept the exception for the 35 npm findings
    and the 4 app findings ("Lets accept the exception for airtrail for now"),
    then the 18 Debian base findings as well ("Except them too").

### Image Gate Result

With the entries in `.trivyignore.yaml`, Trivy `0.76.0` on the pinned digest
reports **0** fixable HIGH or CRITICAL findings for the AirTrail image, and the
repository's `scripts/gha-trivy-image-scan.sh` (CRITICAL) reports none for it.

The other sidecar images use the exact digests already running in other
stacks on `main`. `postgres` 18.6 and `pgautoupgrade` 18.4 (Alpine
`brotli-libs` CVE-2026-111497 and others) and `ubuntu/squid` 7.2 are
repository baseline images, not adoption blockers for AirTrail. Main's weekly
Image Security scan already reports their CRITICAL findings, and no Renovate
pull request updates these digests yet. The exception does not cover them.

#### Open Decision: db-backup Sidecar

`airtrail-db-backup` adds `docker.io/nfrastack/db-backup:4.9.2` to a new
stack. That image has its own CRITICAL findings (bundled `influxdb`, Go
`stdlib` and `grpc`, Alpine `perl` and `brotli-libs`) and needs the same owner
decision as the warehouse stack's proposed backup exception (pull request
#1342). Agents do not approve it. The owner either approves a dated exception
for it, or waits for the db-backup v5 migration, which the AGE key rotation in
issue #1083 unblocks.

The exception expires on 2027-03-16. Trivy then reports the findings again;
re-scan, then renew or drop each entry. A new AirTrail digest changes package
versions, so its findings are reported again and need a fresh gate scan.
Remediation stays upstream, per the
[adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership).

### Accepted Exception

The approval fields stay empty until the owner fills them in personally.

```text
Status:            ACCEPTED BY OWNER 2026-12-16 (chat instruction)
Image:             docker.io/johly/airtrail:v3.15.1@sha256:0d81f5f09affe6ece156cdd504a9dc573cac45014ddf73555a5ef1da65c4654b
                   (linux/amd64 sha256:ae3173e842799f4b70be04e7f6358b552316ace7aa56824fbbf375d487142e60)
Covers:            all 57 HIGH/CRITICAL fixable findings, as 41 entries in .trivyignore.yaml:
                   35 in usr/local/lib/node_modules/npm (npm bundled in node:22-slim; never executed)
                   4 in app/node_modules/cross-spawn 7.0.6 and app/node_modules/body-parser 2.3.0
                   (MCP SDK transitives; not loaded by the AirTrail build)
                   18 in the Debian 12.15 base: glibc CVE-2026-136270, zlib CVE-2026-85091,
                   zstd CVE-2026-124851, util-linux CVE-2026-53613, PAM CVE-2025-6020,
                   shadow CVE-2026-150246
Scope:             each entry pinned to the exact in-image path (language packages) and the exact
                   package version via purls; Trivy cannot scope an ignore to one image
Compensating:      svlnas only (LAN or WireGuard); Forward Auth outside, Pocket ID OIDC inside;
                   non-root 3140, read-only root, cap_drop ALL, no-new-privileges; no direct internet
                   (internal networks + Squid domain allowlist); TREK gateway route GET-only on 3 paths
                   with a flight.read.own key
Expiry:            2027-03-16 (90 days) or the next AirTrail release, whichever is first
Approved by:
Approval date:
Review date:
```

#### Debian Base Findings, CVE by CVE

| CVE             | Packages                                                                                                                      | Impact                                                                             | Likelihood here                                                                                                                  |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| CVE-2026-136270 | `libc6`, `libc-bin` 2.36-9+deb12u14                                                                                           | glibc passes `OUTPUT_CHARSET` to setuid (AT_SECURE) programs: privilege escalation | Very low. Node loads glibc, but the flaw needs a setuid program; `no-new-privileges` makes setuid bits inert, and `cap_drop ALL` |
| CVE-2026-85091  | `zlib1g` 1:1.2.13.dfsg-1                                                                                                      | Heap overflow in `gz_write()` after a failed `write()`: code execution             | None at runtime. Node uses its bundled zlib; nothing loads the system `libz`                                                     |
| CVE-2026-124851 | `libzstd1` 1.5.4+dfsg2-5                                                                                                      | Crafted compressed data discloses a 64 KiB buffer                                  | None at runtime. Node uses its bundled zstd; nothing loads the system `libzstd`                                                  |
| CVE-2026-53613  | `bsdutils`, `libblkid1`, `libmount1`, `libsmartcols1`, `libuuid1`, `mount`, `util-linux`, `util-linux-extra` 2.38.1-5+deb12u3 | setuid `mount` TOCTOU for fstab `user` entries: root                               | None. No such fstab entries, setuid inert, no `CAP_SYS_ADMIN`                                                                    |
| CVE-2025-6020   | `libpam0g`, `libpam-modules`, `libpam-modules-bin`, `libpam-runtime` 1.5.2-6+deb12u2                                          | `pam_namespace` symlink races: root                                                | None. Nothing authenticates through PAM; setuid `su`/`login` inert                                                               |
| CVE-2026-150246 | `login`, `passwd` 1:4.13+dfsg1-1+deb12u2                                                                                      | `usermod --prefix` confusion with a privileged caller: root                        | None. No account management or privileged caller in the container                                                                |

## Compose Files

- `services/airtrail/compose.yaml`: init, app, egress proxy, database, backup, and exporter.
- `services/airtrail/config/squid/squid.conf`: egress allowlist.
- `services/airtrail/secret.sops.env`: encrypted secrets.
- `services/traefik/compose.yaml`: joins the external `airtrail-frontend` network (alias `id.${DOMAINNAME}`) and adds alias `airtrail.internal-api` on `api-trek`.
- `services/traefik/config/rules/middlewares-chains.yml`: `chain-internal-api-airtrail`.
- `services/alloy/compose.yaml` and `services/alloy/config/config.alloy`: the `postgres_airtrail` scrape over `airtrail-backend`.
- `services/adguard/config/unbound/conf.d/a-records.conf`: `airtrail.${DOMAINNAME}` A record to `${IP_SVLNAS}`.
- `truenas-apps.json`: registry key `airtrail` (account `svc-app-airtrail`, `admin_group_member: false`).

## Architecture

Startup order:

```mermaid
flowchart TD
    Init["airtrail-init: validate secrets, own ./data/uploads"] -->|completed| App["airtrail (healthy)"]
    Upgrade["airtrail-db-upgrade: one-shot"] -->|completed| DB["airtrail-db (healthy)"]
    DB --> App
    Proxy["airtrail-egress-proxy (healthy)"] --> App
    DB --> Exporter["airtrail-db-exporter"]
    App -->|healthy| Backup["airtrail-db-backup: one-shot"]
```

### Containers

All images are digest-pinned in Compose.

| Container               | Image                                                   | Identity and isolation                                                                                                                                                                                                                                    |
| ----------------------- | ------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `airtrail-init`         | `docker.io/library/busybox:1.38.0`                      | Root one-shot, `network_mode: none`, read-only root; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. Refuses empty, `CHANGE_ME` or `GENERATE` secrets and a non-alphanumeric DB password, then chowns only `./data/uploads` to `3140:3140`, mode `u=rwX,g=rwX,o=` |
| `airtrail`              | `docker.io/johly/airtrail:v3.15.1`                      | `user: 3140:3140`, which skips the image's root chown/`setpriv` entrypoint path, so no capabilities are needed. Read-only root, tmpfs `/tmp`, `HOME=/tmp`, `cap_drop: ALL`, memory `768m`, PIDs `100`                                                     |
| `airtrail-egress-proxy` | `docker.io/ubuntu/squid:7.2`                            | `65534:65534`, read-only root, `cap_drop: ALL`; mounts `./config/squid/squid.conf:ro`. Stateless                                                                                                                                                          |
| `airtrail-db-upgrade`   | `docker.io/pgautoupgrade/pgautoupgrade:18.4-alpine`     | One-shot, `network_mode: none`; starts as root to upgrade the data directory when needed                                                                                                                                                                  |
| `airtrail-db`           | `docker.io/library/postgres:18.6-alpine`                | Read-only root, tmpfs `/tmp` and `/run`, `--data-checksums`; starts as root and drops to its image user. AirTrail migrations create `unaccent` as the database owner                                                                                      |
| `airtrail-db-backup`    | `docker.io/nfrastack/db-backup:4.9.2`                   | One-shot after `airtrail` is healthy; s6 starts as root, then the backup runs as image-local `airtrailbackup` (`3140:3140`). See [Database Backup](#database-backup)                                                                                      |
| `airtrail-db-exporter`  | `quay.io/prometheuscommunity/postgres-exporter:v0.21.1` | `65534:65534`, read-only root, `cap_drop: ALL`; backend network only                                                                                                                                                                                      |

Every container sets `no-new-privileges=true`. The first start loads about
86,000 airports and peaks near 600 MB, which sets the `768m` limit. The app
health check runs the bundled `airtrail-healthcheck` (`GET /api/ping` must
return `pong`) with a 180-second start period. The proxy health check expects
`403` for a request to a host that is not allowlisted.

## Networks and Egress

```mermaid
flowchart LR
    App["airtrail"] -->|"airtrail-egress"| Proxy["airtrail-egress-proxy: Squid allowlist"]
    Proxy -->|"airtrail-proxy-out"| Net["Allowlisted public hosts"]
    App -->|"airtrail-frontend"| Traefik["Traefik (alias id.${DOMAINNAME})"]
    Traefik --> PID["Pocket ID"]
    App -->|"airtrail-backend"| DB["airtrail-db"]
```

| Network              | Type             | Members and purpose                                                                                                                                                         |
| -------------------- | ---------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `airtrail-frontend`  | `internal: true` | `airtrail` and Traefik. Traefik carries alias `id.${DOMAINNAME}`, so AirTrail reaches the Pocket ID issuer through Traefik (`NO_PROXY` lists that host). No direct internet |
| `airtrail-backend`   | `internal: true` | App, database, backup, exporter, and Alloy's scrape                                                                                                                         |
| `airtrail-egress`    | `internal: true` | App to proxy only                                                                                                                                                           |
| `airtrail-proxy-out` | Normal bridge    | Proxy only; its route to the internet                                                                                                                                       |

AirTrail downloads reference data and lookups on the server side. With
`NODE_USE_ENV_PROXY=1` (Node 22.24.0 in the image), `fetch` honours
`HTTP_PROXY`/`HTTPS_PROXY`, so these requests can leave only through Squid.
Squid allows these `dstdomain` entries:

| Host                        | Used for                                           |
| --------------------------- | -------------------------------------------------- |
| `davidmegginson.github.io`  | OurAirports `airports.csv`                         |
| `raw.githubusercontent.com` | OpenFlights and AirTrail airline and aircraft data |
| `api.github.com`            | AirTrail repository tarball for airline icons      |
| `codeload.github.com`       | Redirect target of that tarball                    |
| `api.adsbdb.com`            | Flight lookup (default provider)                   |
| `aviationweather.gov`       | METAR weather                                      |

Squid also denies private and special-use addresses and any port other than
80 and 443. Map tiles load in the browser (OpenFreeMap), not on the server.
Aircraft photos are disabled (`INTEGRATIONS_AIRCRAFT_PHOTOS_ENABLED=false`).

## Access

| Route                                                            | Entrypoint                            | Authentication                                        | Purpose                   |
| ---------------------------------------------------------------- | ------------------------------------- | ----------------------------------------------------- | ------------------------- |
| `https://airtrail.${DOMAINNAME}`                                 | `https`                               | `chain-auth@file` (Forward Auth), then Pocket ID OIDC | Web UI                    |
| `GET /api/ping` on `airtrail.${DOMAINNAME}`                      | `monitoring` (`:8444`, not published) | `chain-no-auth@file`, exact path and method           | Gatus                     |
| `GET` on three API paths via `http://airtrail.internal-api:8446` | `internal-api` (not published)        | AirTrail API key                                      | [TREK](#trek-integration) |

Forward Auth is the outer gate
([#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280)); the
monitor router uses the exact-path form from
[#1364](https://github.com/DevSecNinja/truenas-apps/issues/1364).

### Pocket ID Sign-In

| Setting     | Value                                                                                                          |
| ----------- | -------------------------------------------------------------------------------------------------------------- |
| Client      | Dedicated confidential client **AirTrail**; owner-only allowed group                                           |
| Discovery   | `https://id.${DOMAINNAME}/.well-known/openid-configuration`                                                    |
| Callback    | `https://airtrail.${DOMAINNAME}/login`                                                                         |
| Scopes      | `openid profile email`                                                                                         |
| PKCE        | S256, automatic                                                                                                |
| Credentials | `AIRTRAIL_OAUTH_CLIENT_ID` and `AIRTRAIL_OAUTH_CLIENT_SECRET` from SOPS                                        |
| Behaviour   | Auto-register on; button "Log in with Pocket ID"; password login form hidden (`OAUTH_HIDE_PASSWORD_FORM=true`) |

The environment values lock the matching fields under **Settings → OAuth**.
AirTrail links an OAuth sign-in to an existing account by username
(GHSA-w7fj-fm46-r3fc, fixed), which is safe only with a trusted IdP. Pocket ID
is the only configured IdP.

### Owner Bootstrap (`/setup`)

<!-- dprint-ignore -->
!!! warning "Create the owner on `/setup` before anyone signs in with Pocket ID"
    The instance owner (`is_owner`, no role) can be created only on the setup
    page `/setup` (`/api/users/setup`), which refuses once any user exists.
    OAuth auto-registration creates regular role users, not the owner. Create
    the owner on `/setup` first, then link Pocket ID under **Settings**.
    The setup form is separate from the hidden login password form; this
    was not verified in the synthetic test.

## TREK Integration

TREK `5.3.0` has a built-in AirTrail add-on. It calls AirTrail through a
dedicated router, `airtrail-api-trek`, attached only to Traefik's
`internal-api` entrypoint (`:8446`, not published) of the
[Internal API gateway](../ARCHITECTURE.md#internal-api-gateway). AirTrail does
not join `api-trek`. **Owner decision: read-only.**

| Setting     | Value                                                                                                                                                  |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| TREK URL    | `http://airtrail.internal-api:8446` (TREK appends `/api`)                                                                                              |
| Match       | ``Host(`airtrail.internal-api`)``, ``ClientIP(`172.30.100.32/29`)`` (the `api-trek` subnet) and `GET` only                                             |
| Paths       | Exactly `/api/v1`, `/api/v1/flights`, and ``PathRegexp(`^/api/v1/flights/[0-9]+$`)`` (one flight by numeric ID)                                        |
| Middlewares | `chain-internal-api-airtrail@file` (`middlewares-encoded-characters`, `middlewares-rate-limit`); no Host rewrite, AirTrail ignores Host for API calls  |
| Source      | Entrypoint-level `internal-api-ipallowlist@file`; Traefik alias `airtrail.internal-api` on `api-trek`, reusing TREK's consumer network (no new subnet) |
| API key     | Scope `flight.read.own` only (AirTrail "Read only" template)                                                                                           |

How TREK uses it (`server/src/nest/integrations/airtrail.client.ts` in TREK
`5.3.0`):

- `Authorization: Bearer <key>` on every request.
- Discovery `GET /api/v1` (cached 10 minutes), list
    `GET /api/v1/flights?limit=100&cursor=...` (up to 50 pages), and one flight
    `GET /api/v1/flights/{id}`. **Test connection** runs discovery and list.
- Sync runs every 5 minutes for owners with linked flights and when a trip
    opens. New flights are imported only through **Import from AirTrail**.
    TREK never creates AirTrail flights.
- Write-back (`PUT /api/v1/flights/{id}` plus `GET /api/v1/me`, `airports`,
    `airlines`, `aircraft`) runs only when the per-user **Write changes back to
    AirTrail** toggle is on (off by default). The gateway does not route those
    paths, and the key cannot write.

TREK also needs `ALLOW_INTERNAL_NETWORK=true`, which PR
[#1278](https://github.com/DevSecNinja/truenas-apps/pull/1278) already sets.
It is a global TREK switch; see the
[TREK warning](trek.md#dawarich-integration). The router has access logs and
metrics enabled, like every `internal-api` router; see
[Internal API observability](../ARCHITECTURE.md#internal-api-observability).
TREK-side setup is in [TREK: AirTrail integration](trek.md#airtrail-integration).

## Monitoring and Homepage

- **Gatus**: `http://172.30.100.6:8444/api/ping` with `Host: airtrail.${DOMAINNAME}`;
    conditions `[STATUS] == 200`, `[BODY] == pong`, `[RESPONSE_TIME] < 1000`;
    email and custom alerts.
- **Alloy**: job `postgres_airtrail` scrapes `airtrail-db-exporter:9187` over
    `airtrail-backend` (see [Alloy](alloy.md)). The exporter runs with
    `--web.disable-exporter-metrics`.
- **Homepage**: group **Productivity**, name **AirTrail**, icon `sh-airtrail`
    (selfh.st, blue `#3c83f6` glyph, HTTP 200), description "Flight Log".

## Persistent State

All paths live in the `vm-pool/apps/services/airtrail` dataset, which
`truenas-prep-app.sh airtrail` creates.

| Host path                   | Container path             | Classification                                                                                         | Protection                               |
| --------------------------- | -------------------------- | ------------------------------------------------------------------------------------------------------ | ---------------------------------------- |
| `./data/db`                 | `/var/lib/postgresql`      | Database                                                                                               | `airtrail-db-backup` dump and ZFS layers |
| `./data/uploads`            | `/app/uploads`             | Critical mutable file state: airline icons (re-downloaded from upstream) and any custom uploads; small | ZFS layers only; not in the dump         |
| `./backups/db-backup`       | `/backup`                  | Encrypted dumps                                                                                        | ZFS layers                               |
| `./config/squid/squid.conf` | `/etc/squid/squid.conf:ro` | Git-tracked proxy config                                                                               | Git                                      |

See the [Persistent State Inventory](../BACKUP.md#additional-persistent-paths-in-covered-database-apps).

## Secrets

Status is from the handoff; no secrets were decrypted for this documentation.

| Variable                       | Purpose                                   | Status                                                                          |
| ------------------------------ | ----------------------------------------- | ------------------------------------------------------------------------------- |
| `DOMAINNAME`                   | Base domain                               | Empty                                                                           |
| `AIRTRAIL_DB_PASSWORD`         | PostgreSQL password, embedded in `DB_URL` | `GENERATE`; the generator emits hex, which is alphanumeric as AirTrail requires |
| `AIRTRAIL_OAUTH_CLIENT_ID`     | Pocket ID client ID                       | Empty                                                                           |
| `AIRTRAIL_OAUTH_CLIENT_SECRET` | Pocket ID client secret                   | Empty                                                                           |
| `DB_ENC_PASSPHRASE`            | GPG passphrase for database dumps         | `GENERATE`                                                                      |

`airtrail-init` fails closed until every value is filled.

<!-- dprint-ignore -->
!!! danger "`DB_ENC_PASSPHRASE` is a data dependency"
    Losing or rotating it makes existing dumps unreadable.

## Database Backup

| Property               | Configuration                                                                                                                                   |
| ---------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| Image                  | `docker.io/nfrastack/db-backup:4.9.2`, digest-pinned                                                                                            |
| Execution              | `backup-now`, `MODE=MANUAL`, one-shot on each deploy after `airtrail` is healthy; `dccd.sh -B` checks freshness                                 |
| Database               | PostgreSQL `airtrail` on `airtrail-db`                                                                                                          |
| Compression / checksum | ZSTD / SHA1                                                                                                                                     |
| Encryption             | GPG with `${DB_ENC_PASSPHRASE}`                                                                                                                 |
| Retention              | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours)                                                                                                  |
| Output                 | `./backups/db-backup`                                                                                                                           |
| Backup identity        | Image-local `airtrailbackup`, `3140:3140`, created and checked by `CONTAINER_INIT_PRE_COMMAND` and selected by `DBBACKUP_USER`/`DBBACKUP_GROUP` |

The nfrastack image ignores `USER_DBBACKUP`/`GROUP_DBBACKUP`
([#1382](https://github.com/DevSecNinja/truenas-apps/issues/1382)), so the
named identity is used instead. The dump does not include `./data/uploads`.
Follow [AirTrail backup and restore](../BACKUP.md#airtrail-backup-and-restore)
to recover. Upstream also documents
[backups](https://airtrail.johan.ohly.dk/docs/administration/backup).

## Validation Evidence (2026-12-16)

Synthetic end-to-end run `tdwat-8f2ebc`, rootless Podman on a shared machine,
against the draft Compose file (identical to the committed file). **48/48
passed**, and every test resource was removed afterwards.

- Compose config and `up`; the app was healthy as `3140`, with a read-only
    root and writable uploads.
- Migrations ran on PostgreSQL 18.6 with `unaccent`.
- The first-start import went through the proxy (86,551 airports, 2,165
    airlines). A host outside the allowlist was refused, and there was no
    direct egress without the proxy.
- TREK `5.3.0`'s own `AirtrailClient` ran `listFlights` and `getFlight`
    through `http://airtrail.internal-api:8446` with a `flight.read.own` key
    (list returned 1 flight; get found it). Without `ALLOW_INTERNAL_NETWORK`,
    TREK blocked the call.
- Gateway: `GET /api/v1`, `/api/v1/flights` and `/api/v1/flights/{id}`
    returned 200; a wrong key returned 401. `POST`, `PUT` and `DELETE`,
    `/api/v1/me`, `/airports`, `/flights/export`, `/flights/{id}/track`,
    `/api/mcp` (`GET` and `POST`), `/api/flight/list`, `/api/ping`, `/login`
    and `/` all returned 404. An encoded path was denied, and the Traefik IP as
    Host returned 404.
- The monitor router returned `pong` on `/api/ping`; other monitor paths and
    methods returned 404. The browser router was not served without Forward
    Auth.
- The API key and `Authorization` header never appeared in Traefik logs, and
    Traefik reported 0 configuration errors.
- `airtrail-db-backup` exited 0 and wrote a `.sql.zst.gpg` owned by `3140`.
    The dump was decrypted, decompressed and restored into a scratch
    PostgreSQL 18.6 (1 flight, 86,551 airports, 2 API keys).

Not covered: real Pocket ID and Forward Auth, the DHI Traefik image, TrueNAS
host networking, production TLS, an Alloy scrape, the Homepage render, and the
first-run `/setup` flow.

## Rollout (Owner Steps)

<!-- dprint-ignore -->
!!! note "Remaining owner steps"
    The image gate is cleared by the
    [accepted exception](#accepted-exception). Before merge the owner still
    decides on the [db-backup sidecar](#open-decision-db-backup-sidecar),
    fills in the exception's approval fields, creates the Pocket ID client and
    stores the secrets. The second phase requires the pull request to have merged.

### Before Merge

Run these on this PR branch.

1. Decide on the [db-backup sidecar](#open-decision-db-backup-sidecar): approve
    a dated exception, as proposed for the warehouse stack in pull request
    #1342, or wait for the db-backup v5 migration (issue #1083).
2. Fill in **Approved by** and **Approval date** of the
    [accepted exception](#accepted-exception) personally. Agents never fill
    approval fields.
3. In Pocket ID, create the confidential client **AirTrail** with PKCE,
    callback `https://airtrail.${DOMAINNAME}/login`, and an owner-only allowed
    group. See [Pocket ID Sign-In](#pocket-id-sign-in).
4. Fill the secrets from the workstation: `Add-SopsGeneratedEnvSecret` for
    `AIRTRAIL_DB_PASSWORD` and `DB_ENC_PASSPHRASE`, then
    `Invoke-SopsOp -File services/airtrail/secret.sops.env -Variable DOMAINNAME,AIRTRAIL_OAUTH_CLIENT_ID,AIRTRAIL_OAUTH_CLIENT_SECRET`.
    Commit the encrypted `secret.sops.env` to the branch.

### After Merge

Run the host steps on `svlnas` with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

Traefik references `airtrail-frontend` and Alloy references `airtrail-backend`
as external networks. The AirTrail stack creates both, so they exist only after
the Custom App starts. Until then a scheduled DCCD run records Traefik and
Alloy deploy failures while the running containers keep serving. Pause the
scheduled DCCD job before merging, or run the steps promptly after merge.

1. Pull and decrypt, limited to AirTrail:

    ```sh
    dccd-app airtrail
    ```

    Expected: dccd reports the missing TrueNAS app config and skips.

2. Provision the `svc-app-airtrail` account, group and dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh airtrail
    ```

3. In the TrueNAS UI, create a Custom App named **`airtrail`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/airtrail/compose.yaml
    services: {}
    ```

4. Deploy all apps so Traefik and Alloy join the AirTrail networks:

    ```sh
    dccd-all
    ```

5. First run: open `https://airtrail.${DOMAINNAME}` (Forward Auth), create the
    owner on `/setup` (see [Owner Bootstrap](#owner-bootstrap-setup)), then
    link Pocket ID under **Settings**. Wait for the airport import. Under
    **Settings → Security → API Keys**, create a key named **TREK** with the
    **Read only** template (`flight.read.own`).

6. TREK: follow [TREK: AirTrail integration setup](trek.md#airtrail-integration-setup)
    and expect "Connected. N flights found".

7. Verify: the Gatus AirTrail check is green, the Homepage tile shows, and
    `airtrail-db-backup` has a fresh dump after `dccd-all`.

## Upgrade Notes

- Every new digest needs a fresh image-gate scan before it is pinned; a
    Renovate bump alone does not clear the gate.
- Restore a dump only into the same or a newer AirTrail version; missing
    migrations apply on start.
- Treat a PostgreSQL major-version change as a database migration; see
    [Database Upgrades](../DATABASE-UPGRADES.md).
