# NetBox

[NetBox](https://github.com/netbox-community/netbox) is an IPAM and DCIM
application. In this repository it is the source of truth for the home lab's
addressing: VLANs, prefixes, the Docker bridge subnets on svlnas and svlazext,
static IP addresses and DNS records
([#1563](https://github.com/DevSecNinja/truenas-apps/issues/1563)). It runs on
svlnas at `https://netbox.${DOMAINNAME}`.

<!-- dprint-ignore -->
!!! warning "Not deployed yet"
    The image digests soak until **2026-12-30**, the earliest merge and
    deploy date. The NetBox, PostgreSQL and Valkey images pass the image gate
    without an exception. The `nfrastack/db-backup` sidecar waits for the
    owner's decision on a [proposed exception](#db-backup-sidecar-exception).
    See [Rollout](#rollout-owner-steps).

## Why

- Addressing data is spread across Compose files, the AdGuard and Unbound
    configuration, and memory. This has already caused a collision:
    [#1349](https://github.com/DevSecNinja/truenas-apps/pull/1349) and
    [#1526](https://github.com/DevSecNinja/truenas-apps/pull/1526) both claim
    `172.30.100.64/29`.
- One place to check before picking a subnet, address or DNS name.
- Later, NetBox should follow Git automatically and be readable by agents; see
    [Planned Follow-Up](#planned-follow-up).

## Adoption Status (2026-12-20)

### Image Scan

Trivy `0.77.0` scanned the pinned images on `linux/amd64` for HIGH and
CRITICAL findings, including findings without a fixed version. Every image is
a multi-arch (`amd64` and `arm64`) OCI index, pinned by digest in Compose.

| Image                                                                                                     | Built      | HIGH and CRITICAL findings                                                                                                                                                       | Fixable                                                |
| --------------------------------------------------------------------------------------------------------- | ---------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| `dhi.io/netbox:4.7.7@sha256:e01f2973fb085130c99e5ade4b5b97cb30dbec214eef5b60ff97df8da3cc7425`             | 2026-12-16 | 31: 1 CRITICAL (`libxml2` CVE-2026-6653); HIGH in `libxml2`, `libexpat1`, `libsqlite3-0`, `libuuid1`, the `krb5` libraries, `libncursesw6`/`libtinfo6`, `libsystemd0`, `libacl1` | None: Debian 13.8 packages, all with status `affected` |
| `dhi.io/postgres:18.7-alpine3.24@sha256:8bffc47fc01fbad9a7346bb6ec483363bbf1731bf21e2981e4f18630a10bac75` | 2026-11-29 | 0                                                                                                                                                                                | N/A                                                    |
| `dhi.io/valkey:9.2.2-debian13@sha256:b42b2cd40646a9a5f8cde5a3160c4c35ddd8782fb936b1cbdbc2e1435da03ecb`    | 2026-12-10 | 7: CRITICAL `gawk` CVE-2026-40468 and CVE-2026-40469; HIGH in `gawk`, `libacl1`, `libsystemd0`, `libtinfo6`                                                                      | None                                                   |

NetBox `4.7.7` (upstream release 2026-12-08) is the latest stable release;
`4.8.0-beta1` is deliberately not used. DHI publishes no Alpine Valkey image,
hence the Debian variant. `busybox:1.38.0` and `nfrastack/db-backup:4.9.2` use
the digests already on `main`; the sidecar needs the
[db-backup Sidecar Exception](#db-backup-sidecar-exception).

### Image Gate Result

The [adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership)
blocks only known, fixable and relevant findings. None of the findings above
has a fixed version, so the NetBox, PostgreSQL and Valkey images need no
exception and add no `.trivyignore.yaml` entries. The repository gate
(`scripts/gha-trivy-image-scan.sh`: `--ignore-unfixed`, CRITICAL, plus
Docker's [DHI VEX statements](../ARCHITECTURE.md#dhi-vex-in-the-image-scan))
reports nothing for them. The weekly
[image risk report](../ARCHITECTURE.md#image-risk-report) covers all HIGH and
CRITICAL findings and will still list the unfixed ones.

### Upstream Maintenance (2026-12-20)

**Verdict: well maintained. Confidence: medium** (no published DHI patch SLA
was checked).

| Area         | Evidence                                                                                                                                                                                                |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Project      | `netbox-community/netbox`, Apache-2.0                                                                                                                                                                   |
| Releases     | Every two weeks on the 4.7 line: 4.7.3 (2026-10-13), 4.7.4 (10-27), 4.7.5 (11-10), 4.7.6 (11-24), 4.7.7 (12-08); 4.8.0-beta1 on 12-14 ([releases](https://github.com/netbox-community/netbox/releases)) |
| Image builds | Docker rebuilds DHI images on base and package updates. The NetBox 4.7.7 image was rebuilt on 2026-12-16, eight days after the upstream release                                                         |

### db-backup Sidecar Exception

`netbox-db-backup` uses the same `docker.io/nfrastack/db-backup:4.9.2` digest
as AirTrail, Dawarich, Pocket ID and TREK. Adding it to a new stack still needs
its own owner decision. The findings and the
[path-by-path analysis](airtrail.md#db-backup-findings-path-by-path) recorded
in AirTrail's [db-backup Sidecar Exception](airtrail.md#db-backup-sidecar-exception)
apply unchanged: same digest, same 316 fixable HIGH/CRITICAL findings, and the
same job shape (`pg_dump` over an internal backend network, GPG, ZSTD, SHA1).

Like AirTrail's, this exception adds no `.trivyignore.yaml` entries. Trivy
cannot scope an ignore to one stack, and main's weekly Image Security scan
keeps reporting the findings.

<!-- dprint-ignore -->
!!! danger "Not approved"
    This is a proposal for the owner to accept or reject. Until the owner
    approves it, `netbox-db-backup` is not cleared and the
    [rollout](#rollout-owner-steps) waits.

```text
Status:            PROPOSED (not approved)
Image:             docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412
                   (linux/amd64), as netbox-db-backup only
Covers:            the 316 HIGH/CRITICAL fixable findings (8 CRITICAL) recorded for this digest in
                   AirTrail's db-backup Sidecar Exception (Trivy 0.76.0, 2026-12-17)
Scope:             manual one-shot job 01: pg_dump of database netbox over netbox-backend, GPG
                   passphrase encryption, ZSTD, SHA1, 2880-minute retention, output only to
                   ./backups/db-backup
Impact:            up to code execution in the affected tool; for job 01, CVE-2026-116318 and
                   CVE-2026-116330 in postgresql18-client let a crafted dump run SQL or code when it
                   is restored
Exposure:          isolated (scripts/image-exposure.sh, 2026-12-20): no router and no published port;
                   netbox-backend only (internal, no egress)
Reachability:      job 01 runs pg_dump, zstd, gpg -c and sha1sum. The two restore CVEs need an
                   attacker who can already create objects in netbox, which means control of
                   NetBox's own superuser connection. The other findings sit in code job 01 does not
                   run (AirTrail's path-by-path table)
Exploitation:      Not in CISA KEV; EPSS at most 0.0046 (2026-12-20), for CVE-2026-116318 (0.0042)
                   and CVE-2026-116330 (0.0046); KEV catalog of 2026-12-18
Likelihood:        low: isolated tier, restore-time only, and the attacker needs the netbox superuser
Risk:              low: high impact on restore, low likelihood, restore goes to a scratch instance first
Compensating:      internal netbox-backend network only (no egress, no published ports), no Docker
                   socket or host paths beyond ./backups/db-backup, run-and-exit lifecycle,
                   no-new-privileges, encrypted output, restore into a scratch instance first
Residual:          root s6 with a writable root filesystem and default capabilities (s6-overlay must
                   start as root); the job connects as netbox, the PostgreSQL superuser that NetBox
                   itself uses
Remediation:       the db-backup v5 migration (open PR #1555 adopts db-backup 5.2.0)
Proposed expiry:   2027-03-16, or when the v5 migration lands, whichever is first
Approved by:
Approval date:
Review date:
```

## Compose Files

- `services/netbox/compose.yaml`: init, app, worker, Valkey, database and backup.
- `services/netbox/config/pocket_id.py`: PKCE and the sign-in button label, mounted read-only.
- `services/netbox/secret.sops.env`: encrypted secrets.
- `services/traefik/compose.yaml`: joins the external `netbox-frontend` network with alias `id.${DOMAINNAME}`.
- `services/traefik/config/rules/middlewares.yml`: `middlewares-netbox-secure-headers`.
- `services/traefik/config/rules/middlewares-chains.yml`: `chain-auth-netbox`.
- `services/adguard/config/unbound/conf.d/a-records.conf`: `netbox.${DOMAINNAME}` A record to `${IP_SVLNAS}`.
- `truenas-apps.json`: registry key `netbox` (account `svc-app-netbox`, `admin_group_member: false`).
- `tests/netbox/compose.bats`: isolation, header and secret-guard checks.

## Architecture

The DHI NetBox image keeps the netbox-docker layout.
`/etc/netbox/config/configuration.py` builds the configuration from the
environment, and NetBox loads every other `*.py` in `/etc/netbox/config` after
it. `config/pocket_id.py` sets the two values the environment cannot set (see
[Pocket ID Sign-In](#pocket-id-sign-in)). The entrypoint waits for the
database, applies pending migrations, then starts granian on port `8080`. The
image has Python but no `curl`, `wget` or `grep`, so the health checks use
Python.

Startup order:

```mermaid
flowchart TD
    Init["netbox-init: validate secrets, own ./data"] -->|completed| DB["netbox-db (healthy)"]
    Init -->|completed| App["netbox: migrations, then granian (healthy)"]
    DB --> App
    Valkey["netbox-valkey (healthy)"] --> App
    App -->|healthy| Worker["netbox-worker"]
    App -->|healthy| Backup["netbox-db-backup: one-shot"]
```

### Containers

| Container          | Image                                 | Identity and isolation                                                                                                                                                                                                                                                                                                                                                                                                   |
| ------------------ | ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `netbox-init`      | `docker.io/library/busybox:1.38.0`    | Root one-shot, `network_mode: none`, read-only root; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. Refuses empty, `CHANGE_ME` or `GENERATE` secrets and a `NETBOX_SECRET_KEY` or `NETBOX_API_TOKEN_PEPPER` under 50 characters. Then creates `./data/scripts/__init__.py`, chowns `./data/media` and `./data/scripts` to `3144:3144` (mode `u=rwX,g=rwX,o=`) and `./data/db` to `70:70` (mode `700`). Never touches `./config` |
| `netbox`           | `dhi.io/netbox:4.7.7`                 | Web UI and API. `user: 3144:3144`, read-only root, tmpfs `/tmp`, `HOME=/tmp`, `cap_drop: ALL`; 2 granian workers, memory `1536m`, 100 PIDs. `update_config` `order: stop-first`, because the entrypoint migrates before serving                                                                                                                                                                                          |
| `netbox-worker`    | `dhi.io/netbox:4.7.7`                 | `rqworker high default low`: webhooks, scripts and NetBox's scheduled housekeeping system job. Same identity and hardening, `netbox-backend` only, memory `768m`. Starts after `netbox` is healthy, so migrations are done                                                                                                                                                                                               |
| `netbox-valkey`    | `dhi.io/valkey:9.2.2-debian13`        | Cache and job queue. `--save ""` and `--appendonly no` keep nothing on disk; password through `--requirepass`; read-only root, `cap_drop: ALL`, memory `256m`. Queued jobs are lost on a restart; NetBox queues scheduled jobs again                                                                                                                                                                                     |
| `netbox-db`        | `dhi.io/postgres:18.7-alpine3.24`     | Runs as the image user `70` from the start, with no root entrypoint or `gosu`, so it keeps `cap_drop: ALL`. Read-only root, tmpfs `/tmp` and `/run/postgresql` (mode `1777`, the Docker default that Podman does not apply), `--data-checksums`, memory `512m`                                                                                                                                                           |
| `netbox-db-backup` | `docker.io/nfrastack/db-backup:4.9.2` | One-shot after `netbox` is healthy. s6 starts as root with a writable root and default capabilities, then the backup runs as image-local `netboxbackup` (`3144:3144`). See [Database Backup](#database-backup)                                                                                                                                                                                                           |

Every container sets `no-new-privileges=true`. The `netbox` health check
requests `/login/` on `:8080` with a 180-second start period. The worker
health check looks for `rqworker` among all processes, because `tini` is
PID 1.

## Networks and Egress

```mermaid
flowchart LR
    Browser["Browser"] --> Traefik["Traefik (alias id.${DOMAINNAME})"]
    Traefik -->|"netbox-frontend"| App["netbox"]
    App -->|"netbox-frontend"| Traefik
    Traefik --> PID["Pocket ID"]
    App -->|"netbox-backend"| Back["netbox-db, netbox-valkey"]
    Jobs["netbox-worker, netbox-db-backup"] -->|"netbox-backend"| Back
```

| Network           | Type                                                    | Members and purpose                                                                                                                      |
| ----------------- | ------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| `netbox-frontend` | `internal: true`, IPv4-only, subnet `172.30.100.136/29` | `netbox` and Traefik. Traefik carries alias `id.${DOMAINNAME}`, so NetBox reaches the Pocket ID issuer through Traefik, as AirTrail does |
| `netbox-backend`  | `internal: true`, IPv4-only                             | App, worker, Valkey, database and backup                                                                                                 |

NetBox has no direct internet route. The frontend subnet is pinned so that the
IPAM's own network has a stable record. `172.30.100.136/29` is the
next free `/29` after `main` and the open pull requests: `main` uses `.0` to
`.63`, [#1526](https://github.com/DevSecNinja/truenas-apps/pull/1526) reserves
`.64/26`, [#1349](https://github.com/DevSecNinja/truenas-apps/pull/1349)
claims `.64/29` and [#1557](https://github.com/DevSecNinja/truenas-apps/pull/1557)
claims `.128/29`.

These settings stop NetBox from calling home:

| Setting                    | Effect                                                                                                        |
| -------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `ISOLATED_DEPLOYMENT=true` | No census report to `census.netbox.oss.netboxlabs.com`, no release check, no plugin catalog and no RSS widget |
| `COPILOT_ENABLED=false`    | NetBox 4.7 does not load `https://static.copilot.netboxlabs.ai/load.js`, which the CSP would also block       |
| `METRICS_ENABLED=false`    | No Prometheus metrics endpoint                                                                                |

## Access

| Route                                                                | Entrypoint                            | Authentication                                               | Purpose            |
| -------------------------------------------------------------------- | ------------------------------------- | ------------------------------------------------------------ | ------------------ |
| `https://netbox.${DOMAINNAME}` (`netbox-rtr`)                        | `https`                               | `chain-auth-netbox@file` (Forward Auth), then Pocket ID OIDC | Web UI             |
| `/oauth/complete/` on the same host (`netbox-auth-rtr`, priority 90) | `https`                               | `chain-auth-netbox@file`; access log off                     | Pocket ID callback |
| `GET /login/` on `netbox.${DOMAINNAME}` (`netbox-monitor`)           | `monitoring` (`:8444`, not published) | `chain-no-auth@file`, exact path and method                  | Gatus              |

Authentication has two tiers:

1. Traefik Forward Auth (`chain-auth-netbox@file`) gates every browser route,
    including the OIDC callback.
2. NetBox then signs the user in with its native OIDC backend (social-auth
    `OpenIdConnectAuth`) against Pocket ID. Header-based remote auth stays off
    (`REMOTE_AUTH_ENABLED=false`); `REMOTE_AUTH_BACKEND` only registers the
    OIDC backend.

`netbox-auth-rtr` uses the same chain but sets
`observability.accesslogs=false`, because the callback's query string carries
the one-time code and `state`. The monitor router follows the exact-path rule
of the [Gatus monitoring entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint).
The OIDC begin URL `/oauth/login/oidc/` accepts only `POST`: the **Pocket ID**
button on the login page submits a form.

### Headers and Rate Limit

`chain-auth-netbox@file` is `chain-auth@file` with
`middlewares-netbox-secure-headers` in place of the shared headers. Checked
against a running 4.7.7 instance: the UI loads only same-origin scripts, styles
and fonts (the Inter fonts and Material Design icons are bundled), uses inline
scripts and `data:` images, and needs `'unsafe-eval'` because `netbox.js` uses
`eval` and `new Function`. The shared CSP already allows all of this, and no
page HTML references an external host.

The one difference: `templates/dcim/cable_trace.html` embeds its same-origin
SVG with `<object>`, and CSP `frame-ancestors` and `X-Frame-Options` govern
`<object>` too.

| Header                | Shared middleware | `middlewares-netbox-secure-headers` |
| --------------------- | ----------------- | ----------------------------------- |
| CSP `frame-ancestors` | `'none'`          | `'self'`                            |
| `X-Frame-Options`     | `DENY`            | `SAMEORIGIN`                        |

Everything else equals `middlewares-secure-headers`; `tests/netbox/compose.bats`
fails if the two drift apart. A page loads about 9 to 11 same-origin assets,
so the default rate limit (average 100, burst 50) fits and no loose limit is
needed.

### Pocket ID Sign-In

| Setting     | Value                                                                                            |
| ----------- | ------------------------------------------------------------------------------------------------ |
| Client      | Dedicated confidential client **NetBox**; owner-only allowed group                               |
| Issuer      | `https://id.${DOMAINNAME}` (`SOCIAL_AUTH_OIDC_OIDC_ENDPOINT`)                                    |
| Callback    | `https://netbox.${DOMAINNAME}/oauth/complete/oidc/`                                              |
| Scopes      | `openid profile email`                                                                           |
| PKCE        | On: `SOCIAL_AUTH_OIDC_USE_PKCE = True` in `config/pocket_id.py`                                  |
| Button      | "Pocket ID": `SOCIAL_AUTH_BACKEND_ATTRS` in `config/pocket_id.py`                                |
| Username    | Taken from `preferred_username`                                                                  |
| Credentials | `NETBOX_OIDC_CLIENT_ID` and `NETBOX_OIDC_CLIENT_SECRET` from SOPS                                |
| Logout      | Ends only the NetBox session; Pocket ID and Forward Auth stay signed in (no RP-initiated logout) |

The environment cannot set PKCE or the button label, which is why
`config/pocket_id.py` exists.

### Owner Setup

1. In Pocket ID (`https://id.${DOMAINNAME}`), open **Administration → Clients →
    Add client** and set:

    - Name: `NetBox`
    - **Callback URLs**: `https://netbox.${DOMAINNAME}/oauth/complete/oidc/`
    - **PKCE**: on
    - **Public Client**: off
    - **Logout Callback URLs**: leave empty. NetBox has no RP-initiated
        logout.
    - **Logo**, **Light** slot (shown on the light theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/netbox.svg` (navy and
        teal) and choose **Use as light logo**.
    - **Logo**, **Dark** slot (shown on the dark theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/netbox-light.svg`
        (white) and choose **Use as dark logo**.

    If a URL is rejected, use the PNG versions:
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/netbox.png` and
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/netbox-light.png`. All four
    URLs returned HTTP 200 on 2026-12-20.

    Create the client and copy the Client ID and Client secret; Pocket ID
    shows the secret only once. Set **Client Launch URL** to
    `https://netbox.${DOMAINNAME}` and save. On the **Access** tab, under
    **Allowed User Groups**, tick only the owner's group and save.

2. Store both values in SOPS; see [Secrets](#secrets).

### Accounts and Owner Promotion

`SKIP_SUPERUSER=true`, so NetBox creates no local superuser and no default
password. NetBox's social-auth pipeline creates an account, with no
permissions, for every Pocket ID user that passes the client's group
restriction on their first sign-in. Keep that group limited to the owner.

The owner signs in once with Pocket ID, then promotes that single account on
svlnas:

```sh
sudo docker exec netbox /opt/netbox/venv/bin/python /opt/netbox/netbox/manage.py shell -c "from users.models import User; u = User.objects.all(); assert u.count() == 1, u.count(); u.update(is_superuser=True); print(u.get().username, 'is now a superuser')"
```

The `assert` refuses to run if any other account exists. NetBox 4.7 has no
`is_staff` flag, so `is_superuser` is the only change.

## Monitoring and Homepage

- **Gatus**: `http://172.30.100.6:8444/login/` with `Host: netbox.${DOMAINNAME}`;
    conditions `[STATUS] == 200` and `[RESPONSE_TIME] < 2000`; email and
    custom alerts.
- **Homepage**: group **Infrastructure**, name **NetBox**, icon
    `sh-netbox-light`, description "IPAM". The default selfh.st `netbox.svg`
    is navy (`#001423`) and teal, and the navy disappears on the dark slate
    theme; `netbox-light.svg` is white.
- **Metrics**: none. `METRICS_ENABLED=false`, and the stack has no database
    exporter.

## Persistent State

All paths live in the `vm-pool/apps/services/netbox` dataset, which
`truenas-prep-app.sh netbox` creates.

| Host path               | Container path                       | Classification                                                 | Protection                             |
| ----------------------- | ------------------------------------ | -------------------------------------------------------------- | -------------------------------------- |
| `./data/db`             | `/var/lib/postgresql`                | Database                                                       | `netbox-db-backup` dump and ZFS layers |
| `./data/media`          | `/opt/netbox/netbox/media`           | Critical mutable file state: image attachments                 | ZFS layers only; not in the dump       |
| `./data/scripts`        | `/opt/netbox/netbox/scripts`         | Critical mutable file state: custom scripts uploaded in the UI | ZFS layers only; not in the dump       |
| `./backups/db-backup`   | `/backup`                            | Encrypted dumps                                                | ZFS layers                             |
| `./config/pocket_id.py` | `/etc/netbox/config/pocket_id.py:ro` | Git-tracked configuration                                      | Git                                    |

Valkey holds only the cache and the job queue and keeps nothing on disk. See
the [Persistent State Inventory](../BACKUP.md#additional-persistent-paths-in-covered-database-apps).

## Secrets

| Variable                    | Purpose                                                                       | Source                                  |
| --------------------------- | ----------------------------------------------------------------------------- | --------------------------------------- |
| `DOMAINNAME`                | Base domain                                                                   | Set by the owner                        |
| `NETBOX_SECRET_KEY`         | Django `SECRET_KEY`; NetBox needs at least 50 characters                      | Generated, 32 bytes (64 hex characters) |
| `NETBOX_API_TOKEN_PEPPER`   | `API_TOKEN_PEPPER_1` for v2 API tokens; at least 50 characters                | Generated, 32 bytes (64 hex characters) |
| `NETBOX_DB_PASSWORD`        | PostgreSQL password of `netbox`, used by the app, worker, database and backup | Generated, 24 bytes                     |
| `NETBOX_VALKEY_PASSWORD`    | Valkey `--requirepass` and NetBox `REDIS_PASSWORD`                            | Generated, 24 bytes                     |
| `NETBOX_OIDC_CLIENT_ID`     | Pocket ID client ID                                                           | Set by the owner                        |
| `NETBOX_OIDC_CLIENT_SECRET` | Pocket ID client secret                                                       | Set by the owner                        |
| `DB_ENC_PASSPHRASE`         | GPG passphrase for database dumps                                             | Generated, 32 bytes                     |

Generated values are hexadecimal: letters and digits only. The owner enters
the values from the repository root (agents never decrypt):

```powershell
Set-Location <worktree>
mise install
Invoke-SopsOp -Mode Generate -File services/netbox/secret.sops.env -Variable NETBOX_SECRET_KEY=32, NETBOX_API_TOKEN_PEPPER=32, NETBOX_DB_PASSWORD=24, NETBOX_VALKEY_PASSWORD=24, DB_ENC_PASSPHRASE=32
Invoke-SopsOp -File services/netbox/secret.sops.env -Variable DOMAINNAME, NETBOX_OIDC_CLIENT_ID, NETBOX_OIDC_CLIENT_SECRET
```

`netbox-init` fails closed until every value is filled, and the whole stack
stays down until then.

<!-- dprint-ignore -->
!!! danger "Keys that are data dependencies"
    Losing or rotating `DB_ENC_PASSPHRASE` makes existing dumps unreadable.
    v2 API tokens are checked against `NETBOX_API_TOKEN_PEPPER`, so changing
    it invalidates them. Do not rotate either as part of an upgrade.

## Database Backup

| Property               | Configuration                                                                                                                                                                  |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Image                  | `docker.io/nfrastack/db-backup:4.9.2` (v4 compatibility release), digest-pinned, same digest as AirTrail, Dawarich, Pocket ID and TREK                                         |
| Execution              | `backup-now`, `MODE=MANUAL`, one-shot on each DCCD deploy after `netbox` is healthy; `dccd.sh -B` fails the deploy if it exits non-zero or its last run is older than 48 hours |
| Database               | PostgreSQL `netbox` on `netbox-db`                                                                                                                                             |
| Compression / checksum | ZSTD / SHA1                                                                                                                                                                    |
| Encryption             | GPG with `${DB_ENC_PASSPHRASE}`                                                                                                                                                |
| Retention              | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours)                                                                                                                                 |
| Output                 | `./backups/db-backup`                                                                                                                                                          |
| Backup identity        | Image-local `netboxbackup`, `3144:3144`, created and checked by `CONTAINER_INIT_PRE_COMMAND` and selected by `DBBACKUP_USER`/`DBBACKUP_GROUP`                                  |

The nfrastack image ignores `USER_DBBACKUP`/`GROUP_DBBACKUP`
([#1382](https://github.com/DevSecNinja/truenas-apps/issues/1382)), so the
named identity is used instead. The dump does not include `./data/media` or
`./data/scripts`. Follow
[NetBox backup and restore](../BACKUP.md#netbox-backup-and-restore) to
recover.

## Validation Evidence (2026-12-20)

Synthetic run with Podman 5.8.6, docker-compose and synthetic secrets:

- A prefix `172.30.100.136/29` was seeded in NetBox.
- `netbox-db-backup` exited `0` and wrote
    `pgsql_netbox_netbox-db_<timestamp>.sql.zst.gpg` (120,067 bytes) and its
    `.sha1`, both owned by `3144:3144` with mode `0600`.
- `gpg -d | zstd -d` gave a 29,870-line dump. A restore into a scratch
    `dhi.io/postgres` 18.7 instance with `ON_ERROR_STOP` succeeded, and 1/1
    prefix and 208/208 public tables matched the source.
- The CSP and asset counts in [Headers and Rate Limit](#headers-and-rate-limit)
    come from a running 4.7.7 instance.

Not yet run on svlnas.

## Rollout (Owner Steps)

Earliest merge and deploy: **2026-12-30**, the end of the 14-day digest soak
set by the NetBox DHI build of 2026-12-16.

### Before Merge

1. Accept or reject the [db-backup Sidecar Exception](#db-backup-sidecar-exception).
2. Create the Pocket ID client: [Owner Setup](#owner-setup).
3. Fill `secret.sops.env` as described under [Secrets](#secrets) and commit
    the re-encrypted file to the PR branch.

### After Merge

Run the host steps on `svlnas` with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout),
except that scheduled DCCD does the final deploy.

Traefik references `netbox-frontend` as an external network, which only the
NetBox stack creates. The Custom App must therefore exist before DCCD deploys
Traefik. Scheduled DCCD deploys merges every 30 to 60 minutes, so run steps 1
to 3 promptly after the merge; until then a scheduled run records a Traefik
deploy failure while the running containers keep serving.

1. Pull and decrypt, limited to NetBox:

    ```sh
    dccd-app netbox
    ```

    Expected: dccd reports the missing TrueNAS app config and skips, because
    the Custom App does not exist yet.

2. Provision the `svc-app-netbox` account, group and dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh netbox
    ```

3. In the TrueNAS UI, create a Custom App named **`netbox`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/netbox/compose.yaml
    services: {}
    ```

4. Let scheduled DCCD deploy NetBox and Traefik, or start your usual deploy.

5. First run: open `https://netbox.${DOMAINNAME}`, pass Forward Auth, choose
    **Pocket ID** and sign in. Then run the promotion command from
    [Accounts and Owner Promotion](#accounts-and-owner-promotion).

6. Verify: `https://netbox.${DOMAINNAME}` loads, the Gatus NetBox check is
    green, and the first `netbox-db-backup` run exited `0` and wrote a dump:

    ```sh
    sudo docker inspect --format '{{.State.ExitCode}} {{.State.FinishedAt}}' netbox-db-backup
    sudo ls -l /mnt/vm-pool/apps/services/netbox/backups/db-backup
    ```

## Upgrade Notes

- Renovate's docker-compose manager picks up every image. The `dhi.io` images
    follow the repository's existing `dhi.io` rules: docker-gated pull
    requests with the 14-day
    [`pr-cooldown` soak](../CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp).
- NetBox minor upgrades run migrations in the entrypoint
    (`update_config` `order: stop-first`). Read the release notes before
    merging a minor bump.
- Restore a dump only into the same or a newer NetBox version; the entrypoint
    applies missing migrations on start.
- Treat a PostgreSQL major-version change as a database migration; see
    [Database Upgrades](../DATABASE-UPGRADES.md).

## Planned Follow-Up

Not built yet; tracked in
[#1563](https://github.com/DevSecNinja/truenas-apps/issues/1563):

- A read-only MCP server,
    [`netboxlabs/netbox-mcp-server`](https://github.com/netboxlabs/netbox-mcp-server)
    (Apache-2.0), with a read-only API token, either through Traefik's
    [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) or run
    locally like the [Dozzle MCP server](dozzle.md#mcp-server).
- An idempotent sync job that pushes Compose networks, AdGuard A records and
    VLANs into NetBox, so that NetBox reflects Git.
