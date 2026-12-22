# AirTrail

[AirTrail](https://github.com/johanohly/AirTrail) is a self-hosted flight log.
It records past and planned flights, shows them on a world map, and keeps
per-user statistics. In this repository it also serves as a read-only flight
source for [TREK](trek.md) and for the owner's GitHub Copilot app through its
[MCP server](#mcp-server).

<!-- dprint-ignore -->
!!! warning "Image gate cleared by an owner-accepted exception"
    AirTrail `v3.15.1` has 57 fixable HIGH/CRITICAL findings (scan
    2026-12-16). The owner accepted all 57 on 2026-12-16 (chat instruction),
    and `.trivyignore.yaml` scopes each one to its exact in-image path and
    package version until 2027-03-16. On 2026-12-17 the owner also accepted
    the [`nfrastack/db-backup` 4.9.2 sidecar](#db-backup-sidecar-exception)
    with a dated exception. The owner's chat decisions are recorded as the
    approval of both exceptions. See
    [Adoption Status](#adoption-status-2026-12-16).

## Why

- Keep a personal flight history on TrueNAS instead of a hosted service.
- Let TREK import flights into trips through the
    [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway), read-only,
    without placing TREK behind Forward Auth.
- Let agents in the owner's GitHub Copilot app read the flight log through
    AirTrail's [MCP server](#mcp-server) with a read-only API key.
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
- 2026-12-17, chat instruction: accept a dated exception for the db-backup
    sidecar ("Backup sidecar is fine for now with a dated exception"). See
    [db-backup Sidecar Exception](#db-backup-sidecar-exception).
- 2026-12-17, chat instruction: the owner's explicit chat decisions count as
    the approval of both exception records, instead of signing them himself
    ("Nah I'm not going to fill in those records. Bit too bureaucratic"). An agent recorded them.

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

### Accepted Exception

The approval fields record the owner's chat decisions; an agent filled them
in at the owner's direction.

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
                   with a flight.read.own key; /api/mcp (MCP SDK path) gated by a header secret and
                   the LAN/VPN allowlist instead of Forward Auth, then a read-only API key
Expiry:            2027-03-16 (90 days) or the next AirTrail release, whichever is first
Approved by:       owner (chat decision, recorded by agent)
Approval date:     2026-12-16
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

The exception expires on 2027-03-16. Trivy then reports the findings again;
re-scan, then renew or drop each entry. A new AirTrail digest changes package
versions, so its findings are reported again and need a fresh gate scan.
Remediation stays upstream, per the
[adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership).

### db-backup Sidecar Exception

`airtrail-db-backup` uses the same
`docker.io/nfrastack/db-backup:4.9.2` digest that already runs for Dawarich,
Open Archiver, Pocket ID and TREK on `main`. Adding it to a new stack still
needs its own owner decision, which follows the
[warehouse proposal](https://github.com/DevSecNinja/truenas-apps/pull/1342).

This exception is recorded here only. It adds no `.trivyignore.yaml`
entries: Trivy cannot scope an ignore to one stack, so a path or purl entry
for this digest would also hide the findings for the four existing stacks,
and main's weekly Image Security scan keeps reporting them.

```text
Status:            ACCEPTED BY OWNER 2026-12-17 (chat instruction: "Backup sidecar is fine for now
                   with a dated exception.")
Image:             docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412
                   (linux/amd64), as airtrail-db-backup only
Covers:            all 316 HIGH/CRITICAL fixable findings (8 CRITICAL), Trivy 0.76.0, 2026-12-17,
                   per path in the table below
Scope:             manual one-shot job 01: pg_dump of database airtrail over airtrail-backend,
                   GPG passphrase encryption, ZSTD, SHA1, 2880-minute retention, output only to
                   ./backups/db-backup
Compensating:      internal airtrail-backend network only (no egress, no published ports), no
                   Docker socket or other host paths, run-and-exit lifecycle, no-new-privileges,
                   encrypted output, restore into a scratch instance first
Residual:          root s6 with a writable root filesystem and default capabilities (s6-overlay
                   must start as root); the job connects as airtrail, the PostgreSQL superuser
                   that AirTrail itself uses
Remediation:       the db-backup v5 migration, unblocked by the AGE key rotation in issue #1083
Expiry:            2027-03-16, or when the v5 migration lands, whichever is first
Approved by:       owner (chat decision, recorded by agent)
Approval date:     2026-12-17
Review date:
```

#### db-backup Findings, Path by Path

Which code job `01` runs was checked in the pinned image:
`/container/functions/10-dbbackup` calls `pg_dump` through
`sudo -Eu airtrailbackup`, then `zstd`, `gpg -c` and `sha1sum`, and the base
scripts call GNU `grep -P`. `ldd` shows `pg_dump` loading `libpq`, `libssl`,
`libcrypto`, `libz`, `libzstd` and `liblz4`, and `gpg` loading `libz`, `libbz2`
and `libsqlite3`. "Not exercised" rests on that inspection, not on proof that
no path reaches the code.

| Path                                                                                                                                                                                                                                               | Findings        | Impact                                                                                                                                                                                                             | Likelihood here                                                                                                                                                                                                       |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `postgresql18-client`, `libpq` 18.6-r0 (fixed in 18.7-r0)                                                                                                                                                                                          | 76 HIGH         | Most describe server-side code (PL/Perl, PL/Tcl, planner, `dblink`). CVE-2026-116318 (constraint quoting) and CVE-2026-116330 (predictable restriction key) let a crafted dump run SQL or code when it is restored | Low. Both need an attacker who can already create objects in `airtrail`, which means control of AirTrail's own superuser connection, and both fire only on restore. Restore into a scratch instance first and inspect |
| `libssl3`, `libcrypto3`, `openssl` 3.5.7-r0                                                                                                                                                                                                        | 9 HIGH          | Denial of service in QUIC frame and stream handling                                                                                                                                                                | None. `pg_dump` loads OpenSSL, but no QUIC is negotiated, and `airtrail-db` has no TLS                                                                                                                                |
| `pcre2` 10.47-r1                                                                                                                                                                                                                                   | 4 HIGH          | Out-of-bounds write through a crafted regular expression                                                                                                                                                           | Very low. GNU `grep -P` runs only fixed patterns from the image's own scripts over environment and config text                                                                                                        |
| `sqlite-libs` 3.53.4-r0                                                                                                                                                                                                                            | 4 HIGH          | FTS5, session changeset and `.recover` bugs: code execution with crafted databases                                                                                                                                 | None. `gpg -c` (symmetric) loads the library but opens no attacker-supplied database, FTS5 index or changeset                                                                                                         |
| `musl`, `musl-utils` 1.2.6-r2                                                                                                                                                                                                                      | 2 HIGH          | Integer overflow in `regcomp`: code execution with a crafted pattern                                                                                                                                               | Very low. Only the image's fixed patterns are compiled                                                                                                                                                                |
| `busybox`, `busybox-binsh`, `ssl_client` 1.37.0-r31                                                                                                                                                                                                | 6 HIGH          | `httpd` document-root disclosure; heap overflow in `ash` field splitting (denial of service)                                                                                                                       | Very low. `httpd` never runs; the job's scripts run in bash and their input is Compose environment                                                                                                                    |
| `zlib` 1.3.2-r0                                                                                                                                                                                                                                    | 1 HIGH          | Heap overflow in `gz_vacate()` after a failed write: code execution                                                                                                                                                | Very low. `pg_dump` writes plain SQL to a `zstd` pipe, so the `gz*` file API is not used                                                                                                                              |
| `sudo` 1.9.17_p2-r1                                                                                                                                                                                                                                | 1 HIGH          | `TZ` bypasses `NOTBEFORE`/`NOTAFTER` time limits in sudoers                                                                                                                                                        | None. Root calls `sudo` to drop to `airtrailbackup`, and the image's sudoers has no time limits                                                                                                                       |
| `/usr/sbin/influxd` (`influxdb` CVE-2019-20933 and `grpc` CVE-2026-33186 CRITICAL; old `x/crypto`, `x/net`, `x/text`, Go `stdlib` 1.26.3 and others)                                                                                               | 67 HIGH, 2 CRIT | InfluxDB authentication bypass and gRPC authorization bypass in a server that would listen on the network                                                                                                          | None. `influxd` is never started; it is only there for InfluxDB jobs                                                                                                                                                  |
| `/usr/sbin/influx` (Go `stdlib` 1.21.9: CVE-2024-24790 and CVE-2025-68121 CRITICAL; `x/text`)                                                                                                                                                      | 33 HIGH, 2 CRIT | IPv4-mapped address checks and TLS session-resumption certificate validation in the InfluxDB client                                                                                                                | None. Runs only for `DB01_TYPE=influx`                                                                                                                                                                                |
| `/usr/local/bin/age` (`x/crypto` v0.45.0, Go `stdlib` 1.27.0)                                                                                                                                                                                      | 20 HIGH         | Library flaws in SSH, TLS, HTTP and parser code                                                                                                                                                                    | None. Runs only for AGE encryption; this job uses a GPG passphrase                                                                                                                                                    |
| Alpine packages the job does not load: `perl` (CVE-2026-13221, CVE-2026-42496, CVE-2026-8376 CRITICAL), `brotli-libs` (CVE-2026-111497 CRITICAL), `git`, `python3`, `mariadb-*`, `curl`, `krb5-libs`, `libexpat`, `sqlite`, `libblkid`, `libmount` | 85 HIGH, 4 CRIT | Mixed, up to code execution in the affected tool                                                                                                                                                                   | None for job `01`. `curl` and `brotli` serve notifications and the version check, both disabled; `krb5` and `expat` are not in the `ldd` output of `pg_dump` or `gpg`                                                 |

## Compose Files

- `services/airtrail/compose.yaml`: init, app, egress proxy, database, backup, and exporter.
- `services/airtrail/config/squid/squid.conf`: egress allowlist.
- `services/airtrail/secret.sops.env`: encrypted secrets.
- `services/traefik/compose.yaml`: joins the external `airtrail-frontend` network (alias `id.${DOMAINNAME}`) and adds alias `airtrail.internal-api` on `api-trek`.
- `services/traefik/config/rules/middlewares-chains.yml`: `chain-internal-api-airtrail`.
- `services/vmagent/compose.yaml` and `services/vmagent/config/scrape.yml`: the `postgres_airtrail` scrape over `airtrail-backend`.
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
| `airtrail-backend`   | `internal: true` | App, database, backup, exporter, and vmagent's scrape                                                                                                                       |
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
| `tiles.openfreemap.org`     | Basemap style for the globe (default provider)     |

Squid also denies private and special-use addresses and any port other than
80 and 443.

The globe's basemap is split between server and browser. The server fetches
only the OpenFreeMap style document (`/styles/positron` or `/styles/dark`)
for `/api/map-styles/airport/style.json`; without it, AirTrail logs
`Configured basemap provider failed` and falls back to a plain background.
The browser then loads the tiles, glyphs and sprites from
`tiles.openfreemap.org` directly. The Traefik CSP on the browser router must
allow that host; see [Access](#access).

Squid logs each request it refuses to stdout, so it shows in Dozzle as
`DENIED <method> <domain>:<port> from <client>`. Paths and queries are never
logged. Allowed requests are not logged at all, and neither is the Compose
healthcheck's expected `403` from `127.0.0.1` every 15 seconds. A new `DENIED` line
after an AirTrail upgrade usually means a new data host belongs on the
allowlist.

Aircraft photos are disabled (`INTEGRATIONS_AIRCRAFT_PHOTOS_ENABLED=false`).

## Access

| Route                                                            | Entrypoint                            | Authentication                                                                 | Purpose                        |
| ---------------------------------------------------------------- | ------------------------------------- | ------------------------------------------------------------------------------ | ------------------------------ |
| `https://airtrail.${DOMAINNAME}`                                 | `https`                               | `chain-auth-airtrail@file` (Forward Auth), then Pocket ID OIDC                 | Web UI                         |
| `POST` or `GET` `https://airtrail.${DOMAINNAME}/api/mcp`         | `https`                               | Header secret and `chain-no-auth-mobile@file` (LAN/VPN), then AirTrail API key | [Copilot app MCP](#mcp-server) |
| `GET /api/ping` on `airtrail.${DOMAINNAME}`                      | `monitoring` (`:8444`, not published) | `chain-no-auth@file`, exact path and method                                    | Gatus                          |
| `GET` on three API paths via `http://airtrail.internal-api:8446` | `internal-api` (not published)        | AirTrail API key                                                               | [TREK](#trek-integration)      |

Forward Auth is the outer gate for the web UI
([#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280)). The MCP
router uses the header-secret form of that rule with the LAN/VPN allowlist
instead; see [MCP Server](#mcp-server). The monitor router uses the exact-path
form from [#1364](https://github.com/DevSecNinja/truenas-apps/issues/1364).

`chain-auth-airtrail@file` is `chain-auth@file` with
`middlewares-airtrail-secure-headers` in place of the shared headers and the
loose rate limit (`middlewares-rate-limit-loose`, as for Immich and Dawarich):
a cold page load fetches more than 50 JavaScript and CSS chunks in parallel,
which exceeded the default burst of 50 and returned `429`. Its
Content Security Policy is the shared one plus what the MapLibre globe needs,
checked in the `v3.15.1` source:

| Directive     | Added                                                            | Why                                                                    |
| ------------- | ---------------------------------------------------------------- | ---------------------------------------------------------------------- |
| `connect-src` | `https://tiles.openfreemap.org`                                  | Default basemap: TileJSON, vector and raster tiles, glyphs and sprites |
| `connect-src` | `https://services.arcgisonline.com`                              | Satellite basemap tiles                                                |
| `connect-src` | `https://api.rainviewer.com`, `https://tilecache.rainviewer.com` | Optional weather radar layer                                           |
| `img-src`     | `blob:`                                                          | Icon upload previews and OpenAIP symbols                               |
| `worker-src`  | `'self'`                                                         | MapLibre's same-origin worker                                          |

With the shared `connect-src 'self'`, the browser could not load the
OpenFreeMap tiles, and the globe stayed blank. Like every secure-headers
middleware, it sends the standard `Permissions-Policy` syntax (see
[Permissions-Policy](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/ARCHITECTURE.md#permissions-policy)).
It denies camera, microphone, payment and USB, and
allows geolocation for AirTrail's own origin only (`geolocation=(self)`),
because the locate button on the main map, the visited-countries map and the
airport location editor uses it.

Expected console messages, left blocked on purpose:

- `Failed to check for new versions`: the in-app release check calls
    `api.github.com`. AirTrail has no setting to turn it off; Renovate tracks
    releases instead.
- A blocked `fonts.googleapis.com` stylesheet: AirTrail's CSS imports Public
    Sans from Google Fonts. No third-party font requests are made; the system
    font fallback applies.
- `GET /airport-overlay.pmtiles 404`: an upstream image bug in `v3.15.1`. The
    Dockerfile copies the file into `build/client` after `bun run build`, and
    adapter-node only serves files in its build-time asset manifest. The
    "Detailed" airport overlay (the default) does not load; the rest of the
    map does.

### Pocket ID Sign-In

| Setting     | Value                                                                                                                                                                                                                                                |
| ----------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Client      | Dedicated confidential client **AirTrail**; owner-only allowed group                                                                                                                                                                                 |
| Discovery   | `https://id.${DOMAINNAME}/.well-known/openid-configuration`                                                                                                                                                                                          |
| Callback    | `https://airtrail.${DOMAINNAME}/login`                                                                                                                                                                                                               |
| Scopes      | `openid profile email`                                                                                                                                                                                                                               |
| PKCE        | S256, automatic                                                                                                                                                                                                                                      |
| Credentials | `AIRTRAIL_OAUTH_CLIENT_ID` and `AIRTRAIL_OAUTH_CLIENT_SECRET` from SOPS                                                                                                                                                                              |
| Behaviour   | Auto-register on; button "Log in with Pocket ID"; password login form hidden (`OAUTH_HIDE_PASSWORD_FORM=true`); `/login` redirects straight to Pocket ID (`OAUTH_AUTO_LOGIN=true`, [#1441](https://github.com/DevSecNinja/truenas-apps/issues/1441)) |

The environment values lock the matching fields under **Settings → OAuth**.
AirTrail links an OAuth sign-in to an existing account by username
(GHSA-w7fj-fm46-r3fc, fixed), which is safe only with a trusted IdP. Pocket ID
is the only configured IdP.

### Owner Bootstrap (`/setup`)

The instance owner (`isOwner`, no role) can be created only on the setup page
`/setup` (`/api/users/setup`). It needs a username and password, and it closes
as soon as any user exists. Until then `/login` redirects to `/setup`, so the
Pocket ID button is not reachable. OAuth auto-registration and OAuth role
mapping create role users, never the owner, and no environment option creates
one (checked in the AirTrail `v3.15.1` source, 2026-12-17).

The least manual path takes one form and one password entry:

1. On `/setup`, use **the same username as your Pocket ID
    `preferred_username`** and a long random password stored in 1Password.
2. Choose **Log in with Pocket ID**. AirTrail finds the local account by
    username and asks for that password once ("Log in with your AirTrail
    password to link this OAuth account"), even though the password form is
    otherwise hidden. The accounts are then linked; no step under
    **Settings → Security** is needed.
3. From then on, Pocket ID signs you straight in.

AirTrail cannot remove a password, so keep it in 1Password. The login page
does not offer it (`OAUTH_HIDE_PASSWORD_FORM=true`), and Forward Auth stays in
front.

<!-- dprint-ignore -->
!!! warning "Finish `/setup` before anyone signs in with Pocket ID"
    If an OAuth user were created first, `/setup` would close and the
    instance would have no owner; only the SQL console or direct database
    access could repair that.

### Sign-In When Pocket ID Is Down

Checked in the AirTrail `v3.15.1` source (2026-12-17); not exercised in a
test.

1. **Forward Auth:** the outer gate does not depend on Pocket ID. Its chooser
    also offers Microsoft Entra ID on svlnas (see
    [Traefik Forward Auth](traefik-forward-auth.md#identity-providers)).
2. **Skip the redirect:** open `https://airtrail.${DOMAINNAME}/login?autoLogin=false`.
    The login page skips auto-login when the URL contains `autoLogin=false`,
    and a failed OAuth callback sends you there itself.
3. **Sign in with the owner password:** the form stays hidden, because
    `OAUTH_HIDE_PASSWORD_FORM=true` comes from the environment and locks the
    UI setting. The login endpoint still accepts the password, since it does
    not check that setting. On the `/login?autoLogin=false` page, open the
    browser console and run:

    ```js
    const f = new FormData();
    f.set('username', prompt('AirTrail username'));
    f.set('password', prompt('AirTrail password'));
    await fetch('/api/users/login', { method: 'POST', body: f });
    location.href = '/';
    ```

The owner password is the one set on `/setup`; keep it in 1Password (see
[Owner Bootstrap](#owner-bootstrap-setup)). There is no environment toggle
that bypasses OAuth. To show the form instead, set
`OAUTH_HIDE_PASSWORD_FORM` to `"false"` in `compose.yaml` and redeploy; DCCD
resets manual host edits, so this needs a commit.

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

## MCP Server

AirTrail's built-in
[MCP server](https://airtrail.johan.ohly.dk/docs/api/model-context-protocol)
lets agents in the GitHub Copilot app read the owner's flight log. It uses
stateless Streamable HTTP at `/api/mcp` with JSON responses to `POST` and
offers 27 tools. `tools/list` always shows all 27, whatever the key's scopes.
AirTrail checks scopes on each call and answers a missing scope with the tool
error "The credential requires `<scope>`". Every call also needs the user's
role permission. Facts below were checked against the upstream source at tag
`v3.15.1` (`src/lib/api/v1/operations.ts`, `src/lib/api/v1/scopes.ts`,
`src/lib/server/mcp/server.ts`, `src/routes/api/mcp/+server.ts`) and the
[API keys documentation](https://airtrail.johan.ohly.dk/docs/features/api-keys).

<!-- dprint-ignore -->
!!! danger "Owner's desktop client only"
    The header secret and the API key are for the owner's GitHub Copilot app
    on the desktop. Never configure them for OpenClaw, Hermes, Paperclip or
    any other automated or shared agent: every caller reads the owner's
    flight history.

The 15 read tools and the scopes each one needs:

| Tools                                                                                                                                                       | Required scopes                     |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------- |
| `airtrail_get_profile` and the resource `airtrail://profile`                                                                                                | `profile.read`                      |
| `airtrail_list_flights`, `airtrail_get_flight`                                                                                                              | `flight.read.own`                   |
| `airtrail_export_flights`                                                                                                                                   | `flight.export.own`                 |
| `airtrail_get_flight_track`                                                                                                                                 | `tracks.read` and `flight.read.own` |
| `airtrail_get_stats`                                                                                                                                        | `stats.read` and `flight.read.own`  |
| `airtrail_search_airports`, `airtrail_get_airport`, `airtrail_search_airlines`, `airtrail_get_airline`, `airtrail_search_aircraft`, `airtrail_get_aircraft` | `reference_data.read`               |
| `airtrail_list_custom_fields`                                                                                                                               | `custom_fields.read`                |
| `airtrail_list_visited_countries`                                                                                                                           | `visited_countries.read`            |
| `airtrail_list_shares`                                                                                                                                      | `shares.read`                       |

A `scope=user` or `scope=all` argument that selects another user's flights
needs the `.any` scopes, which the [Copilot MCP key](#copilot-mcp-key) does
not get.

The 12 write tools all fail with that key:

| Tools                                                                                                     | Required scopes                        |
| --------------------------------------------------------------------------------------------------------- | -------------------------------------- |
| `airtrail_create_flight`                                                                                  | `flight.create.own`                    |
| `airtrail_update_flight`, `airtrail_lookup_flight_details` (writes the looked-up details into the flight) | `flight.update.own`                    |
| `airtrail_delete_flight`                                                                                  | `flight.delete.own`                    |
| `airtrail_set_flight_track`, `airtrail_delete_flight_track`                                               | `tracks.write` and `flight.update.own` |
| `airtrail_update_preferences`                                                                             | `preferences.write`                    |
| `airtrail_set_visited_country`, `airtrail_remove_visited_country`                                         | `visited_countries.write`              |
| `airtrail_create_share`, `airtrail_update_share`, `airtrail_delete_share`                                 | `shares.write`                         |

### How the Gate Works

AirTrail's `/api/mcp` authenticates from the `Authorization` header only,
never from cookies. The Copilot app cannot complete Forward Auth, but it can
send custom headers. Two gates apply.

**Outer gate (Traefik).** The `airtrail-mcp-rtr` router (priority 110) matches
only when all of these hold:

- Host is `airtrail.${DOMAINNAME}` and the path is exactly `/api/mcp`
- Method is `POST` or `GET`
- `X-Airtrail-Mcp-Token` equals `${AIRTRAIL_MCP_PROXY_TOKEN}` and is 128
    lowercase hex characters

After a match, `chain-no-auth-mobile@file` applies the `mobile-ipallowlist`
source allowlist (LAN and VPN), strips identity headers, rate limits and sets
secure headers. The `airtrail-mcp-strip` middleware then removes
`X-Airtrail-Mcp-Token`, so AirTrail never sees the header secret. Any request
without the right header, on another path or with another method falls through
to `airtrail-rtr` and Forward Auth. Because `airtrail-rtr` matches the whole
host, such requests reach Forward Auth rather than a 404.

**Inner gate (AirTrail).** `Authorization: Bearer <AirTrail API key>` passes
through Traefik untouched. AirTrail checks the key, then the key's scopes and
the user's role on every tool call.

`POST` carries every MCP call. A `GET` without `Accept: text/event-stream`
returns AirTrail's public discovery JSON, which needs no key. A `GET` with
that header needs the key and then gets 405, which tells the client there is
no SSE stream. `DELETE` also needs the key and returns 405; it is not routed.
The TREK router `airtrail-api-trek` is unchanged and still returns 404 for
`/api/mcp`.

```mermaid
flowchart LR
    Client["Copilot app"] --> Match{"airtrail-mcp-rtr: header secret, path and method match?"}
    Match -->|No| FA["airtrail-rtr: Forward Auth"]
    Match -->|Yes| Source{"LAN or VPN source?"}
    Source -->|No| Deny["403"]
    Source -->|Yes| Key{"AirTrail: valid API key?"}
    Key -->|No| Unauth["401"]
    Key -->|Yes| Tools["MCP tools: scope and role checked per call"]
```

### Why a Header Secret and Not AirTrail OAuth

AirTrail also supports OAuth for MCP clients (dynamic client registration,
PKCE). Its OAuth endpoints (`/.well-known/oauth-protected-resource/api/mcp`
and `/oauth/...`) stay behind Forward Auth, which the Copilot app cannot pass.
The edge still needs an outer gate, and the repository's outer-gate rule
([#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280)) recognises a
header secret only as an exact ``Header(`Name`, `${VAR}`)`` matcher with a
SOPS-encrypted `VAR`. The design follows the Dozzle precedent: a header-secret
router ([#1359](https://github.com/DevSecNinja/truenas-apps/pull/1359)) with
a bearer credential as the inner gate
([#1412](https://github.com/DevSecNinja/truenas-apps/pull/1412)).

With a wrong or missing key, AirTrail answers 401 with an OAuth
`WWW-Authenticate` challenge. A client that then tries OAuth discovery reaches
only Forward Auth and fails without harm. Keep the key in the client correct.

### Fail-Closed Guard

If `AIRTRAIL_MCP_PROXY_TOKEN` is missing at deploy, the header matcher renders
with an empty value:

```text
Header(`X-Airtrail-Mcp-Token`, ``)
```

The ``HeaderRegexp(`X-Airtrail-Mcp-Token`, `^[0-9a-f]{128}$`)`` matcher
requires a 128-character value at the same time, which makes the router
unmatchable. Every request then goes to Forward Auth. `airtrail-init` does not
check this secret on purpose: a missing value only closes the MCP route and
must not stop AirTrail.

### Copilot MCP Key

The API key named **Copilot MCP** gets exactly these nine read scopes:
`profile.read`, `flight.read.own`, `flight.export.own`, `tracks.read`,
`stats.read`, `reference_data.read`, `custom_fields.read`,
`visited_countries.read` and `shares.read`. This is AirTrail's own OAuth MCP
default scope set (`MCP_DEFAULT_SCOPES`) plus `flight.export.own`.

`flight.read.own` alone is not enough. It covers only `airtrail_list_flights`
and `airtrail_get_flight`; `airtrail_get_profile` then fails with "The
credential requires profile.read".

<!-- dprint-ignore -->
!!! warning "Do not use the Read only template as it is"
    For the owner, AirTrail's **Read only** access template selects every read
    scope the role allows, which adds `flight.read.any`, `flight.export.any`
    and `users.directory.read`. Start from **Read only** and untick
    **All flights** (read and export) and **Users**, or pick the nine rows by
    hand.

Keep this key separate from TREK's key so each can be revoked alone. The write
tools stay unusable until the owner deliberately creates a key with write
scopes, which is a separate, later decision.

### Data Exposure

<!-- dprint-ignore -->
!!! warning "What the Copilot MCP key exposes"
    - The owner's own flights (routes, dates, seats, notes, the names of passengers on those flights, custom fields), tracks, statistics, visited countries, profile, and public-share settings including share links.
    - Tool output is sent to the model provider behind the Copilot app, so this data leaves the home network.
    - The header secret sits in container labels, like the Karakeep, Dawarich and Dozzle tokens. `docker inspect` and Dozzle's MCP `list_containers` with `include_labels` can read it (see [Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint)). The AirTrail API key is the real inner gate for that reason.
    - To revoke access, see [Rotate or Revoke](#rotate-or-revoke).

### Logging and Metrics

The router enables access logs and metrics. The global access log keeps only
status codes 400 to 599. `accessLog.fields.headers` keeps only `User-Agent`
and `Content-Type` and drops `Authorization`; unlisted headers, including
`X-Airtrail-Mcp-Token`, are dropped by default. Neither the header secret nor
the API key is logged. Denied calls are logged with router
`airtrail-mcp-rtr@docker`, and successful calls are counted in
`traefik_router_requests_total{router="airtrail-mcp-rtr@docker"}`.

### Image Exception Impact

The [Image Scan](#image-scan) analysis already covers this endpoint: the build
imports only `@modelcontextprotocol/sdk/server/mcp.js` and
`server/webStandardStreamableHttp.js`, whose import graph never loads
`cross-spawn`, `express` or `body-parser`. `/api/mcp` is exactly that code
path, so the 4 app findings stay not loaded.

`/api/mcp` is the one path that skips Forward Auth. The compensating controls
of the [accepted exception](#accepted-exception) therefore name the MCP route's
own outer gate: the header secret with the LAN/VPN allowlist, an accepted outer
gate under the repository's rule
([#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280)) like Dozzle's,
followed by the read-only API key.

### Owner Setup

Generate the header secret once, from the repository root on a workstation
with the SOPS age key, on the pull request branch before merge.
`Invoke-SopsOp` comes from the dotfiles `DotfilesHelpers` module:

```powershell
Invoke-SopsOp -Mode Generate -File services/airtrail/secret.sops.env -Variable AIRTRAIL_MCP_PROXY_TOKEN=64
```

This stores 64 random bytes as 128 lowercase hex characters. On other
platforms, follow
[Generating Random SOPS Secrets](../CONTRIBUTING.md#generating-random-sops-secrets)
with `AIRTRAIL_MCP_PROXY_TOKEN=64`.

To read the value for the client, open the decrypted file in VS Code:

```powershell
Invoke-SopsOp -File services/airtrail/secret.sops.env
```

Copy the `AIRTRAIL_MCP_PROXY_TOKEN` value, close the file without changes and
store the value in the password manager.

After deploying (`dccd-app airtrail` on svlnas, or as part of the
[AirTrail rollout](#after-merge)), create the API key in AirTrail:

1. Open **Settings → Security → API Keys** and choose **Create**.
2. Name it `Copilot MCP` and select the nine scopes from
    [Copilot MCP Key](#copilot-mcp-key).
3. Copy the key when it is shown. AirTrail stores only a hash and cannot show
    it again.

### Client Configuration

Add an MCP server entry to the Copilot app's global MCP settings, or to
`~/.copilot/mcp-config.json` for the Copilot CLI. Replace `<domain>` with the
`DOMAINNAME` value and the placeholders with the header secret and the API
key:

```json
{
    "mcpServers": {
        "airtrail": {
            "type": "http",
            "url": "https://airtrail.<domain>/api/mcp",
            "headers": {
                "X-Airtrail-Mcp-Token": "<AIRTRAIL_MCP_PROXY_TOKEN value>",
                "Authorization": "Bearer <AirTrail API key>"
            },
            "tools": ["*"]
        }
    }
}
```

The client must be on the LAN (`192.168.2.0/24`) or the corporate/VPN range
(`192.168.10.0/24`) allowed by `mobile-ipallowlist`. A request with the right
header and key from any other source gets a 403.

### Verification

After deploying with `dccd-app airtrail` on svlnas, set `domain` to the
`DOMAINNAME` value and send a request without the header:

```sh
domain='<domain>'
curl -s -o /dev/null -w '%{http_code}\n' -X POST "https://airtrail.${domain}/api/mcp"
```

The result must be the Forward Auth redirect or 401, never 200. Then check in
the Copilot app:

1. An agent can call `airtrail_get_profile` and `airtrail_list_flights`.
2. `airtrail_create_flight` returns "The credential requires
    flight.create.own".

### Rotate or Revoke

Header secret:

1. Replace `AIRTRAIL_MCP_PROXY_TOKEN`: unset it and generate it again with
    `Invoke-SopsOp`, or edit it through the
    [SOPS workflow](../CONTRIBUTING.md#generating-random-sops-secrets).
2. Deploy with `dccd-app airtrail`.
3. Update the header value in every client.

The old value stops working when the deployment takes effect. Removing only
the secret also closes the agent route, because the
[guard](#fail-closed-guard) makes the router unmatchable.

API key: delete it under **Settings → Security → API Keys**, which takes effect
immediately. Create a new key with the same scopes and update the
`Authorization` value in the client.

To disable the MCP route entirely, remove the `airtrail-mcp-rtr` and
`airtrail-mcp-strip` labels from `compose.yaml`, then deploy. `/api/mcp` then
stays reachable only behind Forward Auth.

### Validation Evidence

Disposable rootless Podman run `atmcp-5c1e` on 2026-12-17 on a shared machine:
the real `compose.yaml` plus a test override (unique names; backup and
exporter disabled), upstream Traefik v3.7.19 with the Docker provider, the
repository's own `middlewares.yml` and `middlewares-chains.yml` (only
`mobile-ipallowlist` pointed at a test LAN subnet), the production access-log
settings, a Forward Auth stub that denies everything, and curl clients on an
allowlisted LAN network, a non-allowlisted network and a TREK `api-trek`
network (`172.30.100.32/29`). AirTrail v3.15.1 imported 86,581 airports
through the egress proxy. **55/55 checks passed**, and every test resource was
removed afterwards.

- With the header and the nine-scope read key, `initialize` and `tools/list`
    (27 tools) worked. `get_profile`, `list_flights`, `get_flight`,
    `get_stats`, `export_flights`, `list_visited_countries`, `list_shares`,
    `list_custom_fields` and `search_airports` returned data;
    `get_flight_track` returned null for a flight without a track (no error).
- With the read key, `create_flight`, `set_visited_country` and
    `update_preferences` returned "The credential requires ..." tool errors.
    A `flight.read.own`-only key got "The credential requires profile.read"
    from `get_profile`.
- With the header but a wrong or missing API key, AirTrail returned 401.
- No header, a wrong 128-hex value, an empty header and the uppercased secret
    all fell through to the Forward Auth stub (403).
- With the header and key, `/`, `/api/v1`, `/api/v1/flights`, `/api/mcp/`,
    `/api/mcpx`, `/api/ping`, `/.well-known/oauth-protected-resource/api/mcp`,
    `/login`, and `PUT`, `DELETE`, `PATCH` and `OPTIONS` on `/api/mcp` all
    went to Forward Auth (403), not a 404, because `airtrail-rtr` matches the
    whole host.
- `GET /api/mcp` with the header returned AirTrail's discovery JSON; `GET`
    with `Accept: text/event-stream` and the key returned 405.
- The right header and key from a non-allowlisted source got Traefik's 403
    Forbidden.
- The TREK route was unchanged: `GET /api/v1/flights` through
    `http://airtrail.internal-api:8446` with a `flight.read.own` key returned
    200, and `GET` and `POST` `/api/mcp` there (even with the header) returned
    404.
- A whoami mirror of the rendered router and strip labels showed the header
    secret and a spoofed `X-Forwarded-User` removed and `Authorization` passed
    through.
- With an empty secret at deploy, the rule rendered the empty header matcher
    shown under [Fail-Closed Guard](#fail-closed-guard). An empty header, the
    old secret and no header all fell through to Forward Auth; restoring the
    secret restored access.
- The header secret and all three API keys never appeared in Traefik or
    AirTrail logs. Denied calls were logged with router
    `airtrail-mcp-rtr@docker`, and Traefik reported no configuration errors.

Not covered: real Forward Auth and Pocket ID, the DHI Traefik image,
production TLS, TrueNAS networking, and a real Copilot app client.

`tests/airtrail/integration/compose.bats` checks the router rule, the LAN/VPN
chain with the strip middleware and `Authorization` pass-through, and the
secret's SOPS encryption statically in CI, and expects four routers.

## Monitoring and Homepage

- **Gatus**: `http://172.30.100.6:8444/api/ping` with `Host: airtrail.${DOMAINNAME}`;
    conditions `[STATUS] == 200`, `[BODY] == pong`, `[RESPONSE_TIME] < 1000`;
    email and custom alerts.
- **vmagent**: job `postgres_airtrail` (`instance=airtrail-db`) scrapes
    `airtrail-db-exporter:9187` over `airtrail-backend` (see
    [vmagent](vmagent.md)); the job and labels are unchanged from Alloy. The
    exporter runs with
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

Status checked on 2026-12-17 without decrypting: the file holds the five keys
other than `AIRTRAIL_MCP_PROXY_TOKEN`, each one an encrypted, non-empty value,
with no `GENERATE` sentinel left.

| Variable                       | Purpose                                                                                                         | Status                                                                                    |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| `DOMAINNAME`                   | Base domain                                                                                                     | Set by the owner                                                                          |
| `AIRTRAIL_DB_PASSWORD`         | PostgreSQL password, embedded in `DB_URL`                                                                       | Generated as hex, which is alphanumeric as AirTrail needs                                 |
| `AIRTRAIL_MCP_PROXY_TOKEN`     | Header secret for the MCP router (64 random bytes, 128 lowercase hex characters); see [MCP Server](#mcp-server) | Generated by the owner with `Invoke-SopsOp` before merge; see [Owner Setup](#owner-setup) |
| `AIRTRAIL_OAUTH_CLIENT_ID`     | Pocket ID client ID                                                                                             | Set by the owner                                                                          |
| `AIRTRAIL_OAUTH_CLIENT_SECRET` | Pocket ID client secret                                                                                         | Set by the owner                                                                          |
| `DB_ENC_PASSPHRASE`            | GPG passphrase for database dumps                                                                               | Generated                                                                                 |

`airtrail-init` fails closed until every value except
`AIRTRAIL_MCP_PROXY_TOKEN` is filled. It skips that one on purpose: a missing
header secret only closes the MCP route through the
[fail-closed guard](#fail-closed-guard) and must not stop AirTrail.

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
    [accepted exception](#accepted-exception) and the
    [db-backup sidecar exception](#db-backup-sidecar-exception), both
    approved. The Pocket ID client and the secrets are done. The remaining
    steps require the pull request to have merged.

### Before Merge

Nothing remains. Done on 2026-12-17: the owner accepted the db-backup sidecar exception,
created the Pocket ID client **AirTrail** (confidential, PKCE, callback
`https://airtrail.${DOMAINNAME}/login`, owner-only group; see
[Pocket ID Sign-In](#pocket-id-sign-in)), and filled
`secret.sops.env` (`Add-SopsGeneratedEnvSecret` for `AIRTRAIL_DB_PASSWORD`
and `DB_ENC_PASSPHRASE`, `Invoke-SopsOp` for the other three).

### After Merge

Run the host steps on `svlnas` with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

Traefik references `airtrail-frontend` and vmagent references `airtrail-backend`
as external networks. The AirTrail stack creates both, so they exist only after
the Custom App starts. Until then a scheduled DCCD run records Traefik and
vmagent deploy failures while the running containers keep serving. Pause the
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

4. Deploy all apps so Traefik and vmagent join the AirTrail networks:

    ```sh
    dccd-all
    ```

5. First run: open `https://airtrail.${DOMAINNAME}` (Forward Auth), create the
    owner on `/setup` with your Pocket ID username, then choose **Log in with
    Pocket ID** and enter the setup password once to link the accounts (see
    [Owner Bootstrap](#owner-bootstrap-setup)). Wait for the airport import. Under
    **Settings → Security → API Keys**, create a key named **TREK** with the
    **Read only** template (`flight.read.own`).

6. TREK: follow [TREK: AirTrail integration setup](trek.md#airtrail-integration-setup)
    and expect "Connected. N flights found".

7. Copilot MCP: if AirTrail already runs, deploy this change with
    `dccd-app airtrail`. Under **Settings → Security → API Keys**, create a
    key named **Copilot MCP** with exactly nine read scopes: `profile.read`,
    `flight.read.own`, `flight.export.own`, `tracks.read`, `stats.read`,
    `reference_data.read`, `custom_fields.read`, `visited_countries.read` and
    `shares.read`. Starting from the **Read only** template, untick
    `flight.read.any`, `flight.export.any` and `users.directory.read`
    (**All flights** read and export, and **Users**). Then configure the
    client per [Client Configuration](#client-configuration) and run the
    [Verification](#verification).

8. Verify: the Gatus AirTrail check is green, the Homepage tile shows, and
    `airtrail-db-backup` has a fresh dump after `dccd-all`.

## Upgrade Notes

- Every new digest needs a fresh image-gate scan before it is pinned; a
    Renovate bump alone does not clear the gate.
- Restore a dump only into the same or a newer AirTrail version; missing
    migrations apply on start.
- Treat a PostgreSQL major-version change as a database migration; see
    [Database Upgrades](../DATABASE-UPGRADES.md).
