# Pocket ID

## Why

Passkey-based OpenID Connect (OIDC) provider alongside Microsoft Entra ID,
running in production on svlnas at `https://id.${DOMAINNAME}`. Introduced by
[PR #949](https://github.com/DevSecNinja/truenas-apps/pull/949), tracked in
[issue #941](https://github.com/DevSecNinja/truenas-apps/issues/941).

Its OIDC clients are [Traefik Forward Auth](#traefik-forward-auth-oidc-client),
which offers Pocket ID next to Entra ID on svlnas, and the native sign-in of
[Dozzle](https://github.com/DevSecNinja/truenas-apps/blob/main/services/dozzle/README.md#authentication-and-authorization), AirTrail, Dawarich and
TREK. Entra remains active; no accounts, credentials, authorization or
sessions were migrated from it. App/init adoption is cleared within the
[adoption review](#current-adoption-review-2026-11-22); the backup has a
separate, temporary exception.

## Compose Files

- [Pocket ID Compose](https://github.com/DevSecNinja/truenas-apps/blob/3b6339facfa1ddca202346c2fde656e11493e1f4/services/pocket-id/compose.yaml): profile-free app, init and backup.
- [Active Traefik Compose](https://github.com/DevSecNinja/truenas-apps/blob/3b6339facfa1ddca202346c2fde656e11493e1f4/services/traefik/compose.yaml): frontend attachment and external network declaration.

Source links pin the reviewed implementation; deployments use the tracked checkout.
Existing guide links use published documentation URLs to work from both this
GitHub README and its MkDocs copy; updates become available after publication.

## Access and Prerequisites

| Surface        | Configuration                                                                                                                                                      |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Origin         | `https://id.${DOMAINNAME}`; DNS maps `id.${DOMAINNAME}` to `${IP_SVLNAS}`                                                                                          |
| Authentication | Native Pocket ID passkeys behind HTTPS Traefik, `chain-no-auth-pocket-id@file`: no Forward Auth, [loose rate limit](#traefik-rate-limit)                           |
| Network        | Dedicated `pocket-id-frontend` bridge; no host-published ports or shared backend                                                                                   |
| Monitoring     | Gatus through the `/healthz`-only `pocket-id-monitor` router with email and custom alerts; see [Monitoring](#monitoring)                                           |
| Host identity  | Registry account `svc-app-pocket-id`, UID/primary GID `3133:3133`, no shared memberships or administrator group access; provision using the first-run helper below |

Do not put Pocket ID behind Entra `chain-auth@file` or a Pocket ID-backed
Forward Auth chain: authentication and recovery must not depend on either.
Forward Auth may offer Pocket ID as a login provider (see
[Traefik Forward Auth OIDC Client](#traefik-forward-auth-oidc-client)); that
direction is allowed, the reverse is not.
The bridge is not an air gap or an outbound-egress restriction.

Keep independent recovery of the **original** `ENCRYPTION_KEY`,
`DB_ENC_PASSPHRASE` and host/console access. Do not keep the only recovery
material behind Pocket ID, Entra/TFA, or on the NAS.

### Traefik Rate Limit

`pocket-id-rtr` uses `chain-no-auth-pocket-id@file`. It is `chain-no-auth`
with `middlewares-rate-limit-loose` (average 500, burst 300) instead of the
default `middlewares-rate-limit` (average 100, burst 50). It still has no
Forward Auth.

The default limit caused an intermittent failure. Opening Pocket ID from the
dashboard sometimes showed `id.${DOMAINNAME}/login?redirect=%2F` with
"Something went wrong. A critical error occurred. Please contact your
administrator." A refresh worked.

- **Cause:** the frontend renders that message whenever `appConfig` is null
    ([`+layout.svelte`](https://github.com/pocket-id/pocket-id/blob/v2.19.3/frontend/src/routes/+layout.svelte)).
    It is null when `GET /api/application-configuration` fails for any reason,
    including a Traefik `429`
    ([`+layout.ts`](https://github.com/pocket-id/pocket-id/blob/v2.19.3/frontend/src/routes/+layout.ts)).
- **Burst:** the cold `/login` HTML preloads 62 JavaScript modules and a
    stylesheet in parallel over HTTP/2. A full cold load is 71 to 90 requests.
    A refresh works because the chunks are cached by then.
- **Reproduction:** Pocket ID v2.19.3 behind Traefik v3.7 with this repo's
    middleware files, headless Edge, HTTP/2. With `chain-no-auth`, all 6 cold
    loads got `429` responses. 2 of 6 showed the error, with a `429` on
    `/api/application-configuration`. With the loose limit, 10 of 10 cold loads
    had no `429` and no error.
- **App-side limits:** Pocket ID still rate-limits sensitive endpoints per
    client IP
    ([`rate_limit.go`](https://github.com/pocket-id/pocket-id/blob/v2.19.3/backend/internal/middleware/rate_limit.go)):
    API 100/s with burst 300, WebAuthn login 1 per 5 s with burst 10, one-time
    access token 1 per 10 s with burst 5, signup 2 per minute with burst 10.
    The looser edge limit does not weaken brute-force protection on login and
    recovery.
- **Diagnostics:** access logs stay off on `pocket-id-rtr` (see
    [Recovery Token Log Privacy](#recovery-token-log-privacy)). Traefik `429`
    responses for Pocket ID never appear in the access log. Look for a `429`
    burst in the browser dev tools network panel instead.

AirTrail (`chain-auth-airtrail`,
[#1455](https://github.com/DevSecNinja/truenas-apps/pull/1455)), Immich and
Dawarich use the loose limit for the same cold-load burst.

### Bootstrap Decision 2026-11-22

**Operator choice, 2026-11-22:** deploy without a technical bootstrap access
restriction, accepting first-admin claim risk. This is not a takeover fix and
is **not covered by the backup exception**. The production instance's first
administrator is claimed; the risk returns whenever a fresh, empty instance
is started, for example during a rebuild.

On a fresh instance, unauthenticated `POST /api/signup/setup` creates the first
administrator; any reachable client can claim first. Closed ordinary
registration and localhost/LAN placement do not authenticate that claimant.
Immediately claim the intended admin at `https://id.${DOMAINNAME}/setup` and
verify the account before adding other real accounts or clients.

If unexpectedly claimed, **STOP, isolate and treat the instance as untrusted**.
Rebuild or recover a trusted baseline with security review before adding
accounts or clients. Later noticing the claim or resetting the account cannot
undo a possible compromise.

## First-Run Setup

### Fresh Deployment Runbook

Pocket ID is already deployed on svlnas. Use this sequence only when the
`pocket-id` TrueNAS Custom App does not exist, for example a fresh deployment
or a rebuild after the Custom App was deleted, with valid
[backup exception clearance](#temporary-backup-risk-exception-2026-11-21).
Step 1 relies on the missing Custom App to skip deployment. If the Custom App
still exists, `dccd-app pocket-id` can start an empty instance at once, before
you are ready to claim the first admin. To recover existing identity state, follow the
[restore procedure](https://homelab.devsecninja.com/BACKUP/#pocket-id-coverage-and-restore).

On `svlnas`, use the deployment user with aliases already sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`. Coordinate cron from initial sync
through network enrollment: the active Traefik definition requires the
external network created by the new Custom App. Do not substitute raw
`git pull`, raw `dccd.sh`, ad-hoc fragments or manual network connections.

**1. Sync/decrypt Pocket ID first.**

```sh
dccd-app pocket-id
```

Confirm creation of `services/pocket-id/.env` and the expected deployment
**skip because the TrueNAS Custom App config directory is missing**.
This guard is TrueNAS-mode-specific, not a raw Compose safety control.
Do not run `dccd-all` first.

**2. Prepare the declared account/group and dataset from the updated checkout.**

```sh
cd /mnt/vm-pool/apps
sudo bash scripts/truenas-prep-app.sh pocket-id
```

Verify host allocation and checkout preservation. Registry key `pocket-id`
sets `admin_group_member=false`.

**3. Create the TrueNAS Custom App named `pocket-id`.**

```yaml
include:
    - /mnt/vm-pool/apps/services/pocket-id/compose.yaml
services: {}
```

Verify that it creates `pocket-id-frontend` before deploying Traefik.
Be ready to claim the first admin as soon as the intended HTTPS route is
reachable; do not leave the fresh instance unattended.

**4. Complete the canonical deployment.**

```sh
dccd-all
```

**5. Immediately claim and verify the intended administrator, then complete acceptance.**

- Open `https://id.${DOMAINNAME}/setup` immediately. Follow the
    [bootstrap decision](#bootstrap-decision-2026-11-22), including
    isolation if unexpectedly claimed, before adding real accounts or clients.
- Enroll primary and separately stored spare hardware passkeys. Keep
    registration administrator-controlled and test lost-primary recovery;
    apply the [enrollment policy](#enrollment-and-independent-recovery-policy).
- Verify init completion, healthy nonroot app, actual HTTPS origin,
    issuer/discovery/JWKS, native access and no published ports. Check the
    initial encrypted backup and successful freshness verification.
- Independently recover the original app key, backup passphrase and host
    access. Test native recovery, representative uploads, real passkey/OIDC
    signing, client authorization/denial and applicable mobile flows.
- Confirm Entra sign-in and every existing OIDC client still work before
    resuming coordinated automation. Synthetic evidence does not replace these
    checks.

**6. Capture and verify a post-enrollment recovery point.**

After admin, primary/spare passkey and client setup, run again:

```sh
dccd-all
```

Verify a **new successful job `01` completion and fresh encrypted artifact/SHA1
pair from after enrollment**, not the earlier pre-admin backup. Use the
[bounded restore procedure](https://homelab.devsecninja.com/BACKUP/#pocket-id-coverage-and-restore)
and independently recovered original keys to verify that this recovery point
includes the intended admin, passkeys and clients **before relying on it**.
This extra run does not change the one-shot backup cadence.

### Enrollment and Independent Recovery Policy

- Verify identity out of band with a trusted administrator; email or invitation
    possession alone is insufficient. Keep enrollment narrow, time-limited and
    auditable; verify unapproved users cannot self-enroll or become admins.
- Require and test WebAuthn user verification (PIN/biometric), not just key
    presence. Prove spare-key recovery for each administrator.
- Verify the selected image's native `one-time-access-token` invocation,
    targeting, expiry and single-use behavior before relying on it. Do not
    assume a shell exists in the distroless image.
- Run it only as
    `docker exec pocket-id /app/pocket-id one-time-access-token <user>`. It
    prints a `/lc/` sign-in URL to stdout; `exec` output goes only to the
    operator's terminal. Never use `docker compose run`: that creates a
    container whose stdout the configured logging driver records.
- Use independent host access for recovery. Token/URL output belongs only in
    the authorized operator's terminal, never CI, tickets, chat or transcripts.
    Verify the account, enroll a replacement passkey, invalidate unused
    recovery access and affected sessions, and audit without recording tokens.

### Recovery Token Log Privacy

These controls exist because Pocket ID v2.19.3 logs raw HTTP paths, queries
and referrers that can contain recovery tokens, which `LOG_QUERY_ARGS=false`
(SQL arguments only) does not suppress; see
[router logging](https://github.com/pocket-id/pocket-id/blob/v2.19.3/backend/internal/bootstrap/router_bootstrap.go#L401-L460)
and [observability setup](https://github.com/pocket-id/pocket-id/blob/v2.19.3/backend/internal/bootstrap/observability_boostrap.go#L82-L160).
v3.0.0 and later drop `query` and `referer` from request logs and rewrite
`/lc/<code>` and `/st/<token>` paths to `:token`
([`enrichRequestLog`](https://github.com/pocket-id/pocket-id/blob/v3.3.0/backend/internal/bootstrap/router_bootstrap.go)).
The [v3.3.0 redaction test](#log-redaction-test-2026-12-23) confirmed this at
`LOG_LEVEL=info`, so app console logs are kept on the host, but not shipped.

| Boundary          | Required configured control                                                                                                                                                                    |
| ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| App console       | `LOG_LEVEL=info`, `LOG_JSON=true`. Docker `logging.driver: local` with `max-size: 5m`, `max-file: "3"`: at most 15 MiB of host-local history for `docker logs` and Dozzle                      |
| Central shipping  | `alloy.logs=false`: Alloy drops the container before it starts a tail, and Vector on svlnas drops every line before its buffer and VictoriaLogs. Nothing reaches Grafana Cloud or VictoriaLogs |
| App telemetry     | `OTEL_LOGS_EXPORTER=none`, `OTEL_TRACES_EXPORTER=none`                                                                                                                                         |
| Pocket ID routers | `traefik.http.routers.pocket-id-rtr.observability.accesslogs=false`, including pre-backend `429` rejections; `pocket-id-monitor` sets the same                                                 |
| Recovery CLI      | `docker exec` only, never `docker compose run` (see [Enrollment and Independent Recovery Policy](#enrollment-and-independent-recovery-policy))                                                 |

Proxy access diagnostics for Pocket ID stay lost. Do not raise `LOG_LEVEL`
to `debug`, remove `alloy.logs=false` or re-enable the router access logs
without a new redaction review, and never log real tokens.
[Synthetic privacy evidence](#privacy-test-subset-2026-11-22) for v2.19.3 is
scoped below.

## Architecture

```mermaid
flowchart TD
    Init["Init: protect data root"] -->|completed successfully| App["Pocket ID: SQLite"]
    App -->|healthy| Backup["One-shot SQLite backup"]
```

All three services are profile-free. Active Traefik attaches to the stack-owned
frontend bridge; the other-server override excludes Pocket ID. Init and backup
use `network_mode: none` with no host-control socket.

### Services

Exact image indexes and reviewed AMD64 identities are recorded once in the
[adoption review](#image-and-recovery-evidence-2026-11-21); the v3.3.0 app
is recorded in the [v3 image adoption](#image-adoption-2026-12-20).

| Service               | Image                                 | Role and identity                                                                                                      |
| --------------------- | ------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `pocket-id`           | `ghcr.io/pocket-id/pocket-id:v3.3.0`  | Shell-free Debian 13 (13.8) app; explicit nonroot Compose user, read-only root, capabilities dropped, `/tmp` tmpfs     |
| `pocket-id-db-backup` | `docker.io/nfrastack/db-backup:4.9.2` | One-shot Online Backup API job; root s6 supervisor creates image-local `pocketbackup` matching the app UID/primary GID |
| `pocket-id-init`      | `docker.io/library/busybox:1.38.0`    | Validates inputs, sets only `./data` root to PUID/PGID `3133:3133`, mode `0700`; never `./config`                      |

The [declared identity](https://homelab.devsecninja.com/INFRASTRUCTURE/#pocket-id-identity)
is allocated and unavailable for reuse; provision it using the first-run helper.
Init is nonrecursive, with read-only root and only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`.
Review any descendant ownership repair separately; synthetic tests do not prove TrueNAS ACL behavior.

### Persistent State and Secrets

| Path / input                | Purpose and recovery requirement                                                                                                      |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup`       | Critical mutable file state — encrypted recovery copies; preserve verified snapshots and decryption material                          |
| `./config/verify-backup.sh` | Tracked verifier mounted read-only, never an ownership-repair target                                                                  |
| `./data` → `/app/data`      | Database folder: `DB_CONNECTION_STRING=/app/data`; v3 refuses a file path here                                                        |
| `./data/cache/`             | Regeneratable cache (`CACHE_PATH`); no backup needed                                                                                  |
| `./data/francis.db`         | Francis runtime: admin settings, sessions, login codes; storage-layer coverage only, not in job `01`                                  |
| `./data/pocket-id.db`       | Irreplaceable identity state: users, passkeys, clients, signing/session keys and `FILE_BACKEND=database` uploads; covered by job `01` |
| `DB_ENC_PASSPHRASE`         | Independently generated backup passphrase; recover the matching original                                                              |
| `DOMAINNAME`                | Origin/routing substitution from the per-app encrypted dotenv, not shared Docker Hub credentials                                      |
| `ENCRYPTION_KEY`            | Original app encryption key; a newly generated key cannot restore the existing encrypted state                                        |

SOPS provisioning/validation is complete; original ciphertext and server key
scope are unchanged. Only app/init load per-app `.env`; all three load
`tz.env`. Backup receives explicit variables, including
`DEFAULT_ENCRYPT_PASSPHRASE=${DB_ENC_PASSPHRASE:-}`, **not** the per-app `.env`,
`ENCRYPTION_KEY`, `DOMAINNAME` or raw `DB_ENC_PASSPHRASE`.
Each OIDC client needs its own encrypted credentials and an exact redirect
allowlist, stored with the consuming app. Do not reuse or modify active
Entra/client credentials. The Traefik Forward Auth client is described in
[Traefik Forward Auth OIDC Client](#traefik-forward-auth-oidc-client). Dozzle,
AirTrail, Dawarich and TREK each have their own Pocket ID OIDC client,
documented in their READMEs; for example, Dozzle's client settings, claims and
recovery are in the [Dozzle README](https://github.com/DevSecNinja/truenas-apps/blob/main/services/dozzle/README.md#authentication-and-authorization).

### Database Backup

The [v4.9.2 engine](https://github.com/nfrastack/db-backup/blob/4.9.2/rootfs/container/functions/10-dbbackup#L796-L821)
uses SQLite `.backup` (Online Backup API): a **binary SQLite snapshot**, not
SQL text or a raw live-file copy. It runs once per DCCD deployment in manual
mode, producing one GPG/ZSTD ciphertext + SHA1 pair with
`DEFAULT_CLEANUP_TIME=2880` (**48 hours**) at `./backups/db-backup`.
It is not an independent nightly schedule.

The [guard](https://github.com/DevSecNinja/truenas-apps/blob/3b6339facfa1ddca202346c2fde656e11493e1f4/services/pocket-id/config/verify-backup.sh)
wraps the original `backup01-now now` engine, bounded by **180 seconds plus
10 seconds kill grace**, with `dccd.backup-jobs=01`. It fails closed on:

- Uninitialized/unreadable read-only source, upstream errors, or anything
    other than one dump and one successful completion.
- Missing, stale, partial or corrupt output. Both files must be new or changed
    by device/inode/size/full-precision mtime/ctime; replacement of an existing
    timestamped pair is accepted only when both files change and verify.
- Wrong ownership or permissions: output root `0700`, files `0600`, app
    UID/primary GID; invalid SHA1, GPG decryption or ZSTD decompression.
- Failed SQLite integrity/FK checks, a mismatched or unapplied goose
    migration version (`goose_db_version`), or missing or empty encrypted
    signing/session key rows.

The upstream child uses fixed umask `022` so root-created SQLite scratch
remains readable by `pocketbackup`; private verification scratch retains
umask `077`. The guard checks encrypted key-row bytes, not their decryption,
exact equality, public JWKS or real passkey login. A checksum is not proof of
authenticity or full recovery.

v3 tracks migrations in goose `goose_db_version`, not v2's
`schema_migrations`; the guard passes only on v3 data and fails closed on v2
data. Job `01` covers `pocket-id.db` only. `francis.db` (admin settings,
sessions, login codes) has storage-layer coverage only; this known gap is
tracked in
[#1570](https://github.com/DevSecNinja/truenas-apps/issues/1570). A synthetic restore from the job `01` artifact
alone started healthy with the same JWKS and intact identity rows. Admin
settings reverted to defaults, and sessions and login codes were lost; see
the [v3 rehearsal](#synthetic-rehearsal-2026-12-20).

Keep the healthy writer and readable WAL/SHM available. Missing SHM reproduced
a conditional read-only open failure; it does not explain every platform
failure. Never use a read-write/`immutable` shortcut or arbitrary startup sleep.
Follow the [single restore procedure](https://homelab.devsecninja.com/BACKUP/#pocket-id-coverage-and-restore);
storage-layer coverage must be verified separately.

### Monitoring

Gatus checks Pocket ID through `pocket-id-monitor` on Traefik's internal
`monitoring` entrypoint; see the
[Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint).
The router matches only
``Host(`id.${DOMAINNAME}`) && Path(`/healthz`) && Method(`GET`)``, so setup,
OIDC and recovery paths are never routed on that entrypoint.

| Setting     | Value                                                                                               |
| ----------- | --------------------------------------------------------------------------------------------------- |
| Gatus URL   | `http://172.30.100.6:8444/healthz` with `Host: id.${DOMAINNAME}`                                    |
| Conditions  | `[STATUS] == 204` (`/healthz` returns `204 No Content`), `[RESPONSE_TIME] < 1000`                   |
| Alerts      | Email and custom; see [Gatus alerting](gatus.md#alerting)                                           |
| Access logs | Disabled, like `pocket-id-rtr`                                                                      |
| Middleware  | `chain-no-auth@file`; `pocket-id-rtr` uses `chain-no-auth-pocket-id@file` for its looser rate limit |

The check reaches Traefik by IP with a `Host` header and no longer depends on
the gateway's `id.${DOMAINNAME}` DNS record. Keep that record: Traefik Forward
Auth and LAN clients that resolve through the gateway still need it (see
[Traefik Forward Auth OIDC Client](#traefik-forward-auth-oidc-client)).

## v3 Upgrade Review 2026-12-20

This change moves the app to v3.3.0. Init and backup images are unchanged;
their records stay in the
[2026-11-22 adoption review](#current-adoption-review-2026-11-22).

### Image Adoption 2026-12-20

| Item             | Value                                                                           |
| ---------------- | ------------------------------------------------------------------------------- |
| Tag              | `v3.3.0`, released 2026-12-20; distroless without a tag suffix                  |
| Index digest     | `61e663242502fd0db1207219b3837ac08e6cfa3b82c5391b22852a5fd758aa75`              |
| AMD64 manifest   | `43bd9539bc3f196841c584b7c8941505fae80fc9f37c455354cb95068b5c1406`              |
| AMD64 config     | `de4a3a405597037d21145ac6f1a415d1896b639d816fa056873c847327abc468`              |
| Image created    | 2026-12-20T15:47:19Z; revision label `38991ec3ff4b1d13809b09cfa4a5f05f5c52372e` |
| Base             | Debian 13.8, 6 OS packages; 40 npm entries; 193 Go modules                      |
| Scanner          | Trivy 0.77.0 at 2026-12-20T20:35Z, `--scanners vuln`, linux/amd64               |
| Findings         | 6 HIGH, all fixable, all Go stdlib 1.27.4 in `app/pocket-id`; no CRITICAL       |
| Maintenance      | Partial / medium                                                                |
| 14-day soak ends | 2027-01-03 (do not merge before)                                                |

**Findings:** Go stdlib 1.27.4 CVE-2026-97044, CVE-2026-97047,
CVE-2026-97048, CVE-2026-97049, CVE-2026-97050 and CVE-2026-97053, all fixed
in Go 1.27.5. v3.3.0 already ships `golang.org/x/net` 0.64.0, and its OS and
npm packages have no findings. The deployed v2.19.3 has the same 6 stdlib
findings plus 2 in x/net 0.62.0 (Trivy 0.77.0, same day), so the upgrade
removes known exposure and adds none.

**Upstream:** active (four v3 releases in 10 days, dependency bot PRs
merging), but every release so far builds with `golang:1.27.4-alpine`. The Go
toolchain fix has not reached a released image.

```text
Status:            ACCEPTED BY OWNER 2026-12-20 (chat instruction: "Pocket ID 3.3.0 is also fine")
Image:             ghcr.io/pocket-id/pocket-id:v3.3.0@sha256:61e663242502fd0db1207219b3837ac08e6cfa3b82c5391b22852a5fd758aa75
                   (linux/amd64 sha256:43bd9539bc3f196841c584b7c8941505fae80fc9f37c455354cb95068b5c1406)
Covers:            6 HIGH Go stdlib 1.27.4 findings in app/pocket-id: CVE-2026-97044, CVE-2026-97047,
                   CVE-2026-97048, CVE-2026-97049, CVE-2026-97050, CVE-2026-97053
Does not cover:    any other finding, image, path or stdlib version
Scope:             6 .trivyignore.yaml entries, each pinned to path app/pocket-id and purl
                   pkg:golang/stdlib@v1.27.4; a rebuild with a newer stdlib no longer matches
Impact:            CPU or memory denial of service in hostname, header, multipart and JSON parsing:
                   the container slows or restarts at mem_limit, so sign-in to every client stops
                   until it is healthy. CVE-2026-97053 would expose outbound request content to an
                   https proxy.
Exposure:          private: svlnas only (LAN or WireGuard), pocket-id-rtr on https behind the
                   loose Traefik rate limit, no published ports
Reachability:      CVE-2026-97048 and CVE-2026-97050 are reachable without authentication through
                   form and JSON request bodies; CVE-2026-97044 through admin or client supplied
                   URLs; CVE-2026-97049 mostly after authentication (uploads); CVE-2026-97047 needs
                   a malicious HTTP peer; CVE-2026-97053 is not reachable (no proxy configured)
Exploitation:      not in CISA KEV; EPSS 0.0073 to 0.0125 (2026-12-20)
Likelihood:        low: private exposure, DoS only, no KEV listing and low EPSS
Risk:              low: availability impact on a private IdP with the same findings already deployed
Compensating:      nonroot 3133, read-only root, cap_drop ALL, no-new-privileges, mem_limit 256m,
                   restart on-failure:3, Gatus alerts on /healthz, Traefik rate limit
Expiry:            2027-02-03, or earlier once an upstream release built with Go >= 1.27.5 has
                   passed the 14-day soak and is deployed; then drop the entries
Approved by:       owner (chat decision 2026-12-20, recorded by agent)
```

### One-Way Upgrade Behavior

- **One way:** v2 data is upgraded on first start and there is no in-place
    rollback; see [Upgrade and Rollback](#upgrade-and-rollback).
- **Egress:** the first start downloads the upgrade tool from `github.com`
    over HTTPS and checks it against a SHA-256 built into the binary. Until
    the upgrade finishes, every page answers `503` "Pocket ID is starting".
- **Email case:** v3 compares emails case-insensitively; accounts whose
    emails collide lose their email. Run the case-collision check before
    upgrading rather than relying on the upstream log warning.
- **API paths:** admin endpoints moved under `/api/admin/` and client
    endpoints dropped `oidc` from their path. OIDC sign-in endpoints
    (`/authorize`, `/api/oidc/token`, discovery, JWKS) are unchanged. Nothing
    in this repo calls the admin API.
- **Custom claims:** claims named `picture`, `at_hash`, `c_hash`, `rat`,
    `sid`, `scope` or `scp` are deleted. When several of a person's groups set
    the same key to different values, apps get all values as a list instead
    of one at random. A user-level claim still overrides groups.

### Synthetic Rehearsal 2026-12-20

Podman 5.8 with the real compose files (prefixed names), synthetic secrets
and `example.test`. The run was repeated on v3.2.0 and v3.3.0 with the same
results:

1. v2.19.3 (main's compose) started healthy and was seeded with a first
    admin, a second user, one OIDC client and one group. Main's backup job
    passed.
2. The email case-collision check returned 0. The app was stopped and
    `./data` copied with `cp -a`, keeping ownership.
3. v3.3.0 started `healthy` with a read-only root, the nonroot `user`, the
    `/tmp` tmpfs and `CACHE_PATH` in `./data`. Logs showed the upgrade tool
    download from `github.com`, "Upgraded to Pocket ID v3" and "The database
    is up to date". JWKS `kid`, users, clients and groups were unchanged; all
    four goose versions were applied.
4. The backup job with the new verifier exited `0` ("Pocket ID backup
    verified").
5. A restore from the job `01` artifact alone (SHA1, GPG, ZSTD and integrity
    checks passed) into a fresh `./data` started healthy at once, with the
    same JWKS and intact users, clients and groups. A new `francis.db` was
    created: admin settings reverted to defaults, and sessions and login
    codes were lost.
6. Rollback: with v3 stopped and `./data` replaced by the pre-upgrade copy,
    v2.19.3 started healthy with the same JWKS and counts, and main's backup
    job passed.

**Not proven:** TrueNAS storage and ACL behavior, real passkeys, real OIDC
clients, `github.com` egress from svlnas for the upgrade tool, and
production data.

### Upgrade and Rollback

Before deploying, the owner stops the app and takes a copy of `./data` plus
a ZFS snapshot of its dataset. Rollback means stopping the app, restoring
that copy and reverting the upgrade PR. v2 needs main's previous verifier,
because the v3 verifier fails closed on v2 data. The step-by-step host
commands are in the upgrade PR description.

## Current Adoption Review 2026-11-22

This is the authoritative adoption record for the deployed artifacts. The
v3.3.0 app upgrade is recorded in the
[v3 Upgrade Review 2026-12-20](#v3-upgrade-review-2026-12-20). Dated
evidence below is not a live CI/head assertion.
Follow the [image-adoption policy](https://homelab.devsecninja.com/ARCHITECTURE/#image-selection-upstream-dependency-maintenance);
no downstream dependency-lock patch or fork is an approved workaround.

### Image and Recovery Evidence 2026-11-21

**App normal use and the fixed AMD64 init operation were cleared on November 21.**
Neither is a blanket image-clean claim or a new risk exception.
The backup decision is separate below.

| Artifact                 | Exact image index (`sha256`)                                       | Reviewed AMD64 manifest / config (`sha256`)                                                                                                            | Maintenance / confidence |
| ------------------------ | ------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------ |
| App `v2.19.3-distroless` | `6a0045a89b80fa6624c091786e7be132a4dde880ca64727a6b019c056b091982` | Manifest `523271bff6390c33f149117915f63a375e49c6856695f3da71f9405954b7bb24`; config `0de135f603004c51f81e2fa3734fc38070f1bf7401e8d8c8080769bfdff210a1` | Partial / medium         |
| Backup `4.9.2`           | `cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412` | Config `82b8ef8ca853939cd0ffec97b6401cfdfede6a1b2d821cedc55603adc819ef2d`                                                                              | Unmaintained tag / high  |
| Init `1.38.0` glibc      | `a46257e06c82ad85242d0d38077d0a52d9896389ca60a1a59d3463db586e5fa4` | Manifest `f97baa533a26513c453a362be331a43eb60214302f449c16571b23cea141dce4`; config `aaef90e065235eb0b2d9938be85d1b81add2902cf89affe2cdfa19be33476ac0` | Partial / medium         |

**App:** [v2.19.3](https://github.com/pocket-id/pocket-id/releases/tag/v2.19.3)
delivers Go/stdlib 1.27.4, x/crypto 0.59.0, Go-jose 4.1.6, zod 4.6.7 and
x/net 0.62.0. Labels report revision `c0abd9322d0a67e200434baacc662e9c7cde1389`.
Trivy 0.76.0 at **2026-11-21T20:12:19Z**, DB updated **18:38:32Z** and
downloaded **20:12:08Z**, inventoried 6 Debian 13.7 packages, 44 npm entries
and 194 Go modules. Only UNKNOWN `GO-2026-5932` remained: separate deprecated
`golang.org/x/crypto/openpgp v0.1.0-deprecated`.

The source trace is golang-migrate 4.20.1 `source/github` → go-github 39.2.0;
Pocket ID normally uses embedded `iofs`. The GitHub migration source calls
content retrieval, not `Git.CreateCommit` → `createSignature` →
`ArmoredDetachSign`. This supports **unused optional Git commit-signing
dependency**, not absence of binary symbols or global non-applicability.
Deprecated-dependency cleanup remains an upstream maintenance follow-up.
[Immutable review and source links](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#image-and-recovery-evidence-2026-11-21)
retain the full trace and device-approval patch review.

**Init:** manual inventory confirms BusyBox 1.38.0 and glibc
**2.41-12+deb13u4**, replacing u3; u5 existed at review.
Exact-artifact Trivy 0.76.0 returned **no package results, not a clean scan**.
[Immutable official metadata](https://github.com/docker-library/busybox/blob/7f8c76693ac4a64018eb67cf2768e5792d24bf6e/latest/glibc/amd64/index.json)
and the [full scoped CVE review](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#image-and-recovery-evidence-2026-11-21)
support only fixed numeric, nonrecursive `chown`/`chmod` and quoted input
checks. Reviewed setuid/architecture, glob/regex, shell-program and parser
preconditions were absent from that path, not globally cleared.
Re-review changes to image, command, inputs, mounts or network.
Actual AMD64 validation rejected five invalid-secret cases before ownership
changes; two runs preserved child ownership/mode while setting the data root.
Capabilities, no-new-privileges, read-only root and resource limits were checked.

**Recovery/retention:** on November 21 the exact v2.19.3 app, original v4 engine
and guard passed live read-only-source backup, independent decryption,
integrity/FKs, full seeded schema/linked rows and encrypted key-byte checks.
A fresh same-image/same-key restore became healthy after natural copied-lease
expiry; public JWKS/key IDs matched. The 49h pair was removed, 47h pair retained,
and one new pair verified. The 95-second lease wait was a test observation,
not a production sleep. These were synthetic Linux-volume tests, not real
passkey/client or TrueNAS storage acceptance.

### Temporary Backup Risk Exception 2026-11-21

**Approval source:** @DevSecNinja, **2026-11-21** — “Ok lets accept the risk for now.”
[Acceptance record `84889353`](https://github.com/DevSecNinja/truenas-apps/commit/848893530fd7de4883dea3f90a6290e974cf3738).
The **coordinator**, not the user, defined the scope and **2026-12-21
review/expiry**. This temporarily accepts unsupported/unpatched maintenance
and residual dated-findings uncertainty for **Pocket ID backup only**.
It covers the backup job only; app/init clearance and the
[bootstrap decision](#bootstrap-decision-2026-11-22) are separate records.

The approval originated on November 21. The November 22 environment change
removed inherited app secrets/domain from the backup job: a least-secret
reduction, not a new or broader exception. The scope below includes that reduction.

**Exact scope:** only the table's `4.9.2` index and tested `linux/amd64` config,
with the current Compose/guard:

- Local SQLite Online Backup API, manual one-shot job `01`, GPG/ZSTD/SHA1,
    2880-minute retention and `./backups/db-backup:/backup`.
- `network_mode: none`, no ports/host-control socket, read-only
    `./data:/pocket-id-data:ro` and verifier; no rw/`immutable` fallback.
- Only `tz.env` and explicit backup variables; no inherited app key/domain.
    Image-local `pocketbackup` matches the declared app UID/primary GID.
- All [guard checks, timeout and private-output requirements](#database-backup)
    remain required. Root s6 retains a writable root filesystem,
    `no-new-privileges`, `cap_drop: ALL`, and only `CHOWN`, `FOWNER`,
    `DAC_OVERRIDE`, `SETUID`, `SETGID`, `KILL`.

**Dated findings:** Trivy **0.76.0**, backup scan **2026-11-21T20:12:22Z**,
DB updated **2026-11-21T18:38:32Z**; saved scan JSON SHA256
`6ff7b5173645ad8a011a5f45632f78a2dfb61c9f734cc16766fbd0720a860c08`.
The 166 Alpine 3.24.1 packages had raw **4 CRITICAL / 167 HIGH / 152 MEDIUM /
90 LOW / 5 UNKNOWN**; 15 Python packages had 3 MEDIUM findings. Inactive
bundled Go tools also had HIGH/CRITICAL findings. These counts prove neither
all-reachable nor all-unreachable paths; the [detailed dated inventory assessment](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#image-and-recovery-evidence-2026-11-21)
is retained immutably.

- Used musl **1.2.6-r2**, HIGH **CVE-2026-107891** (`regcomp`, fixed **-r3**):
    inspected scripts/job `01` use fixed patterns; no database-row regex input
    was identified.
- Used sudo **1.9.17_p2-r1**, HIGH **CVE-2026-96512** (fixed **-r2**):
    required `NOTBEFORE`/`NOTAFTER` time-based policy was absent from inspected
    `/etc/sudoers` and its empty include directory.

Those are narrow prerequisite findings, not whole-image safety.
**Residual risk:** root plus `DAC_OVERRIDE` can read identity data and plaintext
scratch/decryption material and modify backup output. Read-only source is not
a confidentiality control. No network and the short lifecycle reduce exposure
but do not prove vulnerable paths unreachable; off-site encryption does not
protect against a compromised source backup container or authenticate output.

**Maintenance/exit:** the tag is **unmaintained / high confidence**, not an
abandoned project. Upstream's [latest-only policy](https://github.com/nfrastack/db-backup/blob/5.0.11/SECURITY.md)
and active [5.0.11 release](https://github.com/nfrastack/db-backup/releases/tag/5.0.11)
leave 4.9.2 unsupported. The [5.0.11 SQLite source](https://github.com/nfrastack/db-backup/blob/5.0.11/src/internal/database/engine/sqlite/sqlite.go)
uses independent source queries; output SQL `BEGIN`/`COMMIT` is not a coherent
live-source snapshot. No v5/latest substitution is approved.
Exit requires a maintained compatible artifact fixing applicable issues, exact-digest/current-inventory
review and actual coherent full-schema live-SQLite, same-key/JWKS encrypted
recovery, retention and fail-closed tests.

**Owner/action:** the Compose TODO assigns **@DevSecNinja** review **before
2026-12-21**, tracked in [#1008](https://github.com/DevSecNinja/truenas-apps/issues/1008).
Record a qualified replacement, a fresh explicit exception review,
or controlled rollback/retirement preserving independent recovery.
Expiry removes exception clearance for first or continued use; it does **not
automatically stop the IdP or its backups**.

**No automatic renewal:** no TREK/other stacks, app/init, other images/digests,
platforms, engines, paths, networks, privileges or future findings are covered.
New relevant findings or changed assumptions require immediate review.

### Log Redaction Test 2026-12-23

Podman 5.8 ran the exact v3.3.0 digest with this compose environment
(`LOG_JSON=true`, `LOG_QUERY_ARGS=false`, OTEL off, user `3133`, read-only
root, `cap_drop: ALL`). Only synthetic markers and `example.test` were used.
Each request carried a marker in its path, query string and/or `Referer`:
`/lc/` and `/st/` sign-in links, `/verify-email?token=`,
`/authorize?id_token_hint=`, an authenticated API call with `?token=`, a
`POST /api/one-time-access-token` with the marker in the JSON body, a v2-style
`/api/one-time-access-token/<code>` path and, after filling the data volume,
two forced `500`s ("database or disk is full").

| `LOG_LEVEL` | Request lines | `5xx` lines | Markers in the log                     |
| ----------- | ------------- | ----------- | -------------------------------------- |
| `info`      | 10            | 2           | only the unknown v2-style path (`404`) |
| `warn`      | 2             | 2           | none                                   |

- `query` and `referer` were absent from every request line, including both
    `500`s.
- `/lc/<code>` and `/st/<token>` were logged as `/lc/:token` and `/st/:token`.
- The `500` `error` strings name the failing operation and SQLite error only;
    request bodies are not logged.
- **Residual at `info`:** a path the router does not know is logged raw
    (truncated to 512 bytes), such as a stale v2-style
    `/api/one-time-access-token/<code>`. v3 never puts a code in such a path.
    At `warn`, a rate-limited (`429`) unknown path would still be logged raw.
- `info` was chosen over `warn` because `warn` also drops startup, cron and
    request lines, which are the point of keeping logs.

This does not prove real passkeys, TrueNAS storage or real recovery flows.

### Privacy Test Subset 2026-11-22

Exact v2.19.3 inspection confirmed Docker logging and OTEL log/trace export
disabled; synthetic path/query/referrer markers were absent from app logs.
A same-version Traefik **3.7.10 file-provider fixture** excluded the marker on
a pre-backend `429`, while a wrong-Host `404` positive control logged its marker.
No real tokens were used.

This and the November 21 proxy fixture do **not** prove the production DHI
artifact, Docker-provider attachment, real DNS/public TLS, browser/passkey or
client acceptance. [Immutable fixture details](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#privacy-test-subset-2026-11-22).

### Backup Environment Test Subset 2026-11-22

The actual reduced-environment job (`tz.env` plus explicit variables, no app
key/domain/raw passphrase input) passed against a healthy v2.19.3 writer:
one start, one completion, exit `0`, one private encrypted pair, guard
decryption/integrity/FK/key-row checks and usable receipts. No fresh full
same-app restore/JWKS/retention rerun was performed.
[Immutable test details](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#backup-environment-test-subset-2026-11-22).

### Local Validation 2026-11-22

Dated local passes: 11 selected mandatory hooks, 296 BATS tests including
42 Pocket ID cases, 12 separate Node policy/compatibility cases, strict
materialized MkDocs and 8 distinct canonical documentation targets.
[Original validation record](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#local-validation-2026-11-22).
These predate the production deployment and are not current remote CI
outcomes.

## Historical Evidence

These immutable records preserve prior evidence, not current procedures or
still-open candidate gates. Use the [current runbook](#fresh-deployment-runbook).

| Evidence date | Record and limits                                                                                                                                                                                                                                                                                                                                                                                                                      |
| ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 2026-10-26    | [Initial blocked image review](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#image-evidence-2026-10-26) and [ARM64 runtime/backup failure](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#native-runtime-evidence-2026-10-26); later AMD64 success does not explain the ARM64 failure |
| 2026-10-28    | [Windows candidate status](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#windows-continuation-status-2026-10-28); profile and activation gates superseded                                                                                                                                                                                                     |
| 2026-10-29    | [v2.19.1 inventory/source-path review](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#image-evidence-2026-10-29) and [AMD64 backup, restore/JWKS and retention proof](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#exact-image-diagnostic-2026-10-29); old app/init pins             |
| 2026-11-08    | [v2.19.2 review/recovery](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#image-and-recovery-evidence-2026-11-08); binary OpenPGP symbols present; candidate remained blocked at that date                                                                                                                                                                      |
| 2026-11-21    | [Full v2.19.3 and scoped init review, recovery and fixture evidence](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#image-and-recovery-evidence-2026-11-21); not production acceptance                                                                                                                                                                         |
| 2026-11-22    | [Archived Windows handoff checklist](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#windows-continuation-checklist); replaced by the current ordered runbook                                                                                                                                                                                                   |

Implementation history: [original guard](https://github.com/DevSecNinja/truenas-apps/commit/49f0027c199a6e62bc62a7444faadd12c4f2eff4),
[umask/replacement proof](https://github.com/DevSecNinja/truenas-apps/commit/c893b8ce5c54cc1ee04757d8d5d8d3ca7da5930a),
[v2.19.3 refresh](https://github.com/DevSecNinja/truenas-apps/commit/343bd75773aae8e8cb626727da32b90621a75343),
[initial deployment wiring](https://github.com/DevSecNinja/truenas-apps/commit/5646268cd9fc06b6ba8b62472f89d3cd882e0233),
[CI fixtures](https://github.com/DevSecNinja/truenas-apps/commit/275905da70ad578d256c0b2d7610e81261c32737).

## Traefik Forward Auth OIDC Client

[Traefik Forward Auth](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/README.md) offers Pocket ID as a second
provider next to Entra ID on svlnas. Every app behind `chain-auth@file` or a
`chain-auth-*` variant shows a provider chooser, so Pocket ID is a login option
for all of them. The Pocket ID client credentials are required to deploy
Traefik Forward Auth on svlnas, even for Entra-only users, because its init
container fails without them. Entra sign-in does not need Pocket ID to be
reachable at login time. svlazext stays Entra-only.

| Setting             | Value                                                                                                                       |
| ------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| Client name         | `Traefik Forward Auth`                                                                                                      |
| Callback URL        | `https://auth.<DOMAINNAME>/oauth2/callback` (exact, same form as the Entra ID app)                                          |
| Client type         | Confidential, PKCE enabled                                                                                                  |
| Allowed User Groups | One dedicated group, for example `forward-auth-users`                                                                       |
| Credentials         | `POCKET_ID_CLIENT_ID` and `POCKET_ID_CLIENT_SECRET` in the Traefik Forward Auth `secret.sops.env`, not in this app's `.env` |

Access is restricted only on the Pocket ID side. Keep the client's access on
**Selected user groups** with only that group ticked, so other Pocket ID users
cannot sign in through Forward Auth. **All Users** lets every Pocket ID user
sign in. **Selected user groups** with no group ticked denies everyone; new
clients start in that mode, so tick the group before the first login
([`IsUserGroupAllowedToAuthorize`](https://github.com/pocket-id/pocket-id/blob/v2.19.3/backend/internal/oidc/authorization_service.go#L938-L952)).
No Traefik Forward Auth `?if=` condition is used.

Pocket ID keeps `chain-no-auth-pocket-id@file`, which has no Forward Auth, so
its own login and recovery do not depend on Forward Auth. The Traefik Forward
Auth container must be able to reach `https://id.${DOMAINNAME}`, which needs
the gateway DNS record described below.
Follow the [manual setup and verification steps](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/README.md#pocket-id-manual-setup)
in the Traefik Forward Auth page.

Pocket ID is reached server-side by Traefik Forward Auth through Docker's
default DNS, which uses the UniFi gateway and not Unbound. The gateway needs an
`id.<DOMAINNAME>` record pointing to `${IP_SVLNAS}` (see
[Manual Infrastructure Records](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/INFRASTRUCTURE.md#manual-infrastructure-records)).
Without it, the callback at `https://auth.<DOMAINNAME>/oauth2/callback` shows
"Error: An internal error occurred" after a successful Pocket ID login. See the
[Traefik Forward Auth troubleshooting](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/README.md#troubleshooting).

## Optional Per-App Cutover and Rollback

Each further integration needs separate approval, explicit identity mapping
(never email-only), authorization/denial testing and reversible per-app
checkpoints. No automatic migration or failover is provided.
The [archived per-app planning notes](https://github.com/DevSecNinja/truenas-apps/blob/3cead72475781c2e5edd7de082a9f4ce1b602c43/services/pocket-id/README.md#optional-per-app-cutover-and-rollback)
are not part of this deployment runbook.

## Upgrade Notes

Every Docker image update in `services/pocket-id/compose.yaml` requires manual,
exact-artifact review: Renovate disables automerge and grouping for this file
without suppressing update visibility; the nfrastack v4 version constraint
remains. Only the reviewed v3.3.0 digest is approved (see the
[v3 Upgrade Review](#v3-upgrade-review-2026-12-20)); no dev, latest or registry
substitution is approved, and cross-registry equality is unproven.

Preserve a compatible image/schema reference, verified pre-upgrade backup,
original key and identity mappings. Prove restore/rollback before upgrading;
do not assume schema downgrades or passkey survival across origin/RP-ID
changes. Keep the origin stable and test real clients after changes.
The v2 to v3 upgrade and rollback were rehearsed only on synthetic data; see
[Synthetic Rehearsal 2026-12-20](#synthetic-rehearsal-2026-12-20).
