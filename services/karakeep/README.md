# Karakeep

[Karakeep](https://karakeep.app/) is a self-hosted bookmark manager for links,
notes, and images, with full-text search and optional AI tagging.

## Why

Karakeep keeps saved content and its search index on locally managed storage.
The split web, worker, and search services isolate background crawling and
indexing from the user-facing application. Browser rendering is enabled in
Compose through a DHI browser and filtering proxy, with a mandatory Chromium
version floor and no active version exception.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/karakeep/compose.yaml)

## Access and Authentication

| Access path | Traefik authentication | Karakeep authentication |
| - | - | - |
| Web UI and all unspecified APIs | `chain-auth@file` | [Pocket ID OIDC](#pocket-id-sign-in) or local password |
| Allowlisted official mobile APIs | Proxy token header, then `chain-no-auth@file` after matching | Public discovery/exchange or API key/session for data |

The standard `karakeep-rtr` router remains behind `chain-auth@file`. The
higher-priority `karakeep-mobile-rtr` matches only the exact mobile route
envelope below when the request includes
`X-Karakeep-Proxy-Token: ${KARAKEEP_MOBILE_PROXY_TOKEN}`. It applies
`chain-no-auth@file`, strips the proxy token header, and then forwards the
request to Karakeep. A missing or incorrect token, a different method, or any
other path falls through to the standard SSO-protected router.

<!-- dprint-ignore -->
!!! warning "The proxy token is not Karakeep user authentication"
    The header only permits an allowlisted request to bypass interactive
    Forward Auth. Karakeep still authenticates user-data operations with the
    user's API key or session and applies its normal scope checks. Treat the
    proxy token as a secret because discovery and API-key exchange routes are
    public upstream.

### Trusted Sign-In Origins

`AUTH_TRUSTED_ORIGINS` is set to `https://karakeep.${DOMAINNAME}`, the same
value as `NEXTAUTH_URL`. Karakeep's sign-in flow accepts requests and
post-authentication redirects only from trusted origins: `NEXTAUTH_URL` and the
`karakeep://` mobile deep link are always trusted, and `AUTH_TRUSTED_ORIGINS`
adds to that list. The upstream default of `*` trusts whichever host the
request was addressed to, based on the `Host` or `X-Forwarded-Host` header.
Pinning the value limits sign-in to the published URL.

- Web sign-in works only at `https://karakeep.${DOMAINNAME}`. Reaching the web
    UI through a LAN IP or another hostname no longer allows signing in. This
    stack publishes only the Traefik hostname.
- The official mobile app is unaffected. API-key exchange and data calls use
    tRPC/API-key authentication and send no browser `Origin` header.
- Both routers are unchanged: `karakeep-rtr` stays behind `chain-auth@file`
    and `karakeep-mobile-rtr` keeps its proxy token gate.

### Mobile Route Envelope

The bypass, audited against official mobile app 1.11.1 at the pinned upstream
commit below, accepts only:

| Method | Path |
| - | - |
| `GET` | `/api/health` |
| `GET` | `/api/version` |
| `GET` | `/api/assets/{single-path-segment}` |
| `POST` | `/api/assets` |
| `GET` | `/api/trpc/{allowlisted-query-or-query-batch}` |
| `POST` | `/api/trpc/{allowlisted-mutation-or-mutation-batch}` |

The tRPC path must contain one of the following procedures or a
comma-separated batch made entirely from the corresponding method's list:

- **GET:** `config.clientConfig`; `bookmarks.getBookmarks`,
    `bookmarks.getBookmark`, `bookmarks.searchBookmarks`,
    `bookmarks.getReadingProgress`; `lists.list`, `lists.stats`, `lists.get`,
    `lists.getListsOfBookmark`; `tags.list`, `tags.get`; `highlights.getAll`,
    `highlights.getForBookmark`; `users.whoami`, `users.settings`, `users.stats`
- **POST:** `apiKeys.exchange`, `apiKeys.validate`, `apiKeys.revoke`;
    `bookmarks.createBookmark`, `bookmarks.updateBookmark`,
    `bookmarks.deleteBookmark`, `bookmarks.updateTags`,
    `bookmarks.summarizeBookmark`, `bookmarks.updateReadingProgress`;
    `lists.create`, `lists.edit`, `lists.delete`, `lists.addToList`,
    `lists.removeFromList`, `lists.leaveList`; `tags.create`, `tags.update`,
    `tags.delete`; `highlights.create`, `highlights.update`,
    `highlights.delete`; `users.updateSettings`, `users.deleteAccount`

`/api/health`, `/api/version`, `config.clientConfig`, `apiKeys.exchange`, and
`apiKeys.validate` are public in Karakeep itself, so the Traefik proxy token is
their authentication boundary in this deployment. Asset and other user-data
routes continue to require Karakeep API-key/session authentication and scope
checks. There are no separate mobile sync or push endpoints.

`/signup` is deliberately excluded. The native app opens that route in a
browser without custom headers, so registration remains behind SSO.

### Configure the Official Mobile App

In the mobile app's **Server Address** form, configure:

| Field | Value |
| - | - |
| Server URL | `https://karakeep.${DOMAINNAME}` |
| Custom header name | `X-Karakeep-Proxy-Token` |
| Custom header value | Decrypted `KARAKEEP_MOBILE_PROXY_TOKEN` |

The app accepts arbitrary custom header name/value pairs and applies them to
tRPC requests, health and version checks, uploads, and Karakeep-local asset
requests. It stores the settings in Expo SecureStore, but the values remain
visible in the configuration UI to anyone with access to the unlocked device.

Complete account creation through the SSO-protected web flow before signing in
from the native app. Browser crawling is separate from mobile authentication
and does not change the mobile route controls.

### Rotate the Mobile Proxy Token

1. Replace `KARAKEEP_MOBILE_PROXY_TOKEN` in `secret.sops.env` through the
    approved
    [SOPS editing workflow](../CONTRIBUTING.md#generating-random-sops-secrets).
2. Deploy the updated encrypted configuration.
3. Replace the custom header value on every configured mobile device.

The old token stops working immediately when the deployment takes effect.
Plan for mobile access to remain unavailable on each device until its stored
value is replaced.

### Upstream Mobile Authentication Evidence

These links are pinned to upstream commit
`a1a887d5a0c311aacfbe13fcc080b1ddef5b8175`:

- [Server Address custom-header configuration](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/apps/mobile/app/server-address.tsx#L113-L218)
- [tRPC custom-header injection](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/packages/shared-react/providers/trpc-provider.tsx#L42-L93)
- [Health, version, and local-asset requests](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/apps/mobile/lib/utils.ts#L46-L58)
- [Upload custom headers](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/apps/mobile/lib/upload.ts#L40-L71)
- [Asset authentication and scope checks](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/packages/api/routes/assets.ts#L15-L71)
- [tRPC authentication and public procedures](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/packages/trpc/index.ts#L136-L199)
- [API-key exchange and validation](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/packages/trpc/routers/apiKeys.ts#L132-L214)
- [Native sign-in flow](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/apps/mobile/app/signin.tsx#L67-L147)
- [Browser signup behavior](https://github.com/karakeep-app/karakeep/blob/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175/apps/mobile/app/signin.tsx#L255-L279)

## Pocket ID Sign-In

Karakeep 0.36.0 signs users in with native Pocket ID OIDC. These settings apply
to the `karakeep` web service only; the workers do not handle sign-in.

| Setting | Value |
| - | - |
| Discovery URL | `https://id.${DOMAINNAME}/.well-known/openid-configuration` (`OAUTH_WELLKNOWN_URL`) |
| Callback URL | `https://karakeep.${DOMAINNAME}/api/auth/callback/custom` (built from `NEXTAUTH_URL` and the provider ID `custom`) |
| Launch URL | `https://karakeep.${DOMAINNAME}` |
| Client credentials | `OAUTH_CLIENT_ID` and `OAUTH_CLIENT_SECRET`, from `KARAKEEP_OAUTH_CLIENT_ID` and `KARAKEEP_OAUTH_CLIENT_SECRET` |
| Provider name | `Pocket ID` (`OAUTH_PROVIDER_NAME`, the sign-in button label) |
| PKCE | Always on (S256); Karakeep has no setting for it |
| Scopes | `openid email profile` (upstream default) |
| Token endpoint authentication | `client_secret_basic` |
| Email account linking | On for a one-time link window (`OAUTH_ALLOW_DANGEROUS_EMAIL_ACCOUNT_LINKING=true`) |
| Password login | On as break-glass and for the mobile app (`DISABLE_PASSWORD_AUTH=false`) |
| Signups | Open behind Forward Auth (`DISABLE_SIGNUPS` unset, unchanged) |

### Authentication Tiers

1. Traefik Forward Auth (`chain-auth@file` on `karakeep-rtr`) gates every
    browser route, including the Pocket ID callback.
2. Karakeep then signs the user in with Pocket ID OIDC or the local password.

The mobile router `karakeep-mobile-rtr` is unchanged; see
[Access and Authentication](#access-and-authentication).

The browser returns from Pocket ID in the same session and already holds the
Forward Auth session for `karakeep.${DOMAINNAME}`. If that session expired
during the flow, reload Karakeep and start again.

Karakeep fetches the discovery document at sign-in, not at boot. If Pocket ID
is unreachable, Karakeep still starts, logs "Discovery fetch failed", and skips
the provider. The `karakeep` container reaches `https://id.${DOMAINNAME}` over
the `karakeep-frontend` bridge, in the same way Dawarich reaches Pocket ID.

Signing out of Karakeep ends only the Karakeep session. Karakeep has no
RP-initiated logout, and Pocket ID and Forward Auth stay signed in.

### Account Linking

Karakeep 0.36.0 resolves a Pocket ID sign-in in this order:

1. An existing link for the Pocket ID identity (provider and subject) signs the
    user in.
2. Otherwise, with email account linking on, the Karakeep account with the same
    email is linked on first sign-in. Karakeep does not check the
    `email_verified` claim.
3. Otherwise, if no Karakeep account has that email, Karakeep creates a new
    account unless `DISABLE_SIGNUPS=true`. The first account on an empty
    instance becomes an administrator; later accounts get the `user` role.

With `OAUTH_ALLOW_DANGEROUS_EMAIL_ACCOUNT_LINKING=false`, implicit linking is
off and Karakeep 0.36.0 blocks better-auth's explicit link endpoints. An
existing password account can then never be joined to Pocket ID. The compose
file therefore opens a one-time link window with `true`.

<!-- dprint-ignore -->
!!! warning "Link window risk"
    While linking is on, any Pocket ID user allowed on the Karakeep client
    whose Pocket ID email equals another Karakeep user's email gets that
    account on first sign-in. The mitigations are the Pocket ID client
    restricted to the owner's group, Forward Auth as the outer gate, verified
    Pocket ID emails, and closing the window in a follow-up.

After each existing user has linked, a follow-up sets
`OAUTH_ALLOW_DANGEROUS_EMAIL_ACCOUNT_LINKING` to `false`. Linked users keep
signing in, because Karakeep looks up the account by provider and subject.

### Mobile App Impact

The official mobile app (1.11.1) has no SSO. It signs in with email and
password (tRPC `apiKeys.exchange`) or with an API key.

- Password sign-in from the app keeps working while
    `DISABLE_PASSWORD_AUTH=false`.
- A user who signs in only through Pocket ID creates an API key in the web UI
    (**Settings → API Keys**) and enters it in the app.
- With `DISABLE_PASSWORD_AUTH=true`, `apiKeys.exchange` fails with "Password
    authentication is currently disabled". Every mobile client must switch to
    an API key before password login is turned off.

### Owner Setup

1. In Pocket ID (`https://id.${DOMAINNAME}`), open **Administration → OIDC
    Clients → Add client** and set:

    - Name: `Karakeep`
    - **Callback URLs**:
        `https://karakeep.${DOMAINNAME}/api/auth/callback/custom`
    - **PKCE**: on
    - **Public Client**: off
    - **Logout Callback URLs**: leave empty. Karakeep has no RP-initiated
        logout.
    - **Logo**, **Light** slot (shown on the light theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/karakeep.svg` (black
        glyph) into **Search icons or paste an image URL** and choose **Use as
        light logo**.
    - **Logo**, **Dark** slot (shown on the dark theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/karakeep-light.svg`
        (white glyph) and choose **Use as dark logo**.

    If a URL is rejected, use the PNG versions instead:
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/karakeep.png` and
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/karakeep-light.png`.

    Create the client and copy the Client ID and Client secret. Pocket ID shows
    the secret only once. Set **Client Launch URL** to
    `https://karakeep.${DOMAINNAME}` and save. On the **Access** tab, under
    **Allowed User Groups**, tick only the owner's group (not **All users**) and
    save.
2. For every Pocket ID user who will sign in to Karakeep, before their first
    sign-in:

    - Open **Administration → Users**, select the user, click **Mark as
        verified** (or tick **Email address is verified**), and click
        **Save**. Karakeep links regardless of `email_verified`, so this
        Pocket ID check is the only confirmation that the address belongs to
        the user.
    - Confirm that the Pocket ID email exactly matches the user's Karakeep
        account email. Linking is by email.

    Do not turn on Pocket ID's **Emails verified by default**. It would mark
    unchecked addresses as verified for every Pocket ID client.
3. Before merging, store both values from the workstation. Replace
    `<worktree>` with the path of the repository checkout:

    ```powershell
    Set-Location <worktree>
    mise install sops
    Invoke-SopsOp -File services/karakeep/secret.sops.env -Variable KARAKEEP_OAUTH_CLIENT_ID,KARAKEEP_OAUTH_CLIENT_SECRET
    ```

    The command prompts for each value and writes it SOPS-encrypted to
    `secret.sops.env`. Commit the re-encrypted file to the PR branch.
    `karakeep-init` fails closed while either value is empty, `CHANGE_ME`, or
    `GENERATE`, which keeps Karakeep from starting.
4. After merging, deploy on svlnas:

    ```sh
    dccd-app karakeep
    ```

5. Open `https://karakeep.${DOMAINNAME}`, pass Forward Auth, and click **Sign
    in with Pocket ID**. Confirm that you land in the existing account with the
    existing bookmarks.

### Close the Link Window

Once every existing user has signed in with Pocket ID and landed in their own
account, set `OAUTH_ALLOW_DANGEROUS_EMAIL_ACCOUNT_LINKING` to `false` in
`compose.yaml` through a PR (tracked in a follow-up issue) and deploy it.

Turning off password login (`DISABLE_PASSWORD_AUTH=true`) is optional. Do it
only after every mobile client uses an API key and the Pocket ID path is
proven, because administrators then have no password break-glass.

### Sign-In Evidence

A runtime test with Podman used the pinned image digest, UID `3130`, a
read-only root, and `cap_drop: ALL`:

- The sign-in page showed the **Pocket ID** button.
- Against a stub issuer, `POST /api/auth/sign-in/social` with
    `{"provider":"custom"}` returned `200` with an authorize URL carrying
    `client_id`, scope `openid email profile`, redirect URI
    `.../api/auth/callback/custom`, and `code_challenge_method=S256`.

A real Pocket ID round trip was not verified. `tests/karakeep/oidc.bats`
(CI-only) checks the settings, the `karakeep-init` credential check, and that
both credentials are SOPS-encrypted.

### Sign-In Errors

| Symptom | Cause | Fix |
| - | - | - |
| "Provider not found"; the log shows "Discovery fetch failed" | Karakeep could not fetch the discovery document | Check that Pocket ID is up and the `karakeep` container reaches `https://id.${DOMAINNAME}` |
| "account not linked" | Linking is off, or the Pocket ID email differs from the Karakeep account email | Make the emails match exactly. After the link window closed, linking needs `OAUTH_ALLOW_DANGEROUS_EMAIL_ACCOUNT_LINKING=true` again |
| Pocket ID reports a redirect URI mismatch | The client callback URL differs from Karakeep's | Set the callback to exactly `https://karakeep.${DOMAINNAME}/api/auth/callback/custom` |

## Architecture

- **Active images**: `ghcr.io/karakeep-app/karakeep:0.33.2`,
    `dhi.io/playwright:1.63.0-debian13`, `docker.io/ubuntu/squid:7.2-26.04_edge`,
    `docker.io/getmeili/meilisearch:v1.54.0`, and
    `docker.io/tiredofit/db-backup:4.1.100`
- **Application user/group**: `3130:3130` (`svc-app-karakeep`) for the web,
    worker, Meilisearch, and database backup processes
- **Reverse proxy**: Traefik with `chain-auth@file` by default and a
    token-gated mobile route allowlist
- **Process model**: split web and worker processes with
    `USING_LEGACY_SEPARATE_CONTAINERS=true`

The upstream all-in-one image normally starts the web and workers under
s6-overlay as root. This stack launches each process directly under the
dedicated service account. The web process runs database migrations before
starting the server.

### Services

| Container | Role |
| - | - |
| `karakeep` | Web UI and API on the internal container port `3000` |
| `karakeep-browser-proxy` | Stateless Squid proxy; filters browser HTTP(S) to public websites |
| `karakeep-chrome` | DHI browser with a mandatory Chromium version floor |
| `karakeep-db-backup` | One-shot encrypted SQLite backup sidecar |
| `karakeep-init` | Validates required settings and assigns runtime directory ownership |
| `karakeep-meilisearch` | Full-text search engine on the internal port `7700` |
| `karakeep-workers` | Background crawling, asset processing, indexing, and optional AI work |

### Browser Rendering and Screenshots

**Browser rendering is enabled by default in Compose.**
`CRAWLER_HEADLESS_BROWSER=true` and
`BROWSER_WEB_URL=http://karakeep-chrome:9222` configure browser crawling.
The web service waits for healthy Chrome, which waits for a healthy Squid
proxy. Neither browser nor proxy has a profile. Normal deployment recreates
changed browser definitions; no profile-related manual shutdown is required.

The browser is `dhi.io/playwright:1.63.0-debian13`, initially tag-only
under the repository's DHI adoption rule; Renovate will add the digest pin.
A fresh pull reported Chromium `153.0.8010.52`
from the actual binary on a disposable rootful Podman VM.
The shared read-only `../shared/config/browser/launch.mjs` rejects versions
below that floor. Neither stack sets `BROWSER_ALLOW_UNPATCHED_VERSION`;
the launcher's retained exact-version exception compatibility is dormant,
so older cached `153.0.8010.47` images fail closed. See
[verified image references and security scope](../ARCHITECTURE.md#browser-egress-policy-public-websites-only).
This binary-version check is not a production deployment, full application
revalidation, or a claim that all CVEs are fixed.

The Node launcher provides a stable IPv4 TCP CDP relay on port `9222` to Chromium's
loopback port `9223`. The Node health check verifies `/json/version` and its
WebSocket URL.
No custom image publication is needed.

Chrome runs as DHI's `65532:65532`, joins only the internal
IPv4 `karakeep-browser` network, and waits for a healthy Squid proxy. It has
no published ports, Traefik labels, frontend, or backend membership.
Its command sets `--proxy-server=http://karakeep-browser-proxy:3128`,
`--proxy-bypass-list=<-loopback>` (removes the implicit loopback bypass),
`--disable-quic`, and
`--force-webrtc-ip-handling-policy=disable_non_proxied_udp`.

Chrome has a default 2 GiB memory allowance
and the proxy adds `${BROWSER_PROXY_MEM_LIMIT:-256m}`. Chrome uses
a fixed 512-task cap (processes and threads); the proxy retains its
separate 100-PID limit. The browser cap provides initial headroom, not a
production capacity guarantee. Changes require a reviewed Compose edit;
no environment override is supported. Size the
host for both in addition to the web, worker, Meilisearch, init, and backup
containers.

#### Public-Website-Only Browser Proxy

`karakeep-browser-proxy` uses the operator-approved, digest-pinned Canonical
`docker.io/ubuntu/squid:7.2-26.04_edge` image and mounts
`../shared/config/browser/squid.conf` read-only. The policy permits
only eligible public destinations on ports `80`/`443`, with `CONNECT`
restricted to `443`.
See the [shared browser egress policy](../ARCHITECTURE.md#browser-egress-policy-public-websites-only)
for private/reserved IPv4, native IPv6, and transition-address filtering.

The proxy runs as `65534:65534`, with a read-only root, `cap_drop: ALL`,
`no-new-privileges`, a 100-PID limit, and only `/tmp` and `/var/spool/squid`
as writable tmpfs scratch. Squid saves `netdb.state` to `/var/spool/squid`
hourly.
It has no published ports, persistent state, disk cache, or URL access log.
Its bundled Perl health check requires an HTTP `403` for a loopback
destination. Both services use `config.watch=../shared/config/browser`
and `config.sha256` so the launcher and policy are watched together.
Config changes trigger recreation on deployment. No new secret, database,
or host dependency is required.

Internal-site crawling is intentionally unsupported. Do not add `DIRECT`
fallbacks, proxy bypass rules, or extra Chrome egress networks to restore it.

#### Browser Threat Model

<!-- dprint-ignore -->
!!! warning "Browser hardening does not patch the image"
    Chrome processes attacker-controlled HTML, JavaScript,
    media, and subresources. The launcher's `--no-sandbox` option is an
    explicit residual browser-engine risk, not a safe operating mode.
    Filtering browser HTTP(S) does not make Chrome
    zero-day-proof or fully contain a native-code compromise. Chrome can
    still reach its web, worker, and proxy peers on the shared internal
    control network.

Chrome has an explicit non-root identity, `init: true`,
a read-only root filesystem, `no-new-privileges=true`, all capabilities dropped, a
`/tmp` tmpfs, a 2 GiB default memory limit, and a
fixed 512-task cap. Network
isolation prevents direct attachment to the frontend and backend application
networks. The internal browser network necessarily includes Karakeep web,
workers, and the proxy, so these peers can reach DevTools. Removing Chrome's
direct internet route and filtering its HTTP(S) requests reduces exposure;
it does not isolate a compromised native browser from those peers.

Karakeep validates HTTP(S) URLs, resolved A/AAAA addresses, redirects, and
browser subrequests against private and reserved address ranges. No internal
hostname allowlists are configured in this deployment. The plain HTTP crawling
path pins the validated DNS result. The browser HTTP(S) path uses Squid's
destination checks rather than relying only on app-side validation before
browser resolution. This targets redirect/subresource SSRF; it is not a
blanket guarantee against every DNS-rebinding or native-code attack;
complete DNS-rebinding protection has not been established. The
web/worker plain HTTP path and optional AI calls retain their own egress and
are not forced through this browser proxy. Review the upstream
[security considerations](https://docs.karakeep.app/administration/security-considerations/)
and the
[source revision reviewed for this deployment](https://github.com/karakeep-app/karakeep/tree/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175)
when changing crawler or network controls.

#### Troubleshooting Browser Readiness

For failed TrueNAS deployments, review DCCD's
[failure diagnostics](../ARCHITECTURE.md#shell-script-logging).
Check the launcher's error logs and selected container state/health output.
The Node launcher exits nonzero on an unexpected browser exit (even code `0`)
or a fatal relay error, allowing the configured on-failure restart policy to
act. Explicit TERM/INT requests trigger normal shutdown; health failure alone
does not restart the container.

#### Browser Remediation Status

Historical synthetic DHI browser/proxy checks are recorded in
[Browser Runtime Validation](../ARCHITECTURE.md#browser-runtime-validation).
They used Chromium `153.0.8010.47` with the former exception and 100-PID
limits, and cover the worker's Playwright client, not the full signup/bookmark
job flow or production TrueNAS. The newly verified binary meets the
`153.0.8010.52` floor; those older results do not validate its application
workflows. No version exception is active. See
[current version policy and residual risks](../ARCHITECTURE.md#browser-egress-policy-public-websites-only).

### Security Model

- `karakeep-init` creates `./backups/db-backup`, then chowns it and both data
    directories to `3130:3130` before the runtime services start. It reaches the
    backup child through the `./backups:/backups` parent mount.
- The web, worker, and Meilisearch containers run as `3130:3130`.
- `karakeep-db-backup` starts s6 as root, then uses `USER_DBBACKUP=3130` and
    `GROUP_DBBACKUP=3130` to drop the backup process to the app-owned identity.
    It has no network and accesses Karakeep data only through a read-only mount.
- The backup sidecar drops all capabilities and adds only `CHOWN`,
    `DAC_OVERRIDE`, `FOWNER`, `SETGID`, `SETUID`, and `SETPCAP`.
    `DAC_OVERRIDE` is runtime-proven necessary for s6 to create root-owned
    runtime paths before dropping privileges; the others are the documented s6
    path-preparation and privilege-drop set.
- The web, worker, and Meilisearch containers use read-only root filesystems,
    `no-new-privileges=true`, dropped capabilities, PID limits, and memory
    limits. The backup sidecar omits the read-only root filesystem required by
    s6 but retains the other controls.
- Chrome uses DHI's non-root identity, a read-only root filesystem,
    `no-new-privileges=true`, dropped capabilities, `init: true`, a `/tmp`
    tmpfs, and explicit memory and PID limits. Its `/json/version` check
    gates web startup.
- The stateless browser proxy uses `65534:65534`, distinct from DHI.
    It has a read-only root, dropped capabilities, and bounded resources.
    Chrome waits for its denial-check health probe.
- Only the web container is routed through Traefik. Meilisearch remains on the
    internal backend network. Chrome is internal-browser-network-only; only the
    browser proxy joins the browser egress bridge.

## Volumes and Networks

### Volumes

| Host path | Container path | Used by | Purpose |
| - | - | - | - |
| `./backups` | `/backups` | Init | Creates and assigns ownership of the `db-backup` child |
| `./backups` | `/backup-data` | Database backup | Parent mount; output is written below `/backup-data/db-backup` |
| `./data/karakeep` | `/data` | Web, workers | SQLite database and saved assets |
| `./data/karakeep` | `/karakeep-data` (`:ro`) | Database backup | Read-only source containing `db.db` |
| `./data/meilisearch` | `/meili_data` | Meilisearch | Regeneratable full-text search index |
| `../shared/config/browser/launch.mjs` | `/opt/browser/launch.mjs` (`:ro`) | Chrome | Shared version gate and CDP relay; no persistent browser data |
| `../shared/config/browser/squid.conf` | `/etc/squid/squid.conf` (`:ro`) | Browser proxy | Shared public-website-only policy; no persistent proxy data |

### Networks

| Network | Members and purpose |
| - | - |
| `karakeep-backend` | Web, workers, and Meilisearch; internal application and search traffic |
| `karakeep-browser` | Web, workers, Chrome, and browser proxy; internal CDP and HTTP proxy traffic |
| `karakeep-browser-egress` | Browser proxy only; outbound connections to permitted public websites |
| `karakeep-frontend` | Web and workers; Traefik access plus outbound crawling and optional AI calls |

Karakeep joins no OpenClaw network. OpenClaw's read-only Karakeep MCP server
reaches the API only through the
[Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) router
`karakeep-api-openclaw`: `GET` on the search and single-bookmark paths, from
the `api-openclaw` subnet only, forwarded over `karakeep-frontend`.
See [OpenClaw: Karakeep Access](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/README.md#karakeep-access-read-only) for the
`bookmarks:read` API key, agent configuration, and setup steps.

## Secrets

Store these values in `secret.sops.env`, committed only in SOPS-encrypted form
and decrypted to `.env` during deployment. Do not commit plaintext values.

| Variable | Classification | Purpose |
| - | - | - |
| `DB_ENC_PASSPHRASE` | Required secret | Encrypts the `karakeep-db-backup` SQLite backup |
| `DOMAINNAME` | Required config | Base domain for Traefik routing and NextAuth |
| `KARAKEEP_NEXTAUTH_SECRET` | Required secret | Random secret used to protect Karakeep authentication sessions |
| `KARAKEEP_MEILI_MASTER_KEY` | Required secret | Random Meilisearch master key |
| `KARAKEEP_MOBILE_PROXY_TOKEN` | Required secret | Authenticates the official mobile client's Traefik bypass |
| `KARAKEEP_OAUTH_CLIENT_ID` | Required secret | Pocket ID OIDC client ID ([Owner Setup](#owner-setup)) |
| `KARAKEEP_OAUTH_CLIENT_SECRET` | Required secret | Pocket ID OIDC client secret ([Owner Setup](#owner-setup)) |
| `KARAKEEP_OPENAI_API_KEY` | Optional secret | User-supplied OpenAI API key for automatic AI tagging |

Before rollout, ensure every required variable above exists in the
SOPS-encrypted service file. Add or rotate `KARAKEEP_MOBILE_PROXY_TOKEN` only
through the approved
[SOPS editing workflow](../CONTRIBUTING.md#generating-random-sops-secrets).
Store `KARAKEEP_OAUTH_CLIENT_ID` and `KARAKEEP_OAUTH_CLIENT_SECRET` from the
Pocket ID client as described in [Owner Setup](#owner-setup).
Do not regenerate or replace the other values during rollout. Preserve
`DB_ENC_PASSPHRASE` with the SOPS-encrypted service secrets because backups
cannot be decrypted without it.

`KARAKEEP_OPENAI_API_KEY` must be populated through SOPS to enable automatic AI
tagging. Leave it empty to keep automatic AI tagging disabled.

## Database Backup

The `karakeep-db-backup` sidecar (`tiredofit/db-backup`) produces an
application-consistent SQLite backup independently of the broader dataset
coverage:

| Property | Value |
| - | - |
| Cadence | One-shot — runs whenever a full `dccd.sh`/`dccd-all` deployment starts it (`MODE=MANUAL`, `MANUAL_RUN_FOREVER=FALSE`, then exits); cadence follows the operator's deployment/cron schedule, documented as every 15 minutes with `-f` on TrueNAS |
| Source | `/karakeep-data/db.db` (`./data/karakeep/db.db` on the host, mounted read-only); the result is a binary database copy, not a plain-text SQL dump |
| Consistency | SQLite Online Backup API while Karakeep remains online in WAL mode (`DB_WAL_MODE=true`) |
| Compression | ZSTD |
| Checksum | SHA1 sidecar file |
| Encryption | GPG, via `DB_ENC_PASSPHRASE` |
| Retention | 2880 minutes (48 hours) |
| Output | `services/karakeep/backups/db-backup/` |

The sidecar mounts the parent `./backups` directory at `/backup-data` and sets
`DEFAULT_FILESYSTEM_PATH=/backup-data/db-backup`. The image resets read-write
mount roots to root ownership during startup, while the pre-owned child keeps
the `3130:3130` ownership assigned by `karakeep-init`. Host output therefore
remains exactly `./backups/db-backup`.

The `*-db-backup` container name lets the default `dccd.sh -B` check discover
the job. `dccd-all` verifies that `karakeep-db-backup` exited successfully and
finished within the previous 48 hours; see
[Backup Strategy § Application-Level Database Backups](../BACKUP.md#application-level-database-backups)
for the full freshness-check mechanics.

The database backup does not include `./data/karakeep/assets`. These saved
assets are **critical mutable file state** and remain protected by the
`vm-pool` ZFS snapshot, replication, and off-site layers. The
`./data/meilisearch` directory is a regeneratable search index and is protected
by the same storage layers, but it does not need application-level backup.

### Synthetic Backup and Restore Validation

On September 13, 2026, the production Karakeep image, backup image, reduced
capability set, and `3130:3130` backup identity passed an end-to-end synthetic
test with Podman 5.8.6 while the source database remained live in WAL mode.
This was not a production deployment or a test on the TrueNAS host.

| Stage | Evidence |
| - | - |
| Source | Karakeep 0.33.2 ran in WAL mode against the real `/data/db.db` schema; `karakeep-backup-sentinel` was inserted into a synthetic `synthetic_restore_probe` table |
| Backup | The exact pinned `tiredofit/db-backup:4.1.100` image started s6 as root with the reduced capability set, dropped the backup process to `3130:3130`, and produced exactly one encrypted GPG+ZSTD `sqlite3_db_*.sqlite3.zst.gpg` artifact, its `.sha1` sidecar, and the `latest-sqlite3_db` symlink |
| Artifact | SHA1 verification and GPG passphrase decryption passed; ZSTD decompression produced a binary file with the `SQLite format 3` header |
| Restore | The database was restored into a disposable volume with the configured Karakeep service-account ownership, opened with Karakeep's own `better-sqlite3` runtime, and returned `ok` from `PRAGMA integrity_check`; the sentinel row matched |

**Restore guidance:** see
[Backup Strategy § Restore a Database Dump](../BACKUP.md#restore-a-database-dump)
for the decrypt, decompress, WAL/SHM cleanup, ownership restore, integrity
check, and restart procedure.

## First-Run Setup

The aliases from `/mnt/vm-pool/apps/scripts/aliases.sh` must already be sourced
in the current TrueNAS shell. The SOPS-encrypted service file must contain all
required values from [Secrets](#secrets). Preserve existing values when
provisioning the mobile proxy token.

1. Pull the repository changes and decrypt the committed SOPS secrets with the
    app-scoped alias:

    ```sh
    dccd-app karakeep
    ```

    On this first pass, dccd is expected to report that the `karakeep` TrueNAS
    Custom App configuration directory is missing and skip deployment. The pull
    and secret decryption still complete.

    **Do not start with `dccd-all`.** Traefik references the
    `karakeep-frontend` network before it exists; the Karakeep Custom App must
    create that network first.
2. From the updated TrueNAS checkout, provision the Karakeep host
    prerequisites:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh karakeep
    ```

    The idempotent helper creates or verifies the `truenas-apps.json`-declared
    `svc-app-karakeep` group and user with the configured matching IDs and
    primary group. It does not add `truenas_admin` as an auxiliary group member.
    It creates the `vm-pool/apps/services/karakeep` child dataset, staging and
    restoring the existing service directory when needed, then sets the app
    directory ownership and mode. It refuses account identity collisions or
    mismatches. See
    [Infrastructure](../INFRASTRUCTURE.md#karakeep-dataset) for storage details.
3. In the TrueNAS UI, create a Custom App named `karakeep` with this standalone
    YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/karakeep/compose.yaml
    services: {}
    ```

4. Run the canonical full deployment:

    ```sh
    dccd-all
    ```

    This decrypts the committed secrets, deploys Karakeep and its dependent
    integrations, runs the first one-shot database backup after Karakeep becomes
    healthy, and performs the default backup freshness check. Confirm that
    `karakeep-init` completes successfully and the browser proxy, Chrome,
    Meilisearch, web, and workers become healthy. Check the actual browser
    version is at least `153.0.8010.52`, with no exception warning.
5. Complete the application setup and validation:

    - Open `https://karakeep.${DOMAINNAME}` through Forward Auth and create the
        first Karakeep account, either with Pocket ID or a local password. The
        first account becomes the administrator.
    - Configure the registration and access policy.
    - Save a public JavaScript-rendered page and verify its rendered content
        and browser screenshot. Do not use a private/internal URL as a crawler test.
    - Save a test note, then verify that full-text search returns the bookmark
        and note.
    - Verify that `karakeep-db-backup` exited successfully and that
        `services/karakeep/backups/db-backup/` contains a fresh backup artifact.

    AI tagging remains disabled until `KARAKEEP_OPENAI_API_KEY` is configured.
6. Configure every official mobile client as described in
    [Configure the Official Mobile App](#configure-the-official-mobile-app),
    then verify sign-in, bookmark retrieval, and an asset upload.

## Upgrade Notes

- Renovate manages image updates. Review the
    [Karakeep releases](https://github.com/karakeep-app/karakeep/releases) before
    major upgrades.
- After DHI updates, verify the actual Chromium version in both browsers is
    at least `153.0.8010.52`, with no exception warning. The obsolete
    `BROWSER_ALLOW_UNPATCHED_VERSION` override is already absent from both
    stacks; do not restore it for an older cached image. The Playwright tag
    alone does not prove the running binary version or that all CVEs are fixed.
- The web container applies database migrations before startup and uses a
    stop-first update order so the replacement does not serve traffic before
    migrations finish.
- Before a planned upgrade, confirm a fresh `karakeep-db-backup` artifact exists
    and snapshot the complete `vm-pool/apps/services/karakeep` dataset so the
    SQLite database, saved assets, and Meilisearch index have a coordinated
    recovery point. For an already-blocked startup, use the recovery helper
    below rather than waiting for a new sidecar backup.
- Preserve the SOPS-encrypted secrets with the backup. The repository's ZFS
    snapshot, replication, and off-site strategy covers the child dataset; see
    [Backup Strategy](../BACKUP.md).

### Meilisearch Upgrades and Startup Recovery

[PR #823](https://github.com/DevSecNinja/truenas-apps/pull/823)
(`b50af84`, 2026-10-06) changed Meilisearch from `v1.41.0` to `v1.54.0`.
The reported logs explicitly rejected the older database format. Healthy
web, browser, and worker containers did not prove search was working; the
latest backup remained at October 6 because the startup dependency chain
blocked a new backup run.

Compose now sets `MEILI_UPGRADE_DB: "true"`. According to the upstream
[Meilisearch upgrade guide](https://www.meilisearch.com/docs/resources/migration/updating),
this option is supported since `v1.51` and upgrades databases created by
`v1.12` or later on startup. The reported `v1.41.0` database is within that
range. Renovate disables automerge for Meilisearch major, minor, and patch
updates so an operator can review compatibility and snapshot before deployment.

<!-- dprint-ignore -->
!!! warning "Snapshot before starting an upgrade"
    Meilisearch database upgrades are non-atomic. An interruption or failed
    upgrade can leave the index unusable. A healthy `/health` response is not
    proof of migration success: verify the `upgradeDatabase` task.
    Switching only the image back after migration is unsafe.

For this **existing installation**, prefer the generic
[snapshot-protected recovery helper](../BACKUP.md#snapshot-protected-app-recovery).
**Before first installing its code**, pause cron, let old DCCD processes
finish, wait for backup jobs, stop Karakeep, and take a manual protective
snapshot preserving its old configuration and decrypted secrets. Follow the
[first-install instructions](../BACKUP.md#first-installation-of-recovery-locking).
Do not obtain the helper through a normal deployment that could start the
migration before snapshotting.

Once the reviewed helper and matching locking changes are installed without
deploying, run as the deployment user, **not** with `sudo bash`:

```sh
cd /mnt/vm-pool/apps
bash scripts/truenas-recover-app.sh karakeep
```

For normal future use, the helper validates current coverage, waits for old
backup jobs, stops Karakeep's containers, and recursively snapshots its dataset
**before Git sync or decryption**. It then syncs without deploying, validates
target coverage, strictly pulls images, persists their IDs before freezing the
target Git revision, and deploys only Karakeep. It checks container image IDs
against that inventory, service health, current-run backup completion, and
Meilisearch's migration task.
Do not repeat first-run provisioning, recreate the Custom App, or regenerate
secrets. Other apps keep running, but all other DCCD operations for this
checkout are excluded; UI/manual Docker changes must not bypass that lock.

On failure, the maintenance marker and any created snapshot remain.
Before the first deployment attempt, sync, target-coverage, or pull failures
leave the app **stopped** with its pre-sync snapshot. Default to retrying the
**same command**, inspecting any active migration task first. Retries reuse
the original snapshot and may
resync until a target revision is frozen; afterwards Git revision and target
image drift are refused and Git sync is skipped. Do not delete `.dccd.lock`
or blindly remove the marker; see
[failure handling](../BACKUP.md#run-recovery). There is no automatic rollback.
Success removes the marker; manually paused bootstrap cron still needs
explicit re-enabling after acceptance.

Verify bookmark/note search, saved asset access, and a fresh encrypted `.gpg`
backup with its SHA1 sidecar, not just the October 6 backup. Completion checks
alone do not prove artifact encryption or recoverability; see
[backup checks and restore guidance](../BACKUP.md#how-they-run).
Retain the protective snapshot until acceptance, then use the **exact
`--cleanup` command printed by the helper**. No snapshot TTL or automatic old
snapshot deletion is applied. Retain the separate manual bootstrap snapshot;
helper cleanup does not manage it.

#### Manual Fallback Without the Helper

Use this only when the helper is not available, not to bypass an active
helper or its maintenance marker:

1. Pause scheduled DCCD and other writers/restart automation. Let active
    deployments and backup jobs finish, then stop the entire Karakeep app
    through TrueNAS and confirm all its containers have stopped.
2. **Before merging/deploying the migration**, create and verify a recursive
    manual snapshot of `vm-pool/apps/services/karakeep`. Check coverage of
    `./data/karakeep` (SQLite, WAL/SHM if present, and assets),
    `./data/meilisearch`, backups, and service configuration. Preserve secrets,
    snapshot name, repository revision, and previous image references/IDs.
    Retain earlier known-good snapshots: this protects current state, not a
    proven healthy index.
3. Only after verifying the snapshot, install the reviewed changes and deploy
    **only Karakeep** as the deployment user:

    ```sh
    cd /mnt/vm-pool/apps
    bash scripts/dccd.sh -d /mnt/vm-pool/apps \
        -k /mnt/vm-pool/apps/age.key -t -f -a karakeep -B -w 900
    ```

    This is an explicit recovery/troubleshooting invocation, not the normal
    first-run rollout. It does not create the helper's snapshot or maintenance
    marker; keep automation manually paused.
4. Verify the migration task, service health, search, assets, and a successful
    backup from this deployment before resuming automation. Retain the manual
    snapshot until verification; helper cleanup does not own it.

#### Inspect an Asynchronous Meilisearch Upgrade

The helper checks the latest `upgradeDatabase` task. For a timeout or failure,
inspect progress without restarting the engine:

1. Inspect Meilisearch startup logs and query its upgrade tasks internally:

    ```sh
    sudo docker logs --tail 100 karakeep-meilisearch
    sudo docker exec karakeep-meilisearch sh -ec '
        printf "Authorization: Bearer %s\n" "$MEILI_MASTER_KEY" |
            curl --fail --silent --show-error --header @- \
                "http://127.0.0.1:7700/tasks?types=upgradeDatabase"
    '
    ```

    The container shell reads `MEILI_MASTER_KEY` from its existing environment;
    the header goes to curl over stdin, not in its arguments. Do not enable
    shell tracing, use verbose HTTP output, print environment variables, or
    paste the key into the host command line.

    Identify the task for this upgrade by its UID and timestamps, not an older
    successful task. Require `"type": "upgradeDatabase"` and
    `"status": "succeeded"`. Wait and recheck while it is `enqueued` or
    `processing`; investigate `failed`, `canceled`, or an absent expected task.
    Inspect its error details and startup logs before proceeding. If DCCD
    times out, check migration progress rather than repeatedly restarting it.
2. The generic helper accepts no upgrade task when none is needed; that alone
    does not prove this known old-format database was migrated. Once the
    expected task succeeds, retry the helper if it timed out, then complete
    the application and backup acceptance checks above.

Earlier synthetic Podman testing of the `v1.41.0` → `v1.54.0` upgrade
passed the migration task, search, non-root/read-only operation, and restart
checks. A subsequent synthetic run also passed the actual
`recovery_check_meilisearch` function against that real engine upgrade.
This validates the task check, not the complete helper, a production
deployment, or recovery against real TrueNAS ZFS.

**If the upgrade task fails:** after the helper exits, keep automation blocked
and plan operator-led recovery; do not treat a still-processing task as failed.
Stop the app as part of that reviewed recovery and preserve the failed state
for diagnosis. Follow the upstream guide to recover from a
pre-upgrade snapshot **with its matching Meilisearch binary**, or perform the
documented dump migration using a compatible engine and intact source state.
Do not start an older binary against the migrated directory.

`./data/meilisearch` is a regeneratable search index; the bookmark database
`./data/karakeep/db.db` and saved assets are separate, authoritative state.
Do not delete these directories or restore an older bookmark database merely
to repair search. Prefer isolated recovery of the index from the snapshot;
rolling back the entire dataset also rolls back SQLite and assets. If an
index rebuild is needed, verify Karakeep's version-specific reindex procedure
before proceeding. These are operator recovery steps, not evidence of a
completed host deployment or runtime validation.
