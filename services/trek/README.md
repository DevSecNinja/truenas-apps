# TREK

[TREK](https://github.com/liketrek/TREK) is a collaborative travel planner.
**Status, 2026-12-12:** TREK `5.3.0` is ready for merge and deployment
([#948](https://github.com/DevSecNinja/truenas-apps/issues/948), PR #954).
The `trek-candidate` profile is removed from all three services, and registry
key `trek`, the Unbound record `trek.${DOMAINNAME}`, and the Traefik
`trek-frontend` attachment are in place. The first deployment and the remaining
owner and operational checks are [post-merge steps](#post-merge-deployment),
not merge blockers.

## Status History

| Date       | Record                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 2026-11-22 | Pocket ID PR #949 merged at `eafb883`; the operator reported Pocket ID in production with first-admin passkey setup and a post-setup backup (not independently verified). @DevSecNinja accepted the [TREK backup risk](#temporary-backup-risk-exception-2026-11-22).                                                                                                                                                                                          |
| 2026-12-05 | The operator reported Pocket ID live alongside Entra through traefik-forward-auth. The user decided to keep `5.1.4` in this PR and upgrade later; superseded on 2026-12-12.                                                                                                                                                                                                                                                                                   |
| 2026-12-12 | @DevSecNinja: "Image is cleared." (image gate, recorded before the version change). The owner created the dedicated TREK Pocket ID client and stored its credentials through SOPS (`d929d554`).                                                                                                                                                                                                                                                               |
| 2026-12-12 | The user chose `5.3.0` over `5.2.2` after a scan ([adopted release](#adopted-release-530-2026-12-12)), asked to activate TREK in this PR and make it mergeable, and stated "No need to test sign in." Live sign-in checks are optional post-deploy checks.                                                                                                                                                                                                    |
| 2026-12-13 | @DevSecNinja reported that the official iOS app connected without a header secret or client certificate and asked for an outer gate, with exceptions only by personal approval. `trek-rtr` moved behind Forward Auth; the mobile app is blocked pending the [owner's decision](#mobile-app-access); `trek-mcp-rtr` was added for [OpenClaw](#openclaw-mcp-router). Desktop MCP clients are refused until the owner chooses an [option](#desktop-mcp-clients). |

## Why

Keep trip planning and uploaded travel documents on TrueNAS, behind Traefik
Forward Auth as the outer gate with TREK's native Pocket ID OIDC inside it.

## Compose Files

- `services/trek/compose.yaml`: init, app, and backup.
- `services/trek/config/backup.sh`: fail-closed backup verifier.
- `services/traefik/compose.yaml`: joins the external `trek-frontend` network.
- `services/adguard/config/unbound/conf.d/a-records.conf`: `trek.${DOMAINNAME}` A record to `${IP_SVLNAS}`.

## Access

TREK settings as configured in Compose:

| Setting                      | Value                                                                                                                                 |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| Application                  | `https://trek.${DOMAINNAME}`                                                                                                          |
| Issuer / discovery           | `https://id.${DOMAINNAME}` / `https://id.${DOMAINNAME}/.well-known/openid-configuration`                                              |
| Exact callback               | `https://trek.${DOMAINNAME}/api/auth/oidc/callback`                                                                                   |
| Client                       | Dedicated confidential client named **TREK**; public client disabled; no HTTP or wildcard redirects                                   |
| TREK scopes / username claim | `openid email profile` / `preferred_username`                                                                                         |
| Authentication               | `OIDC_ONLY=true`; native TREK sessions; no inferred admin-group mapping                                                               |
| Proxy                        | HTTPS, `chain-auth-trek@file` (rate limit, shared headers with TREK's own CSP, Forward Auth); OpenClaw's MCP path uses `trek-mcp-rtr` |

The [svlnas TFA template at `a22c8a3f`](https://github.com/DevSecNinja/truenas-apps/blob/a22c8a3fac0d611c4dd3a5a8f948d2b5a69014c2/services/traefik-forward-auth/config/config.yaml)
offers Entra and Pocket in default portal `main`;
[svlazext remains Entra-only](https://github.com/DevSecNinja/truenas-apps/blob/a22c8a3fac0d611c4dd3a5a8f948d2b5a69014c2/services/traefik-forward-auth/config/config.svlazext.yaml).
These are separate confidential clients:

| Consumer             | Credentials                                       | Exact callback                                      |
| -------------------- | ------------------------------------------------- | --------------------------------------------------- |
| TREK native OIDC     | `OIDC_CLIENT_ID` / `OIDC_CLIENT_SECRET`           | `https://trek.${DOMAINNAME}/api/auth/oidc/callback` |
| Traefik Forward Auth | `POCKET_ID_CLIENT_ID` / `POCKET_ID_CLIENT_SECRET` | `https://auth.${DOMAINNAME}/oauth2/callback`        |

Do not reuse the TFA client: Forward Auth does not establish a native TREK
identity. Since 2026-12-13, under the
[outer-gate policy](../ARCHITECTURE.md#outer-gate-policy), `trek-rtr` covers the
whole host with `chain-auth-trek@file`: `middlewares-rate-limit`,
`middlewares-trek-secure-headers`, and `middlewares-forward-auth`. TREK keeps
`OIDC_ONLY=true` and its own Pocket ID sign-in inside that gate, so users sign
in twice: Forward Auth first, then TREK's Pocket ID login, which is usually
quick with an active Pocket ID session. This supersedes the 2026-12-12 guidance
to keep `chain-no-auth-trek@file` on the public router; that chain now serves
only [`trek-mcp-rtr`](#openclaw-mcp-router).
`middlewares-trek-secure-headers` keeps the shared HSTS, frame, sniffing,
referrer and permissions headers but does not replace TREK's own CSP. The shared
`connect-src 'self'` would block the tile, geocoding, routing and weather hosts
listed in TREK's helmet policy, so maps would not load.

Per the upstream [v5 wiki](https://github.com/liketrek/TREK/wiki), **the first SSO user becomes administrator**.
Restrict client assignment to that bootstrap user before first login. Choose TREK's invitation/SSO
auto-provisioning policy before widening assignment; authentication is not trip authorization.

Restricting the Pocket ID client does not protect bootstrap on its own. Through
`5.2.2`, TREK accepted an anonymous `POST /api/auth/register` while the database
had no users, and that first registrant became administrator even with `OIDC_ONLY=true`
([`auth.service.ts` at 5.1.4](https://github.com/liketrek/TREK/blob/v5.1.4/server/src/nest/auth/auth.service.ts#L441-L482));
invitations also skipped the registration policy. `5.3.0` fixes this
([GHSA-g6cr-f6rq-3vcv](https://github.com/liketrek/TREK/security/advisories/GHSA-g6cr-f6rq-3vcv)).
The higher-priority `trek-register-deny` router stays as defence in depth: it
returns `403` for any case or trailing-slash variant of that path, so native
password and invitation registration is unavailable; SSO users are provisioned
through the OIDC callback instead. Verify the denial through the real Traefik
route against the empty database during [post-merge deployment](#post-merge-deployment).

### Mobile App Access

**Pending exception request, not approved.** As of 2026-12-13, Forward Auth
blocks the official mobile app (fail closed) until @DevSecNinja decides. The
request is `trek-mobile-app` under `requests` in
`services/traefik/outer-gate-exceptions.yaml`.

Findings from upstream first-party sources at tag `v5.3.0` (commit
`b97d3b49042e5c031209817565166ecee6ff2e6d`; upstream moved from
`mauriceboe/TREK` to `liketrek/TREK`):

- **App type:** the iOS and Android app "TREK Travel Planner" is a Capacitor
    wrapper that loads the server's web UI in a WebView
    ([Native-Apps.md](https://github.com/liketrek/TREK/blob/v5.3.0/wiki/Native-Apps.md)).
- **Header secret:** not possible. "Behind a sign-in proxy" states that header
    or service-token rules without a sign-in page cannot work: "The app cannot
    add headers to the requests the TREK interface makes." The Karakeep and
    Dawarich header-secret pattern does not apply.
- **Client certificate:** supported through a per-device `.p12` imported into
    the app ("Client certificates (mTLS)"). The app does not use
    system-installed certificates.
- **SSO:** sign-in runs in the system browser (Safari or Custom Tabs), starting
    at `${server}/api/auth/native/start`. TREK binds the `trek_oidc_state` state
    cookie and the exchange to the browser on the `APP_URL` host and derives the
    redirect URI from `APP_URL`
    ([`oidc.controller.ts`](https://github.com/liketrek/TREK/blob/v5.3.0/server/src/nest/oidc/oidc.controller.ts)).
    A separate mobile hostname would fail with `invalid_state`, so the dedicated
    mobile hostname used for Immich and OpenClaw does not work for TREK.
- **In-app proxy sign-in:** the app has a "Sign in to …" mode for proxies with
    a sign-in page, but only the sign-in host seen during the address check
    opens inside the app. Other hosts, such as the identity providers behind the
    Forward Auth provider chooser, open in the system browser, and passkeys do
    not work in embedded WebViews. Untested; likely does not work with this
    Forward Auth setup.

Options for the owner:

| Option                             | Change                                                                                                                                | Notes                                                                                                                                                                  |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A. mTLS on the whole TREK host     | Traefik TLS option with `clientAuth.caFiles` from the owner's own CA and `RequireAndVerifyClientCert`; a per-device `.p12` in the app | A recognised outer gate, so no exception is needed, but a design change: it replaces Forward Auth on that host, and every browser and device needs its own certificate |
| B. In-app proxy sign-in            | Try the app's "Sign in to …" mode against Forward Auth                                                                                | Untested; likely fails for the reasons above                                                                                                                           |
| C. Exception without an outer gate | Remove the outer gate for the app                                                                                                     | Means reopening the whole TREK host, because a separate hostname breaks SSO. Not recommended                                                                           |

Only the owner can approve an exception. Once the owner picks an option, the
request is removed and any resulting route without an outer gate is recorded
under `exceptions` per the
[outer-gate policy](../ARCHITECTURE.md#outer-gate-policy). Until then the app
stays blocked and browsers remain the supported client.

### OpenClaw MCP Router

`trek-mcp-rtr` is a machine path for the OpenClaw-to-TREK read-only MCP
integration in open PR #1276, which pins `trek.${DOMAINNAME}` to Traefik's
`openclaw-frontend` address `172.30.100.30` with `extra_hosts`.

| Setting      | Value                                                                                                                                                                            |
| ------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Router       | Priority `100`, `chain-no-auth-trek@file` (rate limit and TREK headers), access logs off                                                                                         |
| Source       | ``ClientIP(`172.30.100.26/31`)``: OpenClaw's dynamic range on `openclaw-frontend` (`172.30.100.24/29`, `ip_range` `.24/30`, gateway `.25`); Traefik's static `.30` is outside it |
| MCP          | `/mcp` or `/mcp/...` with `GET`, `POST`, or `DELETE`                                                                                                                             |
| OAuth client | `POST` to `/oauth/register`, `/oauth/token`, or `/oauth/revoke`                                                                                                                  |
| Discovery    | `GET` under `/.well-known/oauth-`                                                                                                                                                |

- Every other request from OpenClaw, and every request from any other source,
    falls through to `trek-rtr` and Forward Auth.
- The browser consent step (`/oauth/authorize`, then the SPA's
    `/oauth/consent`, then `/api/oauth/authorize`) stays behind Forward Auth.
    With PR #1276, `mcp login trek` opens the consent URL in the browser, which
    passes Forward Auth first.
- `ClientIP` matches the TCP source address, not `X-Forwarded-For`.
- Any future container on `openclaw-frontend` would share that source range.
- The route has no outer gate and is recorded as `pending-owner-review` in
    `services/traefik/outer-gate-exceptions.yaml`. It is one of the 14 routes
    in the checker's 2026-12-13 `PENDING_BASELINE`, so it may stay pending;
    a new TREK route without an outer gate would need the owner's approval.
    Compensating controls: the
    source range, exact paths and methods, TREK OAuth bearer tokens with user
    consent and read-only scopes, rate limiting, and TREK security headers. It
    is not approved.

### Desktop MCP Clients

**Pending exception request, not approved.** The request is
`trek-desktop-mcp-clients` under `requests` in
`services/traefik/outer-gate-exceptions.yaml`.

Desktop MCP clients, such as an MCP client in a desktop app on the owner's
workstation, use TREK's OAuth flow from a workstation. With this change, their
`/mcp`, `/oauth/token`, `/oauth/register`, and `/.well-known/oauth-*` requests
come from outside OpenClaw's range, reach `trek-rtr`, and are refused: a
bearer-token client cannot complete Forward Auth. Only the browser consent step
works. Merging this change without an approved option disconnects desktop MCP
clients from TREK until the owner chooses one.

Options for the owner:

| Option                                | Notes                                                                                                                                                                                                                                                                                                     |
| ------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A. Source address allowlist           | One workstation address reservation or a dedicated network, on the machine paths only. An address is a compensating control, not an outer gate, so this needs an approved exception                                                                                                                       |
| B. Header secret on the machine paths | Works only if the client sends a configured header on every MCP, OAuth, and discovery request. Support is unknown and not verified. Would be a recognised outer gate if every alternative of the rule requires the header and its value is encrypted in every `secret*.sops.env` file in `services/trek/` |
| C. Client certificate (mTLS)          | Works only if the client supports one. Support is unknown. A separate hostname may conflict with TREK's OAuth issuer and resource, which are bound to the TREK host (`APP_URL`)                                                                                                                           |
| D. No desktop access                  | Only the source-restricted OpenClaw path stays open                                                                                                                                                                                                                                                       |

Nothing is approved. Only the owner chooses; the same registry rules as for the
[mobile app](#mobile-app-access) apply.

### Calendar Feed Subscriptions

**Pending exception request, not approved.** The request is
`trek-calendar-feeds` under `requests` in
`services/traefik/outer-gate-exceptions.yaml`.

Findings from upstream at tag `v5.3.0`:

- **Routes** ([`feeds.controller.ts`](https://github.com/liketrek/TREK/blob/v5.3.0/server/src/nest/feeds/feeds.controller.ts)):
    anonymous `GET /api/feed/trip/<token>.ics` (one trip) and
    `GET /api/feed/user/<token>.ics` (every trip the user can open, from 90 days
    ago), with an optional `?days=0` query. Feed URLs are built from `APP_URL`.
    Calendar apps re-read them hourly (`REFRESH-INTERVAL PT1H`).
- **Token:** a random UUID v4 stored per trip or per user
    ([`feeds.service.ts`](https://github.com/liketrek/TREK/blob/v5.3.0/server/src/nest/feeds/feeds.service.ts)).
    It is the only credential. Signed-in users can rotate or disable it in the
    web interface (`/api/trips/:tripId/feed/token` needs `share_manage`;
    `/api/feed/user/token`).
- **Contents:** the subscription feeds include bookings with their
    confirmation numbers and notes, plus the trip description and day notes
    ([`calendar.service.ts`](https://github.com/liketrek/TREK/blob/v5.3.0/server/src/nest/calendar/calendar.service.ts)
    `TripCalendarOptions`: `includeReservations` is on unless set to false,
    and the feed routes never set it). Anyone with the URL can read them.

Impact of this change: Forward Auth now covers these paths and a calendar app
cannot complete it, so subscriptions stop updating once this merges, even on
the LAN or VPN. Cloud calendar services, which fetch from their own servers,
could never reach the internal-only hostname; only on-device calendar apps on
the LAN or VPN were affected.

Options for the owner:

- **A. Narrow feed router (needs the owner's approved exception):** a
    `trek-feed-rtr` with:
    - rule ``Host(`trek.${DOMAINNAME}`) && Method(`GET`) && PathRegexp(`^/api/feed/(trip|user)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.ics$`)``;
    - middlewares `chain-no-auth-mobile@file` (source allowlist,
        identity-header stripping, rate limiting, and secure headers);
    - access logs off, because the token is in the URL.

    The shared `mobile-ipallowlist` also admits a non-home subnet today, so
    anyone on that network holding a feed URL could read the feed. A
    TREK-specific allowlist limited to the home and VPN ranges would be
    narrower. TREK's own headers chain differs from the shared one, which does
    not matter for ICS. The route cannot be recorded without the owner's
    approval, because new routes cannot be pending in the registry.
- **B. No subscriptions:** accept that subscriptions stop working and use the
    one-time ICS download in the signed-in web interface.

This section makes no recommendation; the owner decides.

## Architecture

```mermaid
flowchart TD
    Init["trek-init: validate secrets; prepare data"] -->|completed successfully| App["trek: native OIDC + SQLite"]
    App -->|healthy| Backup["trek-db-backup: one-shot + verification"]
```

### Services

| Service          | Image                                 | Isolation                                                                                                                                                    |
| ---------------- | ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `trek`           | `docker.io/mauriceboe/trek:5.3.0`     | Direct non-root Node with dumb-init; bypasses root-only chown/gosu startup; read-only root, no capabilities, private `/tmp`                                  |
| `trek-db-backup` | `docker.io/nfrastack/db-backup:4.9.2` | No network; read-only source; writable-root s6 risk conditionally [accepted until 2026-12-22](#temporary-backup-risk-exception-2026-11-22); owner review due |
| `trek-init`      | `docker.io/library/busybox:1.38.0`    | Root one-shot; no network; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`                                                                                            |

All three have no Compose profile, so `dccd.sh` deploys them normally once
the `trek` Custom App exists.
They share `tz.env`, `no-new-privileges=true`, and PID limit `100`.
Memory: init `64m`, app `${MEM_LIMIT:-1024m}`, backup `${BACKUP_MEM_LIMIT:-512m}`.
Init recursively chowns `./data/app` and `./data/uploads` under `/data` to the
[dedicated PUID/PGID](../INFRASTRUCTURE.md#trek-identity), applies `u=rwX,g=,o=`,
and sets `/data` to `0700`; never `./config`. The app uses direct `user:`, not PUID/PGID variables.
Backup pre-init verifies image-local `trekbackup` with the same identity; s6 manages output ownership.
Its writable root and added `CHOWN`, `FOWNER`, `DAC_OVERRIDE`, `SETUID`, `SETGID`, and `KILL`
are covered only by the [scoped backup exception](#temporary-backup-risk-exception-2026-11-22)
until **2026-12-22**; no broader privilege approval is granted.

Only the app joins `trek-frontend`; no host port is published. Readiness is `/api/health/ready`
on container port `3000`. Shared Traefik joins `trek-frontend` as an external network.
`TREK_SERVICES: "off"` prevents automatic hosted-map enrollment, not egress.
No community-sharing consent or add-on enablement is granted.

### Proxy Health and Log Privacy

- `trek-rtr` uses `chain-auth-trek@file` (Forward Auth outer gate);
    `chain-no-auth-trek@file` serves only the source-restricted
    [`trek-mcp-rtr`](#openclaw-mcp-router).
- `trek-monitor` matches only ``Host(`trek.${DOMAINNAME}`)`` and
    ``Path(`/api/health/ready`)`` on `monitoring`, with `chain-no-auth@file`.
    Gatus uses `http://172.30.100.6:8444/api/health/ready`, the
    `Host: trek.${DOMAINNAME}` header, and `client.ignore-redirect=true`.
    The existing entrypoint-level `monitoring-ipallowlist@file` restricts sources
    to `172.30.100.0/29`; port `8444` remains unpublished.
- `trek-rtr` and `trek-mcp-rtr` set `observability.accesslogs=false`. Shared Traefik logs
    `400-599` responses with query strings, and Alloy forwards those logs without
    redaction. Rejected OIDC callbacks or invitations could otherwise expose
    `code` or `token`; app-level redaction cannot protect proxy logs.
- Only TREK's two HTTPS app routers lose those proxy access diagnostics; other routers
    and shared logging are unchanged. The monitoring entrypoint already disables
    access logs.
- The `trek` container uses `logging: driver: none`, like Pocket ID. The
    November 22 review of `5.1.4` found that at `LOG_LEVEL=info` TREK logs a
    rate-limited request's full path, including a still-valid
    `/api/auth/invite/:token`, and Alloy exports container logs without
    redaction. The `5.2` and `5.3` release notes mention no fix, and the
    behaviour was not re-reviewed on `5.3.0`. Disabling Traefik access logs
    cannot prevent that application leak.
    The cost is no `docker logs` output or Grafana Cloud application logs for TREK;
    diagnose with the health check, Gatus, and records TREK keeps under `./data/app`,
    which stay local. Re-enable only after upstream path-token redaction is verified.

Native TREK OIDC sign-in was not live-tested before merge (user decision
2026-12-12); the logging change is not a claim of blanket log privacy.

#### December 13 Outer-Gate Fixture

**Recorded 2026-12-13 synthetic results; not production acceptance.**
Official `docker.io/library/traefik:v3.7.19` (not the pinned DHI image) on
Podman used a file-provider translation of the actual TREK labels plus the
repository's `middlewares.yml` and `middlewares-chains.yml`. A stub backend
stood in for TREK, and a stub Forward Auth service returned `302` to an auth URL
unless a test session header was present. Networks mirrored `openclaw-frontend`
(`172.30.100.24/29`, Traefik `.30`) and the Gatus network (`172.30.100.0/29`,
Traefik `.6`). All 28 probes passed.

| Source                                 | Results                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| -------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| LAN client                             | `GET /` → `302` (auth); with the test session → `200` from the stub backend. App probe `GET /api/health/features` → `302` with and without an arbitrary header. `POST /api/auth/native/exchange` → `302`. `POST /mcp`, discovery, and `POST /oauth/token` → `302`. `POST /api/auth/register` → `403` even after Forward Auth; `GET /API/Auth/Register/` → `403`. `POST /mcp` with spoofed `X-Forwarded-For` and `X-Real-Ip` of OpenClaw → `302` |
| OpenClaw source `.26`                  | `POST`, `GET`, and `DELETE /mcp`, `GET /.well-known/oauth-protected-resource/mcp`, `GET /.well-known/oauth-authorization-server`, and `POST` to `/oauth/register`, `/oauth/token`, and `/oauth/revoke` → `200`. `GET /oauth/authorize` → `302`. `PUT /mcp`, `POST /mcpx`, `GET /oauth/token`, and `GET /api/trips` → `302`                                                                                                                      |
| Other `openclaw-frontend` source `.28` | `POST /mcp` → `302`                                                                                                                                                                                                                                                                                                                                                                                                                             |
| Monitoring                             | Gatus source → `200` on `/api/health/ready`; LAN source → `403`                                                                                                                                                                                                                                                                                                                                                                                 |

Not tested: real TREK, real Traefik Forward Auth or Pocket ID, the real iOS app,
the Docker provider, production TLS, and the DHI Traefik image. The BATS suites
`tests/outer-gate` (6 tests) and `tests/trek/integration/compose.bats` passed in WSL.

#### November 22 Proxy Fixture

**Recorded 2026-11-22 synthetic results; not production acceptance.**
Official Traefik `3.7.10` (not the pinned DHI image) used a file-provider
translation of the actual TREK labels and exact shared chain, rate limit,
headers, and IP allowlist, against actual TREK `5.1.4` with synthetic data only.

- Monitoring: Gatus-subnet readiness `200`, private path `404`, non-Gatus source `403`.
- TREK OIDC exchange rejection `400`; rate limiting returned `429` for 139 of 200 requests.
- Public callback `code` and invitation markers were absent from access logs;
    an access-log-enabled control router's `401` marker was present.

No host ports were published. This fixture does not validate the full Docker
provider, production TLS, or a real identity provider; it is historical `5.1.4` evidence.

### State

| Host path             | Container path                         | Recovery role                                       |
| --------------------- | -------------------------------------- | --------------------------------------------------- |
| `./backups/db-backup` | `/backup`                              | Encrypted SQLite artifacts and SHA1 sidecars        |
| `./config`            | `/trek-config:ro`                      | Git-tracked backup wrapper                          |
| `./data/app`          | `/app/data`; `/trek-data:ro` in backup | `travel.db`, WAL/SHM, persisted encryption/JWT keys |
| `./data/uploads`      | `/app/uploads`                         | Travel documents, absent from the database dump     |

Registry key `trek` declares the `svc-app-trek` account and the
`vm-pool/apps/services/trek` dataset; `truenas-prep-app.sh` provisions them
during [post-merge deployment](#post-merge-deployment). Recover the database,
original keys, and uploads as one coordinated set.

## Secrets

Status is from the owner's handoff; no secrets were read or decrypted for this documentation.

| Variable             | Purpose / handoff status                                                                                   |
| -------------------- | ---------------------------------------------------------------------------------------------------------- |
| `DB_ENC_PASSPHRASE`  | Existing independent 36-byte random hex value; preserve the GPG backup passphrase                          |
| `DOMAINNAME`         | Existing deployment domain; preserve                                                                       |
| `ENCRYPTION_KEY`     | Existing independent 32-byte value encoded as 64 hex characters; preserve                                  |
| `OIDC_CLIENT_ID`     | Dedicated confidential Pocket ID client **TREK**, created by the owner on 2026-12-12; stored in `d929d554` |
| `OIDC_CLIENT_SECRET` | Secret for that client, created by the owner on 2026-12-12; stored through SOPS in `d929d554`              |

Init rejects missing, empty, `GENERATE`, or `CHANGE_ME` values and malformed `ENCRYPTION_KEY`.
It does not load `.env`; it receives only the interpolated `DOMAINNAME`, `ENCRYPTION_KEY`,
`DB_ENC_PASSPHRASE`, `OIDC_CLIENT_ID`, and `OIDC_CLIENT_SECRET` values that Compose passes
to the app and backup, plus shared `tz.env`. A value exported in the operator's shell overrides
`.env` during interpolation, so init checks it exactly as the app receives it and rejects a
shell-exported placeholder too. Unrelated keys such as JWT material are not visible to init.
Backup loads only shared timezone via `env_file`; explicit `DEFAULT_ENCRYPT_PASSPHRASE`
receives `DB_ENC_PASSPHRASE`. It does not inherit `.env`, raw `DB_ENC_PASSPHRASE`, domain,
OIDC secrets, or application/JWT keys as environment variables. Its source mount still contains
persisted key files; environment minimization is not file isolation.

## First-Run Setup

### Post-Merge Deployment

Run these steps on `svlnas` after PR #954 merges, with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).
Without a Compose profile, raw Compose or generic dccd outside TrueNAS mode
would start TREK before its dataset exists; use only the sequence below.

Between merge and rollout, the scheduled DCCD cron job (forced, `-f`) pulls the
merge and redeploys Traefik, which now references the external `trek-frontend`
network. That network exists only after the TREK Custom App starts. DCCD skips
the not-yet-created TREK app and records a Traefik deploy failure ("declared as
external, but could not be found") without stopping other apps. Compose aborts
before recreating Traefik, and the running Traefik keeps serving. To avoid
repeated failure alerts, either pause the scheduled DCCD job before merging and
resume it after step 4 (`dccd-all`), or run steps 1-4 promptly after merging.
This is an operational choice, not a merge blocker.

1. Pull and decrypt, limited to TREK:

    ```sh
    dccd-app trek
    ```

    Expected: dccd reports that the TrueNAS app config directory for `trek` is
    missing and skips deployment. Do not run `dccd-all` first: Traefik now
    references the external `trek-frontend` network, which does not exist
    until the Custom App starts.

2. Provision the registry-declared `svc-app-trek` account/group and the
    `vm-pool/apps/services/trek` dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh trek
    ```

    Before step 3, confirm in Pocket ID that the TREK client's allowed group
    contains **only** the bootstrap administrator. Step 3 starts TREK, and a
    scheduled DCCD run can expose it through Traefik at any time after that; the
    first SSO user becomes TREK administrator.

3. In the TrueNAS UI, create a Custom App named **`trek`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/trek/compose.yaml
    services: {}
    ```

    Confirm `trek-init` completed, `trek` is healthy, and the `trek-frontend`
    network exists. The first `trek-db-backup` run is a pre-SSO baseline only.

4. Deploy all apps so Traefik joins `trek-frontend`:

    ```sh
    dccd-all
    ```

    Before anyone signs in, while the database has no users, send an anonymous
    `POST /api/auth/register` to `https://trek.${DOMAINNAME}` and expect `403`
    from `trek-register-deny`. See the
    [December 12 synthetic evidence](#december-12-530-upgrade-synthetic).

5. First run in TREK:
    - Re-check that the TREK client's allowed group in Pocket ID still contains
        only the bootstrap administrator (set before step 3). The first SSO sign-in
        at `https://trek.${DOMAINNAME}` must be that user; it becomes TREK administrator.
    - Set the invitation, SSO auto-provisioning, and add-on (Journeys, Places)
        policy before widening the allowed group. Keep `TREK_SERVICES: "off"`.
    - Optional: in Pocket ID, set the TREK client's back-channel logout URL to
        `https://trek.${DOMAINNAME}/api/auth/oidc/backchannel-logout` so a Pocket ID
        sign-out ends TREK sessions. No Compose or environment change is needed.
        This was not live-tested.
    - Optional: check permitted sign-in, denial of a Pocket ID user outside the
        allowed group, private-trip isolation, and logout. This is not a merge or
        deployment blocker (user decision 2026-12-12).

6. After setup, take a fresh post-setup backup:

    ```sh
    dccd-all
    ```

    Require a new job `01` zero-exit receipt (`Backup 01`), the wrapper
    verification success message, and a new encrypted dump/SHA1 pair created
    **after setup**. Then verify recovery from that point per
    [TREK coverage and restore](../BACKUP.md#trek-coverage-and-restore):
    administrator, users, trips, original keys, and uploads.

7. @DevSecNinja reviews the [TREK backup exception](#temporary-backup-risk-exception-2026-11-22)
    **by 2026-12-22**. The exception has no automatic renewal. Deploying after
    2026-12-22 without the owner renewing or replacing it runs the backup job
    outside an accepted exception. The adopted `5.3.0` app image also triggers
    the exception's immediate-review clause, because the job now backs up a
    `5.3.0` database.

### Post-Merge Checks

These items are tracked after merge; none blocks merging PR #954.

| Item                               | Owner / timing                           | Notes                                                                                                 |
| ---------------------------------- | ---------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Backup exception review            | @DevSecNinja, by 2026-12-22              | Immediate review also due for the `5.3.0` image change; see step 7                                    |
| Empty-database registration denial | Done synthetically; host check in step 4 | App returned `403` in the December 12 synthetic run; step 4 also checks the Traefik route on the host |
| Target-host coordinated recovery   | Operator, step 6                         | Database, original keys, and uploads from one post-setup recovery point                               |
| Real-container retention drill     | Done synthetically; optional on host     | Real `4.9.2` job removed only the 49-hour pair in the December 12 synthetic run                       |
| Post-setup backup                  | Operator, step 6                         | New job `01` receipt and encrypted pair created after setup                                           |
| Live sign-in, denial, and logout   | Optional                                 | Not required (user decision 2026-12-12)                                                               |

Pocket ID's separate backup exception (**2026-12-21**) covers Pocket ID only.
Do not rotate `ENCRYPTION_KEY` or `DB_ENC_PASSPHRASE`.

### Outer-Gate Rollout (2026-12-13)

TREK is already deployed on `svlnas`. After the outer-gate change merges, run
this on `svlnas` with the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh`
sourced. The PR #954 steps above are unchanged.

Merging this change without an approved option disconnects desktop MCP clients
from TREK until the owner chooses one; see
[Desktop MCP Clients](#desktop-mcp-clients). The mobile app is also blocked
until the owner decides on [Mobile App Access](#mobile-app-access), and calendar
subscriptions stop updating until the owner decides on
[Calendar Feed Subscriptions](#calendar-feed-subscriptions).

1. Deploy all apps:

    ```sh
    dccd-all
    ```

    Traefik hot-reloads the file rules, and Compose recreates the `trek`
    container with the new labels.

2. Verify:
    - A browser at `https://trek.${DOMAINNAME}` gets the Forward Auth provider
        chooser first, then TREK's Pocket ID sign-in.
    - The iOS app is refused; it reports that a sign-in page protects the
        server. See [Mobile App Access](#mobile-app-access).
    - Desktop MCP clients are refused unless the owner has approved an option.
    - An anonymous `POST /api/auth/register` still returns `403`.

No new secret is needed: TREK has no header secret.

## Backup

Deployment-triggered GPG/ZSTD binary SQLite + SHA1, retained 48 hours by the wrapper; no autonomous nightly timer.
Verification requires exactly one new nonempty pair, no extra new files, checksum/decrypt/decompress
success, `quick_check=ok`, and `users`/`trips`. New files are paths absent from a pre-dump
inventory of `/backup`, so retained files with future timestamps are never selected.
Before the dump, the wrapper refuses to run unless the current local timestamp is newer
than every retained `sqlite3_travel_<YYYYMMDD-HHMMSS>` name. v4 moves a new pair over any
same-named file, so a clock or DST rollback fails closed (for example during the repeated
autumn DST hour) instead of replacing a verified backup with an unverified one.
Right after the pre-dump inventory, the wrapper deletes any pre-existing `sqlite3_travel_*`
file that is not an encrypted dump (`sqlite3_travel_*.sqlite3.zst.gpg`) or its `.sha1` sidecar,
such as a plaintext `.sqlite3` or `.sqlite3.zst` left by an earlier run whose failure cleanup
could not delete it, and logs "removed leftover unencrypted output". If that deletion fails, the
run fails before dumping. Any other unexpected pre-existing file in `/backup` makes the run refuse
to dump until an operator inspects and removes it. A run never succeeds beside a leftover plaintext dump.
If a run fails at any stage, including an early dump or discovery failure, a bounded scan
deletes any new output that is not an encrypted dump or its SHA1 sidecar; older retained
backups are never touched and the original failure status is preserved.
Retention is wrapper-owned: `DEFAULT_CLEANUP_TIME` is unset, disabling v4's pre-verification cleanup.
Only after the new pair passes every check does a bounded `prune` stage delete expired
`sqlite3_travel_YYYYMMDD-HHMMSS.sqlite3.zst.gpg(.sha1)` files, never the new pair. A dump and its
SHA1 sidecar expire as a pair: both are deleted only when both are older than 2880 minutes
(48 hours), and both are kept if either is still inside the window. An expired file whose partner
no longer exists is deleted. A failed verification leaves retained pairs untouched; a failed
retention scan fails the run without deleting anything.
After verification succeeds, the wrapper deletes the decrypted verification copy (`restored.sqlite3`)
and its private GnuPG home before printing the success message; if that deletion fails, the run fails.
If exit cleanup of scratch fails after an otherwise successful run, the run also exits nonzero;
an earlier failure status is preserved.
The sidecar must contain one lowercase SHA1 record naming the selected dump
(two spaces for text mode, or space plus `*` for binary mode). Verification hashes
that selected dump directly with `sha1sum --`; it never follows a manifest path
to another, possibly older file.
All inventory/dump/discovery/checksum/decrypt/decompress/integrity/schema/prune stages share one
70-second budget: each runs under `timeout --signal=TERM --kill-after=10s <remaining>s`, and the
run fails once the budget is spent. The failure-cleanup scan reserves another 30 seconds
(20-second timeout plus 10-second KILL grace). The worst case (about 110 seconds) fits inside
the default 120-second DCCD backup check (`WAIT_TIMEOUT`).
Pipeline `pipefail`, private `umask 077` scratch, and exit cleanup remain; only upstream
invocation uses `umask 022` for root-created scratch compatibility. Table presence is not
a row-level restore drill. [Recovery](../BACKUP.md#trek-coverage-and-restore)
also requires original keys and uploads.

**Database size:** the backup sidecar's `/tmp` is an in-memory tmpfs that counts against
`BACKUP_MEM_LIMIT` (default `512m`). During the dump, v4 writes its temporary SQLite copy and
compressed file under `/tmp`; during verification the wrapper writes the full uncompressed
restored database there. Keep `travel.db` under about 200 MiB at the default limit. For a larger
database, raise `BACKUP_MEM_LIMIT` to at least 2.5 times the database size plus 100 MiB.
Exceeding the limit fails the run (OOM kill or write error), and DCCD reports the failed backup;
an unverified backup is never reported as successful.

### Live Linux Backup and Recovery Evidence

#### December 12 5.3.0 Upgrade (synthetic)

**Recorded 2026-12-12, synthetic data only, not production approval.** Rootless Podman 5.8.6
(linux/amd64) with Docker Compose 5.5.1 against the Podman socket, on a disposable copy of
this PR's tree with synthetic secrets, an override renaming every container and network to a
test prefix, internal-only networks, and no published ports. Traefik and Pocket ID OIDC were
not exercised; API calls went to the app container directly.

| Check                | Result                                                                                                                                                                                                                                                   |
| -------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Image identity       | `5.1.4` index `991ff5aa…` → amd64 manifest `d0ece755…` → config `0b71074b…`; `5.3.0` index `f65ad939…` → amd64 manifest `f2069276…` → config `5a5a9738…`; each config matched the running container's image ID                                           |
| Populated upgrade    | Seeded `5.1.4` (users, one private trip, one upload) → `5.3.0` healthy in about 21 seconds without manual repair; 554 → 621 schema objects, additions only; users/trips/files 3/1/1 before and after                                                     |
| Access after upgrade | Owner trip `200`, nonmember `404`, anonymous `401`; pre-upgrade session `/api/auth/me` `200`; upload served to the owner with an identical hash, nonmember `404`, anonymous `401`; `.encryption_key` and `.jwt_secret` contents unchanged                |
| Registration denial  | Empty `5.3.0` database with `OIDC_ONLY=true`: `POST /api/auth/register`, `/api/auth/register/` and `/API/Auth/Register` each returned `403` ("Password registration is disabled"), no session cookie, zero users afterwards (app-level, without Traefik) |
| Backup               | Real `4.9.2` job `01` with this PR's wrapper exited `0` while TREK ran: one new GPG/ZSTD dump plus SHA1, `3134:3134`, mode `0600`; one start, one `Backup 01` zero-exit receipt, one wrapper success message; passphrase absent from logs                |
| Restore              | Checksum, decrypt (wrong passphrase rejected), decompress, `integrity_check` ok, zero foreign-key violations, 621 schema objects; fresh `5.3.0` instance on the restored database plus original keys and uploads passed the same access checks           |
| Retention drill      | Planted 49-hour and 47-hour pairs plus two aged non-matching decoys, reran the job (exit `0`): only the 49-hour pair was removed                                                                                                                         |
| Hardening            | UID/GID `3134`, `CapEff`/`CapPrm`/`CapBnd` `0`, `NoNewPrivs` `1`, root write denied, `/tmp` writable tmpfs, memory 1 GiB, PID limit `100`, logging driver `none`, no port bindings                                                                       |
| Cleanup              | Seven test containers and three test networks removed; name and label queries empty                                                                                                                                                                      |

Deviations: health was polled with `podman healthcheck run` because the machine has no
systemd; `5.1.4` auto-creates an `admin` user on first boot, so the seeded owner was a
regular user; the restore did not copy `.trek-install-id`. This is not production TrueNAS,
ZFS/ACL, changing-upload, Traefik, or live OIDC coverage.

#### November 22 Wrapper Fix (5.1.4)

The **2026-11-22 review fix** was exercised against live synthetic TREK `5.1.4`
using the same pinned AMD64 backup image and original `/init`. The tightened
selected-dump checksum verifier passed real GPG/ZSTD/SHA1, SQLite integrity,
and schema checks; the one-shot exited `0` with one encrypted pair.
This targeted wrapper compatibility check did not repeat the full recovery
and retention drill below or extend the backup exception.

#### November 21 Candidate (5.1.4)

**Recorded 2026-11-21 against superseded `5.1.4`; not production approval.** Rootless Podman 5.8.6 /
Compose 5.5.1 on Linux AMD64 pulled the exact official artifact with verified config digest.
Synthetic secrets, owned Linux named volumes with child bind paths, no ports, no-egress networks.

| Check                   | Recorded result                                                                                                                                                                                                                                                              |
| ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Real upgrade            | Populated `5.1.0` → `5.1.4`, healthy without manual DB repair; 550 → 554 SQL objects, only two tables/two autoindexes added; geography data also changed                                                                                                                     |
| Migration choices       | Deleted legacy chat text cleared, live text retained; existing journeys/collections off preserved                                                                                                                                                                            |
| Live backup             | Original `4.9.2` `/init` plus unchanged wrapper exited `0`; writer completed 417 transactions, coherent snapshot revision `211`; source database/WAL/SHM readable at `RW=false`, write denied                                                                                |
| Output and receipts     | Each cycle: one GPG/ZSTD + SHA1 pair, ownership `3134:3134`, mode `0600`; one start, one `Backup 01` zero-exit receipt, one wrapper-success message                                                                                                                          |
| Full recovery           | Checksum/decrypt/decompress/integrity/foreign-key checks passed; all 554 schema objects matched; original `.encryption_key`/`.jwt_secret`, AES-GCM value, and uploads preserved                                                                                              |
| Access and repeat       | Upload `200`, pre-upgrade session `/api/auth/me` `200`, owner `200`, nonmember `404`, anonymous `401`; all recovery/migration assertions passed again after restored-app force-recreation, without clock/expiry workarounds                                                  |
| Retention and hardening | Previous v4-cleanup configuration only, rerun needed on the host/container for wrapper-owned retention: second cycle kept 47-hour pair, removed 49-hour pair; `CapEff=0`, `NoNewPrivs=1`, read-only root, writable `/tmp`, 1 GiB memory, PID `100`, data `0700`, keys `0600` |
| Checks and cleanup      | 19 Compose/init/activation tests with BATS 1.14.0, 10 selected pre-commit checks, separate strict MkDocs build with 32 materialized link targets passed; four containers/four volumes/two networks removed, label queries empty                                              |

Direct-app checks did not exercise Pocket OIDC or Traefik. Keys/uploads stayed unchanged during writes;
changing-upload coordination, ARM64, hardware/mobile, and production TrueNAS recovery remain unproven.
Logical chat deletion does not erase old backups. Hashes, receipts, prior October/November proofs,
and test limits are in the [immutable historical record][history].

The **2026-11-22** handoff reports **62 regression checks passed**. This is historical
evidence, not a new execution for this documentation or production acceptance.
On **2026-12-05** the suite contained **73 TREK regressions** (47 backup, 26 Compose/init);
none was run for this documentation update. The real backup, proxy, and full-recovery
evidence above remains dated **2026-11-21/22** against `5.1.4`, not fresh validation.

### Focused Wrapper Evidence (2026-10-28)

Historical: 41 mocked backup tests plus 18 Compose/init tests passed. Real TERM/KILL checks prove
signals, not crypto/backup. Real wrong-schema/sentinel rejection belongs only to the `5.0.0` run;
see the [historical record][history], not a claim of November 21 reruns.

### Native Runtime Evidence and Limits

The 2026-10-27 ARM64 `5.0.0` backup timed out in `sqlite3 .backup` at 300 seconds, exit `124`,
with no encrypted output. Later AMD64 success supersedes blanket incompatibility, not that observation.

## Image Evidence

### Adopted Release 5.3.0 (2026-12-12)

**User decision, 2026-12-12, relayed by the coordinator:** the user first asked
for `5.2.2`, then chose `5.3.0` after the scan below. Compose pins
`docker.io/mauriceboe/trek:5.3.0@sha256:f65ad939cf6edc8528b5648bd065e554b252fc23a0664494fb891ecddceccf7d`
(index digest). [v5.3.0](https://github.com/liketrek/TREK/releases/tag/v5.3.0)
was released **2026-12-10**; under upstream's latest-only policy it replaced
`5.2.2` as the supported release.

Trivy, run 2026-12-12 through mise with `--scanners vuln --severity HIGH,CRITICAL
--ignore-unfixed --platform linux/amd64`:

| Image   | Digest                                                                    | Base        | Fixable HIGH/CRITICAL |
| ------- | ------------------------------------------------------------------------- | ----------- | --------------------- |
| `5.2.2` | `sha256:593377c1aa873fca6d5b513b00abde369fbcfae22ec57754bf1a287e2682d1ee` | Debian 13.8 | 14 entries            |
| `5.3.0` | `sha256:f65ad939cf6edc8528b5648bd065e554b252fc23a0664494fb891ecddceccf7d` | Debian 13.8 | None                  |

The `5.2.2` entries were CRITICAL CVE-2026-137199 and HIGH CVE-2026-137197/137198
in npm cross-spawn `7.0.6`; HIGH CVE-2026-144292 in dompurify `3.4.17`; HIGH
CVE-2026-140009 in ws `8.21.3`; HIGH CVE-2026-136270 in glibc (`libc-bin`/`libc6`
`2.41-12+deb13u5`); HIGH CVE-2026-143951 in `libdbus-1-3` `1.16.2-2`; and HIGH
CVE-2026-107494 and CVE-2026-124709 in OpenSSL `3.5.9`
(`libssl3t64`/`openssl`/`openssl-provider-legacy`).

The `5.3.0` release notes close 19 advisories, including
[GHSA-g6cr-f6rq-3vcv](https://github.com/liketrek/TREK/security/advisories/GHSA-g6cr-f6rq-3vcv)
(on a fresh OIDC-only instance the first account could still register with a
password, and invitations skipped the registration policy), and update
DOMPurify, cross-spawn, and ws. The six advisories in the
[2026-12-05 review](#release-review-2026-12-05) are all fixed in `5.3.0`.

Limits of that scan: it used `--ignore-unfixed`. The unfiltered review below
covers the raw findings.

#### Unfiltered 5.3.0 Review (2026-12-12)

Trivy `0.76.0` (DB `UpdatedAt=2026-12-12T13:08:19Z`), `--scanners vuln
--list-all-pkgs --platform linux/amd64`, no severity or `--ignore-unfixed`
filter, against the pinned index digest. Trivy resolved image ID
`sha256:5a5a9738590d06966d54d65836b93a33f50066000341ebbf4c637ab9c6cfa156`
(Debian 13.8).

| Inventory        | Packages | Findings | HIGH/CRITICAL                                    | Fixable HIGH/CRITICAL |
| ---------------- | -------- | -------- | ------------------------------------------------ | --------------------- |
| Debian OS        | 264      | 562      | 89 entries, 35 unique CVEs (1 CRITICAL, 88 HIGH) | 0                     |
| npm (`node-pkg`) | 498      | 1        | 0                                                | 0                     |
| Go binaries      | 4        | 2        | 0                                                | 0                     |

Every HIGH/CRITICAL entry is a Debian package with no fixed version (`affected`,
or `fix_deferred` for Perl CVE-2026-9538). They span util-linux, GnuPG, Qt 6,
libexpat, libsqlite3, libcurl, libxml2, ncurses, wget and others.

**Parser applicability.** `libxml2=2.12.7+dfsg+really2.9.14-2.1+deb13u3` carries
CRITICAL [CVE-2026-6653](https://security-tracker.debian.org/tracker/CVE-2026-6653)
and HIGH CVE-2026-74860 and CVE-2026-86138/86140/86142/86143/86144, all unfixed
in Debian. Its expected consumer is the bundled Kitinerary extractor, which parses
booking documents (with Qt and libtiff) that a **signed-in** user uploads. With
`OIDC_ONLY=true`, only Pocket ID users allowed onto the TREK client can reach it.
The process runs as `3134:3134` with a read-only root, no capabilities,
`no-new-privileges`, PID and memory limits, and only the TREK frontend network.
These controls limit impact; they do not make the parser safe, and reachability
was not exercised.

**Adoption decision.** Under the
[adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership), only
known _fixable_ relevant HIGH/CRITICAL findings block adoption, and none exist in
this artifact. The unfixed findings, including the libxml2 parser exposure, are
accepted with the mitigations above. Remediation stays upstream (Debian security
updates rebuilt into a TREK image). Renovate proposes new TREK versions for manual
review. TREK's images all use exact version tags, so a same-tag rebuild opens no
PR: the shared preset disables digest-only updates, and this repository re-enables
them only for `latest`/`beta` and a few rolling tags (`renovate.json5`; evaluation:
[#1270](https://github.com/DevSecNinja/truenas-apps/issues/1270)). The owner's
"Image is cleared." statement (2026-12-12) predates the
version change; this review is the `5.3.0` evidence.

| Image        | Maintenance / confidence | Notes                                                                                                         |
| ------------ | ------------------------ | ------------------------------------------------------------------------------------------------------------- |
| TREK `5.3.0` | Partial / medium         | Upstream latest-only support policy, frequent releases (5.2.2 on 2026-11-28, 5.3.0 on 2026-12-10), Dependabot |

### Release Review 2026-12-05

**Superseded:** this review covered the then-pinned `5.1.4`. All six advisories
below are fixed in the adopted `5.3.0`.

**Evidence update, 2026-12-06:** supplied [GitHub latest-release API](https://api.github.com/repos/liketrek/TREK/releases/latest)
evidence confirms upstream [v5.2.2](https://github.com/liketrek/TREK/releases/tag/v5.2.2),
published **2026-11-28T13:25:13Z**, remains latest.
The pinned/tested candidate remains **5.1.4**, no longer the current supported
release under the [latest-only policy](https://github.com/liketrek/TREK/blob/v5.1.4/SECURITY.md).
The first three advisories below were published **2026-11-28**; supplied
GitHub API evidence confirmed the other three on **2026-12-06**. All six
include `5.1.4` in their affected ranges.

| Advisory                                                                                        | Severity | Affected versions  | Fixed   | Status in `5.3.0` | Issue                                                                                                                                   |
| ----------------------------------------------------------------------------------------------- | -------- | ------------------ | ------- | ----------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| [GHSA-ggc6-wm39-6mcm](https://github.com/liketrek/TREK/security/advisories/GHSA-ggc6-wm39-6mcm) | MEDIUM   | `<=5.2.1`          | `5.2.2` | Fixed             | Removed trip member still receives already-joined WebSocket broadcasts                                                                  |
| [GHSA-v9pf-4vxh-732f](https://github.com/liketrek/TREK/security/advisories/GHSA-v9pf-4vxh-732f) | LOW      | `<=5.2.1`          | `5.2.2` | Fixed             | Removed Journey contributor remains in studio presence                                                                                  |
| [GHSA-m2m5-wpwm-ff74](https://github.com/liketrek/TREK/security/advisories/GHSA-m2m5-wpwm-ff74) | HIGH     | `>=3.0.0, <=5.2.1` | `5.2.2` | Fixed             | Password-reset links survive email change                                                                                               |
| [GHSA-jjrp-qrgw-hh6x](https://github.com/liketrek/TREK/security/advisories/GHSA-jjrp-qrgw-hh6x) | HIGH     | `>=4.1.0, <=5.1.4` | `5.2.0` | Fixed             | A valid read-only public API key can be escalated to its owner's full session                                                           |
| [GHSA-mvrg-q9p8-whp4](https://github.com/liketrek/TREK/security/advisories/GHSA-mvrg-q9p8-whp4) | HIGH     | `>=5.0.0, <=5.1.4` | `5.2.0` | Fixed             | A `4.3.3/4.3.4` admin-created account with a self-modified email, migrated to an affected release, can be mislinked to a later SSO user |
| [GHSA-v8rq-hxr6-fj4x](https://github.com/liketrek/TREK/security/advisories/GHSA-v8rq-hxr6-fj4x) | MEDIUM   | `>=5.1.1, <=5.2.1` | `5.2.2` | Fixed             | Native sign-in codes issued by a browser session remain valid after that session ends                                                   |

`GHSA-jjrp-qrgw-hh6x` requires a valid public API key; even a read-only key
can be escalated. Without any API key, this specific escalation does not apply.
API-key presence was not checked. `GHSA-mvrg-q9p8-whp4` requires the specified
legacy account history and migration; applicability to a fresh empty
installation has not been demonstrated, and no migration history was verified
here. The native sign-in-code finding is separate from the password-reset finding;
the existing native-auth and session-revocation gates remain open.

The supplied
[pinned auth-source review](https://github.com/liketrek/TREK/blob/v5.1.4/server/src/nest/auth/auth.service.ts#L950-L1042)
finds reset-link issuance denied when password login is disabled, and separately
for OIDC-linked users. With `OIDC_ONLY=true` and configured OIDC, no new reset link
is expected on a fresh stack; `GHSA-m2m5-wpwm-ff74` is not a demonstrated
OIDC-only exploit. However, `resetPassword` lacks the equivalent global-mode guard:
OIDC-only mode does not invalidate old valid links in restored/mixed-mode data.
Trip WebSocket revocation applies independently of provider. This is limited
applicability analysis, not security clearance.

**User decision, 2026-12-05, relayed by the coordinator:** retain `5.1.4`
in PR #954; upgrade to `5.2.2` in a separate follow-up PR.
**Superseded 2026-12-12:** the user adopted `5.3.0` in PR #954 instead; see
[Adopted Release 5.3.0](#adopted-release-530-2026-12-12). The applicability
notes above describe `5.1.4` and are kept as history.

### November 21 Artifact Scan

**2026-11-21**, Trivy 0.76, DB `UpdatedAt=2026-11-21T18:38:32.889609542Z`,
`NextUpdate=2026-11-22T18:38:32Z`: 254 Debian 13.7 packages, 473 npm entries, four Go entries.
**146 raw OS HIGH/CRITICAL entries / 51 unique CVEs, zero fixed-distro HIGH/CRITICAL entries,
zero npm/Go HIGH/CRITICAL**. Not global zero-CVE clearance or proof every raw finding is exploitable.

| Image                       | Maintenance / confidence | Remaining gate                                                                                                                                                                                      |
| --------------------------- | ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| BusyBox `1.38.0`            | Unknown / medium         | Cleared by the owner on 2026-12-12 ("Image is cleared."). The same `fd8d9…` digest is pinned in 23 compose files in this repository. A broader exact-build maintenance/delivery review was not done |
| nfrastack/db-backup `4.9.2` | Unmaintained tag / high  | Unsupported; exact backup-job risk conditionally [accepted until 2026-12-22](#temporary-backup-risk-exception-2026-11-22), no automatic renewal; owner review due                                   |
| TREK `5.1.4`                | Partial / medium         | Superseded by the adopted `5.3.0`; kept as history                                                                                                                                                  |

The November 21 `dpkg` inventory confirmed apt/libapt `3.0.4` and zlib `1:1.3.dfsg+really1.3.1-1+deb13u1`:
prior `CVE-2026-109518`, `CVE-2026-76844`, and `CVE-2026-85091` were **fixed in that artifact**.
`libxml2=2.12.7+dfsg+really2.9.14-2.1+deb13u3` remains affected by
[CVE-2026-6653](https://security-tracker.debian.org/tracker/CVE-2026-6653)
and [CVE-2026-86138](https://security-tracker.debian.org/tracker/CVE-2026-86138).
The upload extractor loads libxml2/zlib/Qt/TIFF; upstream fixes for newer versions do not clear
Debian's `really2.9.14`. Unknown reachability is not safety. The
[versioned policy](https://github.com/liketrek/TREK/blob/v5.1.4/SECURITY.md) provides latest-only
support, Dependabot, and a 48-hour response target, not complete parser/base coverage.

| Exact SHA256 artifact             | Digest                                                             |
| --------------------------------- | ------------------------------------------------------------------ |
| Backup index                      | `cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412` |
| Backup scanned AMD64              | `af1a483f04a19427be307c356645adc887352f1e3432bb21bd8b60ccf12c4012` |
| BusyBox TREK index                | `fd8d9aa63ba2f0982b5304e1ee8d3b90a210bc1ffb5314d980eb6962f1a9715d` |
| TREK `5.1.4` index                | `991ff5aa53244b25d5a8ea40361dc286cfc8211638044eabe12b9926729db5cc` |
| TREK `5.1.4` scanned/tested AMD64 | `d0ece755ef4cc365fe656d42ffbb274d9880df4616fce7ed0d2d4ac7a20bc349` |

These `5.1.4` digests are superseded; the adopted `5.3.0` digest is listed under
[Adopted Release 5.3.0](#adopted-release-530-2026-12-12).

### Shared Image Review (Pocket Coordinator)

The supplied **2026-11-21** review covers the demonstrated local SQLite pipeline only.
Backup's fixed script/job-ID regex inputs and inspected sudoers including includes lack the
particular musl/sudo exploit preconditions. BusyBox's narrow glibc findings required absent
elevated-executable/`AT_SECURE` paths or Power8 rather than AMD64. Neither clears broader review.
TREK still pins `fd8d9…`, not Pocket's reviewed `a46257…` BusyBox build.

Pocket's [versioned backup exception](https://github.com/DevSecNinja/truenas-apps/blob/eafb8839edce0e48fdd7b0bc0f7cf8dee5189903/services/pocket-id/README.md#temporary-backup-risk-exception-2026-11-21)
expires **2026-12-21**, is Pocket-only, and cannot be inherited by TREK.
TREK instead has its own [November 22 backup-only acceptance](#temporary-backup-risk-exception-2026-11-22)
until **2026-12-22**; the shared evidence is not itself approval.
The November 21 review of then-latest backup
[`5.0.11`](https://github.com/nfrastack/db-backup/blob/5.0.11/src/internal/database/engine/sqlite/sqlite.go)
found independent `*sql.DB` source queries: `BEGIN`/`COMMIT` wrap output, not a hot-source
transaction. Its autoincrement fix is not live-consistency or TREK compatibility proof.
Do not blindly upgrade major versions or patch dependencies downstream.
Main's [v5 backup harness at `a22c8a3f`](https://github.com/DevSecNinja/truenas-apps/blob/a22c8a3fac0d611c4dd3a5a8f948d2b5a69014c2/scripts/gha-backup-restore-test-v5.sh)
does not establish TREK-specific consistent v5 recovery or replace the accepted
exact `4.9.2` job.

### Temporary Backup Risk Exception 2026-11-22

**Approval source:** @DevSecNinja, **2026-11-22**: "Trek backup risk is accepted."
The **coordinator**, not the user quote, defines the exact scope below and the
**30-day review/expiry of 2026-12-22**, with **no automatic renewal**.
Only unsupported/unpatched maintenance and residual dated findings for this
backup job/artifact/platform/privileges are accepted; not deployment or production coverage.

**Exact artifact:** `docker.io/nfrastack/db-backup:4.9.2`, SHA256 identities:

- Index: `cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412`.
- `linux/amd64` platform manifest: `af1a483f04a19427be307c356645adc887352f1e3432bb21bd8b60ccf12c4012`.

**Exact job:** tracked [Compose](https://github.com/DevSecNinja/truenas-apps/blob/29c7e97a8686ef886e5dd2c73c2676b42e098ffd/services/trek/compose.yaml)
and [wrapper](https://github.com/DevSecNinja/truenas-apps/blob/29c7e97a8686ef886e5dd2c73c2676b42e098ffd/services/trek/config/backup.sh)
at `29c7e97a8686ef886e5dd2c73c2676b42e098ffd`; recorded wrapper SHA256
`6b59bb8de430c5de31fb016ccd048a734522f60db7f421242c0d7f29d9d0d42b`.

PR #954 tightens checksum verification to bind the record to the selected dump
and hash that dump directly. It also adds a shared 70-second stage budget,
inventory-based discovery, failure cleanup of new unencrypted outputs, pre-dump
removal of leftover unencrypted outputs, pair-wise retention expiry, and deletion
of decrypted verification scratch before the success message.
These wrapper changes alter no backup artifact, path, engine, network, or
privileges and grant no new exception.
The commit/hash above remain the historical proof, not the revised wrapper's
hash or evidence of a new runtime validation. The original acceptance and
**2026-12-22** expiry remain unchanged.
Wrapper-owned post-verification retention now replaces v4 `DEFAULT_CLEANUP_TIME=2880` cleanup.
This changed retention behavior does not renew, extend, or broaden the exception;
@DevSecNinja must review it as part of exception review.

- Only `trek-db-backup`: local SQLite Online Backup API binary snapshot of
    `/trek-data/travel.db`, `./data/app:/trek-data:ro`, `./config:/trek-config:ro`,
    and output `./backups/db-backup:/backup`; no other engine or path.
- Manual deployment-triggered one-shot job `01`, GPG/ZSTD/SHA1, wrapper-owned post-verification
    2880-minute/48-hour retention (v4 cleanup disabled); image-local `trekbackup`
    UID/GID `3134:3134`, PID limit `100`, memory `${BACKUP_MEM_LIMIT:-512m}`; no autonomous timer.
- `network_mode: none`, no ports or host-control socket; root s6/writable root,
    `no-new-privileges`, `cap_drop: ALL`, only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`,
    `SETUID`, `SETGID`, `KILL` added.
- Only shared `tz.env` plus explicit backup settings/GPG passphrase; no inherited
    app `.env`, `ENCRYPTION_KEY`, JWT or OIDC credentials in the environment.
    Persisted key files remain in the source mount; read-only is not confidentiality.
- Preserve [all wrapper checks](#backup): one shared 70-second budget, each stage
    bounded by the remaining time plus a 10-second KILL grace; pre-dump removal of
    leftover unencrypted outputs; one new pair by
    path inventory, no extra new files, checksum, decrypt/decompress, `quick_check`,
    `users`/`trips`, failure cleanup of new unencrypted outputs, scratch cleanup before
    the success message, pair-wise post-verification retention prune, private scratch and cleanup.
    Keep `config.watch=config`, `config.sha256=${CONFIG_HASH:-}`, `dccd.backup-jobs=01`.

**Dated evidence, not new execution:** reuse the [November 21 results](#november-21-candidate-514),
[shared review](#shared-image-review-pocket-coordinator), and [immutable history][history].
The shared Trivy 0.76.0 scan at **2026-11-21T20:12:22Z** (DB updated **18:38:32Z**)
reported 166 Alpine 3.24.1 packages: raw **4 CRITICAL / 167 HIGH / 152 MEDIUM /
90 LOW / 5 UNKNOWN**; Python and inactive bundled Go findings also remain.
Inventory counts are not applicability conclusions. Used musl `1.2.6-r2`,
**CVE-2026-107891** (`regcomp`, fixed `-r3`): inspected scripts/job `01` use fixed
regex patterns; no database-row regex input was identified. Used sudo `1.9.17_p2-r1`
**CVE-2026-96512** (fixed `-r2`) lacked required `NOTBEFORE`/`NOTAFTER` policies
in inspected sudoers/includes. These are narrow preconditions, not whole-image clearance.

**Residual risk:** root plus `DAC_OVERRIDE` can read key files, plaintext scratch
and passphrase material and modify outputs despite read-only source. No network
and a short job reduce, not eliminate, exposure. GPG/SHA1 neither protects against
a compromised backup container nor establishes output authenticity.

**Maintenance/exit:** **unmaintained tag / high confidence**, not supported or clean.
This is not a claim that the project is abandoned: upstream's
[latest-only policy](https://github.com/nfrastack/db-backup/blob/5.0.11/SECURITY.md) and
[5.0.11 release](https://github.com/nfrastack/db-backup/releases/tag/5.0.11) leave 4.9.2 unsupported.
The [5.0.11 SQLite source](https://github.com/nfrastack/db-backup/blob/5.0.11/src/internal/database/engine/sqlite/sqlite.go)
uses independent source queries; output `BEGIN`/`COMMIT` is not a coherent live snapshot.
No blind v5/latest upgrade or custom runner is approved.

**Owner/action:** @DevSecNinja must review **by 2026-12-22**: choose a maintained
compatible upstream artifact with exact-artifact/current-inventory scan and coherent full-schema
SQLite, users/trips, OIDC/original-key and uploads recovery, retention and fail-closed proof;
an explicitly reviewed new dated exception; or controlled rollback/retirement preserving recovery.
Expiry removes exception clearance; it **does not automatically stop backups**.
At approval time, profiles and runtime stayed unchanged; the 2026-12-12 activation below changes that.
Changed image/platform/job paths/engine/network/privileges or new relevant findings require immediate review.
No blanket approval for future versions/findings or other stacks. TREK `5.1.4` parser/libxml2,
old BusyBox init, real SSO/client credentials, proxy/activation/operator gates,
production-host coverage and Pocket's separate exception are not cleared or changed.

**2026-12-12 change, immediate review required:** PR #954 now activates TREK
and pins app image `5.3.0` in place of `5.1.4`. The backup artifact, job paths,
engine, network, and privileges are unchanged, but the job now backs up a
`5.3.0` database (`5.2.0` migrates the database on first start and `5.2.2`
adds two columns). Under the clause above, this changed image requires
immediate owner review. This update does not extend, renew, or broaden the
exception, and its **2026-12-22** expiry stands. Deploying after 2026-12-22
without @DevSecNinja renewing or replacing the exception would run the backup
job outside an accepted exception. See [post-merge step 7](#post-merge-deployment).

## Upgrade Notes

Every app/init/backup update Renovate proposes, including digest changes that come with a
version bump, requires manual exact-artifact review. Same-tag rebuilds of TREK's exact
version tags are not proposed: the shared preset disables digest-only updates, and the local
re-enable rules cover only `latest`/`beta` and a few rolling tags (evaluation: [#1270](https://github.com/DevSecNinja/truenas-apps/issues/1270)).
The scoped Renovate rule for `services/trek/compose.yaml` sets `automerge: false`, `groupName: null`.
After approval, preserve coordinated recovery points and repeat OIDC/permissions/backup/restore
checks under the [adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership).

- [v5.3.0](https://github.com/liketrek/TREK/releases/tag/v5.3.0): back up before
    updating. Browser writes need a trusted origin; `APP_URL` and `ALLOWED_ORIGINS`
    are both set to `https://trek.${DOMAINNAME}` in Compose. SSO email linking now
    requires the local part to match exactly, including case. Passkey origins
    outside `APP_URL` need `WEBAUTHN_ORIGINS` (not set). Collections are renamed
    to Places.
- `5.2.0` migrates the database on first start; `5.2.2` adds two columns on
    first start and OIDC back-channel logout at
    `https://trek.${DOMAINNAME}/api/auth/oidc/backchannel-logout`, included in
    `5.3.0`. Registering that URL in the Pocket ID TREK client is optional
    ([post-merge step 5](#post-merge-deployment)) and was not live-tested.
    No production TREK database is recorded, so these migrations matter when
    restoring a pre-`5.3.0` backup.
- Since `5.1.4`, TREK includes the LOW [AirTrail fix](https://github.com/liketrek/TREK/security/advisories/GHSA-mwf5-5px8-c9h5);
    compiled-service checks used stubs and real crypto, not outbound integration.
- New installs enable journeys/collections (now Places); upgrade preserved off choices. Review policy before widening access.
- Compiled OIDC checks on `5.1.4` rejected unverified/self-asserted email and changed subjects; HTTP unlink
    rejected non-admin/self-unlink. Not native Pocket login acceptance or automatic email relinking.
- Native-app closed testing requires `5.1.4` or later; no mobile/hardware test is claimed.
- Keep `LOG_LEVEL=info`. The November 22 [versioned middleware review](https://github.com/liketrek/TREK/blob/v5.1.4/server/src/middleware/globalMiddleware.ts)
    of `5.1.4` found info-level error/warn request lines use `req.path`, unlike Pocket's raw-URL behavior.
    Query/body appear only in redacted debug logging; `code`, `token`, and `client_secret` are redacted.
    That review missed path tokens: `req.path` still carries a live `/api/auth/invite/:token`,
    so the app's container logs are now disabled like Pocket's
    ([log privacy](#proxy-health-and-log-privacy)). Do not debug real OIDC flows until reviewed.
    Error stacks may vary: this is not blanket log safety or privacy/ingress acceptance. App
    redaction does not cover Traefik's query-bearing error access logs; the router-specific
    control disables those for TREK.

[history]: https://github.com/DevSecNinja/truenas-apps/blob/e37798bde88184534ec54d171e27f0ab1a25792b/services/trek/README.md
