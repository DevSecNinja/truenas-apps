# Wallos

[Wallos](https://github.com/ellite/Wallos) is a self-hosted subscription and
expense tracker. It records recurring payments, converts them to a main
currency, and shows upcoming renewals in a list and a calendar. In this
repository it runs on svlnas at `https://wallos.${DOMAINNAME}`, behind Forward
Auth, with native Pocket ID sign-in inside
([#1553](https://github.com/DevSecNinja/truenas-apps/issues/1553)).

<!-- dprint-ignore -->
!!! note "Approved, first deployment pending"
    Both image gates are cleared by owner-approved exceptions (2027-01-01):
    the [Wallos 6.2.0 image exception](#image-exception) and the
    [db-backup sidecar exception](#db-backup-sidecar-exception). Wallos stays
    on 6.2.0 because 6.2.1 and later break Pocket ID sign-in behind the egress
    proxy; see [Adoption Status](#adoption-status-2027-01-01).

## Why

- Keep subscription and recurring-cost tracking on TrueNAS instead of a
    hosted service or a spreadsheet.
- Native OIDC (supported since Wallos 4.x) lets Pocket ID sign the owner in
    behind Forward Auth, with password login disabled while Pocket ID is
    reachable.
- A single PHP container with an SQLite database keeps the stack small: no
    database server, no cache, one backup job.

## Files

- `services/wallos/compose.yaml`: init, app, egress proxy and backup.
- `services/wallos/config/wallos/start.sh`: non-root start script that
    replaces the image's root-only `startup.sh` (see
    [Non-Root Runtime](#non-root-runtime)).
- `services/wallos/config/wallos/nginx.conf`: nginx configuration for a
    non-root, read-only container.
- `services/wallos/config/wallos/php-fpm.conf`: loads the image's pool files
    and binds FastCGI to `127.0.0.1:9000`.
- `services/wallos/config/squid/squid.conf`: egress allowlist.
- `services/wallos/secret.sops.env`: encrypted secrets.
- `services/traefik/compose.yaml`: joins the external `wallos-frontend`
    network with alias `id.${DOMAINNAME}`.
- `services/adguard/config/unbound/conf.d/a-records.conf`: `wallos.${DOMAINNAME}`
    A record to `${IP_SVLNAS}`.
- `truenas-apps.json`: registry key `wallos` (account `svc-app-wallos`,
    `account_id` 3145, `admin_group_member: false`).
- `renovate.json5`: Wallos Compose updates need manual review (automerge off).
- `tests/wallos/integration/compose.bats` and
    `tests/wallos/fixtures/cronjobs-v6.2.0`: static Compose checks and the
    6.2.0 crontab used by the scheduler tests.

## Architecture

Startup order:

```mermaid
flowchart TD
    Init["wallos-init: validate secrets, own ./data/db and ./data/logos"] -->|completed| App["wallos (healthy)"]
    Proxy["wallos-egress-proxy (healthy)"] --> App
    App -->|healthy| Backup["wallos-db-backup: one-shot"]
```

### Containers

All images are digest-pinned in Compose. Every container sets
`no-new-privileges=true`.

| Container | Image | Identity and isolation |
| - | - | - |
| `wallos-init` | `docker.io/library/busybox:1.38.0` | Root one-shot, `network_mode: none`, read-only root; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. Refuses empty, `CHANGE_ME` or `GENERATE` values of `DOMAINNAME`, `WALLOS_OIDC_CLIENT_ID`, `WALLOS_OIDC_CLIENT_SECRET` and `DB_ENC_PASSPHRASE`, then creates and chowns only `./data/db` and `./data/logos` to `3145:3145`, mode `u=rwX,g=rwX,o=`. Never touches `./config` |
| `wallos` | `docker.io/bellamy/wallos:6.2.0` | `user: 3145:3145`, runs `start.sh` from `./config/wallos` (read-only). Read-only root, `cap_drop: ALL`, tmpfs `/tmp` and `/var/www/html/.tmp`, `HOME=/tmp`, memory `512m`, PIDs `100`, restart `on-failure:3` |
| `wallos-egress-proxy` | `docker.io/ubuntu/squid:7.2` | `65534:65534`, read-only root, `cap_drop: ALL`, memory `256m`; mounts `./config/squid/squid.conf:ro`. Stateless: tmpfs `/tmp` and `/var/spool/squid` (netdb state, `65534:65534`). Same pinned digest as AirTrail, Karakeep, Immich and changedetection.io |
| `wallos-db-backup` | `docker.io/nfrastack/db-backup:4.9.2` | One-shot after `wallos` is healthy, `network_mode: none`. s6 starts as root with a writable root and only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`, `SETUID`, `SETGID`, `KILL`; the backup runs as image-local `wallosbackup` (`3145:3145`). See [Database Backup](#database-backup) |

The app health check runs `curl -fsS http://127.0.0.1:8080/health.php`
(nginx and PHP-FPM answer `OK`). The proxy health check expects `403` for a
request to a host that is not allowlisted.

### Networks

```mermaid
flowchart LR
    User["Browser"] -->|"https: chain-auth"| Traefik["Traefik"]
    Gatus["Gatus"] -->|"monitoring"| Traefik
    Traefik -->|"wallos-frontend"| App["wallos"]
    App -->|"wallos-frontend: alias id.${DOMAINNAME}"| PID["Pocket ID via Traefik"]
    App -->|"wallos-egress"| Proxy["wallos-egress-proxy"]
    Proxy -->|"wallos-proxy-out"| Net["Allowlisted public hosts"]
```

| Network | Type | Members and purpose |
| - | - | - |
| `wallos-frontend` | `internal: true` | `wallos` and Traefik; browser and monitor routers. Traefik carries alias `id.${DOMAINNAME}`, so Wallos reaches the Pocket ID issuer through Traefik. No direct internet |
| `wallos-egress` | `internal: true` | App to proxy only |
| `wallos-proxy-out` | Normal bridge | Proxy only; the stack's single route to the internet |

`wallos-init` and `wallos-db-backup` run with `network_mode: none`. No
container publishes a host port.

## Persistent State

All paths live in the `vm-pool/apps/services/wallos` dataset, which
`truenas-prep-app.sh wallos` creates.

| Host path | Container path | Classification | Protection |
| - | - | - | - |
| `./data/db` | `/var/www/html/db` | Database: SQLite `wallos.db` (rollback journal, busy timeout 5 s). Also `setup_token.db`, which despite its name is a plain-text restore token, not a database (see below) | `wallos-db-backup` dump of `wallos.db`, plus the ZFS layers |
| `./data/logos` | `/var/www/html/images/uploads/logos` | Critical mutable file state: subscription logos, payment icons and avatars | ZFS snapshots and Cloud Sync layers only; not in the dump |
| `./backups/db-backup` | `/backup` (`wallos-db-backup`) | Encrypted dumps | ZFS layers |
| `./config/wallos` | `/wallos-config:ro` | Git-tracked `start.sh`, `nginx.conf`, `php-fpm.conf` | Git |
| `./config/squid/squid.conf` | `/etc/squid/squid.conf:ro` | Git-tracked proxy config | Git |
| tmpfs | `/tmp`, `/var/www/html/.tmp` | Ephemeral: PHP sessions, uploads, logo caches, nginx temp files and pid; restore staging (`.tmp`, `0700`) | None; a container restart clears them and signs users out |

**`setup_token.db` needs no backup sidecar (reviewed 2027-01-01).**
`createdatabase.php` writes it as a plain-text file holding one random
64-hex token, and only when it creates a new, empty `wallos.db`. The token
unlocks only the database import on the registration page, which is offered
only while no account exists. A database restore brings its own accounts, and
a rebuilt instance writes a new token. The ZFS layers are enough; the
`wallos-db-backup` dump covers the data that matters.

See the [Persistent State Inventory](../BACKUP.md#additional-persistent-paths-in-covered-database-apps)
and [Identity and Dataset](#identity-and-dataset).

### Identity and Dataset

Registry key `wallos` in `truenas-apps.json` declares the `svc-app-wallos`
account (UID and primary GID `3145`, no shared-purpose group memberships,` admin_group_member: false`) and the child dataset` vm-pool/apps/services/wallos`. Nothing is provisioned until the pull request
merges; the [After Merge](#after-merge) steps run` truenas-prep-app.sh wallos`, which preserves the checked-out files and creates
or verifies the account, group and dataset.

- `wallos` runs directly as `3145:3145`. `wallos-init` refuses empty,` CHANGE_ME` or `GENERATE` secrets, creates `./data/db` and` ./data/logos/avatars`, chowns `./data/db` and `./data/logos` recursively
    to `3145:3145` and applies `u=rwX,g=rwX,o=`. It never touches `./config`.
- The app writes nothing else to the dataset: PHP sessions, uploads, nginx
    temp files and restore staging live on tmpfs.
- The nfrastack `4.9.2` backup supervisor starts as root, then creates and
    checks the image-local `wallosbackup` identity (`3145:3145`) through` CONTAINER_INIT_PRE_COMMAND` and `DBBACKUP_USER`/`DBBACKUP_GROUP`.
- The egress proxy runs as `65534:65534` and is stateless.

`wallos-frontend` is owned by the Wallos stack, not `_bootstrap`, and Traefik
references it as an external network, so it exists only after the Custom App
starts. Storage-layer coverage is unverified until the dataset exists; after
deployment, verify snapshots, replication and off-site recovery for the child
dataset before claiming protection.

## Secrets

`secret.sops.env` is committed as an encrypted template: `DOMAINNAME`,
`WALLOS_OIDC_CLIENT_ID` and `WALLOS_OIDC_CLIENT_SECRET` are empty, and
`DB_ENC_PASSPHRASE` holds the `GENERATE` sentinel. The owner fills them before
merge; see [Owner Setup Before Merge](#owner-setup-before-merge).

| Variable | Type | Purpose |
| - | - | - |
| `DOMAINNAME` | User-supplied | Base domain for the routers, OIDC URLs, `SSRF_ALLOWLIST` and `no_proxy` |
| `WALLOS_OIDC_CLIENT_ID` | User-supplied (from Pocket ID) | Passed to Wallos as `OIDC_CLIENT_ID` |
| `WALLOS_OIDC_CLIENT_SECRET` | User-supplied (from Pocket ID) | Passed to Wallos as `OIDC_CLIENT_SECRET` |
| `DB_ENC_PASSPHRASE` | Random (`Invoke-SopsOp -Mode Generate`, 64 hex characters) | GPG passphrase for the database dumps (`DEFAULT_ENCRYPT_PASSPHRASE`) |

`wallos-init` fails closed until all four values are filled.

<!-- dprint-ignore -->
!!! danger "`DB_ENC_PASSPHRASE` is a data dependency"
    Losing or rotating it makes existing dumps unreadable.

## Access

| Route | Entrypoint | Authentication | Purpose |
| - | - | - | - |
| `https://wallos.${DOMAINNAME}` | `https` | `chain-auth@file` (Forward Auth), then Pocket ID OIDC | Web UI |
| `GET /health.php` on `wallos.${DOMAINNAME}` | `monitoring` (`:8444`, not published) | `chain-no-auth@file`, exact path and method | Gatus |

Forward Auth is the outer gate for the web UI
([#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280)). The browser
router `wallos-rtr` uses the shared `chain-auth@file` as it is: the shared
Forward Auth chain, the default rate limit, and the shared secure headers and
Content Security Policy. Wallos needs no custom chain; the checks below found
no reason for one. The monitor router `wallos-monitor` matches
``Host(`wallos.${DOMAINNAME}`) && Path(`/health.php`) && Method(`GET`)``, the
exact-path form from [#1364](https://github.com/DevSecNinja/truenas-apps/issues/1364).

### Content Security Policy

Checked by loading the dashboard (`subscriptions.php`) in a browser. Every
request was same-origin except six Barlow `woff2` fonts from
`https://fonts.gstatic.com`, referenced by `styles/barlow.css`.

- Logos and avatars are same-origin. The profile avatar preview uses `data:`.
- Catalogue and search thumbnails are `https:` images, which
    `img-src 'self' data: https:` allows.
- Wallos has no external `connect-src` targets and no frames. Push
    notification subscription is browser-internal.

Expected console message, left blocked on purpose: the six
`fonts.gstatic.com` Barlow fonts. The shared CSP (`font-src 'self' data:`)
blocks them, as it blocks AirTrail's Google Fonts. No third-party font
requests are made; the system font fallback applies.

### Rate Limit

A cold dashboard load made 16 same-origin requests plus one logo request per
subscription. The default burst of 50 covers up to about 30 subscriptions with
logos on a cold load, so `wallos-rtr` keeps the default
`middlewares-rate-limit`. If `429` responses show up, switch the router to a
chain with the loose limit, as for AirTrail, Immich and Dawarich.

### Pocket ID Sign-In

Wallos 6.2.0 reads its OIDC settings from the environment and locks the
matching fields on the admin page.

| Setting | Value |
| - | - |
| Client | Dedicated confidential client **Wallos**; owner-only allowed group |
| Issuer | `https://id.${DOMAINNAME}` (`OIDC_ISSUER`); discovery runs on every login page load, 10-second timeout |
| Callback | `https://wallos.${DOMAINNAME}/index.php` (`OIDC_REDIRECT_URL`) |
| End session | `https://id.${DOMAINNAME}/api/oidc/end-session` (`OIDC_LOGOUT_URL`) |
| Scopes | `openid email profile` (`OIDC_SCOPES`) |
| Identifier | `email` (`OIDC_USER_IDENTIFIER`) |
| PKCE | **Off**. Wallos sends no PKCE parameters |
| Token auth | `client_secret_post` |
| Auto-create | Off (`OIDC_AUTO_CREATE_USER=false`) |
| Password login | Disabled while Pocket ID is reachable (`OIDC_DISABLE_PASSWORD_LOGIN=true`) |
| Verified email | Required (`OIDC_REQUIRE_EMAIL_VERIFIED=true`) |
| SSRF guard | `SSRF_ALLOWLIST=id.${DOMAINNAME}`; Wallos refuses Traefik's private address otherwise |
| Button label | `Pocket ID` (`OIDC_PROVIDER_NAME`) |
| Credentials | `WALLOS_OIDC_CLIENT_ID` and `WALLOS_OIDC_CLIENT_SECRET` from SOPS |

**Identity and linking.** The identity key is the `email` claim; Wallos stores
its value in `user.oidc_sub`.

1. On the first sign-in no `oidc_sub` matches. Wallos looks up the Wallos
    account by email, requires `email_verified=true`, links the account and
    signs in.
2. Later sign-ins match `oidc_sub` (the email).
3. Changing the email in Pocket ID breaks the link until the Wallos account
    email matches again; Wallos then re-links on the next sign-in.

No account is ever created automatically. Only an existing Wallos account with
the same, verified email can sign in.

**PKCE.** Wallos sends only `response_type`, `client_id`, `redirect_uri`,
`scope` and `state`, so PKCE must be **off** on the Pocket ID client. The token
request uses `client_secret_post`. Pocket ID's discovery document confirms
`/authorize`, `/api/oidc/userinfo`, `/api/oidc/end-session` and token auth
methods `client_secret_basic`, `client_secret_post` and `none`.

**Logout.** Wallos redirects to the end-session endpoint with `id_token_hint`,
`client_id` and `post_logout_redirect_uri=https://wallos.${DOMAINNAME}/index.php`.
Register that URL as the client's **Logout Callback URL**. Signing out of
Wallos also ends the Pocket ID session; Forward Auth stays signed in.

**Issuer path.** Wallos has no direct internet route. It reaches the issuer
through Traefik's `id.${DOMAINNAME}` alias on `wallos-frontend`, and `no_proxy`
lists that host so the request skips Squid. AirTrail uses the same pattern.

### Sign-In When Pocket ID Is Down

Wallos follows recovery over break-glass: there is no standing switch that
re-enables password login.

1. **Forward Auth:** the outer gate does not depend on Pocket ID. Its chooser
    also offers Microsoft Entra ID on svlnas (see
    [Traefik Forward Auth](traefik-forward-auth.md#identity-providers)).
2. **Pocket ID unreachable:** Wallos treats OIDC as not configured when
    discovery fails, so the login page shows the password form again by
    itself. Sign in with the owner's local password from 1Password. Verified:
    with the issuer unreachable, the password form appeared and the owner
    password signed in. Each login page load waits up to 10 seconds for
    discovery.
3. **Pocket ID reachable, owner locked out of it** (for example a lost
    passkey): use Pocket ID's own recovery; see
    [Enrollment and Independent Recovery Policy](pocket-id.md#enrollment-and-independent-recovery-policy).
    While Pocket ID is reachable, Wallos refuses the password form.
4. **Last resort:** set `OIDC_DISABLE_PASSWORD_LOGIN` to `"false"` in
    `compose.yaml` and redeploy. DCCD resets manual host edits, so this needs
    a commit. Revert it once Pocket ID sign-in works again.

## Egress

Wallos makes outbound HTTP(S) requests only through `wallos-egress-proxy`.
Wallos reads only the lowercase `http_proxy`, `https_proxy` and `no_proxy`
variables (httpoxy guard), so the uppercase forms are not set. Squid allows
these `dstdomain` entries, on public addresses and ports 80 and 443 only:

| Host | Used for |
| - | - |
| `api.frankfurter.dev` | Exchange rates (provider **Frankfurter**, no API key) |
| `cdn.jsdelivr.net` | Logo catalogues: selfh.st icons and dashboard-icons |
| `raw.githubusercontent.com` | Logo catalogue images; Wallos's code treats it as a catalogue host as well |

Verified: Frankfurter and jsDelivr through the proxy returned `200`;
`example.com` and `api.github.com` got `403` from Squid.

Squid logs each refused request to stdout, so it shows in Dozzle as
`DENIED <method> <domain>:<port> from <client>`. Paths and queries are never
logged. Allowed requests and the health check's expected `403` are not logged.

Blocked on purpose:

| Feature | What the owner sees |
| - | - |
| Fixer/APILayer and AllRatesToday exchange-rate providers | Rate updates fail; a `DENIED` line in the proxy log. Use Frankfurter |
| Web logo search (Google, Brave, DuckDuckGo, SerpAPI) and arbitrary logo URLs | The search fails fast: external DNS does not resolve on the internal networks. Use the catalogue icon search or upload a file |
| GitHub release check | Not run; `start.sh` skips `checkforupdates.php` (see [Scheduler](#scheduler)). Renovate tracks releases |
| AI recommendation providers | Requests are refused by the proxy |
| Notification channels: SMTP email, Discord, Telegram, ntfy, Gotify, Pushover, Mattermost, webhooks, web-push | SMTP cannot pass an HTTP proxy at all. HTTP channels are refused until their host is allowlisted. Renewal reminders stay in the UI and calendar for now |

### Adding a Notification Host

A notification channel is a follow-up decision. To enable an HTTP channel:

1. Add its host to the `wallos_sites` ACL in
    `services/wallos/config/squid/squid.conf` (for example
    `acl wallos_sites dstdomain ntfy.sh`).
2. For a target on a private address, Squid refuses it regardless of the
    allowlist. It needs the host in `SSRF_ALLOWLIST` and a Traefik alias on
    `wallos-frontend` instead, as for the Pocket ID issuer.
3. Commit, deploy with `dccd-app wallos`, and send a test notification. A
    `DENIED` line in Dozzle shows a host that is still missing.

## Non-Root Runtime

The image's `startup.sh` runs as root. It rewrites `www-data` in
`/etc/passwd` with `groupmod`/`usermod`, runs `chown -R` on the web root, and
starts `dcron`, whose `/usr/sbin/crond` is mode `0700` and root-only. None of
that works with `user:`, `read_only: true` and `cap_drop: ALL`, so the stack
mounts three tracked files from `./config/wallos`:

| File | Why it exists |
| - | - |
| `start.sh` | Keeps upstream's order as UID 3145: `createdatabase.php`, `migrate.php`, creates `logos/avatars`, then starts PHP-FPM, nginx, the [scheduler](#scheduler), and the startup jobs `updatenextpayment.php` and `updateexchange.php`. If PHP-FPM, nginx or the scheduler exits, the container exits non-zero (`on-failure:3`) |
| `nginx.conf` | Location rules copied verbatim from the image's `/etc/nginx/nginx.conf` (6.2.0), including the deny rules for `/.tmp/`, PHP under `images/uploads/logos/` and `/includes/*.php`. Differences: the deny rules for everything under `/db/` and for database file names (`.db`, `.db-journal`, `.db-wal`, `.db-shm`, `.sqlite`, `.sqlite3`) come from 6.3.1 (GHSA-xm63-h555-wm8r; 6.2.0 denies only `*.db`, which leaves `wallos.db-journal` servable); no `user`, pid and temp paths on `/tmp`, errors to stderr, access log off, IPv4 port `8080`, absolute includes, `server_tokens off`, no `conf.d` include, and a 48 MiB request body limit instead of 256 MiB so a restore upload fits the 128 MiB `/tmp` and `.tmp` tmpfs mounts |
| `php-fpm.conf` | Loads the image's pool files, then binds FastCGI to `127.0.0.1:9000`. The image's `docker.conf` sets `listen = 9000` on all interfaces, which would let any container on a shared network talk FastCGI to PHP. FPM access log is off |

`createdatabase.php` prints a "Setup token for database restore" line;
`start.sh` redacts the token from the log. The token stays in
`db/setup_token.db`.

PHP sessions live on the `/tmp` tmpfs, so a container restart signs users out.

### Scheduler

The scheduler reads the image's own crontab (`/etc/wallos/cronjobs` from
Wallos 6.0.1, otherwise `/etc/cron.d/cronjobs`), so upstream schedule changes
come along with an update. It supports `*`, numbers, ranges, lists and steps
with cron semantics, including either-day matching. It strips upstream's
`>> /var/log/cron/*.log 2>&1` redirects; job output goes to the container log,
prefixed `[job]`. It logs only job failures.

The container stops on an unsupported schedule, or on a command other than
`timeout N /usr/local/bin/php /var/www/html/endpoints/cronjobs/<name>.php [word]`.
It skips `checkforupdates.php`: it asks `api.github.com`, which Squid
refuses, so the job can only fail.

Jobs in 6.2.0 (the same since 5.13.1); times follow `TZ` from `services/shared/env/tz.env`:

| Job | Schedule |
| - | - |
| `updatenextpayment` | 01:00 daily, and at container start |
| `updateexchange` | 02:00 daily, and at container start |
| `sendcancellationnotifications` | 08:00 daily |
| `sendnotifications` | 09:00 daily |
| `sendverificationemails` | Every 2 minutes |
| `sendresetpasswordemails` | Every 2 minutes |
| `storetotalyearlycost` | Monday 01:30 |
| `cleanupresettokens` | 03:00 daily |
| `generaterecommendations weekly` | Monday 03:30 |
| `generaterecommendations monthly` | 1st of the month, 04:00 |
| `checkforupdates` | Skipped (upstream: every 6 hours) |

Observed: `sendverificationemails.php` and `sendresetpasswordemails.php`
started at 12:28:00, an even minute.

## Monitoring and Homepage

- **Gatus**: `http://172.30.100.6:8444/health.php` with
    `Host: wallos.${DOMAINNAME}`; conditions `[STATUS] == 200`,
    `[BODY] == OK`, `[RESPONSE_TIME] < 1000`; email and custom alerts.
- **Homepage**: group **Productivity**, name **Wallos**, icon `sh-wallos`,
    description "Subscription Tracker". The selfh.st colour logo (a light-blue
    triangle with a dark-blue dot) stands out on the dark slate theme. The
    `sh-wallos-light` variant is not used: jsDelivr currently answers `403`
    ("Package size exceeded") for it at `@main`.

## Adoption Status (2027-01-01)

**Status: image gates cleared by owner-approved exceptions (2027-01-01); first
deployment pending.**

### Image and Soak

| Item | Value |
| - | - |
| Image | `docker.io/bellamy/wallos:6.2.0@sha256:2bafb54e0068af7a7841a4d88769c485ae6d155c4b7fcfcf3f1086dfb6621842` (multi-arch index) |
| linux/amd64 | `sha256:4932a01d9ddcdfd1008304d497abfeabdd3379eb6a4f43da82e39c90adcd5201` |
| Base | `php:8.3-fpm-alpine`: Alpine 3.25.0, PHP 8.3.37, nginx 1.30.8 |
| Soak | Pushed to Docker Hub 2026-12-16T00:48Z; 16 days old on 2027-01-01, past the 14-day digest soak |
| Registry | `docker.io`, per the [registry preference](../ARCHITECTURE.md#image-selection-registry-preference); upstream also publishes `ghcr.io/ellite/wallos` |
| Replaces | The earlier candidate `5.13.1`, which has 11 HIGH CVEs (Trivy, 2027-01-01) against 5 for `6.2.0` |

**Why 6.2.0 and not 6.2.1 or later.** From 6.2.1, `validate_oidc_endpoint_url()`
refuses every OIDC token and userinfo URL when an HTTP proxy is configured for
its scheme, and `wallos_proxy_for_url()` ignores `no_proxy`. With this stack's
`https_proxy`, the Pocket ID callback would end in `oidc_invalid_config`,
while discovery still succeeds and hides the password form. Reproduced on
2027-01-01: the check returns `false` on 6.3.1 with `https_proxy` and
`no_proxy` set, and `true` on 6.2.0. Version 6.3.1 scanned clean and was
briefly pinned under a soak waiver, but it breaks sign-in; the owner chose
6.2.0 with exceptions instead ("D353 A", 2027-01-01). Move to the first
release that honours `no_proxy` for OIDC; see [Upgrades](#upgrades).

**Soak waiver (unused).** On 2027-01-01 the owner waived the soak for the
newest Wallos digest ("Tubesync and outline, fine to proceed without soak as a
nexception for now." and "Thats fine for both."), which was
`docker.io/bellamy/wallos:6.3.1@sha256:87a09564d08c26c344d89eaa5601d84bf62da90f540d5d168029db76ca2f5ade`.
That digest is no longer pinned, and the waiver covers no other digest.

**Upgrade check (5.13.1 to 6.2.0).** Diffed in the pulled images on
2027-01-01:

- `/var/www/html/startup.sh`: one change, `crontab /etc/wallos/cronjobs`
    instead of `/etc/cron.d/cronjobs` (6.0.1). `start.sh` already looks in
    `/etc/wallos/cronjobs` first. The order of steps is unchanged.
- `/etc/nginx/nginx.conf`, the PHP-FPM pool files, the PHP `conf.d` files and
    the crontab are unchanged, so the [Scheduler](#scheduler) jobs and
    `php-fpm.conf` still hold. The tracked `nginx.conf` carries Wallos 6.3.1's
    database deny rules (see [Application Advisories](#application-advisories)).
    The test fixture is `tests/wallos/fixtures/cronjobs-v6.2.0`.
- The OIDC and proxy environment variables are unchanged. `checkforupdates.php`
    now fetches through the proxy-aware HTTP client, but `api.github.com` is not
    allowlisted, so `start.sh` still skips it.
- Breaking change in 6.0.0: importing data on the profile page replaces the
    account's data after a warning. Nothing in this deployment imports data.
- 6.0.0 to 6.2.0 add API endpoints (profile, users, a browser sign-in for the
    mobile app, `api/users/register.php`). They sit behind Forward Auth like the
    web UI. The registration API refuses when password login is disabled, and
    both it and the registration page allow only the first account while
    registrations are closed.

**DHI.** No Docker Hardened Image exists for Wallos. DHI has `php` and `nginx`
images, but using them would mean building a derived Wallos image, which this
repository does not do. There is no DHI Squid either; the proxy reuses the
repository's approved `docker.io/ubuntu/squid:7.2-26.04_edge` pin.

### Upstream Maintenance (2027-01-01)

**Verdict: partial. Confidence: medium.**

| Area | Evidence (checked 2027-01-01) |
| - | - |
| Releases | 19 releases between 2026-10-23 and 2027-01-01, cut with release-please ([releases](https://github.com/ellite/Wallos/releases)) |
| Image builds | [`build-release.yaml`](https://github.com/ellite/Wallos/blob/main/.github/workflows/build-release.yaml) is the only workflow. It builds every release with `pull: true` (a fresh `php:8.3-fpm-alpine`), and the Dockerfile runs `apk upgrade`. There is no scheduled rebuild, so base OS fixes reach the image only when a release is cut |
| Dependency automation | No Renovate or Dependabot. PHP libraries are vendored under `libs/` and updated by hand. Trivy cannot see vendored PHP code without composer metadata |
| Security reporting | [`SECURITY.md`](https://github.com/ellite/Wallos/blob/main/SECURITY.md) supports `latest`/`main` only, with email disclosure. It says the image is scanned with Trivy periodically; no workflow does this |
| Advisories | 53 published ([advisories](https://github.com/ellite/Wallos/security/advisories)). Five affect 6.2.0; see [Application Advisories](#application-advisories). Every other affected range ends before 6.2.0, except two older SSRF records without a patched version (GHSA-c75x-9vj6-57qj, per-user SMTP host; GHSA-6hfw-3m9g-m85q, notification endpoints), which need a standard user or a route to internal hosts that this deployment does not have |

Security fixes are responsive and every release gets a fresh base. There is no
dependency bot, PHP libraries are vendored, and there are no scheduled
rebuilds.

### Image Scan

Trivy `0.77.0` (DB 2026-12-31) scanned the `linux/amd64` digest on
2027-01-01, HIGH and CRITICAL: **0 CRITICAL, 5 HIGH CVEs** on 13 package
entries, all in Alpine packages with a fixed version. None is in CISA KEV
(catalog 2026.12.31); EPSS on 2026-12-31 ranges from 0.0036 to 0.0158.
Reachability was checked in the image: nothing uses `wget` or `httpd`, Wallos
creates no FTS5 tables and runs no `MATCH`, the app does not run the `sqlite3`
CLI, and `usermod` never runs because the container starts as `3145` without
the image's `startup.sh`. With the approved `.trivyignore.yaml` entries, a scan
of the Compose reference reports nothing.

| CVE | Packages (version) | Impact | Likelihood here | Risk |
| - | - | - | - | - |
| CVE-2026-124747 | `busybox`, `busybox-binsh`, `ssl_client` 1.38.0-r9 | BusyBox `wget` heap overflow when resuming an FTP download | Low. Nothing runs `wget`; FTP cannot pass the Squid allowlist | Low |
| CVE-2026-150246 | `shadow` 4.20.4-r1 | `usermod`/`useradd` `--prefix` argument confusion: local privilege escalation through a privileged caller | Low. `start.sh` never runs the account tools; the container has no root process, no `setuid` path (`no-new-privileges`) and no AccountsService | Low |
| CVE-2026-119586 | `sqlite`, `sqlite-dev`, `sqlite-libs` 3.54.1-r0 | `sqlite3` CLI `.recover` output can carry dot-commands that run when piped | Low. The app never runs the CLI; the [restore procedure](#restore-procedure) does not use `.recover` | Low |
| CVE-2026-154739 | `sqlite`, `sqlite-dev`, `sqlite-libs` 3.54.1-r0 | FTS5 `NEAR` query heap overflow with `pgsz=65536`: code execution in the process running the SQL | Low. Wallos creates no FTS5 tables and its SQL has no `MATCH` or `NEAR`; only the owner can reach the app | Low |
| CVE-2026-154740 | `sqlite`, `sqlite-dev`, `sqlite-libs` 3.54.1-r0 | FTS5 prefix `MATCH` heap overflow on a crafted index: code execution | Low. No FTS5 tables and no `MATCH`; a crafted database could arrive only through the admin restore page, behind Forward Auth and Pocket ID | Low |

### Image Exception

```text
Status:            APPROVED BY OWNER 2027-01-01 (chat decision "D353 A": Wallos 6.2.0 with these exceptions)
Image:             docker.io/bellamy/wallos:6.2.0@sha256:2bafb54e0068af7a7841a4d88769c485ae6d155c4b7fcfcf3f1086dfb6621842 (linux/amd64 sha256:4932a01d9ddcdfd1008304d497abfeabdd3379eb6a4f43da82e39c90adcd5201)
Covers:            5 HIGH Alpine 3.25.0 findings as 5 .trivyignore.yaml entries scoped to this image's Trivy target and the exact purls: busybox 1.38.0-r9 (CVE-2026-124747), shadow 4.20.4-r1 (CVE-2026-150246), SQLite 3.54.1-r0 (CVE-2026-119586, CVE-2026-154739, CVE-2026-154740)
Does not cover:    any other finding, package version or digest; the db-backup sidecar (separate exception below)
Impact:            heap overflows in busybox wget and SQLite FTS5 (crash, possibly code execution in the affected process), command execution through sqlite3 .recover output piped back into the CLI, local privilege escalation through usermod --prefix confusion
Exposure:          private: svlnas only (LAN or WireGuard); web UI behind Forward Auth and Pocket ID; no published ports; internal networks with egress only through the Squid allowlist
Reachability:      not reached: no wget use, no account tools run (no startup.sh, no root), no FTS5 tables or MATCH queries in Wallos SQL, the sqlite3 CLI is not run by the app
Exploitation:      Not in CISA KEV (catalog 2026.12.31); EPSS 0.0036 to 0.0158 (2026-12-31)
Likelihood:        low: private exposure, vulnerable code paths not reached, no known exploitation
Risk:              low: impact up to code execution in one process, combined with low likelihood
Compensating:      non-root 3145, read-only root, cap_drop ALL, no-new-privileges; FastCGI on loopback only; no direct internet; Forward Auth outside, Pocket ID OIDC inside
Expiry:            the first adopted Wallos release that honours no_proxy for OIDC, or 2027-03-31, whichever is first
Approved by:       DevSecNinja (owner, chat decision relayed by the coordinator, recorded by agent)
Approval date:     2027-01-01
Review date:       2027-03-31
```

### Application Advisories

Five Wallos advisories affect 6.2.0. None has a CVE, so image scanners do not
report them.

The owner accepted the four medium advisories fixed in 6.2.1 on 2027-01-01
("D353 A"), with these mitigations: a single user (the owner), no SMTP route,
and Squid refusing private addresses and hosts that are not allowlisted.

| Advisory | Impact | Likelihood here |
| - | - | - |
| [GHSA-8c82-96r6-c3p4](https://github.com/ellite/Wallos/security/advisories/GHSA-8c82-96r6-c3p4) | A stolen session can change the account email without the password, then take the account over through a password reset | Low. The session must first pass Forward Auth and Pocket ID; reset emails cannot be sent (no SMTP route), and password login is off while Pocket ID is reachable |
| [GHSA-j4h9-wmcx-cgvw](https://github.com/ellite/Wallos/security/advisories/GHSA-j4h9-wmcx-cgvw) | A standard user can send a Discord webhook POST to an internal address (percent-encoded host) | Low. The owner is the only user, and webhook requests leave through Squid, which refuses private addresses and non-allowlisted hosts |
| [GHSA-459p-95jv-f76c](https://github.com/ellite/Wallos/security/advisories/GHSA-459p-95jv-f76c) | A standard user can open SMTP connections to allowlisted internal hosts | Low. No second user, and SMTP has no route: the internal networks reach only Traefik and Squid |
| [GHSA-mffh-2jmj-m32h](https://github.com/ellite/Wallos/security/advisories/GHSA-mffh-2jmj-m32h) | SMTP host checks skip AAAA records and do not pin the checked address (DNS rebinding) | Low. Same as above; external DNS does not resolve on the internal networks |

The fifth, GHSA-xm63-h555-wm8r (high, fixed in 6.3.1), is mitigated by
configuration rather than accepted: upstream's nginx served
`wallos.db-journal` and other files under `db/`. The tracked `nginx.conf`
carries 6.3.1's deny rules for everything under `/db/` and for database file
names; the 2027-01-01 runtime test got `403` for `/db/wallos.db`,
`/db/wallos.db-journal` and `/db/setup_token.db`. Version 6.3.1 also stores
stay-logged-in tokens as digests; in 6.2.0 a copy of `wallos.db` holds them in
clear. The dumps are GPG-encrypted and `./data/db` is never served.

### db-backup Sidecar Exception

`wallos-db-backup` uses the same
`docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412`
digest as AirTrail, Dawarich, Pocket ID, TREK and Warehouse, with the same v4
compatibility exception. It adds no `.trivyignore.yaml` entries: an entry for
this digest would also hide the findings of the other stacks. For the
path-by-path findings of this digest, see the
[AirTrail record](airtrail.md#db-backup-findings-path-by-path).

Trivy `0.77.0` on 2027-01-01: 314 HIGH and 9 CRITICAL findings, 322 with a
fixed version. One is in CISA KEV: `brotli-libs` CVE-2026-111497 (added
2026-10-27, EPSS 0.99999 on 2026-12-31), a decoder flaw triggered by a crafted
Brotli stream. Job `01` does not load Brotli: only `curl` uses it, for
notifications and the version check, both disabled, and the container has no
network.

```text
Status:            APPROVED BY OWNER 2027-01-01 (chat decision "D354 yes")
Image:             docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412 (linux/amd64), as wallos-db-backup only
Covers:            all 323 HIGH/CRITICAL findings (9 CRITICAL), Trivy 0.77.0, 2027-01-01, per path in the AirTrail record
Scope:             manual one-shot job 01 (backup-now, MODE=MANUAL, MANUAL_RUN_FOREVER=FALSE): SQLite backup of /wallos-data/wallos.db from a read-only mount of ./data/db; GPG, ZSTD, SHA1, 2880-minute retention; output only to ./backups/db-backup
Impact:            up to code execution in the backup container, which runs s6 as root with a writable root filesystem and DAC_OVERRIDE; it can read DB_ENC_PASSPHRASE and the database, and tamper with backup output (encryption does not authenticate the dump)
Exposure:          isolated: network_mode none, no published ports, no Docker socket, no host paths beyond the read-only database and the backup output
Reachability:      not reached for the KEV-listed Brotli flaw (no network, curl not run); the code job 01 runs (sqlite3, zstd, gpg -c, sha1sum) reads only the owner's own database and Compose environment
Exploitation:      brotli-libs CVE-2026-111497 is in CISA KEV (catalog 2026.12.31, added 2026-10-27), EPSS 0.99999 (2026-12-31); no other finding is in KEV
Likelihood:        low: isolated container, run-and-exit lifecycle, the KEV finding needs network input the container cannot receive
Risk:              low: high impact inside the container, combined with low likelihood
Compensating:      only CHOWN, FOWNER, DAC_OVERRIDE, SETUID, SETGID and KILL kept; no-new-privileges; backup runs as image-local wallosbackup (3145:3145); encrypted output; restore into a scratch check first
Remediation:       the db-backup v5 migration; see the v4 compatibility constraint in docs/BACKUP.md
Expiry:            2027-03-20, or when the v5 migration lands, whichever is first
Approved by:       DevSecNinja (owner, chat decision relayed by the coordinator, recorded by agent)
Approval date:     2027-01-01
Review date:       2027-03-20
```

## Database Backup

| Property | Configuration |
| - | - |
| Image | `docker.io/nfrastack/db-backup:4.9.2`, digest-pinned (v4 compatibility release) |
| Cadence | Every DCCD deploy: one-shot `backup-now` with `MODE=MANUAL` and `MANUAL_RUN_FOREVER=FALSE`, after `wallos` is healthy |
| Check | `dccd.sh -B` checks job `01` (label `dccd.backup-jobs=01`, container name `wallos-db-backup`) |
| Database | `DB01_TYPE=sqlite3`, `/wallos-data/wallos.db` (read-only mount of `./data/db`) |
| Compression / checksum | ZSTD / SHA1 |
| Encryption | GPG with `${DB_ENC_PASSPHRASE}` |
| Retention | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours) |
| Output | `./backups/db-backup` |
| Network | `network_mode: none` |
| Backup identity | Image-local `wallosbackup`, `3145:3145`, created and checked by `CONTAINER_INIT_PRE_COMMAND` and selected by `DBBACKUP_USER`/`DBBACKUP_GROUP` |

The SQLite online backup API copies a consistent snapshot while Wallos keeps
writing. The nfrastack image ignores `USER_DBBACKUP`/`GROUP_DBBACKUP`
([#1382](https://github.com/DevSecNinja/truenas-apps/issues/1382)), so the
named identity is used instead. The dump does not include `./data/logos` or
`setup_token.db`; those rely on the ZFS layers.

**Synthetic backup and restore (2027-01-01, Wallos 6.2.0)**, rootless Podman
on a workstation with synthetic secrets only. Podman rejects the `uid`/`gid`
options of the `.tmp` and Squid `/var/spool/squid` tmpfs mounts, so the test
copy used `mode=1777` there; Docker on svlnas accepts them.

- `wallos` started as `3145:3145` under `dumb-init`, ran
    `createdatabase.php` and the migrations, logged every crontab job as
    scheduled and the `checkforupdates.php` skip, and `/health.php` returned
    `OK`. nginx returned `403` for `/db/wallos.db`, `/db/wallos.db-journal`,
    `/db/setup_token.db`, `/.tmp/`, `/includes/*.php` and `*.sqlite3`.
    Through the proxy, Frankfurter returned `200` and `api.github.com` got
    `403`.
- `docker stop` (SIGQUIT, the image's stop signal) ended the container in
    under a second with exit `0`. Killing nginx made `start.sh` log
    `PHP-FPM, nginx or the scheduler exited; stopping`, and the container
    restarted under `on-failure`.
- With the issuer unreachable, the login page showed the password form. A
    test owner registered through `api/users/register.php` with a marker
    (`firstname=RestoreMarker`).
- `wallos-db-backup` exited `0` and logged "Backup 01 routines finish time ...
    exit code 0". It wrote `sqlite3_wallos_<ts>.sqlite3.zst.gpg`, its `.sha1`
    and a `latest-sqlite3_wallos` symlink, mode `600`, owned by `3145:3145`.
- In the backup image with `--network none`, `sha1sum -c` printed `OK`,
    `gpg --decrypt` and `zstd -d` gave a SQLite file, `PRAGMA integrity_check`
    returned `ok`, and the marker row was intact.
- A scratch Wallos container (same image and `start.sh`, `3145:3145`,
    read-only, `cap_drop: ALL`, no network) started on the restored file and
    `/health.php` returned `OK`.

Earlier runs with Wallos 5.13.1 (2026-12-20) and 6.3.1 (2027-01-01) gave the
same results. No backup or restore has run on svlnas yet.

### Restore Procedure

For the engine-generic steps, see
[Restore a Database Dump](../BACKUP.md#restore-a-database-dump). The
[v4 compatibility constraint](../BACKUP.md#v4-compatibility-constraint)
applies to this sidecar.

<!-- dprint-ignore -->
!!! warning "Not yet exercised on svlnas"
    The synthetic test above decrypted and started a restored copy, but this
    host procedure has not been run on production data. Stop at the first
    failing step.

The dump is a binary SQLite database, not SQL text: it replaces `wallos.db`
while Wallos is stopped. Run the steps on svlnas as the deployment user, in
one shell session; the blocks work in zsh and Bash. `gpg`, `zstd`, `sqlite3`
and `sha1sum` run inside the pinned backup image with `--network none`, so
nothing is installed on the host. Supply the matching `DB_ENC_PASSPHRASE` at
GPG's prompt, retrieved through
[safe human review](../CONTRIBUTING.md#safe-human-review), never in command
arguments or history.

| Variable | Example | What to set |
| - | - | - |
| `DUMP` | `/mnt/vm-pool/apps/services/wallos/backups/db-backup/SELECTED.sqlite3.zst.gpg` | Absolute path of the selected timestamped `sqlite3_wallos_*.sqlite3.zst.gpg`, not the `latest-` symlink |
| `NAME` | Derived from `DUMP` | Leave as set |
| `SCRATCH` | Set by `mktemp` | Private scratch directory; leave as generated |
| `BACKUP_IMAGE` | The pinned `wallos-db-backup` image | Leave as set; it matches `services/wallos/compose.yaml` |
| `TOOLS` | `docker run` prefix | Leave as set: no network, no capabilities, the deployment user's UID, scratch mounted at `/work` |

1. Pause scheduled and manual deployments. A DCCD run would restart Wallos
    and start a new backup, which prunes dumps older than 48 hours. Then list
    the available dumps:

    ```sh
    sudo ls -l /mnt/vm-pool/apps/services/wallos/backups/db-backup/
    ```

2. Set the variables and copy the selected pair into private scratch. The pair
    is owned by `3145:3145` with mode `0600`, so `sudo install` copies it to
    files owned by the deployment user:

    ```sh
    umask 077
    DUMP=/mnt/vm-pool/apps/services/wallos/backups/db-backup/SELECTED.sqlite3.zst.gpg
    NAME=${DUMP##*/}
    SCRATCH=$(mktemp -d /tmp/wallos-restore.XXXXXX)
    BACKUP_IMAGE=docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412
    TOOLS=(sudo docker run --rm --network none --cap-drop ALL --security-opt no-new-privileges=true --user "$(id -u):$(id -g)" -v "${SCRATCH}:/work" -w /work)
    mkdir -m 700 "${SCRATCH}/gnupg"
    sudo install -o "$(id -u)" -g "$(id -g)" -m 0600 -- "${DUMP}" "${SCRATCH}/${NAME}"
    sudo install -o "$(id -u)" -g "$(id -g)" -m 0600 -- "${DUMP}.sha1" "${SCRATCH}/${NAME}.sha1"
    ```

3. Verify the checksum, decrypt (GPG prompts for the passphrase),
    decompress, and check the restored database:

    ```sh
    "${TOOLS[@]}" --entrypoint sha1sum "${BACKUP_IMAGE}" -c "${NAME}.sha1"
    "${TOOLS[@]}" -it --entrypoint gpg "${BACKUP_IMAGE}" --homedir /work/gnupg --pinentry-mode loopback --output /work/wallos.db.zst --decrypt "/work/${NAME}"
    "${TOOLS[@]}" --entrypoint zstd "${BACKUP_IMAGE}" -d -o /work/wallos.db /work/wallos.db.zst
    "${TOOLS[@]}" --entrypoint sqlite3 "${BACKUP_IMAGE}" /work/wallos.db 'PRAGMA integrity_check;'
    "${TOOLS[@]}" --entrypoint sqlite3 "${BACKUP_IMAGE}" /work/wallos.db 'SELECT count(*) FROM user;'
    ```

    Require `<NAME>: OK` from `sha1sum`, `ok` from the integrity check, and the
    expected number of users. A sidecar that names another file fails the
    check. SHA1 detects accidental corruption, not authenticity. Do not run
    `.recover` on the file.

4. Stop only `wallos`; Traefik, Forward Auth and Pocket ID keep running. Move
    the current database (and a leftover `wallos.db-journal`, if any) and a
    copy of the selected encrypted pair into a private pre-restore directory.
    The subshell stops at the first failing command, so nothing moves unless
    Wallos stopped:

    ```sh
    (
    set -e
    cd /mnt/vm-pool/apps/services/wallos
    STAMP=$(date +%Y%m%d-%H%M%S)
    sudo docker stop wallos
    sudo mkdir -m 700 "backups/pre-restore-${STAMP}"
    sudo mv -- data/db/wallos.db "backups/pre-restore-${STAMP}/"
    if sudo test -e data/db/wallos.db-journal; then sudo mv -- data/db/wallos.db-journal "backups/pre-restore-${STAMP}/"; fi
    sudo cp -- "${SCRATCH}/${NAME}" "${SCRATCH}/${NAME}.sha1" "backups/pre-restore-${STAMP}/"
    echo "pre-restore copy: backups/pre-restore-${STAMP}"
    )
    ```

    Continue only when it prints the `pre-restore copy` line. Keep these
    copies out of `./data/db`: it is part of the web root, and only the
    tracked `nginx.conf` deny rule for `/db/` keeps it unservable.

5. Install the restored database with the ownership and mode that
    `wallos-init` sets, then start Wallos. Wallos starts only after the
    install succeeds; without a database it would create a new, empty one.
    Repeat the inspect command until it prints `healthy`:

    ```sh
    (
    set -e
    cd /mnt/vm-pool/apps/services/wallos
    test -s "${SCRATCH}/wallos.db"
    sudo install -o 3145 -g 3145 -m 0660 -- "${SCRATCH}/wallos.db" data/db/wallos.db
    sudo docker start wallos
    )
    sudo docker inspect --format '{{.State.Health.Status}}' wallos
    sudo docker logs --tail 50 wallos
    ```

    `start.sh` runs `migrate.php` on every start, and the log shows
    `Database already exist. Checking for upgrades...`. Restore into the same
    or a newer Wallos version.

6. Sign in with Pocket ID and check representative subscriptions. If logos,
    payment icons or avatars are missing, restore `./data/logos` from a ZFS
    snapshot taken close to the dump time; see
    [Selective File Restore](../BACKUP.md#selective-file-restore).
7. Resume deployments and run `dccd-all`. Confirm that the backup check lists
    `wallos-db-backup` as successful and that a new `.zst.gpg` and `.sha1`
    exist. Then delete the scratch directory:

    ```sh
    rm -rf -- "${SCRATCH}"
    ```

    Remove `backups/pre-restore-*` only after the restore is accepted and a
    snapshot taken after the restore exists.

## Deployment

<!-- dprint-ignore -->
!!! warning "Both image gates must stay clear"
    Merge and roll out only while both image gates are clear. Today both are,
    through the owner-approved [image exception](#image-exception) for the
    pinned `6.2.0` digest and the
    [db-backup sidecar exception](#db-backup-sidecar-exception). A new Wallos
    digest needs its own gate scan, and an expired exception needs renewal or
    a reviewed replacement image before the next rollout.

### Owner Setup Before Merge

#### Pocket ID Client

1. In Pocket ID, open **Administration → OIDC Clients → Add** and set:
    - Name: `Wallos`
    - **Callback URLs**: `https://wallos.${DOMAINNAME}/index.php`
    - **Logout Callback URLs**: `https://wallos.${DOMAINNAME}/index.php`
    - **Public Client**: off
    - **PKCE**: off (Wallos sends no PKCE parameters)
    - **Logo**, **Light** slot (shown on the light theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/wallos.svg` (colour)
        into **Search icons or paste an image URL** and choose **Use as light
        logo**.
    - **Logo**, **Dark** slot (shown on the dark theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/wallos-light.svg`
        (white) and choose **Use as dark logo**.

    If a URL is rejected, use the PNG versions instead:
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/wallos.png` and
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/wallos-light.png`. All four
    URLs returned HTTP 200 on 2027-01-01.

2. Create the client and copy the Client ID and Client secret. Pocket ID shows
    the secret only once. Set **Client Launch URL** to
    `https://wallos.${DOMAINNAME}` and save.
3. On the **Access** tab, under **Allowed User Groups**, tick only the owner's
    own group (not **All users**) and save.
4. Mark the owner's Pocket ID email address as verified. Wallos links the
    account only when the `email_verified` claim is true, and Pocket ID sends
    `false` until the address is verified. Open **Administration → Users**,
    select the owner, click **Mark as verified** (newer Pocket ID releases show
    an **Email address is verified** checkbox instead), and click **Save**.

    Do not turn on Pocket ID's **Emails verified by default** to skip this. It
    would assert email ownership that nobody checked, for Wallos and every
    other Pocket ID client. See the same guidance for
    [Dawarich](dawarich.md#owner-setup).

#### SOPS Secrets

Run these on a workstation with the SOPS age key, from the repository root, on
the pull request branch. `Invoke-SopsOp` comes from the dotfiles
`DotfilesHelpers` module. First change to your checkout (replace the
placeholder with its path) and install the tools:

```powershell
Set-Location <repository root>
mise install sops
```

Then generate the passphrase and fill the other values:

```powershell
Invoke-SopsOp -Mode Generate -File services/wallos/secret.sops.env -Variable DB_ENC_PASSPHRASE=32
Invoke-SopsOp -File services/wallos/secret.sops.env -Variable DOMAINNAME, WALLOS_OIDC_CLIENT_ID, WALLOS_OIDC_CLIENT_SECRET, DB_ENC_PASSPHRASE
```

1. The first command generates a 64-hex-character passphrase (letters and
    digits only) into the encrypted `GENERATE` sentinel.
2. The second opens the file in VS Code through `sops edit`. Fill
    `DOMAINNAME` and the two Pocket ID values, then save and close. The
    validator then checks all four names.

On other platforms, follow
[Generating Random SOPS Secrets](../CONTRIBUTING.md#generating-random-sops-secrets)
with `DB_ENC_PASSPHRASE=32`. Use letters and digits only for any password you
type by hand, including the owner's Wallos password.

#### DCCD Timing

Traefik references `wallos-frontend` as an external network. The Wallos stack
creates it, so it exists only after the Custom App starts. Until then a
scheduled DCCD run records a Traefik deploy failure while the running
containers keep serving. Pause the scheduled DCCD job before merging, or run
the steps below promptly after merge.

### After Merge

Run the host steps on svlnas with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

1. Pull and decrypt, limited to Wallos:

    ```sh
    dccd-app wallos
    ```

    Expected: dccd reports the missing TrueNAS app config directory and skips
    the deployment.

2. Provision the `svc-app-wallos` account, group and dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh wallos
    ```

3. In the TrueNAS UI, create a Custom App named **`wallos`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/wallos/compose.yaml
    services: {}
    ```

4. Deploy all apps so Traefik joins `wallos-frontend`:

    ```sh
    dccd-all
    ```

### First Run

1. Open `https://wallos.${DOMAINNAME}` and pass Forward Auth. Wallos shows the
    registration page, because no account exists yet. Register the owner:
    username, first and last name, **the same email as the owner's Pocket ID
    account**, a long letters-and-digits password saved in 1Password, main
    currency and language. Ignore the setup-token restore option.
2. Sign out if needed and choose **Login with Pocket ID**. Wallos links the
    account by email (the email must be verified in Pocket ID) and signs in.
    The password form is hidden while Pocket ID is reachable.
3. On the admin page, keep registrations closed; only the owner uses Wallos.
    The OIDC fields show as managed by the environment.
4. Under **Settings**, choose **Frankfurter** as the exchange-rate provider
    (no API key). Rates refresh at 02:00 and at each container start.
5. For logos, use the catalogue icon search (selfh.st or dashboard-icons) or
    upload a file. Web image search is blocked by design.
6. Run `dccd-all` again, so the backup includes the owner account and
    settings. The earlier run backed up an empty database.
7. Verify:
    - The Gatus Wallos endpoint is green and the Homepage tile shows.
    - The second `dccd-all` backup check lists `wallos-db-backup` as
        successful.
    - A `.zst.gpg` and its `.sha1` newer than the first-run setup exist:

        ```sh
        ls -l /mnt/vm-pool/apps/services/wallos/backups/db-backup
        ```

    - Squid's `DENIED` lines in Dozzle show any blocked host.
8. If you paused the scheduled DCCD job before merging, re-enable it and
    confirm that its next scheduled run succeeds.

## Upgrades

- Stay on 6.2.0 until a Wallos release honours `no_proxy` for OIDC endpoints
    (see [Adoption Status](#adoption-status-2027-01-01)). Check a candidate
    with its tag in `NEW`; it must print `bool(true)`:

    ```sh
    docker run --rm --network none -e https_proxy=http://wallos-egress-proxy:3128 \
        -e no_proxy=localhost,127.0.0.1,1.1.1.1 --entrypoint php "docker.io/bellamy/wallos:${NEW}" \
        -r 'require "/var/www/html/includes/ssrf_helper.php"; var_dump(validate_oidc_endpoint_url("https://1.1.1.1/api/oidc/token", null) !== false);'
    ```

    Adopting that release ends the [image exception](#image-exception).
- The `renovate.json5` rule for `services/wallos/compose.yaml` turns automerge
    off, so every Wallos update is merged by hand after review.
- Every new digest needs a fresh image-gate scan and the 14-day soak. The
    approved `.trivyignore.yaml` entries are pinned to this image's Trivy
    target and package versions, so a new image reports its findings again.
    Remove them when the digest changes.
- On every Wallos update, diff the new image's `/etc/nginx/nginx.conf`,
    `/var/www/html/startup.sh` and crontab against the tracked files and the
    crontab fixture in `tests/wallos/fixtures`. Port relevant upstream changes into `nginx.conf`
    and `start.sh`. Run this on a workstation with Docker, not on svlnas, with
    `NEW` set to the candidate tag:

    ```sh
    NEW=6.3.2
    docker run --rm --entrypoint cat "docker.io/bellamy/wallos:${NEW}" /etc/nginx/nginx.conf | diff - services/wallos/config/wallos/nginx.conf
    docker run --rm --entrypoint cat "docker.io/bellamy/wallos:${NEW}" /var/www/html/startup.sh
    docker run --rm --entrypoint cat "docker.io/bellamy/wallos:${NEW}" /etc/wallos/cronjobs | diff - tests/wallos/fixtures/cronjobs-v6.2.0
    ```

    Before 6.0.1 the crontab is at `/etc/cron.d/cronjobs`. A crontab line the
    scheduler does not support stops the container, so check new schedules
    and commands before merging.

- Read the release notes for breaking changes (v6.0.0 made a data import
    replace the account's data), take a fresh backup, and restore only into
    the same or a newer Wallos version; `migrate.php` runs on every start.
