# Wallos

[Wallos](https://github.com/ellite/Wallos) is a self-hosted subscription and
expense tracker. It records recurring payments, converts them to a main
currency, and shows upcoming renewals in a list and a calendar. In this
repository it runs on svlnas at `https://wallos.${DOMAINNAME}`, behind Forward
Auth, with native Pocket ID sign-in inside
([#1553](https://github.com/DevSecNinja/truenas-apps/issues/1553)).

<!-- dprint-ignore -->
!!! danger "Candidate: image exceptions proposed, not approved"
    Wallos `5.13.1` has 9 fixable HIGH findings in Alpine packages (Trivy,
    2026-12-20). They are proposed as exceptions in
    [Adoption Status](#adoption-status-2026-12-20), together with the
    [db-backup sidecar exception](#db-backup-sidecar-exception). The image
    remains a candidate until the owner approves both. The approval fields
    stay empty until then.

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
    `tests/wallos/fixtures/cronjobs-v5.13.1`: static Compose checks and the
    5.13.1 crontab used by the scheduler tests.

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

| Container             | Image                                 | Identity and isolation                                                                                                                                                                                                                                                                                                                                                  |
| --------------------- | ------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `wallos-init`         | `docker.io/library/busybox:1.38.0`    | Root one-shot, `network_mode: none`, read-only root; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. Refuses empty, `CHANGE_ME` or `GENERATE` values of `DOMAINNAME`, `WALLOS_OIDC_CLIENT_ID`, `WALLOS_OIDC_CLIENT_SECRET` and `DB_ENC_PASSPHRASE`, then creates and chowns only `./data/db` and `./data/logos` to `3145:3145`, mode `u=rwX,g=rwX,o=`. Never touches `./config` |
| `wallos`              | `docker.io/bellamy/wallos:5.13.1`     | `user: 3145:3145`, runs `start.sh` from `./config/wallos` (read-only). Read-only root, `cap_drop: ALL`, tmpfs `/tmp` and `/var/www/html/.tmp`, `HOME=/tmp`, memory `512m`, PIDs `100`, restart `on-failure:3`                                                                                                                                                           |
| `wallos-egress-proxy` | `docker.io/ubuntu/squid:7.2`          | `65534:65534`, read-only root, `cap_drop: ALL`, memory `256m`; mounts `./config/squid/squid.conf:ro`. Stateless. Same pinned digest as AirTrail, Karakeep, Immich and changedetection.io                                                                                                                                                                                |
| `wallos-db-backup`    | `docker.io/nfrastack/db-backup:4.9.2` | One-shot after `wallos` is healthy, `network_mode: none`. s6 starts as root with a writable root and only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`, `SETUID`, `SETGID`, `KILL`; the backup runs as image-local `wallosbackup` (`3145:3145`). See [Database Backup](#database-backup)                                                                                           |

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

| Network            | Type             | Members and purpose                                                                                                                                                     |
| ------------------ | ---------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `wallos-frontend`  | `internal: true` | `wallos` and Traefik; browser and monitor routers. Traefik carries alias `id.${DOMAINNAME}`, so Wallos reaches the Pocket ID issuer through Traefik. No direct internet |
| `wallos-egress`    | `internal: true` | App to proxy only                                                                                                                                                       |
| `wallos-proxy-out` | Normal bridge    | Proxy only; the stack's single route to the internet                                                                                                                    |

`wallos-init` and `wallos-db-backup` run with `network_mode: none`. No
container publishes a host port.

## Persistent State

All paths live in the `vm-pool/apps/services/wallos` dataset, which
`truenas-prep-app.sh wallos` creates.

| Host path                   | Container path                       | Classification                                                                                            | Protection                                                  |
| --------------------------- | ------------------------------------ | --------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| `./data/db`                 | `/var/www/html/db`                   | Database: SQLite `wallos.db` (rollback journal, busy timeout 5 s) and `setup_token.db`                    | `wallos-db-backup` dump of `wallos.db`, plus the ZFS layers |
| `./data/logos`              | `/var/www/html/images/uploads/logos` | Critical mutable file state: subscription logos, payment icons and avatars                                | ZFS snapshots and Cloud Sync layers only; not in the dump   |
| `./backups/db-backup`       | `/backup` (`wallos-db-backup`)       | Encrypted dumps                                                                                           | ZFS layers                                                  |
| `./config/wallos`           | `/wallos-config:ro`                  | Git-tracked `start.sh`, `nginx.conf`, `php-fpm.conf`                                                      | Git                                                         |
| `./config/squid/squid.conf` | `/etc/squid/squid.conf:ro`           | Git-tracked proxy config                                                                                  | Git                                                         |
| tmpfs                       | `/tmp`, `/var/www/html/.tmp`         | Ephemeral: PHP sessions, uploads, logo caches, nginx temp files and pid; restore staging (`.tmp`, `0700`) | None; a container restart clears them and signs users out   |

See the [Persistent State Inventory](../BACKUP.md#additional-persistent-paths-in-covered-database-apps)
and the [Wallos dataset](../INFRASTRUCTURE.md#wallos-dataset).

## Secrets

`secret.sops.env` is committed as an encrypted template: `DOMAINNAME`,
`WALLOS_OIDC_CLIENT_ID` and `WALLOS_OIDC_CLIENT_SECRET` are empty, and
`DB_ENC_PASSPHRASE` holds the `GENERATE` sentinel. The owner fills them before
merge; see [Owner Setup Before Merge](#owner-setup-before-merge).

| Variable                    | Type                                                       | Purpose                                                                 |
| --------------------------- | ---------------------------------------------------------- | ----------------------------------------------------------------------- |
| `DOMAINNAME`                | User-supplied                                              | Base domain for the routers, OIDC URLs, `SSRF_ALLOWLIST` and `no_proxy` |
| `WALLOS_OIDC_CLIENT_ID`     | User-supplied (from Pocket ID)                             | Passed to Wallos as `OIDC_CLIENT_ID`                                    |
| `WALLOS_OIDC_CLIENT_SECRET` | User-supplied (from Pocket ID)                             | Passed to Wallos as `OIDC_CLIENT_SECRET`                                |
| `DB_ENC_PASSPHRASE`         | Random (`Invoke-SopsOp -Mode Generate`, 64 hex characters) | GPG passphrase for the database dumps (`DEFAULT_ENCRYPT_PASSPHRASE`)    |

`wallos-init` fails closed until all four values are filled.

<!-- dprint-ignore -->
!!! danger "`DB_ENC_PASSPHRASE` is a data dependency"
    Losing or rotating it makes existing dumps unreadable.

## Access

| Route                                       | Entrypoint                            | Authentication                                        | Purpose |
| ------------------------------------------- | ------------------------------------- | ----------------------------------------------------- | ------- |
| `https://wallos.${DOMAINNAME}`              | `https`                               | `chain-auth@file` (Forward Auth), then Pocket ID OIDC | Web UI  |
| `GET /health.php` on `wallos.${DOMAINNAME}` | `monitoring` (`:8444`, not published) | `chain-no-auth@file`, exact path and method           | Gatus   |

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

Wallos 5.13.1 reads its OIDC settings from the environment and locks the
matching fields on the admin page.

| Setting        | Value                                                                                                  |
| -------------- | ------------------------------------------------------------------------------------------------------ |
| Client         | Dedicated confidential client **Wallos**; owner-only allowed group                                     |
| Issuer         | `https://id.${DOMAINNAME}` (`OIDC_ISSUER`); discovery runs on every login page load, 10-second timeout |
| Callback       | `https://wallos.${DOMAINNAME}/index.php` (`OIDC_REDIRECT_URL`)                                         |
| End session    | `https://id.${DOMAINNAME}/api/oidc/end-session` (`OIDC_LOGOUT_URL`)                                    |
| Scopes         | `openid email profile` (`OIDC_SCOPES`)                                                                 |
| Identifier     | `email` (`OIDC_USER_IDENTIFIER`)                                                                       |
| PKCE           | **Off**. Wallos sends no PKCE parameters                                                               |
| Token auth     | `client_secret_post`                                                                                   |
| Auto-create    | Off (`OIDC_AUTO_CREATE_USER=false`)                                                                    |
| Password login | Disabled while Pocket ID is reachable (`OIDC_DISABLE_PASSWORD_LOGIN=true`)                             |
| Verified email | Required (`OIDC_REQUIRE_EMAIL_VERIFIED=true`)                                                          |
| SSRF guard     | `SSRF_ALLOWLIST=id.${DOMAINNAME}`; Wallos refuses Traefik's private address otherwise                  |
| Button label   | `Pocket ID` (`OIDC_PROVIDER_NAME`)                                                                     |
| Credentials    | `WALLOS_OIDC_CLIENT_ID` and `WALLOS_OIDC_CLIENT_SECRET` from SOPS                                      |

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

| Host                        | Used for                                                                   |
| --------------------------- | -------------------------------------------------------------------------- |
| `api.frankfurter.dev`       | Exchange rates (provider **Frankfurter**, no API key)                      |
| `cdn.jsdelivr.net`          | Logo catalogues: selfh.st icons and dashboard-icons                        |
| `raw.githubusercontent.com` | Logo catalogue images; Wallos's code treats it as a catalogue host as well |

Verified: Frankfurter and jsDelivr through the proxy returned `200`;
`example.com` and `api.github.com` got `403` from Squid.

Squid logs each refused request to stdout, so it shows in Dozzle as
`DENIED <method> <domain>:<port> from <client>`. Paths and queries are never
logged. Allowed requests and the health check's expected `403` are not logged.

Blocked on purpose:

| Feature                                                                                                      | What the owner sees                                                                                                                                     |
| ------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Fixer/APILayer and AllRatesToday exchange-rate providers                                                     | Rate updates fail; a `DENIED` line in the proxy log. Use Frankfurter                                                                                    |
| Web logo search (Google, Brave, DuckDuckGo, SerpAPI) and arbitrary logo URLs                                 | The search fails fast: external DNS does not resolve on the internal networks. Use the catalogue icon search or upload a file                           |
| GitHub release check                                                                                         | Not run; `start.sh` skips `checkforupdates.php` (see [Scheduler](#scheduler)). Renovate tracks releases                                                 |
| AI recommendation providers                                                                                  | Requests are refused by the proxy                                                                                                                       |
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

| File           | Why it exists                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `start.sh`     | Keeps upstream's order as UID 3145: `createdatabase.php`, `migrate.php`, creates `logos/avatars`, then starts PHP-FPM, nginx, the [scheduler](#scheduler), and the startup jobs `updatenextpayment.php` and `updateexchange.php`. If PHP-FPM, nginx or the scheduler exits, the container exits non-zero (`on-failure:3`)                                                                                                                                                                                                                                                                                                       |
| `nginx.conf`   | Location rules copied verbatim from the image's `/etc/nginx/nginx.conf` (5.13.1), including the deny rules for `*.db`, PHP under `images/uploads/logos/`, `/.tmp/` and `/includes/*.php`. Differences: no `user`, pid and temp paths on `/tmp`, errors to stderr, access log off, IPv4 port `8080`, absolute includes, `server_tokens off`, no `conf.d` include, an added deny rule for everything under `/db/` (upstream denies only names ending in `.db`, which leaves `wallos.db-journal` servable), and a 48 MiB request body limit instead of 256 MiB so a restore upload fits the 128 MiB `/tmp` and `.tmp` tmpfs mounts |
| `php-fpm.conf` | Loads the image's pool files, then binds FastCGI to `127.0.0.1:9000`. The image's `docker.conf` sets `listen = 9000` on all interfaces, which would let any container on a shared network talk FastCGI to PHP. FPM access log is off                                                                                                                                                                                                                                                                                                                                                                                            |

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
It skips `checkforupdates.php`: PHP's stream wrapper ignores the proxy, so the
job can only fail.

Jobs in 5.13.1; times follow `TZ` from `services/shared/env/tz.env`:

| Job                               | Schedule                            |
| --------------------------------- | ----------------------------------- |
| `updatenextpayment`               | 01:00 daily, and at container start |
| `updateexchange`                  | 02:00 daily, and at container start |
| `sendcancellationnotifications`   | 08:00 daily                         |
| `sendnotifications`               | 09:00 daily                         |
| `sendverificationemails`          | Every 2 minutes                     |
| `sendresetpasswordemails`         | Every 2 minutes                     |
| `storetotalyearlycost`            | Monday 01:30                        |
| `cleanupresettokens`              | 03:00 daily                         |
| `generaterecommendations weekly`  | Monday 03:30                        |
| `generaterecommendations monthly` | 1st of the month, 04:00             |
| `checkforupdates`                 | Skipped (upstream: every 6 hours)   |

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

## Adoption Status (2026-12-20)

### Image and Soak

| Item        | Value                                                                                                                                                    |
| ----------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Image       | `docker.io/bellamy/wallos:5.13.1@sha256:250a81b57e51c85c76c5763e262183c953226a8404752e8a469e373659fed58e` (multi-arch index)                             |
| linux/amd64 | `sha256:359cd663cb64b05b9d0b0075b5175babfe8611df92d3efdcfc40367b6b8f93f6`                                                                                |
| Base        | `php:8.3-fpm-alpine`: Alpine 3.24.4, PHP 8.3.37, nginx 1.30.8                                                                                            |
| Soak        | Pushed to Docker Hub 2026-12-04T20:58Z; 16 days old on 2026-12-20, past the 14-day digest soak                                                           |
| Registry    | `docker.io`, per the [registry preference](../ARCHITECTURE.md#image-selection-registry-preference); upstream also publishes `ghcr.io/ellite/wallos`      |
| Newer tags  | v6.0.0 and v6.0.1 (2026-12-09) and v6.2.0 (2026-12-16) were too new. v6.0.0 is a major release with a breaking change: data import replaces account data |

**DHI.** No Docker Hardened Image exists for Wallos. DHI has `php` and `nginx`
images, but using them would mean building a derived Wallos image, which this
repository does not do. There is no DHI Squid either; the proxy reuses the
repository's approved `docker.io/ubuntu/squid:7.2-26.04_edge` pin.

### Upstream Maintenance (2026-12-20)

**Verdict: partial. Confidence: medium.**

| Area                  | Evidence (checked 2026-12-20)                                                                                                                                                                                                                                                                                    |
| --------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Releases              | 15 releases between 2026-10-23 and 2026-12-16, cut with release-please ([releases](https://github.com/ellite/Wallos/releases))                                                                                                                                                                                   |
| Image builds          | [`build-release.yaml`](https://github.com/ellite/Wallos/blob/main/.github/workflows/build-release.yaml) builds every release with `pull: true` (a fresh `php:8.3-fpm-alpine`), and the Dockerfile runs `apk upgrade`. There is no scheduled rebuild, so base OS fixes reach the image only when a release is cut |
| Dependency automation | No Renovate or Dependabot. PHP libraries are vendored under `libs/` (PHPMailer 6.8.1 from 2023-11, OTPHP, Parsedown, Psr) and updated by hand. Trivy cannot see vendored PHP code without composer metadata                                                                                                      |
| Security reporting    | [`SECURITY.md`](https://github.com/ellite/Wallos/blob/main/SECURITY.md) supports `latest`/`main` only, with email disclosure. It says the image is scanned with Trivy periodically; no workflow does this                                                                                                        |
| Advisories            | 40 published; every patched version is 5.13.1 or older. The 2026-12-04 batch (including GHSA-p29f-9579-grmm, GHSA-55q2-whj6-mw6w, GHSA-9gpf-75j3-pfxm and GHSA-q3vp-67ff-vwgr) is fixed in 5.13.1 itself. None published after 5.13.1 ([advisories](https://github.com/ellite/Wallos/security/advisories))       |

Security fixes are responsive and every release gets a fresh base. There is no
dependency bot, PHP libraries are vendored, and there are no scheduled
rebuilds.

### Image Scan

Trivy `0.77.0` scanned the `linux/amd64` digest on 2026-12-20, HIGH and
CRITICAL: **0 CRITICAL, 9 HIGH**, all in Alpine packages with a fixed version.
None is in CISA KEV (catalog 2026.12.18); EPSS on 2026-12-19 ranges from
0.0024 to 0.0158. Reachability was checked in the running container: PHP's
curl has no HTTP/3 feature, `nginx.conf` has no `quic` listener, nothing uses
`wget` or `httpd`, Wallos's SQL uses no FTS5 or changesets, and the app does
not run the `sqlite3` CLI.

| CVE             | Packages (version)                                  | Impact                                                                     | Likelihood here                                                                                                          | Risk |
| --------------- | --------------------------------------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ | ---- |
| CVE-2026-124747 | `busybox`, `busybox-binsh`, `ssl_client` 1.37.0-r31 | BusyBox `wget` heap overflow when resuming an FTP download                 | Low. Nothing runs `wget`; FTP cannot pass the Squid allowlist                                                            | Low  |
| CVE-2026-140044 | `busybox`, `busybox-binsh`, `ssl_client` 1.37.0-r31 | BusyBox `httpd` started through OpenRC serves `/`                          | Low. No OpenRC or `busybox-extras`; `start.sh` starts only PHP-FPM, nginx and the scheduler                              | Low  |
| CVE-2026-38754  | `busybox`, `busybox-binsh`, `ssl_client` 1.37.0-r31 | `ash` `ifsbreakup()` heap overflow: denial of service                      | Low. No request data reaches a shell; the scheduler splits only the image crontab and `date` output                      | Low  |
| CVE-2026-107494 | `libcrypto3`, `libssl3`, `openssl` 3.5.9-r1         | QUIC `RETIRE_CONNECTION_ID` frame queueing: memory exhaustion              | Low. PHP's curl has no HTTP/3, nginx has no `quic` listener, egress is HTTP `CONNECT` over TCP                           | Low  |
| CVE-2026-124709 | `libcrypto3`, `libssl3`, `openssl` 3.5.9-r1         | QUIC server keeps rejected stream state: memory exhaustion                 | Low. No process accepts QUIC connections                                                                                 | Low  |
| CVE-2026-119373 | `sqlite`, `sqlite-dev`, `sqlite-libs` 3.53.4-r0     | FTS5 prefix `MATCH` heap overflow                                          | Low. Wallos creates no FTS tables and runs no `MATCH`; restore is an admin page behind Forward Auth and Pocket ID        | Low  |
| CVE-2026-119374 | `sqlite`, `sqlite-dev`, `sqlite-libs` 3.53.4-r0     | FTS5 secure-delete heap overflow on a corrupted index                      | Low. No FTS5 tables, and Wallos never deletes from one                                                                   | Low  |
| CVE-2026-119379 | `sqlite`, `sqlite-dev`, `sqlite-libs` 3.53.4-r0     | `sqlite3changeset_apply()` heap overflow on crafted changesets             | Low. PHP exposes no changeset API; Wallos applies no changesets                                                          | Low  |
| CVE-2026-119586 | `sqlite`, `sqlite-dev`, `sqlite-libs` 3.53.4-r0     | `sqlite3` CLI `.recover` output can carry dot-commands that run when piped | Low. The app never runs the CLI; the [restore procedure](../BACKUP.md#wallos-backup-and-restore) does not use `.recover` | Low  |

An upstream update does not clear all of them yet. Wallos 6.2.0, which passes
its 14-day soak on 2026-12-30, fixes the OpenSSL CVEs and three of the SQLite
CVEs. It still has busybox CVE-2026-124747, sqlite CVE-2026-119586 and shadow
CVE-2026-150246 (HIGH).

### Proposed Image Exception

The nine entries are proposed, not yet in `.trivyignore.yaml`: an entry there
makes an exception effective in the scan, so it waits for the owner's approval
([Exception Risk Statements](../ARCHITECTURE.md#exception-risk-statements)).
None of the findings is CRITICAL, so the scan gate passes without them; until
then they appear in the weekly image risk report. Agents only propose: the
approval fields stay empty until the owner decides.

After approval, append the block under
[Entries for `.trivyignore.yaml`](#entries-for-trivyignoreyaml) to
`.trivyignore.yaml` with the approval date filled in. Each entry is scoped by
purls to the exact package versions and expires on 2027-03-20, so a rebuilt
image or a new finding is reported again.

```text
Status:            PROPOSED - NOT APPROVED
Image:             docker.io/bellamy/wallos:5.13.1@sha256:250a81b57e51c85c76c5763e262183c953226a8404752e8a469e373659fed58e (linux/amd64 sha256:359cd663cb64b05b9d0b0075b5175babfe8611df92d3efdcfc40367b6b8f93f6)
Covers:            9 HIGH Alpine 3.24.4 findings as 9 purl-scoped .trivyignore.yaml entries (added after approval): busybox 1.37.0-r31 (CVE-2026-124747, CVE-2026-140044, CVE-2026-38754), OpenSSL 3.5.9-r1 (CVE-2026-107494, CVE-2026-124709), SQLite 3.53.4-r0 (CVE-2026-119373, CVE-2026-119374, CVE-2026-119379, CVE-2026-119586)
Does not cover:    any other finding, package version or digest; the db-backup sidecar (separate exception below)
Impact:            heap overflows in busybox wget, ash and SQLite (crash, possibly code execution in the affected process), file disclosure through busybox httpd, memory exhaustion in OpenSSL QUIC
Exposure:          private: svlnas only (LAN or WireGuard); web UI behind Forward Auth and Pocket ID; no published ports; internal networks with egress only through the Squid allowlist
Reachability:      not reached: no wget or httpd use, no QUIC (curl without HTTP/3, no quic listener), no FTS5 tables or changesets in Wallos SQL, the sqlite3 CLI is not run by the app
Exploitation:      Not in CISA KEV (catalog 2026.12.18); EPSS 0.0024 to 0.0158 (2026-12-19)
Likelihood:        low: private exposure, vulnerable code paths not reached, no known exploitation
Risk:              low: impact up to code execution in one process, combined with low likelihood
Compensating:      non-root 3145, read-only root, cap_drop ALL, no-new-privileges; FastCGI on loopback only; no direct internet; Forward Auth outside, Pocket ID OIDC inside
Proposed expiry:   2027-03-20, or the next adopted Wallos digest (which needs a fresh gate scan), whichever is first
Approved by:
Approval date:
Review date:
```

#### Entries for `.trivyignore.yaml`

Proposed, not active. Append after approval and replace `<date>`:

```yaml
# Wallos (services/wallos): docker.io/bellamy/wallos:5.13.1@sha256:250a81b57e51c85c76c5763e262183c953226a8404752e8a469e373659fed58e
# (linux/amd64 sha256:359cd663cb64b05b9d0b0075b5175babfe8611df92d3efdcfc40367b6b8f93f6,
# Alpine 3.24.4). Owner-approved on <date>; approval record in
# services/wallos/README.md. All nine are HIGH Alpine package findings with a fixed version;
# none is CRITICAL. Every entry is pinned to the exact package versions
# through purls, so a rebuilt image or a new finding is reported again.
# Wallos 6.2.0 already ships the OpenSSL and three of the SQLite fixes and
# passes its 14-day soak on 2026-12-30.
- id: CVE-2026-124747
  purls:
    - "pkg:apk/alpine/busybox@1.37.0-r31?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/busybox-binsh@1.37.0-r31?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/ssl_client@1.37.0-r31?arch=x86_64&distro=3.24.4"
  statement: >-
    BusyBox wget heap overflow when resuming an FTP download. Nothing in the
    Wallos container runs wget: PHP fetches with libcurl, and start.sh and the
    healthcheck use curl.
  impact: >-
    A malicious FTP server or on-path attacker can overflow the heap of a
    resuming wget process, which can crash it or run code as that process.
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: no wget call in Wallos 5.13.1, start.sh or the
      healthcheck, and FTP cannot pass the Squid allowlist (ports 80 and 443
      to three hosts).
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0036 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
- id: CVE-2026-140044
  purls:
    - "pkg:apk/alpine/busybox@1.37.0-r31?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/busybox-binsh@1.37.0-r31?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/ssl_client@1.37.0-r31?arch=x86_64&distro=3.24.4"
  statement: >-
    BusyBox httpd started by the busybox-extras OpenRC service serves / as
    root. The image has no OpenRC and no busybox-extras, and nothing starts
    httpd; nginx serves Wallos.
  impact: >-
    An unauthenticated client could read any file the httpd process can read.
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: the OpenRC service that starts httpd does not exist in
      the image, and start.sh starts only PHP-FPM, nginx and the scheduler.
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0073 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
- id: CVE-2026-38754
  purls:
    - "pkg:apk/alpine/busybox@1.37.0-r31?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/busybox-binsh@1.37.0-r31?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/ssl_client@1.37.0-r31?arch=x86_64&distro=3.24.4"
  statement: >-
    BusyBox ash heap overflow in ifsbreakup() on crafted input. start.sh runs
    in ash, but its only inputs are the image's own crontab, validated against
    a fixed pattern, and date output.
  impact: >-
    Crafted shell input can crash the ash process (denial of service).
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: no request data reaches a shell. PHP-FPM serves requests,
      and the scheduler splits only the image crontab and date output.
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0024 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
- id: CVE-2026-107494
  purls:
    - "pkg:apk/alpine/libcrypto3@3.5.9-r1?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/libssl3@3.5.9-r1?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/openssl@3.5.9-r1?arch=x86_64&distro=3.24.4"
  statement: >-
    OpenSSL QUIC stack queues RETIRE_CONNECTION_ID frames without bound. PHP's
    libcurl is built without HTTP/3, nginx has no quic listener, and outbound
    traffic only crosses Squid as HTTP CONNECT over TCP.
  impact: >-
    A malicious QUIC peer can exhaust the memory of the process that runs the
    QUIC connection (denial of service).
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: no QUIC connection exists. php -r curl_version() reports
      no HTTP3 feature, nginx.conf listens on TCP 8080 only, and the internal
      networks carry no UDP route out.
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0050 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
- id: CVE-2026-124709
  purls:
    - "pkg:apk/alpine/libcrypto3@3.5.9-r1?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/libssl3@3.5.9-r1?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/openssl@3.5.9-r1?arch=x86_64&distro=3.24.4"
  statement: >-
    OpenSSL QUIC server keeps rejected stream state until the connection ends.
    Wallos runs no QUIC server: nginx serves plain HTTP on TCP 8080 behind
    Traefik.
  impact: >-
    A client that completes a QUIC handshake can grow server memory without
    bound (denial of service).
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: no process in the container accepts QUIC connections;
      nginx.conf has no quic listener.
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0052 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
- id: CVE-2026-119373
  purls:
    - "pkg:apk/alpine/sqlite@3.53.4-r0?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/sqlite-dev@3.53.4-r0?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/sqlite-libs@3.53.4-r0?arch=x86_64&distro=3.24.4"
  statement: >-
    SQLite FTS5 prefix MATCH on a detail=none table with negative rowids
    overflows the heap. PHP loads libsqlite3, but Wallos 5.13.1 creates no FTS
    tables and runs no MATCH query.
  impact: >-
    Heap corruption in the PHP worker that runs the query, at least a crash.
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: Wallos sends only its own fixed SQL. A database restore
      could bring FTS5 tables, but restore is an admin page behind Forward Auth
      and Pocket ID, and Wallos never queries such tables.
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0032 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
- id: CVE-2026-119374
  purls:
    - "pkg:apk/alpine/sqlite@3.53.4-r0?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/sqlite-dev@3.53.4-r0?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/sqlite-libs@3.53.4-r0?arch=x86_64&distro=3.24.4"
  statement: >-
    SQLite deleting from a corrupted FTS5 index with secure-delete overflows
    the heap. Wallos 5.13.1 has no FTS5 tables and never deletes from one.
  impact: >-
    Heap corruption in the PHP worker that runs the delete; the CVE names code
    execution.
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: the crafted database would have to come in through the
      admin-only restore page (behind Forward Auth and Pocket ID), and Wallos
      would still have to delete from its FTS5 table, which its SQL never does.
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0034 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
- id: CVE-2026-119379
  purls:
    - "pkg:apk/alpine/sqlite@3.53.4-r0?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/sqlite-dev@3.53.4-r0?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/sqlite-libs@3.53.4-r0?arch=x86_64&distro=3.24.4"
  statement: >-
    SQLite sqlite3changeset_apply() heap overflow on crafted changesets. The
    session extension API is not exposed by PHP, and Wallos applies no
    changesets.
  impact: >-
    Heap corruption in the process that applies the changeset; the CVE names
    code execution.
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: PHP's sqlite3 and pdo_sqlite extensions have no changeset
      API, and the sqlite3 CLI is not run by Wallos.
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0027 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
- id: CVE-2026-119586
  purls:
    - "pkg:apk/alpine/sqlite@3.53.4-r0?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/sqlite-dev@3.53.4-r0?arch=x86_64&distro=3.24.4"
    - "pkg:apk/alpine/sqlite-libs@3.53.4-r0?arch=x86_64&distro=3.24.4"
  statement: >-
    sqlite3 CLI .recover output can carry planted dot-commands that run when
    piped back into sqlite3. Wallos never runs the CLI, and the documented
    restore uses the backup image's sqlite3 without .recover.
  impact: >-
    Commands planted in a crafted database run as the operator who pipes the
    .recover output into sqlite3.
  likelihood:
    exposure: private
    reachability: >-
      Not reachable: needs an operator to run .recover on a crafted database
      and pipe the output into sqlite3 by hand; no service does.
    exploitation: Not in CISA KEV (catalog 2026.12.18); EPSS 0.0158 (2026-12-19).
    rating: low
  risk: low
  expired_at: 2027-03-20
```

### db-backup Sidecar Exception

`wallos-db-backup` uses the same
`docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412`
digest as AirTrail and TREK, with the same v4 compatibility exception. The
AirTrail and Pocket ID approvals do not cover other stacks, so it is proposed
here for Wallos. It adds no `.trivyignore.yaml` entries: Trivy cannot scope an
ignore to one stack. For the path-by-path findings of this digest, see the
[AirTrail record](airtrail.md#db-backup-findings-path-by-path) (2026-12-17).

**Status:** proposed, not approved.

**Exact scope:** `linux/amd64`, as `wallos-db-backup` only, with the current
Compose:

- Manual one-shot job `01` (`backup-now`, `MODE=MANUAL`,
    `MANUAL_RUN_FOREVER=FALSE`): SQLite backup of `/wallos-data/wallos.db`
    from a read-only mount of `./data/db`; GPG, ZSTD, SHA1, 2880-minute
    retention; output only to `./backups/db-backup`.
- `network_mode: none`, no published ports, no Docker socket, no other host
    paths; only `tz.env` and explicit backup variables.
- s6-overlay must start as root, so the root filesystem stays writable. The
    root supervisor keeps only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`, `SETUID`,
    `SETGID` and `KILL`, with `no-new-privileges`. The backup runs as
    image-local `wallosbackup` (`3145:3145`).

**Residual risk:** a compromised backup container runs as root with
`DAC_OVERRIDE`, can read `DB_ENC_PASSPHRASE`, and can tamper with backup
output. Encryption does not authenticate the dump.

**Remediation:** the db-backup v5 migration; see the
[v4 compatibility constraint](../BACKUP.md#v4-compatibility-constraint).

**Proposed expiry:** 2027-03-20, or when the v5 migration lands, whichever is
first.

**Approved by:**

**Approval date:**

**Review date:**

## Database Backup

| Property               | Configuration                                                                                                                                 |
| ---------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| Image                  | `docker.io/nfrastack/db-backup:4.9.2`, digest-pinned (v4 compatibility release)                                                               |
| Cadence                | Every DCCD deploy: one-shot `backup-now` with `MODE=MANUAL` and `MANUAL_RUN_FOREVER=FALSE`, after `wallos` is healthy                         |
| Check                  | `dccd.sh -B` checks job `01` (label `dccd.backup-jobs=01`, container name `wallos-db-backup`)                                                 |
| Database               | `DB01_TYPE=sqlite3`, `/wallos-data/wallos.db` (read-only mount of `./data/db`)                                                                |
| Compression / checksum | ZSTD / SHA1                                                                                                                                   |
| Encryption             | GPG with `${DB_ENC_PASSPHRASE}`                                                                                                               |
| Retention              | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours)                                                                                                |
| Output                 | `./backups/db-backup`                                                                                                                         |
| Network                | `network_mode: none`                                                                                                                          |
| Backup identity        | Image-local `wallosbackup`, `3145:3145`, created and checked by `CONTAINER_INIT_PRE_COMMAND` and selected by `DBBACKUP_USER`/`DBBACKUP_GROUP` |

The SQLite online backup API copies a consistent snapshot while Wallos keeps
writing. The nfrastack image ignores `USER_DBBACKUP`/`GROUP_DBBACKUP`
([#1382](https://github.com/DevSecNinja/truenas-apps/issues/1382)), so the
named identity is used instead. The dump does not include `./data/logos` or
`setup_token.db`; those rely on the ZFS layers.

**Synthetic backup and restore (2026-12-20)**, rootless Podman on a
workstation with synthetic secrets only:

- Registered a test owner and set a marker (`firstname=RestoreMarker`).
- `wallos-db-backup` exited `0` and logged "Backup 01 routines finish time ...
    exit code 0". It wrote `sqlite3_wallos_<ts>.sqlite3.zst.gpg`, its `.sha1`
    and a `latest-sqlite3_wallos` symlink, mode `600`, owned by the app UID (`3143` in that run; the account later moved to `3145`).
- The SHA1 matched the encrypted file. `gpg -d` with the passphrase, then
    `zstd -d`, gave a valid SQLite 3 file.
- A scratch Wallos container (same image and `start.sh`, read-only,
    `cap_drop: ALL`, no network) started on the restored file: it logged
    `Database already exist. Checking for upgrades...`, `/health.php` returned
    `OK`, `PRAGMA integrity_check` returned `ok`, and the marker row was
    intact.

Not yet run on svlnas. Follow
[Wallos backup and restore](../BACKUP.md#wallos-backup-and-restore) to
recover.

## Deployment

<!-- dprint-ignore -->
!!! warning "Owner approval first"
    Merge only after the owner approves or rejects the
    [proposed image exception](#proposed-image-exception) and the
    [db-backup sidecar exception](#db-backup-sidecar-exception).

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
    URLs returned HTTP 200 on 2026-12-20.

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
mise install
```

Then generate the passphrase and fill the other values:

```powershell
Invoke-SopsOp -Mode Generate -File services/wallos/secret.sops.env -Variable DB_ENC_PASSPHRASE=32
Invoke-SopsOp -File services/wallos/secret.sops.env -Variable DOMAINNAME,WALLOS_OIDC_CLIENT_ID,WALLOS_OIDC_CLIENT_SECRET,DB_ENC_PASSPHRASE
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
6. Verify:
    - The Gatus Wallos endpoint is green and the Homepage tile shows.
    - The `dccd-all` backup check lists `wallos-db-backup` as successful.
    - A fresh `.zst.gpg` and its `.sha1` exist:

        ```sh
        ls -l /mnt/vm-pool/apps/services/wallos/backups/db-backup
        ```

    - Squid's `DENIED` lines in Dozzle show any blocked host.

## Upgrades

- The `renovate.json5` rule for `services/wallos/compose.yaml` turns automerge
    off, so every Wallos update is merged by hand after review.
- Every new digest needs a fresh image-gate scan and the 14-day soak. The
    approved `.trivyignore.yaml` entries are pinned to package versions, so a
    new image reports its findings again.
- On every Wallos update, diff the new image's `/etc/nginx/nginx.conf`,
    `/var/www/html/startup.sh` and crontab against the tracked files and the
    5.13.1 crontab fixture. Port relevant upstream changes into `nginx.conf`
    and `start.sh`. Run this on a workstation with Docker, not on svlnas, with
    `NEW` set to the candidate tag:

    ```sh
    NEW=6.2.0
    docker run --rm --entrypoint cat "docker.io/bellamy/wallos:${NEW}" /etc/nginx/nginx.conf | diff - services/wallos/config/wallos/nginx.conf
    docker run --rm --entrypoint cat "docker.io/bellamy/wallos:${NEW}" /var/www/html/startup.sh
    docker run --rm --entrypoint cat "docker.io/bellamy/wallos:${NEW}" /etc/wallos/cronjobs | diff - tests/wallos/fixtures/cronjobs-v5.13.1
    ```

    Before 6.0.1 the crontab is at `/etc/cron.d/cronjobs`. A crontab line the
    scheduler does not support stops the container, so check new schedules
    and commands before merging.

- Wallos 5 to 6 is a major update. v6.0.0 changes data import: an import
    replaces the account's data. Read the release notes, take a fresh backup,
    and restore only into the same or a newer Wallos version; `migrate.php`
    runs on every start.
