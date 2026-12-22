# Dawarich

[Dawarich](https://dawarich.app/) is a self-hosted location history service
for importing, visualising, and searching GPS data.

## Why

Dawarich keeps location history under local control while supporting imports
and API-key-authenticated GPS clients. This stack separates the web application,
background processing, PostGIS, Redis, database backups, and metrics exporter
so each component can be isolated and operated independently.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/dawarich/compose.yaml)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/dawarich/secret.sops.env)

## Access

| Route                                                                | Authentication                                             | Description                                                      |
| -------------------------------------------------------------------- | ---------------------------------------------------------- | ---------------------------------------------------------------- |
| `https://dawarich.${DOMAINNAME}` and all unspecified routes          | Traefik Forward Auth, then Pocket ID or Dawarich password  | Web UI and default route                                         |
| `/users/auth/openid_connect/callback` and `/auth/account_link`       | Traefik Forward Auth, then Pocket ID or account-link token | Pocket ID callback and emailed account-link URL; access logs off |
| `/api/v1/health`                                                     | `X-Dawarich-Proxy-Token`                                   | iOS discovery; returns no user data                              |
| Other allowlisted official mobile API routes                         | `X-Dawarich-Proxy-Token` and Dawarich API key              | Official iOS mobile data                                         |
| `POST /api/v1/overland/batches`                                      | Dawarich API key                                           | Overland ingestion                                               |
| `POST /api/v1/owntracks/points`                                      | Dawarich API key                                           | OwnTracks, GPSLogger, and PhoneTrack ingestion                   |
| `POST /api/v1/traccar/points`                                        | Dawarich API key                                           | Traccar ingestion                                                |
| `GET` on six read-only paths via `http://dawarich.internal-api:8446` | Dawarich API key                                           | TREK integration; internal entrypoint only                       |

