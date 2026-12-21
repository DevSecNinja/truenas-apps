# Hermes Agent

[Hermes Agent](https://github.com/NousResearch/hermes-agent) by Nous Research
is a self-hosted AI agent with a browser Webapp, persistent sessions, memories
and skills ([#1343](https://github.com/DevSecNinja/truenas-apps/issues/1343)).
It runs next to [OpenClaw](openclaw.md) on svlnas and shares nothing with it:
containers (`hermes-*`), frontend network (`hermes-frontend` versus
`openclaw-frontend`), hostname, data directory, secrets, model-provider
credentials and egress are all separate. OpenClaw is unchanged.

The image gate is cleared by an owner-accepted exception (2026-12-20); see
[Owner Exception](#owner-exception-2026-12-20). The stack is implemented and
tested in rootless Podman and is not deployed yet.

## Adoption Status (2026-12-20)

### Image Scan

The pin is
`docker.io/nousresearch/hermes-agent:v0.23.6@sha256:0baca7f8fc79c3cac0b06d3537e8d2e98b5ee1283f2d7d73a763d42cabfa579b`
(pushed 2026-12-02, commit `a6d60eda2aa6d0bf59189a79647ca8e35600a141`), the
newest stable tag past the 14-day digest soak. It is Debian 13.7 with a Python
3.14 venv, Node and npm under `/opt/hermes/tools`, Chromium and s6-overlay v3.

Trivy 0.77 (`--scanners vuln --severity HIGH,CRITICAL`, `linux/amd64`) found
**470 fixable HIGH/CRITICAL findings, 3 of them CRITICAL**:

| Layer                                | Fixable          | Packages                                                                                                                                                                                                                                                                                                                                                                                                                 |
| ------------------------------------ | ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Debian 13.7 base                     | 414 (3 CRITICAL) | 340 in `linux-libc-dev` (kernel UAPI headers, never executed; the container uses the host kernel), including all three CRITICALs (CVE-2026-139281, CVE-2026-99083, CVE-2026-99362). The other 74: Kerberos (`libkrb5-3`, `libgssapi-krb5-2`, `libk5crypto3`, `libkrb5support0`, 14 CVEs each), OpenSSL (`openssl`, `libssl3t64`, `openssl-provider-legacy`), glibc, `zlib1g`, `libzstd1`, `libdbus-1-3`, `apt`, `passwd` |
| npm CLI bundle (`/opt/hermes/tools`) | 50 HIGH          | `tar` 7.5.22 (about 20 CVEs, two copies), `undici` 6.28.0 (4), `brace-expansion` 5.0.9 (2)                                                                                                                                                                                                                                                                                                                               |
| Python venv                          | 6 HIGH           | `urllib3` 2.7.0 (CVE-2026-97687, CVE-2026-97689; fixed in 2.8.0), `msgpack` 1.1.2 (CVE-2026-114613, GHSA-6v7p-g79w-8964), `setuptools` 70.3.0 (CVE-2025-47273), and a false positive CVE-2026-53869 on `hermes_agent-0.0.0.dist-info` (fixed in 0.16.0; the image is v0.23.6)                                                                                                                                            |

The newer `v1.0.8`
(`sha256:9e2becbb852d515be0261ae813bffbfc5bd0389446e90e7518f93b4d58be90a0`,
pushed 2026-12-20, still soaking) has **54 fixable, 0 CRITICAL**: 5 Debian, 44
in the npm CLI bundle and 5 Python.

### Upstream Maintenance (2026-12-20)

**Verdict: partial. Confidence: medium.**

| Area                  | Evidence                                                                                                                                                                                 |
| --------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Releases              | Very frequent: v0.23.3 (2026-11-20), v0.23.4 (11-24), v0.23.5 (11-28), v0.23.6 (12-02), v1.0.0 (12-08) to v1.0.8 (12-20), per Docker Hub tags                                            |
| Security reporting    | [`SECURITY.md`](https://github.com/NousResearch/hermes-agent/blob/v0.23.6/SECURITY.md) asks for private reports                                                                          |
| Dependency automation | `.github/dependabot.yml` at v0.23.6 covers GitHub Actions only; no Renovate. pip and npm updates are manual (NousResearch/hermes-agent#138026, 2026-10-14; #75037, 2026-07-31)           |
| Base image            | Digest-pinned and refreshed by hand. v0.23.6, built 2026-12-02, still used `trixie-20261020` without package upgrades, hence 414 fixable Debian findings; v1.0.8 uses a fresher base (5) |
| Supply chain          | No Docker Hardened Image exists, and rebuilt vendor images are not allowed. No OCI referrers (SBOM or provenance) on Docker Hub; `/etc/hermes/image-provenance.json` is not signed       |
| Documentation         | [Docker guide](https://github.com/NousResearch/hermes-agent/blob/v0.23.6/website/docs/user-guide/docker.md)                                                                              |

Releases are active, but language and base-image dependencies are refreshed
manually and irregularly, which matches the findings above.

### Owner Exception (2026-12-20)

At first the owner chose to keep `v0.23.6` blocked until `v1.0.8` cleared the
soak. Later the same day he accepted the image instead, in the Home Lab chat:
"A. Note that vulns over time just build up. So we can wait but by then we
prob have just as many vulns. Doesn't mean we should ignore it but you should
keep asking for an exception in those cases with vuln images."

```text
Status:            ACCEPTED BY OWNER 2026-12-20 (chat instruction, quoted above)
Image:             docker.io/nousresearch/hermes-agent:v0.23.6@sha256:0baca7f8fc79c3cac0b06d3537e8d2e98b5ee1283f2d7d73a763d42cabfa579b
                   (linux/amd64 sha256:1baa7699ef3578af3292b740558f413459adb486b546192367da782877e7d547)
Covers:            all 470 HIGH/CRITICAL fixable findings (Trivy 0.77, 2026-12-20; table above),
                   plus the 3 CRITICALs without a fix (libxml2 CVE-2026-6653, openssh-client
                   CVE-2026-60002, linux-libc-dev CVE-2026-143060)
Entries:           6 in .trivyignore.yaml, one per CRITICAL, pinned to the exact Debian package
                   version through purls. The HIGHs get no entry: none is in CISA KEV or has EPSS
                   >= 0.1, so neither the weekly scan nor the risk report lists them. One that
                   later enters KEV or crosses the threshold shows up unsuppressed for review.
Impact:            per finding: kernel header CVEs describe kernel code that is not in the image;
                   Kerberos, apt, dbus, shadow and glibc ones need code paths Hermes does not run
                   (KDC/kadmind, package installs, setuid programs); OpenSSL QUIC, zlib, zstd,
                   urllib3, msgpack and the npm CLI's tar and undici could at worst crash or
                   misbehave in the gateway or one tool process
Exposure:          private: svlnas only (LAN or WireGuard); the Webapp router sits behind Forward
                   Auth, then Pocket ID OIDC; no published port; the API server is off
Reachability:      low: the gateway and tools run as UID 10000 with no capabilities and
                   no-new-privileges on a read-only root; the only egress is CONNECT to
                   openrouter.ai:443 through Squid; the npm CLI only runs if a tool calls it
Exploitation:      no finding in CISA KEV (catalog 2026.12.18); highest EPSS 0.083 (2026-12-20)
Likelihood:        low
Risk:              low
Compensating:      internal frontend and egress networks, Squid domain allowlist, lazy installs
                   off, Traefik access logs off for the Webapp router, read-only root, s6 caps
                   only for /init
Expiry:            2027-03-20 (90 days) or the switch to v1.0.8, whichever is first
Approved by:       owner (chat decision, recorded by agent)
Approval date:     2026-12-20
Review date:
```

A follow-up pull request moves the pin to `v1.0.8` after its soak clears on
2027-01-03 (54 fixable, 0 CRITICAL on 2026-12-20), with a fresh scan and, per
the owner's instruction, a new exception request for whatever remains.
Remediation stays upstream, per the
[adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership).

## Compose Files and Containers

`services/hermes/` holds `compose.yaml`, `secret.sops.env`, the
`config/config.yaml` seed, the `config/squid/squid.conf` allowlist and
`config/backup/backup.sh` (adapted from TREK's). Shared edits: Traefik gains
the `chain-auth-hermes` middleware, Unbound resolves
`hermes.${DOMAINNAME}` to `${IP_SVLNAS}`, and `truenas-apps.json` adds key
`hermes` (`svc-app-hermes`, `3143`, `admin_group_member: false`).
Traefik does **not** join `hermes-frontend` yet: shared Traefik takes no
dependency on a network that exists only after the Custom App starts, per
[per-service isolation](../ARCHITECTURE.md#networking-per-service-isolation).
The [activation change](#activation-change) adds it.

| Container             | Image                                         | Identity and isolation                                                                                                                                                                                                                                                                                             |
| --------------------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `hermes-init`         | `docker.io/library/busybox:1.38.0`            | Root one-shot, `network_mode: none`, read-only root, only `CHOWN` and `DAC_OVERRIDE`. Refuses an empty, `GENERATE` or `CHANGE_ME` value for `DOMAINNAME`, `HERMES_OIDC_CLIENT_ID`, `HERMES_OIDC_CLIENT_SECRET` and `DB_ENC_PASSPHRASE`, then seeds `./data/config.yaml` once (see [Configuration](#configuration)) |
| `hermes`              | `docker.io/nousresearch/hermes-agent:v0.23.6` | s6-overlay `/init` starts as root and runs the gateway and every tool as the image's `hermes` user (`10000:10000`). Only `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID` and `KILL`. Read-only root (`S6_READ_ONLY_ROOT=1`), tmpfs `/run` and `/tmp`, memory `2048m`, PIDs `100`                             |
| `hermes-egress-proxy` | `docker.io/ubuntu/squid:7.2`                  | `65534:65534`, read-only root, `cap_drop: ALL`, memory `256m`; same image and hardening as AirTrail's proxy. Stateless                                                                                                                                                                                             |
| `hermes-db-backup`    | `docker.io/nfrastack/db-backup:4.9.2`         | One-shot after `hermes` is healthy, `network_mode: none`, `./data` read-only. s6 starts as root, then the backup runs as image-local `hermesbackup` (`3143:3143`)                                                                                                                                                  |

Every container sets `no-new-privileges=true` and `cap_drop: ALL`; all images
are digest-pinned. A `user:` override is refused by the image, and
`HERMES_UID` remapping rewrites `/etc`, which the read-only root forbids, so
the stack runs the image identity `10000`, like Outline's. The six
capabilities serve `/init` only: in the live test every `hermes` process had
`CapEff=0` and `NoNewPrivs=1`. `./data` ends up `10000:10000`, mode `0700`.
`svc-app-hermes` (`3143`) is used only by the backup process.

## Networks and Egress

```mermaid
flowchart LR
    User["Browser"] --> RTR["Traefik https: chain-auth-hermes"]
    Gatus["Gatus"] --> Mon["Traefik monitoring: GET /api/health"]
    RTR -->|"hermes-frontend"| App["hermes: Webapp :9120"]
    Mon --> App
    App -->|"hermes-frontend"| PID["Pocket ID via Traefik alias"]
    App -->|"hermes-egress"| Proxy["hermes-egress-proxy: Squid"]
    Proxy -->|"hermes-proxy-out"| OR["openrouter.ai"]
```

| Network            | Type                                                           | Members and purpose                                                                                                                                                        |
| ------------------ | -------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `hermes-frontend`  | `internal: true`, `172.30.100.128/29`, dynamic range `.128/30` | `hermes`, and Traefik after the [activation change](#activation-change) (static `172.30.100.134`, alias `id.${DOMAINNAME}`; `NO_PROXY` lists that host). No internet route |
| `hermes-egress`    | `internal: true`                                               | `hermes` and the proxy only                                                                                                                                                |
| `hermes-proxy-out` | Normal bridge                                                  | Proxy only; the stack's single route out                                                                                                                                   |

The `/29` is the stack's only claimed subnet, outside `172.30.100.32/27`
(internal-api consumers) and `172.30.100.64/26` (claimed by open PRs #1349 and
#1526). There is no `api-hermes` network, no Home Assistant access, no
messaging integration and no published host port.

Squid allows only `openrouter.ai` on ports 80 and 443 (CONNECT only to 443) and denies private
and special-use addresses. `HERMES_DISABLE_LAZY_INSTALLS=1` and
`security.allow_lazy_installs: false` stop on-demand PyPI/npm installs and
default plugin fetches, so the boot-time requests to
`hermes-agent.nousresearch.com` and `raw.githubusercontent.com` are refused
(non-essential; `default plugins not settled; continuing` is expected). Web
search, browser tools and skill hubs stay blocked. Refusals show in Dozzle as
`DENIED <method> <domain>:<port> from <client>`. To add a provider, add its
API host to `squid.conf` first.

## Access and Sign-In

| Route                                       | Entrypoint                            | Authentication                                          | Purpose |
| ------------------------------------------- | ------------------------------------- | ------------------------------------------------------- | ------- |
| `https://hermes.${DOMAINNAME}`              | `https`                               | `chain-auth-hermes@file` (Forward Auth), then Pocket ID | Webapp  |
| `GET /api/health` on `hermes.${DOMAINNAME}` | `monitoring` (`:8444`, not published) | `chain-no-auth@file`, exact path and method             | Gatus   |

The browser UI is the supported Hermes **Webapp** on port 9120, not the
deprecated 9119 dashboard. The OpenAI-compatible API server (8642) stays
disabled: the seed sets `gateway.platforms.api_server.enabled: false`,
because the image's first boot writes an `API_SERVER_KEY` to `./data/.env`
that would otherwise start it on loopback (seen in the live test). `chain-auth-hermes@file` is `chain-auth@file` with the loose rate
limit, because the Webapp is a build of 987 JavaScript chunks. The default
secure headers fit: scripts, API calls and WebSockets are same-origin, inline
script is allowed, and WebAssembly's `'unsafe-eval'` is present. Google Fonts
(system sans fallback) and optional radio streams stay blocked. `hermes-rtr`
sets `observability.accesslogs=false`: shared Traefik logs `400-599` requests
with their query string and Alloy forwards them unredacted, so a rejected OIDC
callback would otherwise leak its `code` and `state`. Hermes loses only its
router's access diagnostics; its own logs, health checks and metrics remain.

The Webapp honours `X-Forwarded-For` and `X-Forwarded-Proto` only from
`dashboard.trusted_proxies: ["172.30.100.134"]`, Traefik's static address, and
rejects wildcards. Keep the subnet, the Traefik `ipv4_address` and this
setting in step.

### Pocket ID Client

| Setting     | Value                                                                                    |
| ----------- | ---------------------------------------------------------------------------------------- |
| Client      | Dedicated confidential client; restrict it to the owner's user group in Pocket ID        |
| Issuer      | `https://id.${DOMAINNAME}`, reached through Traefik's alias on `hermes-frontend`         |
| Callback    | `https://hermes.${DOMAINNAME}/auth/callback` (`webapp.public_url` plus `/auth/callback`) |
| PKCE        | S256, together with the client secret                                                    |
| Credentials | `HERMES_OIDC_CLIENT_ID` and `HERMES_OIDC_CLIENT_SECRET` from SOPS                        |

Unauthenticated requests are redirected to `/auth/login?provider=self-hosted`.
Gatus checks `/api/health` for `[BODY].ok == true`. The Homepage tile
(**Productivity**) uses `sh-hermes-agent-light`, because the default selfh.st
black glyph disappears on the dark slate theme; the white mark was checked rendered on
the dashboard's dark slate background.

## Secrets and Owner Setup

| Variable                    | Source                               | Purpose                                                                     |
| --------------------------- | ------------------------------------ | --------------------------------------------------------------------------- |
| `DOMAINNAME`                | User-supplied                        | Base domain: router rule, `webapp.public_url`, issuer, `NO_PROXY`           |
| `HERMES_OIDC_CLIENT_ID`     | User-supplied (Pocket ID)            | Webapp OIDC client ID                                                       |
| `HERMES_OIDC_CLIENT_SECRET` | User-supplied (Pocket ID)            | Webapp OIDC client secret                                                   |
| `OPENROUTER_API_KEY`        | User-supplied; optional for start-up | OpenRouter key; Hermes keeps only a fingerprint in `auth.json`, not the key |
| `DB_ENC_PASSPHRASE`         | Generated (32 bytes, hex)            | GPG passphrase for the `state.db` dumps                                     |

Today the first four values are empty and `DB_ENC_PASSPHRASE` holds the
encrypted `GENERATE` sentinel, so `hermes-init` fails closed. Create the
[Pocket ID client](#pocket-id-client) first. Then, on the Windows workstation,
`Set-Location` to the worktree root, run `mise install`, and fill the file
with the `DotfilesHelpers` module (hex output uses letters and digits only):

```powershell
Invoke-SopsOp -Mode Generate -File services/hermes/secret.sops.env -Variable DB_ENC_PASSPHRASE=32
Invoke-SopsOp -File services/hermes/secret.sops.env -Variable DOMAINNAME,HERMES_OIDC_CLIENT_ID,HERMES_OIDC_CLIENT_SECRET,OPENROUTER_API_KEY
```

Commit the re-encrypted file signed. Keep a copy of `DB_ENC_PASSPHRASE` in the
password manager: losing or rotating it makes existing dumps unreadable.

## Model Provider and Tool Execution

OpenRouter is the initial provider: one SOPS key and one allowlisted host.
Pick the model in the Webapp settings or with
`sudo docker exec -it hermes hermes model`. Keys entered in the Webapp or with
`hermes auth add` are stored in `./data` (`auth.json`, `.env`). Azure Foundry
(`AZURE_FOUNDRY_API_KEY`, `AZURE_FOUNDRY_BASE_URL`), Anthropic or OpenAI need
their API host in `squid.conf` first. Provider credentials stay
owner-controlled: never reuse OpenClaw's Copilot token, Azure key, Home
Assistant token or bot tokens.

The `local` terminal backend runs commands inside the hardened `hermes`
container as `10000`: read-only root, writes only to `/opt/data` and `/tmp`,
no Docker socket, egress through the allowlist. Tools run as the gateway's
user, so a tool can read everything in `./data`. Docker as the tool backend
is **off** and a separate owner decision: it would isolate each task, but
needs the Docker socket (root-equivalent on the host) or a separate sandbox
runtime.

## Configuration

`config/config.yaml` is a seed. `hermes-init` copies it to `./data/config.yaml`
only when that file is absent (umask `077`, chown `10000:10000`); it reads
`./config` read-only and never chowns it. Hermes then owns the file and expands
`${DOMAINNAME}` from its environment. To change a seeded value later, replace
the two placeholders and run:

```sh
key='<key>'
value='<value>'
sudo docker exec hermes hermes config set "${key}" "${value}"
sudo docker restart hermes
```

## Persistent State

All paths live in the `vm-pool/apps/services/hermes` dataset.

| Host path                                                                                      | Classification                  | Protection                                    |
| ---------------------------------------------------------------------------------------------- | ------------------------------- | --------------------------------------------- |
| `./data/state.db` (sessions, messages)                                                         | Database                        | `hermes-db-backup` and ZFS                    |
| `./data/kanban.db`, `cron/executions.db`, `response_store.db`, `runs_idempotency.db`           | Secondary databases, not dumped | ZFS snapshots only (proposed exception below) |
| `./data/config.yaml`, `.env`, `auth.json`, `SOUL.md`, `memories/`, `skills/`, `cron/`, `home/` | Critical mutable file state     | ZFS snapshots only                            |
| `./data/logs`, `cache`, `image_cache`, `audio_cache`                                           | Regeneratable                   | None needed                                   |
| `./backups/db-backup`                                                                          | Encrypted `state.db` dumps      | ZFS layers                                    |

See the [Persistent State Inventory](../BACKUP.md#additional-persistent-paths-in-covered-database-apps).

## Backup and Restore

`hermes-db-backup` (nfrastack 4.9.2, `DB01_HOST=/hermes-data/state.db`, label
`dccd.backup-jobs=01`) runs once per deployment and writes a GPG-encrypted,
ZSTD-compressed `state.db` dump with a SHA1 sidecar to `./backups/db-backup`.
`backup.sh` verifies checksum, decryption, decompression, SQLite integrity and
the `sessions` and `messages` tables before it prunes to 48 hours. The image's
`hermes backup --quick` cannot produce this artifact (no `gpg`, `sqlite3` or
`zstd`), and the db-backup v5 path is blocked on the age key rotation
([#1083](https://github.com/DevSecNinja/truenas-apps/issues/1083)) and the
v5 adoption ([#1555](https://github.com/DevSecNinja/truenas-apps/pull/1555)).

Status: implemented and synthetically validated in Podman, never run on
svlnas. See [Hermes backup and restore](../BACKUP.md#hermes-backup-and-restore).

### db-backup Sidecar Exception

`hermes-db-backup` uses the same `docker.io/nfrastack/db-backup:4.9.2` digest
that already runs for AirTrail, Dawarich, Open Archiver, Pocket ID and TREK.
Adding it to a new stack still needs its own owner decision, as for
[AirTrail](airtrail.md#db-backup-sidecar-exception). This is a **proposed**
exception; the approval fields stay empty until the owner decides. It adds no
`.trivyignore.yaml` entries: Trivy cannot scope an ignore to one stack, so an
entry would also hide these findings for the five existing stacks.

The code this job runs was checked in the pinned image. Unlike AirTrail's
`pg_dump` job, `dbbackup_backup_sqlite3` runs `sqlite3 <db> ".backup ..."` as
root inside the container, then `zstd`, `gpg -c` and `sha1sum`; `backup.sh`
then runs `sqlite3` again on the decrypted copy. Hermes keeps FTS5 search
tables in `state.db`, so the `sqlite` and `sqlite-libs` findings are on an
exercised path.

```text
Status:            PROPOSED, owner decision pending
Image:             docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412
                   (linux/amd64), as hermes-db-backup only
Covers:            all 319 HIGH/CRITICAL fixable findings (8 CRITICAL), Trivy 0.77.0, 2026-12-20:
                   195 in Alpine packages, 69 in /usr/sbin/influxd, 35 in /usr/sbin/influx,
                   20 in /usr/local/bin/age; the 8 CRITICALs are in perl, brotli-libs, influx
                   and influxd, none of which job 01 runs
Exercised:         sqlite and sqlite-libs 3.53.4-r0 (CVE-2026-119373, -119374, -119379, -119586;
                   fixed in 3.54.1): FTS5 index, session changeset and .recover bugs. musl
                   regcomp (CVE-2026-107891) and zlib gz_vacate (CVE-2026-85091) are loaded but
                   only fed the image's fixed patterns and no gz* file API
Impact:            code execution inside the backup container
Exposure:          private: svlnas only; network_mode: none, no published port
Reachability:      low: needs a crafted state.db, which means Hermes (UID 10000) is already
                   compromised; the container has no network, ./data is read-only, and its only
                   writable host path is ./backups/db-backup
Exploitation:      no finding in CISA KEV (catalog 2026.12.18); highest EPSS 0.016 (2026-12-20),
                   for CVE-2026-119586 among the exercised findings
Likelihood:        low
Risk:              low
Compensating:      run-and-exit lifecycle, no-new-privileges, six named capabilities, GPG-encrypted
                   output, fail-closed wrapper, restore into a scratch container first
Residual:          root s6 with a writable root filesystem; the .backup step runs as root
Remediation:       the db-backup v5 migration (#1555), unblocked by the AGE key rotation (#1083);
                   moving Hermes alone would add a one-off backup path
Expiry:            2027-03-16, or when the v5 migration lands, whichever is first (as AirTrail)
Approved by:
Approval date:
Review date:
```

### Proposed Snapshot-Only Exception

The four secondary SQLite stores are not in the dump. This is a **proposed**
exception to the sidecar convention, awaiting the owner's review; it is not
approved. Each store's role at `v0.23.6`:

- `response_store.db` and `runs_idempotency.db` belong to the OpenAI-compatible
    API server, which the seed keeps off (`api_server.enabled: false`).
- `cron/executions.db` is an audit ledger of cron attempts, capped at 1000
    finished entries; it is not a retry queue.
- `kanban.db` holds Kanban boards, which are empty until the owner creates
    one. If boards become important, add them to the sidecar instead.

ZFS snapshots of the dataset are atomic, so each holds a crash-consistent
copy of every SQLite file with its WAL. Restore each file together with its
`-wal` and `-shm` from a snapshot, with the gateway stopped. See the
[backup exception record](../BACKUP.md#hermes-backup-and-restore).

## Upgrades and Rollback

- Renovate proposes digest and tag updates; the major `0.x` to `1.x` step is
    merged by hand, and every new digest must pass the image gate again.
- On start, Hermes runs non-interactive config and database migrations. The
    DCCD dump runs only after the new version is healthy, so it may already
    hold the migrated schema and is **not** a rollback point.
- Never run two gateways against the same `./data`.

Before merging an upgrade, pause the scheduled DCCD job and take a
pre-upgrade point on svlnas. With the gateway stopped, the backup run must
print `Hermes encrypted backup verified`, and the manual snapshot keeps that
dump, every SQLite file and the configuration together. Periodic snapshot
tasks do not prune manually named snapshots.

```sh
from='v0.23.6' # the version being replaced
sudo docker stop hermes
sudo docker start -a hermes-db-backup
sudo zfs snapshot "vm-pool/apps/services/hermes@pre-upgrade-${from}"
sudo docker start hermes
```

Then merge and deploy. To roll back, revert the pin, stop `hermes`, and move
the live `data/state.db`, the other SQLite files with their `-wal` and `-shm`,
and `data/config.yaml` into a private directory under `backups/`. Copy the
same files, including any `-wal` and `-shm`, from
`/mnt/vm-pool/apps/services/hermes/.zfs/snapshot/pre-upgrade-<version>/data/`
into `data/`, keeping owner `10000:10000`. Deploy the reverted pin, then
resume DCCD. Once the upgrade or rollback is accepted, delete that directory
and destroy the snapshot with
`sudo zfs destroy vm-pool/apps/services/hermes@pre-upgrade-<version>`.

## Removal

Follow the `retire-docker-app` skill (`.github/skills/retire-docker-app/SKILL.md`)
and [Retiring an App](../INFRASTRUCTURE.md#retiring-an-app). Before the
retirement pull request merges, review `destroy-app --dry-run --purge hermes`,
then run `destroy-app --purge --accept-data-loss hermes` on svlnas. Keep UID
and GID `3143` reserved.

## Rollout After Merge

Before merge: create the [Pocket ID client](#pocket-id-client), then fill the
[secrets](#secrets-and-owner-setup). After merge, run these steps on svlnas
with `/mnt/vm-pool/apps/scripts/aliases.sh` sourced, following the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

1. Pull and decrypt for Hermes only; dccd reports the missing Custom App and
    skips:

    ```sh
    dccd-app hermes
    ```

2. Provision `svc-app-hermes` and the dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh hermes
    ```

3. In the TrueNAS UI, create a Custom App named **`hermes`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/hermes/compose.yaml
    services: {}
    ```

4. Merge the [activation change](#activation-change), then deploy all apps so
    Traefik joins `hermes-frontend`:

    ```sh
    dccd-all
    ```

5. First run: sign in at `https://hermes.${DOMAINNAME}` (Forward Auth, then
    Pocket ID), pick a model, and send a test message. Check
    `sudo docker logs hermes-egress-proxy` for unexpected `DENIED` lines, and
    confirm `sudo docker logs hermes-db-backup` shows
    `Hermes encrypted backup verified`. The Gatus check must be green.

### Activation Change

A separate, reviewed pull request merged only after `hermes` runs on svlnas
adds Traefik to the network. In `services/traefik/compose.yaml` it adds
`hermes-frontend` to Traefik's `networks` with `ipv4_address: 172.30.100.134`
and the alias `id.${DOMAINNAME}`, and declares the network as
`external: true`. Until then the Webapp is unreachable through Traefik, and
unrelated Traefik deployments do not depend on this stack.

## Test Evidence

Rootless Podman 5 with docker-compose v5.5.1, 2026-12-20, `DOMAINNAME=example.test`
and dummy secrets:

- `up -d --wait` came up healthy in about 30 seconds (PIDs 21 to 34, about
    343 MB) with no read-only or permission errors.
- A client at `172.30.100.134` with `X-Forwarded-Proto: https` got a 302 to
    sign-in and a `Secure; HttpOnly; SameSite=lax` cookie.
- `hermes chat` reached `openrouter.ai` through Squid (401 for the dummy
    key); `example.com` through the proxy got 403. A session survived
    `compose down` and `up`.
- The backup printed the verified line (pair `3143:3143`, mode `0600`), and
    the restore drill came back healthy with the session. No test secret
    appeared in any log.

Not verified (needs svlnas): Traefik routing, Forward Auth, Pocket ID sign-in
end to end, the Gatus probe, a real OpenRouter conversation, and `dccd -B` on
the host.