The main router uses `chain-auth-dawarich@file` as defense in depth because
upstream seeds a demo administrator. The chain combines the loose rate limit,
Forward Auth, and `middlewares-dawarich-secure-headers`. The secure headers set
a restrictive CSP that permits `connect-src 'self' https: wss:`. HTTPS permits
upstream's user-configurable vector, raster, and style basemap URLs; custom
basemap endpoints must use HTTPS, and HTTP custom origins remain intentionally
blocked. Explicit `wss:` permits ActionCable updates for the live map, family
locations, tracks, and notifications because browsers do not consistently treat
`'self'` as authorizing WSS. `worker-src` remains limited to `'self' blob:` for
MapLibre. The permissions policy allows `geolocation=(self)` because the
onboarding "use my location" step for the home area calls
`navigator.geolocation` (see
[Permissions-Policy](../ARCHITECTURE.md#permissions-policy)).

The chain uses `middlewares-rate-limit-loose` (average 500, burst 300), the
same limit as Immich and Home Assistant, instead of the default
`middlewares-rate-limit` (average 100, burst 50). The 1.24 upgrade increased
the number of JS chunks per page. On 2026-12-16, Dawarich accounted for 1,116 of the 1,162
Traefik 429 responses in the previous 24 hours, all on JS assets. Failing
asset loads may also have broken the sign-in page. The mobile and ingestion
routers keep the default limit through `chain-no-auth@file`.

The `dawarich-auth-rtr` router (priority 90) matches exactly
`/users/auth/openid_connect/callback` and `/auth/account_link`. It uses the
same `chain-auth-dawarich@file` and sets `observability.accesslogs=false`. The
Pocket ID callback carries `code` and `state` in the query string, and the
emailed account-link URL carries `token`, a one-time credential that signs the
clicker in. Traefik logs 4xx and 5xx requests with their query string, which
would record these credentials. No sign-in route is opened without Forward
Auth. See [Pocket ID Sign-In](#pocket-id-sign-in).

With `SELF_HOSTED=true` on Dawarich 1.24.0, `/sidekiq` requires a signed-in
Dawarich administrator account. No separate Sidekiq dashboard credentials are
configured.

Two higher-priority routers provide narrowly scoped Forward Auth bypasses:

- The official mobile router requires an `X-Dawarich-Proxy-Token` header matching
    `DAWARICH_MOBILE_PROXY_TOKEN`. It accepts only the following `/api/v1`
    resources: `health`, `users/me`, `plan`, `settings/mobile`, `points`,
    `timeline`, `tracks`, `visits`, `stats`, `insights`, `digests`, `demo_data`,
    `families`, `photos`, `countries`, `maps`, `tiles`, and `places`.
    `/api/v1/health` intentionally skips API-key authentication upstream because
    the official iOS app uses it for server and version discovery; it returns no
    user data. Every other allowlisted mobile data endpoint requires both the
    proxy token and the user's Dawarich API key.
- The third-party ingestion router accepts only `POST` requests to the three
    exact endpoints listed in the table. These endpoints still require a
    Dawarich API key.

Authentication login and registration routes, `/api-docs`, requests with a
missing or incorrect mobile proxy token, and every other route remain behind
`chain-auth-dawarich@file`.

### Official iOS App

Dawarich iOS 2.5 and later supports custom reverse-proxy headers. Configure:

| Setting             | Value                                                |
| ------------------- | ---------------------------------------------------- |
| Server URL          | `https://dawarich.${DOMAINNAME}`                     |
| API key             | The user's API key from **Account** in Dawarich      |
| Custom header name  | `X-Dawarich-Proxy-Token`                             |
| Custom header value | The decrypted value of `DAWARICH_MOBILE_PROXY_TOKEN` |

The API key identifies and authorizes the Dawarich user for every mobile data
endpoint. The separate proxy token permits the request to use only the mobile
router's allowlisted API surface without interactive Entra Forward Auth. The
app's `/api/v1/health` discovery request requires only the proxy token and
returns no user data.

### Third-Party GPS Clients

Configure OwnTracks-compatible clients, including GPSLogger and PhoneTrack, to
send `POST` requests to `/api/v1/owntracks/points`. Overland and Traccar use
their corresponding exact endpoints in the access table. Supply a Dawarich API
key as required by the client and Dawarich; the proxy bypass does not replace
API-key authentication.

<!-- dprint-ignore -->
!!! warning "Protect query-string API keys"
    Third-party clients may place their Dawarich API key in the request query
    string. Query strings can appear in Traefik or other intermediary access
    logs. Restrict access to those logs, avoid sharing raw request URLs, and
    rotate an API key if it may have been exposed.

### TREK Integration

[TREK](trek.md)'s read-only Dawarich add-on uses a separate router,
`dawarich-api-trek`, attached only to Traefik's `internal-api` entrypoint
(`:8446`, not published) of the
[Internal API gateway](../ARCHITECTURE.md#internal-api-gateway). It does not
change the public routers above.

| Setting     | Value                                                                                                                                                                                    |
| ----------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| TREK URL    | `http://dawarich.internal-api:8446` (TREK appends `/api/v1`)                                                                                                                             |
| Match       | ``Host(`dawarich.internal-api`)``, ``ClientIP(`172.30.100.32/29`)`` (the `api-trek` subnet) and `GET` only                                                                               |
| Paths       | Exactly `/api/v1/users/me`, `/api/v1/visits`, `/api/v1/tracks`, `/api/v1/points`, `/api/v1/countries/visited_cities`, `/api/v1/locations`                                                |
| Middlewares | `chain-internal-api-dawarich@file` (identity-header strip, rate limit and `middlewares-dawarich-secure-headers`, which sets `X-Forwarded-Proto: https`) and `dawarich-internal-api-host` |
| Source      | Entrypoint-level `internal-api-ipallowlist@file`; only `trek` and `traefik` join the `api-trek` network                                                                                  |

`dawarich-internal-api-host` rewrites `Host` and `X-Forwarded-Host` to
`dawarich.${DOMAINNAME}`, so Rails host authorization accepts the request and
`APPLICATION_HOSTS` stays unchanged. The header middleware supplies
`X-Forwarded-Proto: https`, which `force_ssl` requires. The router skips
Forward Auth, but Dawarich still requires each user's API key. Dawarich itself
does not join `api-trek`.

The router has access logs and metrics enabled. Failed calls it handles (for
example `401` for a wrong key) appear in Traefik's logs under
`dawarich-api-trek`, and off-list requests appear as `404` from the `api-trek`
source address. Successful calls are counted in Traefik's Prometheus router
metrics in Grafana Cloud. See
[Internal API observability](../ARCHITECTURE.md#internal-api-observability) and
[TREK: Dawarich integration](trek.md#dawarich-integration).

### TREK Integration (Internal API Consumer)

This is the reverse direction of the [TREK integration](#trek-integration)
above: Dawarich imports trips from [TREK](trek.md). Two containers call TREK
through router `trek-api-dawarich` on the
[Internal API gateway](../ARCHITECTURE.md#internal-api-gateway):

- `dawarich`: the **Settings → Integrations → TREK** connect and
    trip-selection pages.
- `dawarich-sidekiq`: `Trek::SyncSchedulingJob`, `Trek::SyncJob` and
    `Trek::ImportTripsJob`, on the `imports` queue.

`dawarich-redis`, `dawarich-db`, `dawarich-db-backup` and
`dawarich-db-exporter` do not join `api-dawarich`.

| Setting        | Value                                                                                                                                                                                      |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| TREK URL       | `http://trek.internal-api:8446`, without a path; Dawarich strips whitespace and a trailing slash                                                                                           |
| Network        | Internal `api-dawarich`, owned by `_bootstrap`, subnet `172.30.100.56/29`; Traefik has static address `172.30.100.62` and alias `trek.internal-api`                                        |
| Match          | ``Host(`trek.internal-api`)``, ``ClientIP(`172.30.100.56/29`)`` (the `api-dawarich` subnet) and `GET` only, on the `internal-api` entrypoint only                                          |
| Paths          | Exactly `/api/v1/trips` and `/api/v1/trips/{id}` (numeric id)                                                                                                                              |
| Middlewares    | `chain-internal-api-trek@file` (encoded-characters check, identity-header strip, rate limit and `middlewares-trek-secure-headers`, which sets `X-Forwarded-Proto: https`); no Host rewrite |
| Authentication | The user's read-only TREK API key on every request                                                                                                                                         |

Behaviour, checked against the Dawarich `1.24.0` source
(`app/services/trek/client.rb` and `app/services/concerns/url_validatable.rb`):

- **Calls:** the TREK client makes only `GET /api/v1/trips` and
    `GET /api/v1/trips/{id}`, with `Authorization: Bearer <key>`,
    `Accept: application/json` and a 10 s timeout.
- **No redirects:** Dawarich refuses a `3xx` and asks the user to save the
    final URL. TREK sets `FORCE_HTTPS=true` and answers plain HTTP with a `301`
    unless `X-Forwarded-Proto` is `https`, so the header middleware is
    required. TREK does not check `Host`, so there is no Host rewrite.
- **URL guard:** Dawarich blocks private (RFC 1918) addresses only when it is
    not self-hosted. The stack sets `SELF_HOSTED: "true"`, so the internal URL
    is accepted without an extra setting. Cloud-metadata, multicast, reserved,
    `0.0.0.0/8` and link-local IPv6 addresses stay blocked.
- **Proxy variables:** `Net::HTTP` honours `HTTP_PROXY`, `HTTPS_PROXY` and
    `NO_PROXY`. The stack sets none, and a BATS guard keeps it that way. If a
    proxy is ever added, `trek.internal-api` must be in `NO_PROXY`.
- **Data read:** from the trip detail, Dawarich reads `days` (date, day
    number, title, notes), `places` per day and `unplanned_places` (name,
    address, coordinates, time, end time, duration, category, transport mode,
    notes), `day_notes` (text, time), `reservations` per day and
    `unscheduled_reservations`, `accommodations` (name, address, coordinates,
    start and end dates, check-in and check-out, notes) and `travellers` (name,
    owner). It does not use the bucket list or stats.
- **Errors:** a `401` from TREK disables the source in Dawarich and records
    the error. A `404` on a trip stops that trip.
- **Schedule:** sync runs on Dawarich's schedule (`Trek::SyncSchedulingJob`)
    and on **Sync now**.

<!-- dprint-ignore -->
!!! warning "Do not use the public TREK URL"
    `trek.${DOMAINNAME}` does not resolve from inside the Dawarich containers.
    It would only work with a pinned IP or an `extra_hosts` entry, and would
    then land on TREK's public `https` router, which exposes the whole API with
    no path or source scoping. `trek.internal-api` does not depend on external
    DNS: it is Traefik's Docker network alias on `api-dawarich`, resolved by
    Docker's embedded DNS, and `trek-api-dawarich` admits only Dawarich's two
    `GET` paths from that network.

#### TREK Import Setup

No secrets, DNS records, or datasets are needed. Traefik and Dawarich reference
`api-dawarich` as an external network, so it must exist before either
redeploys. With the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh` sourced:

1. Create the network:

    ```sh
    dccd-app _bootstrap
    ```

2. Redeploy all apps. This recreates Traefik on `api-dawarich`, applies TREK's
    `trek-api-dawarich` router labels, and redeploys Dawarich onto the new
    network:

    ```sh
    dccd-all
    ```

3. In TREK (`https://trek.${DOMAINNAME}`), open
    **Settings → Integrations → API Keys → Create key** in the desktop layout.
    Name it `Dawarich` and tick exactly these seven scopes: `trips`, `days`,
    `places`, `notes`, `reservations`, `accommodations`, `travellers`. Leave
    `bucket-list` and `stats` unticked; the router does not expose those paths.
    Copy the key; TREK shows it once.
4. In Dawarich (`https://dawarich.${DOMAINNAME}`), open
    **Settings → Integrations → TREK**. Set the URL to
    `http://trek.internal-api:8446`, paste the TREK key, and leave
    **Skip SSL certificate verification** off (it applies only to `https`
    URLs; the gateway is plain HTTP on an internal network).
5. Connect, then choose the trips to import.
6. Verify:
    - Traefik metrics count requests for the router in
        `traefik_router_requests_total{router="trek-api-dawarich@docker"}`,
        and denied or failed calls appear in Traefik's access log under
        `trek-api-dawarich@docker`.
    - Dawarich's TREK card shows a last-synced time and no error.

<!-- dprint-ignore -->
!!! warning "A narrowed key gives incomplete trips, not an error"
    Dawarich calls `/api/v1/trips/{id}` without `?include=`. Measured against
    TREK `5.3.0` for the exporter, a key that lacks a section scope does not
    fail: TREK returns `200` and leaves that section out (see the
    [TREK exporter live measurement](trek-export.md#live-measurement-trek-530-synthetic-data)).
    If places, notes or bookings are missing in Dawarich, recreate the key
    with all seven scopes.

<!-- dprint-ignore -->
!!! note "Known limitation: Open in TREK links"
    Dawarich 1.24 builds the **Open in TREK** link on an imported trip from the
    same saved TREK URL (`trek_trip_url` in `app/helpers/trips_helper.rb`), so
    the link points to `http://trek.internal-api:8446/trips/{id}`. That address
    exists only on the Docker network, and `trek-api-dawarich` does not route
    `/trips/{id}`, so the link does not open in a browser. Imports and sync are
    not affected. Dawarich 1.24 has no separate public-URL setting for TREK
    sources; open the trip in TREK at `https://trek.${DOMAINNAME}` instead.

See [TREK Trip Import Errors](#trek-trip-import-errors) for troubleshooting and
[Internal API observability](../ARCHITECTURE.md#internal-api-observability).

## Pocket ID Sign-In

Dawarich 1.24.0 signs users in with native Pocket ID OIDC. The settings live in
the shared environment anchor, so the web application and Sidekiq use the same
values.

| Setting               | Value                                                                                     |
| --------------------- | ----------------------------------------------------------------------------------------- |
| Issuer                | `https://id.${DOMAINNAME}` (`OIDC_ISSUER`, used for discovery)                            |
| Callback URL          | `https://dawarich.${DOMAINNAME}/users/auth/openid_connect/callback` (`OIDC_REDIRECT_URI`) |
| Launch URL            | `https://dawarich.${DOMAINNAME}`                                                          |
| Provider name         | `Pocket ID` (`OIDC_PROVIDER_NAME`, the sign-in button label)                              |
| PKCE                  | On (`OIDC_PKCE_ENABLED=true`, S256)                                                       |
| Auto-register         | Off (`OIDC_AUTO_REGISTER=false`)                                                          |
| Password login        | On as break-glass (`ALLOW_EMAIL_PASSWORD_LOGIN=true`)                                     |
| Password registration | Off (`ALLOW_EMAIL_PASSWORD_REGISTRATION=false`)                                           |

Dawarich strips a pasted `/.well-known/openid-configuration` suffix from the
issuer. Password login stays on while OIDC is new. A follow-up sets
`ALLOW_EMAIL_PASSWORD_LOGIN` to `false` once Pocket ID sign-in is proven.

### Authentication Tiers

1. Traefik Forward Auth (`chain-auth-dawarich@file`) gates every browser route,
    including the Pocket ID callback and the account-link URL.
2. Dawarich then signs the user in with Pocket ID OIDC, or with email and
    password while the break-glass stays on.

The OIDC flow works through Forward Auth because the browser returns from
Pocket ID in the same session and already holds the Forward Auth session cookie
for `dawarich.${DOMAINNAME}`. If the Forward Auth session expired during the
flow, reload Dawarich and start again.

Discovery runs at sign-in, not at boot. A wrong issuer does not stop Dawarich
from starting, but the sign-in shows "provider unavailable". The `dawarich`
container reaches `https://id.${DOMAINNAME}` over `dawarich-frontend`, in the
same way TREK reaches Pocket ID.

### Account Linking

Dawarich 1.24.0 resolves a Pocket ID sign-in in this order:

1. An existing link for the Pocket ID identity (provider and subject) signs the
    user in.
2. Otherwise, an existing Dawarich user with the same email starts the link
    flow.
3. Otherwise, `OIDC_AUTO_REGISTER` applies. With `false`, Dawarich reports that
    the account requires an administrator and creates no account.

Auto-register off still links the owner's existing account, which makes it the
safest setting.

The link flow requires the OIDC `email_verified` claim to be true. Pocket ID v2
sends this claim per user. If the user's Pocket ID email is not verified,
Dawarich rejects the sign-in; see
[Email Not Verified](#openid-connect-email-not-verified).

On the first Pocket ID sign-in, Dawarich redirects to the link challenge page
(`/auth/account_link/challenge`, valid for 15 minutes). Choose one option:

- Enter the current Dawarich password (5 attempts).
- Request the link email (one per hour per user). The link
    (`/auth/account_link?token=...`) is single use. Clicking it links the Pocket
    ID identity and signs in. Use this option when the password is unknown.
    SMTP is already configured.

If the Dawarich account has 2FA enabled, linking still requires the second
factor at the next sign-in.

### Owner Setup

1. In Pocket ID (`https://id.${DOMAINNAME}`), open **Administration → Clients →
    Add client** and set:

    - Name: `Dawarich`
    - **Callback URLs**:
        `https://dawarich.${DOMAINNAME}/users/auth/openid_connect/callback`
    - **PKCE**: on
    - **Public Client**: off
    - **Logout Callback URLs**: leave empty. Dawarich 1.24.0 has no RP-initiated
        logout, so signing out of Dawarich ends only the Dawarich session;
        Pocket ID and Forward Auth stay signed in.
    - **Logo**, **Light** slot (shown on the light theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/dawarich.svg` (colour)
        into **Search icons or paste an image URL** and choose **Use as light
        logo**.
    - **Logo**, **Dark** slot (shown on the dark theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/dawarich-light.svg`
        (white) and choose **Use as dark logo**.

    Pocket ID accepts SVG logos. If a URL is rejected, use the PNG versions
    under `/png/` instead:
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/dawarich.png` and
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/dawarich-light.png`.

    Create the client and copy the Client ID and Client secret. Pocket ID shows
    the secret only once. Set **Client Launch URL** to
    `https://dawarich.${DOMAINNAME}` and save. On the **Access** tab, under
    **Allowed User Groups**, tick only the group that may use Dawarich (the owner's
    own group, not **All users**) and save.

    Then, for every Pocket ID user who will sign in to Dawarich, mark the email
    address as verified **before their first sign-in**. Dawarich only links an
    existing account when the `email_verified` claim is true, and Pocket ID
    sends `false` until the address is verified. Open **Administration →
    Users**, select the user, click **Mark as verified** (newer Pocket ID
    releases show an **Email address is verified** checkbox instead), and click
    **Save**. With
    Pocket ID emails turned on, the user can verify through the emailed link
    instead; see
    [Email verification](https://pocket-id.org/docs/setup/user-management#email-verification).
    Also confirm that the Pocket ID email matches the Dawarich account email.

    Do not turn on Pocket ID's **Emails verified by default** to skip this. It
    would assert email ownership that nobody checked, for Dawarich and every
    other Pocket ID client. Dawarich keys accounts on email, but 1.24.0 still
    asks for the existing account's password or emailed link before linking,
    so the override would not hand over an account on its own. It would only
    remove the ownership check that this step exists for. Verify each user on
    purpose instead.
2. Before merging, from the repository root on the workstation, run
    `mise install`, then store both values:

    ```powershell
    Invoke-SopsOp -File services/dawarich/secret.sops.env -Variable OIDC_CLIENT_ID,OIDC_CLIENT_SECRET
    ```

    The command prompts for each value and writes it SOPS-encrypted to
    `secret.sops.env`. Commit the re-encrypted file to the PR branch.
3. After merging, deploy on svlnas:

    ```sh
    dccd-app dawarich
    ```

4. Open `https://dawarich.${DOMAINNAME}`, pass Forward Auth, and click
    **Pocket ID** on the sign-in page. Complete Pocket ID, then on the link page
    either enter the Dawarich password or request the link email and click the
    link within its validity. Confirm that you land signed in and that the next
    Pocket ID sign-in skips the link step.

## Architecture

- **Images**: Dawarich `1.24.0`, PostGIS `17-3.5-alpine`, Redis
    `8.10-alpine`, nfrastack/db-backup `4.9.2`, and postgres_exporter `v0.21.1`;
    Compose pins each image by digest
- **Application user/group**: `3128:3128` (`svc-app-dawarich`)
- **Reverse proxy**: Traefik with `chain-auth-dawarich@file` on the default
    router and the `dawarich-auth-rtr` sign-in router, plus separate
    higher-priority mobile and third-party ingestion routers using
    `chain-no-auth@file`, and the internal-only [TREK router](#trek-integration)
- **Networks**: `dawarich-frontend` and the external, internal
    `dawarich-backend` and `api-dawarich`

### Services

| Container              | Role                                                                                       |
| ---------------------- | ------------------------------------------------------------------------------------------ |
| `dawarich-init`        | Validates required decrypted values, creates temporary paths, and assigns ownership        |
| `dawarich`             | Runs `web-entrypoint.sh` with `bin/rails server -p 3000 -b ::`; Rails metrics are disabled |
| `dawarich-sidekiq`     | Runs `sidekiq-entrypoint.sh` for background GPS import and processing                      |
| `dawarich-redis`       | Password-protected job queue and cache with persistent snapshots                           |
| `dawarich-db`          | PostGIS database                                                                           |
| `dawarich-db-backup`   | One-shot GPG-encrypted PostgreSQL backup after healthy Rails startup                       |
| `dawarich-db-exporter` | Exposes PostgreSQL metrics on the backend network                                          |

The application health check sends `X-Forwarded-Proto: https` with its internal
HTTP request. Because `APPLICATION_PROTOCOL=https` enables Rails `force_ssl`,
omitting the header redirects the probe instead of returning the expected
health response.

The Sidekiq health check uses the image's Ruby interpreter to inspect
`/proc/1/cmdline` and confirm that PID 1 contains `sidekiq`. It does not use
`pgrep` because the image does not include `pgrep`/procps.

### Networks

| Network             | Members and purpose                                                                                                                                                                                         |
| ------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `dawarich-frontend` | Traefik reaches the web application; the app and worker also use it for outbound requests                                                                                                                   |
| `dawarich-backend`  | External internal network for the app, worker, PostGIS, Redis, DB backup, exporter, and vmagent scrape                                                                                                      |
| `api-dawarich`      | External internal network for the app, worker, and Traefik only; reaches TREK only through router `trek-api-dawarich` ([TREK integration (internal API consumer)](#trek-integration-internal-api-consumer)) |

`_bootstrap` creates `dawarich-backend` before vmagent and Dawarich deploy. This
ordering lets both stacks reference the external network on a fresh deployment
without either stack owning or recreating it.

[vmagent](vmagent.md) joins `dawarich-backend` as an external network and
actively scrapes `dawarich-db-exporter:9187` as job `postgres_dawarich`
(`instance=dawarich-db`), the same job and labels Alloy used. The exporter
endpoint is not published on the host. The Rails Prometheus exporter is
disabled, so vmagent does not scrape the Dawarich application container.

## Storage

All persistent paths remain inside the
`vm-pool/apps/services/dawarich` dataset.

| Host path             | Container path                 | Used by        | Purpose                            |
| --------------------- | ------------------------------ | -------------- | ---------------------------------- |
| `./data/public`       | `/var/app/public`              | App, worker    | Generated public assets            |
| `./data/storage`      | `/var/app/storage`             | App, worker    | Application storage                |
| `./data/watched`      | `/var/app/tmp/imports/watched` | App, worker    | Watched GPS imports                |
| `./data/app-tmp`      | `/var/app/tmp`                 | App            | PID, cache, socket, and home paths |
| `./data/sidekiq-tmp`  | `/var/app/tmp`                 | Worker         | Worker cache and home paths        |
| `./data/redis`        | `/data`                        | Redis          | Persistent Redis snapshots         |
| `./data/db`           | `/var/lib/postgresql/data`     | PostGIS        | Database cluster                   |
| `./backups/db-backup` | `/backup`                      | Backup sidecar | GPG-encrypted database backups     |

## Secrets

Secrets are managed in `secret.sops.env`, committed SOPS-encrypted, and
decrypted to `.env` during deployment.

| Variable                           | Purpose                                                                                                             |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `DOMAINNAME`                       | Base domain for Traefik routing                                                                                     |
| `DAWARICH_SECRET_KEY_BASE`         | Rails secret key base                                                                                               |
| `DAWARICH_DB_PASSWORD`             | PostGIS password for the Dawarich database user                                                                     |
| `DAWARICH_REDIS_PASSWORD`          | Redis authentication password                                                                                       |
| `DAWARICH_OTP_PRIMARY_KEY`         | Primary key for encrypted OTP attributes                                                                            |
| `DAWARICH_OTP_DETERMINISTIC_KEY`   | Deterministic key for encrypted OTP attributes                                                                      |
| `DAWARICH_OTP_KEY_DERIVATION_SALT` | Key-derivation salt for encrypted OTP attributes                                                                    |
| `DAWARICH_ARCHIVE_ENCRYPTION_KEY`  | Dawarich archive encryption key                                                                                     |
| `DAWARICH_MOBILE_PROXY_TOKEN`      | Official mobile router header secret                                                                                |
| `OIDC_CLIENT_ID`                   | Client ID of the dedicated confidential Pocket ID client **Dawarich**; do not reuse the Forward Auth or TREK client |
| `OIDC_CLIENT_SECRET`               | Client secret of the same Pocket ID client **Dawarich**                                                             |
| `NOTIFICATIONS_EMAIL_FROM`         | Sender address for Dawarich application email                                                                       |
| `NOTIFICATIONS_EMAIL_HOST`         | SMTP server for Dawarich application email                                                                          |
| `NOTIFICATIONS_EMAIL_DOMAIN`       | SMTP HELO domain for Dawarich application email                                                                     |
| `NOTIFICATIONS_EMAIL_USERNAME`     | SMTP username for Dawarich application email                                                                        |
| `NOTIFICATIONS_EMAIL_PASSWORD`     | SMTP password for Dawarich application email                                                                        |
| `NOTIFICATIONS_EMAIL_PORT`         | SMTP port for Dawarich application email                                                                            |
| `DB_ENC_PASSPHRASE`                | GPG passphrase for database backup files                                                                            |

`dawarich-init` checks every required decrypted value before changing runtime
permissions. It exits unsuccessfully if any value is empty or equals
`CHANGE_ME`, which blocks deployment with placeholder domain, SMTP, database,
Redis, mobile proxy, OIDC, application, or backup settings. PostGIS and Redis
require successful init completion before startup, so a placeholder database
password cannot initialize PostGIS; the application and worker start only after
those backends are healthy.

<!-- dprint-ignore -->
!!! warning "Store the OIDC secrets before merging"
    `dawarich-init` rejects an empty or `CHANGE_ME` `OIDC_CLIENT_ID` or
    `OIDC_CLIENT_SECRET`. If either value is missing when the change deploys,
    init fails and the whole stack stays down: web UI, Sidekiq, PostGIS, Redis,
    and mobile and third-party ingestion. Complete steps 1 and 2 of
    [Owner Setup](#owner-setup) before merging.

<!-- dprint-ignore -->
!!! danger "Encryption keys are data dependencies"
    Never rotate `DAWARICH_SECRET_KEY_BASE`, any `DAWARICH_OTP_*` key,
    `DAWARICH_ARCHIVE_ENCRYPTION_KEY`, or `DB_ENC_PASSPHRASE` without a tested
    migration or restore plan. Losing or changing them can make application
    data, archived data, OTP attributes, or database backups unreadable.

## First-Run Setup

1. From the repository root on TrueNAS, provision the Dawarich host
    prerequisites:

    ```sh
    sudo bash scripts/truenas-prep-app.sh dawarich
    ```

    The helper ensures that the `svc-app-dawarich` group uses GID 3128, adds
    `truenas_admin` as an auxiliary member for access to mode `770` runtime
    directories, creates the `svc-app-dawarich` user with UID 3128 and that
    primary group, and creates the `vm-pool/apps/services/dawarich` child dataset
    without discarding an existing checkout. It is idempotent and stops on
    account ID collisions or before creating a missing dataset while Dawarich is
    running.
2. Manually add a unique, high-entropy `DAWARICH_MOBILE_PROXY_TOKEN`, replace
    every shared `CHANGE_ME` value in `secret.sops.env`, then re-encrypt the file
    with SOPS. Do not reuse a Dawarich API key as the proxy token.
3. Create the Pocket ID client and store `OIDC_CLIENT_ID` and
    `OIDC_CLIENT_SECRET` as described in steps 1 and 2 of
    [Owner Setup](#owner-setup). `dawarich-init` fails without them.
4. Run a full `dccd.sh` deployment so `_bootstrap` creates
    `dawarich-backend` before vmagent and Dawarich.
5. Confirm `dawarich-init` validates the decrypted values and completes before
    PostGIS or Redis starts; the application and worker then wait for the
    backends to become healthy.
6. Open `https://dawarich.${DOMAINNAME}` through Traefik Forward Auth and sign
    in with the upstream seeded
    account.
7. **Immediately change the seeded `demo@dawarich.app` / `safepassword`
    credentials before importing data or configuring a GPS client.**
8. Link the account to Pocket ID with step 4 of [Owner Setup](#owner-setup).
    The Dawarich account email must match the verified Pocket ID email.
9. Create a separate Dawarich API key for each GPS client.
10. For the official iOS app 2.5 or later, configure the server URL, API key,
    and custom proxy header described under [Official iOS App](#official-ios-app).
11. Configure third-party clients to use only the applicable exact ingestion
    endpoint. GPSLogger and PhoneTrack use `/api/v1/owntracks/points`. These
    endpoints bypass Forward Auth only for `POST` and still require Dawarich
    API-key authentication.

## Security Model

- The Rails application and Sidekiq worker run the upstream role-specific
    `web-entrypoint.sh` and `sidekiq-entrypoint.sh` scripts directly as
    `svc-app-dawarich` (`3128:3128`). The web command is explicitly
    `bin/rails server -p 3000 -b ::`.
- `dawarich-init` is the only application-specific root process. It retains
    only `CHOWN`, `FOWNER`, and `DAC_OVERRIDE`; the latter is required to traverse
    mode `770` runtime paths on repeat deployments. It rejects empty or
    `CHANGE_ME` required values, prepares the writable paths, and exits before
    PostGIS, Redis, or the application starts.
- The app, worker, Redis, and exporter use read-only root filesystems,
    `no-new-privileges`, and dropped Linux capabilities.
- The official PostGIS image retains its root-start entrypoint so it can
    initialise ownership and then drop to its internal PostgreSQL user.
- PostGIS, Redis, database backup access, and metrics stay on the internal
    backend network. The backup job sets `ENABLE_NOTIFICATIONS=FALSE` and does not
    join the frontend network. Only the web application is routed through
    Traefik.
- The web UI and unspecified routes use `chain-auth-dawarich@file`, combining
    the loose rate limit, Forward Auth, and Dawarich-specific secure headers. Its CSP
    permits `connect-src 'self' https: wss:`. HTTPS supports upstream's
    user-configurable vector, raster, and style basemap URLs; custom endpoints
    must use HTTPS because HTTP custom origins remain blocked. Explicit `wss:`
    supports ActionCable updates for the live map, family locations, tracks, and
    notifications because browsers do not consistently treat `'self'` as
    authorizing WSS. `worker-src 'self' blob:` stays unchanged, and the other
    directives remain restrictive.
- The chain uses `middlewares-rate-limit-loose` because Dawarich 1.24 page
    loads tripped the default limit with 429 responses on JS assets. The
    encoded-characters check, Forward Auth, and secure headers are unchanged.
- Inside Forward Auth, Dawarich signs users in with Pocket ID OIDC using PKCE
    (S256). `OIDC_AUTO_REGISTER=false` lets a Pocket ID sign-in link an
    existing Dawarich account with the same verified email but never create
    one. The Pocket ID client allows only the owner's group.
- `ALLOW_EMAIL_PASSWORD_LOGIN=true` keeps password sign-in as break-glass while
    OIDC is new. A follow-up sets it to `false` once Pocket ID sign-in is
    proven. Password registration stays off.
- `dawarich-auth-rtr` serves the Pocket ID callback and the account-link URL
    through the same `chain-auth-dawarich@file`, with access logs off because
    their query strings carry one-time credentials.
- With `SELF_HOSTED=true` on Dawarich 1.24.0, `/sidekiq` requires a signed-in
    Dawarich administrator account rather than separate dashboard credentials.
- The official mobile router uses `chain-no-auth@file` only when the request
    has the configured `X-Dawarich-Proxy-Token` and targets an allowlisted mobile
    API resource. `/api/v1/health` needs only the proxy token and returns no user
    data; every other mobile data endpoint also requires the user's Dawarich API
    key.
- The third-party ingestion router uses `chain-no-auth@file` only for `POST` to
    `/api/v1/owntracks/points`, `/api/v1/overland/batches`, or
    `/api/v1/traccar/points`; Dawarich API-key authentication still applies.
    Login, registration, `/api-docs`, all other methods and endpoints, and mobile
    requests without the proxy token stay behind Forward Auth.
- The TREK router accepts only `GET` on six read-only paths from the
    `api-trek` subnet, only on the internal `internal-api` entrypoint whose
    `ipAllowList` admits the consumer subnets. Dawarich API-key authentication
    still applies; see [TREK integration](#trek-integration).
- In the other direction, the app and worker join the internal `api-dawarich`
    network and reach TREK only through router `trek-api-dawarich` (`GET` on
    two read-only paths); TREK API-key authentication still applies. See
    [TREK integration (internal API consumer)](#trek-integration-internal-api-consumer).
- Forward Auth reduces exposure of the seeded demo administrator but does not
    replace rotating `demo@dawarich.app` / `safepassword` immediately.
- SOPS encrypts credentials at rest in Git. Decrypted `.env` files and all
    runtime/backup directories are gitignored.

## Backup and Restore

`dawarich-db-backup` is a one-shot job started by each full `dccd.sh`
deployment. It runs `backup-now` with `MODE=MANUAL` and has no intrinsic
scheduler, so its cadence follows `dccd`. The documented TrueNAS cron runs every
15 minutes with `-f`, which means the one-shot backup may run on every forced
full deployment. It writes ZSTD-compressed PostgreSQL dumps, GPG-encrypts them
with `DEFAULT_ENCRYPT=TRUE` and
`DEFAULT_ENCRYPT_PASSPHRASE=${DB_ENC_PASSPHRASE}`, and writes a SHA1 sidecar.
`DEFAULT_CLEANUP_TIME=2880` retains backup artifacts for 2880 minutes (48
hours). The image maps its internal backup account to the Dawarich service
identity with `USER_DBBACKUP=3128` and `GROUP_DBBACKUP=3128`.

The backup job depends on the healthy `dawarich` Rails service rather than only
PostgreSQL. This ordering lets startup migrations, data migrations, and seeding
finish before the dump can run.

The stack intentionally uses the unsupported
`docker.io/nfrastack/db-backup:4.9.2` v4 compatibility artifact from the actively
maintained nfrastack upstream project. Runtime restore
validation of v5.0.0 failed with an invalid bigint conversion. Version 4.9.2
keeps the proven v4 backup and restore workflow, not upstream support for this
tag. Pocket ID's backup-only exception does not cover Dawarich; see the
[v4 compatibility constraint](../BACKUP.md#v4-compatibility-constraint).
`ENABLE_NOTIFICATIONS=FALSE` keeps the one-shot
job backend-only; all `NOTIFICATIONS_EMAIL_*` values belong only to the Dawarich
application.

Runtime testing successfully decrypted the resulting GPG-encrypted,
ZSTD-compressed dump and restored it into a fresh PostgreSQL database.

ZFS snapshots and replication protect the complete Dawarich dataset, including
PostGIS, Redis, storage, public assets, watched imports, temporary paths, and
encrypted database backups. See [Backup Strategy](../BACKUP.md).

For a restore:

1. Preserve the SOPS secrets used by the backup, especially
    `DB_ENC_PASSPHRASE` and the Dawarich encryption keys.
2. Stop the Rails application and Sidekiq worker.
3. Restore file-backed paths from the same ZFS snapshot when a coordinated
    dataset rollback is required.
4. Verify the SHA1 sidecar, then use `DB_ENC_PASSPHRASE` to GPG-decrypt and
    ZSTD-decompress the dump.
5. Restore the resulting PostgreSQL dump into PostGIS.
6. Start the stack and verify the health endpoint, login, imports, and
    background jobs.

Prefer the application-level PostgreSQL dump for database recovery; use a
whole-dataset rollback only when all runtime paths must return to the same
point in time.

## Troubleshooting

### Password Sign-In Fails or the Account Is Locked

Dawarich 1.24.0 uses Devise lockable with `maximum_attempts = 10` and
`unlock_strategy = :both`: an unlock email, or automatic unlock after
`unlock_in = 1.hour`. The 7 failed sign-ins logged on 2026-12-15 around 22:21
are below the threshold, and the account may not be locked.

Try these options in order:

1. Wait one hour. A lock expires on its own.
2. Use **Forgot your password?** on the sign-in page. Dawarich emails a reset
    link, and resetting the password also unlocks the account.
3. As an administrator, set the user's password in **Settings → Users**. The
    1.24.0 release notes state that this also unlocks the account.
4. Use the Rails fallback on svlnas. Replace the email address.

    Unlock the account:

    ```sh
    sudo docker exec dawarich bin/rails runner 'User.find_by!(email: "you@example.com").unlock_access!'
    ```

    Email a password reset link:

    ```sh
    sudo docker exec dawarich bin/rails runner 'User.find_by!(email: "you@example.com").send_reset_password_instructions'
    ```

    Both commands run as the container user with the container environment. No
    password appears in shell history.

    If the reset email does not arrive, set a new password directly. `read -rs`
    keeps it off the screen and out of shell history, and stdin keeps it out of
    the process list. This also unlocks the account:

    ```sh
    read -rsp 'New Dawarich password: ' pw && echo && printf '%s\n' "$pw" | sudo docker exec -i dawarich bin/rails runner 'u = User.find_by!(email: "you@example.com"); u.password = u.password_confirmation = $stdin.gets.chomp; u.save!; u.unlock_access!; puts "password set"'; unset pw
    ```

### Pocket ID Sign-In Errors

#### OpenID Connect Email Not Verified

Dawarich shows:

> Your OpenID Connect email is not verified. Verify it with the provider, then
> try again — or sign in with your existing password.

Pocket ID sent `email_verified=false` for this user. In Pocket ID, open
**Administration → Users**, select the user, click **Mark as verified** (or tick
**Email address is verified** on newer releases), and click **Save**. Then
sign in with Pocket ID again. With Pocket ID emails turned on, the user can
instead verify through the emailed link; see
[Email verification](https://pocket-id.org/docs/setup/user-management#email-verification).
Do not enable **Emails verified by default** as a shortcut: it would mark
unchecked addresses as verified for every Pocket ID client, so verify each user
individually.

#### Other Errors

| Symptom                                                  | Cause                                                                 | Fix                                                                                                  |
| -------------------------------------------------------- | --------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| Redirect URI mismatch                                    | The Pocket ID callback URL differs from `OIDC_REDIRECT_URI`           | Set the callback to exactly `https://dawarich.${DOMAINNAME}/users/auth/openid_connect/callback`      |
| PKCE error                                               | PKCE is off on one side                                               | Turn PKCE on in the Pocket ID client and keep `OIDC_PKCE_ENABLED=true`                               |
| Account "requires an administrator"                      | No Dawarich account has the Pocket ID email, and auto-register is off | Make the Pocket ID email match the existing Dawarich account email                                   |
| "Provider unavailable"                                   | Discovery against `OIDC_ISSUER` failed                                | Check that the `dawarich` container can reach `https://id.${DOMAINNAME}`                             |
| No **Pocket ID** button                                  | `OIDC_CLIENT_ID` or `OIDC_CLIENT_SECRET` is missing                   | Store both values with step 2 of [Owner Setup](#owner-setup); `dawarich-init` would also have failed |
| Forward Auth sign-in appears again or the callback fails | The Forward Auth session expired during the flow                      | Reload Dawarich and start again                                                                      |

### HTTP 429 or Unstyled Pages

The chain uses the loose rate limit (average 500, burst 300). Under the default
limit, Dawarich 1.24 JS asset loads returned 429 responses, which can leave
pages, including the sign-in page, without scripts or styles. If 429 responses
return, check the Traefik logs for the Dawarich host and the affected paths.

### TREK Trip Import Errors

| Symptom                                                    | Cause                                                                                                    | Fix                                                                                                                        |
| ---------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| `404` for every call                                       | Wrong URL path, or the container is not on `api-dawarich`                                                | Set the URL to exactly `http://trek.internal-api:8446`; check that `dawarich` and `dawarich-sidekiq` joined `api-dawarich` |
| "TREK URL was rejected"                                    | `SELF_HOSTED` is not `true`, so the URL guard blocks the private address                                 | Keep `SELF_HOSTED: "true"` in Compose and redeploy                                                                         |
| Redirect error (HTTP 301)                                  | `X-Forwarded-Proto: https` is missing, so TREK's `FORCE_HTTPS` redirects                                 | Check that the router uses `chain-internal-api-trek@file`                                                                  |
| `401`, or the source shows as disabled                     | The TREK key was revoked, rotated or mistyped                                                            | Create a new key with the seven scopes and save it in Dawarich                                                             |
| `403`                                                      | The `trips` scope is missing                                                                             | Recreate the key with all seven scopes                                                                                     |
| Places, notes or bookings missing                          | The key lacks a section scope; TREK leaves the section out with `200`                                    | Recreate the key with all seven scopes                                                                                     |
| `404` on every call although the URL and network are right | `api-dawarich` has an IPv6 subnet; Ruby connects from an `fdd0::` address that `ClientIP` does not match | Recreate the network IPv4-only: [Recreating networks](../ARCHITECTURE.md#recreating-networks-after-a-configuration-change) |
| **Open in TREK** does not open                             | Dawarich builds the link from the internal TREK URL                                                      | Known limitation; open the trip in TREK at `https://trek.${DOMAINNAME}`                                                    |

## Upgrade Notes

- Renovate manages image updates. Review Dawarich release notes for migrations
    and breaking configuration changes before deployment.
- Take a current database backup and ZFS snapshot before major Dawarich or
    PostGIS changes.
- The application uses stop-first replacement so migrations complete before a
    replacement instance serves traffic.
- Treat a PostGIS major-version change as a database migration. Follow
    [Database Upgrades](../DATABASE-UPGRADES.md) rather than replacing the image
    in place.
- Do not rotate persistent encryption keys as part of a routine upgrade.
