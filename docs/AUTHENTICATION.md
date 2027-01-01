# Authentication Register

This is the maintained inventory of authentication layers, Pocket ID candidates,
and integration blockers. [Architecture](ARCHITECTURE.md#forward-auth-login-providers)
describes the routing patterns; this page owns the cross-service comparison.

## Scope and Evidence

- Baseline: repository `main` at `83617afd5fd4d2b84e69ed9d7b22613576e8cfba`,
    reviewed on 2027-01-01. The first review (2026-12-10) used
    `2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5`. Versions below identify the main
    application image, not every sidecar. Compose links preserve the full
    tag/digest and router rules at the reviewed revision.
- Coverage: **40 service directories: 39 Compose stacks plus `shared/`**.
    Three host-override rows give **43 inventory rows**.
    [Server assignments][servers] list AdGuard, Traefik and Traefik Forward Auth
    on `svlazext`; Cloudflared is commented out there. Base rows describe
    `svlnas` configuration, not confirmed deployment or TrueNAS enrollment.
- Retired since 2026-12-10 and removed from the tables: Alloy (retired
    2026-12-28, [#1765][i1765]; see [Grafana Alloy](RETIRED-SERVICES.md#grafana-alloy))
    and Open Archiver (retired 2026-12-29, [#789][i789]; see
    [Open Archiver](RETIRED-SERVICES.md#open-archiver)). Stacks proposed in open
    pull requests are not inventoried until they merge.
- **Checked means source/docs reviewed on the row's date (2027-01-01 for every row in this revision), not a login or device test.**
    Secret files, dotenv, runtime data, backups, and UI/database settings were not
    inspected. "Not configured in tracked files" does not mean disabled at runtime.
    Starter templates can differ from their runtime copies.
- "Not established" identifies an evidence limit, not a categorical claim that
    upstream can never support SSO. Documented capability is not rollout approval.

## Can More Apps Use Pocket ID?

**Yes: TubeSync is the one new candidate, once its pin moves from v0.19.4 to v0.20.2 or later.**
Its native OIDC support is newly introduced; the pinned version still lacks it.

- **TubeSync:** [v0.20.2 on 2026-12-28][tubesync-release] added OpenID Connect
    sign-in ([meeb/tubesync#1699][tubesync-feature]), and its
    [README][tubesync-oidc] names Pocket ID. The upstream
    [OIDC guide][tubesync-oidc-guide] (wiki, not versioned) describes a
    confidential client with PKCE and the callback `/oidc/callback`. Everyone who
    signs in through OIDC gets full access (there is no role mapping).
    The Pocket ID client group and v0.20.2's `sub` allowlist
    (`TUBESYNC_OIDC_ALLOWED_SUBJECTS`, [settings][tubesync-settings]) control
    only OIDC sign-in. Django admin accounts stay separate; the
    admin-subject option in the wiki is on upstream `main`, not in a release.
    Optional `HTTP_USER`/`HTTP_PASS` is a separate shared credential that
    bypasses both controls ([middleware][tubesync-middleware]): a request
    with an `Authorization` header goes to Basic auth, so removing
    someone from the client group does not revoke the password.
    Scripts can use that password, and browsers fall back
    to it while the provider is unreachable. Sign-out is local only. OIDC always
    allows `/healthcheck`, while the current monitor probes `/`. Forward Auth
    plus the OIDC callback is untested here. Not selected: it needs an owner
    decision and the pin update first.
- **Implemented since the 2026-12-10 check:** Dozzle (the candidate selected on
    2026-12-10) and Dawarich now use native Pocket ID OIDC inside Forward Auth.
    The new AirTrail stack does the same. The new TREK stack uses native Pocket
    ID OIDC without Forward Auth, an interim deviation from the confirmed policy
    that the owner accepted on 2027-01-01 until [#1280][pr1280] merges. jwt-gate
    validates Pocket ID access tokens for the Victoria MCP routes (machine
    clients, not browser sign-in).
- **Existing candidates, older support, not configured:** Immich and Outline in
    [PR #1145][pr1145] (draft); Karakeep and Memos; Homepage and Gatus after a
    public/private decision; Frigate only through trusted headers on its
    authenticated port `8971`; Home Assistant only through a community
    integration.
- **No next candidate is selected.** The owner picks the next one.
- **Not candidates:** Bitwarden needs an Enterprise organization for SSO; Plex
    keeps native accounts; OpenClaw already has trusted-proxy identity.

## Confirmed Target Policy

**Confirmed by the owner on 2026-12-10.** This target policy is not per-app
rollout authorization and does not change tracked or deployed configuration.
Visibility changes and each integration still require separate approval.
Pocket ID runs as the production passkey identity provider
([Pocket ID isolation](ARCHITECTURE.md#pocket-id-isolation)); [#941][i941]
remains open as the original evaluation issue.

```mermaid
flowchart LR
    Browser --> Gate["Traefik Forward Auth: browser gate"]
    Gate --> Identity["App identity: native Pocket ID OIDC where supported"]
    Identity --> Roles["App authorization"]
    Device["Mobile or API client"] --> Split["Separately reviewed route protection"]
    Split --> Native["Native app token or pairing"]
    Native --> Roles
```

- Keep Forward Auth as the browser outer gate: Entra ID plus Pocket ID chooser
    on `svlnas`, Entra-only on `svlazext`. **Outer Forward Auth and app identity
    are complementary layers.** Prefer native Pocket ID OIDC wherever supported,
    with a separate client/group per app. Supported trusted-header identity
    remains an option for apps without native OIDC and for existing trusted-proxy
    integrations such as OpenClaw.
- A group restricting client sign-in does **not** assign application roles.
    Review claims, account mapping, existing data ownership, logout, recovery,
    and actual browser/mobile/device behavior before accepting an integration.
- Native Pocket-ID-only login remains a Pocket ID dependency even when the outer
    gate still accepts Entra ID. Retain a supported native fallback where a Pocket
    ID outage would lock users out; do not assume Entra at the proxy is that
    fallback. Current state: Dozzle and TREK have no native password fallback,
    Dawarich keeps email/password login as break-glass, and AirTrail hides the
    password form but still accepts passwords for accounts that have one.
- Forward Auth success or a proxy-token header is not automatically application
    identity. Trusted-header apps need an explicit trusted-proxy boundary,
    overwritten identity headers, and stripping on routes that bypass that boundary.
- Preserve native mobile/API authentication. Review path/method scope, callbacks,
    WebSockets, token protection, and header stripping separately for split routers.
    The future secret-backed verifier [#1179][i1179] is not implemented.
- Never put Pocket ID or Traefik Forward Auth behind their own auth chain:
    that creates a login/recovery loop. Existing public endpoints require an owner
    decision before adding either layer.
- TREK is the current exception: native Pocket ID OIDC with no outer gate.
    **The owner accepted it as an interim deviation on 2027-01-01** (decision
    quoted verbatim: "D347 accept interim"); it ends when [#1280][pr1280]
    merges. #1280 moves TREK behind Forward Auth and adds an exception registry;
    link that registry here once merged instead of duplicating it.
- Machine clients (MCP and internal API) do not use Forward Auth. They use a
    route-scoped header secret on `N-mobile`, a Pocket ID access token checked
    by jwt-gate, or the [internal API gateway](ARCHITECTURE.md#internal-api-gateway),
    always combined with the app's own credential.

## Inventory Conventions

| Shorthand | Meaning |
| - | - |
| `rtr`, `auth-rtr`, `mobile-rtr`, `admin-rtr`, `ingest-rtr`, `mcp-rtr`, `webhook-rtr`, `users-self-rtr`, `guest-rtr`, `metrics-rtr`, `logs-rtr` | Prefix with the linked Compose directory name, for example `immich-mobile-rtr` or `victoria-metrics-rtr`. Explicit names are used for exceptions. |
| `api-<consumer>` | Internal API gateway router for the named consumer, prefixed the same way, for example `dawarich-api-trek`. |
| `A`, `N` | `chain-auth@file`, `chain-no-auth@file`. |
| `A-<name>`, `N-<name>` | `chain-auth-<name>@file`, `chain-no-auth-<name>@file`. These are real chain variants, not additional identity providers. |
| `N-mobile` | `chain-no-auth-mobile@file`: no Forward Auth; `mobile-ipallowlist` admits only the VPN and corporate subnets. |
| `I-<name>` | `chain-internal-api-<name>@file` on the unpublished `internal-api` entrypoint. Each router's `ClientIP` rule admits only its consumer's network, and the provider's own API key or token still applies. See [Internal API gateway](ARCHITECTURE.md#internal-api-gateway). |
| `E+P`, `E`, `none` | Forward Auth offers Entra ID plus Pocket ID, Entra ID only, or is not applied on that route. This says nothing about native login. |
| Public | No app/proxy login required by tracked configuration; not evidence of Internet exposure or current runtime behavior. |
| Keep FA | Retain the current browser gate. Native identity integration is not established by this review. |
| `-` in In flight | No repository-specific app item recorded here; cross-app tracking remains [#159][i159]. Upstream reports are identified by project name. |

Chain definitions are in [shared middleware chains][chains]. Every chain first
rejects encoded special characters and strips client-supplied identity headers
([#1385][pr1385]), so only the Forward Auth response can set them. Provider
templates are [svlnas][tfa-config] and [svlazext][tfa-ext-config]. Service links
below are the repository's Compose sources; external evidence links describe
upstream support or the remaining question. Override rows inherit the base image
pin. The **Target / selection** column describes intended architecture or
remaining evaluation, not rollout authorization. No candidate is currently
selected; Dozzle, selected on 2026-12-10, is implemented. Other targets remain
conditional, and existing issue/PR tracking is unchanged.

### Monitoring Convention

For browser stacks below, the base Compose normally adds `<directory>-monitor`
on the `monitoring` entrypoint using `N`. This entrypoint is not host-published
and has `monitoring-ipallowlist@file`, scoped to the Gatus frontend network
([entrypoint][traefik-config], [middleware][middlewares]). Each monitor router
matches only the service host, the exact Gatus path and `GET` ([#1364][pr1364];
see [Router scope](ARCHITECTURE.md#gatus-internal-monitoring-entrypoint)). These
internal monitoring routes skip Forward Auth but are **not public auth
bypasses**: the entrypoint stays network-restricted, and native app
authentication applies only where the app requires it on the probed path.

Exceptions, rather than a repeated monitor entry in every row:

- No monitor router: Gatus itself (automatic self-monitoring is disabled).
    `_bootstrap`, Cloudflared, Matter Server, Mosquitto, `shared`, trek-export,
    Warehouse and wmbusmeters have no routers at all. changedetection and Pocket
    ID now have monitors.
- Bitwarden uses `N-bitwarden` for `bitwarden-monitor`.
- OpenClaw's monitor still adds `middlewares-strip-identity-headers@file` after
    `N`; this is now redundant because every chain strips identity headers.
- UniFi also has `unifi-guest-monitor`.
- Victoria has `victoria-metrics-monitor`, `victoria-logs-monitor`, the two MCP
    monitors and `victoria-metrics-query-monitor`, which can run any metrics query
    from the Gatus subnet; the owner accepted that read scope in [#1648][pr1648].
- Vector has `vector-monitor`, `vector-journal-monitor` and
    `vector-syslog-monitor`; vmagent has `vmagent-monitor`; jwt-gate has
    `jwt-gate-monitor`.
- `svlazext` label overrides remove the AdGuard, Traefik and Forward Auth
    monitors.

### svlnas Browser and Identity Services

| Service / pinned version (Compose) | Host | Router(s) / chain(s) | FA providers | Native app auth / tracked state | Target / selection | Blocker / upstream evidence | In flight | Checked |
| - | - | - | - | - | - | - | - | - |
| [AdGuard v1.0.2][adguard] | svlnas | `rtr: A` | E+P | [Template][adguard-config] has `users: []`; runtime unverified | Keep FA | [Empty users disables native auth][adguard-auth] ([v1.0.2 code][adguard-code]); native OIDC or header auth not established | - | 2027-01-01 |
| [AirTrail v3.15.1][airtrail] | svlnas | `rtr: A-airtrail`; `mcp-rtr: N-mobile,airtrail-mcp-strip`; `api-trek: I-airtrail` | Main E+P; MCP and internal none | **Native Pocket ID OIDC implemented**: auto-register, auto-login, password form hidden. MCP needs a header secret plus an AirTrail API key; TREK reads flights with a `flight.read.own` key | Implemented: FA plus native Pocket ID OIDC | [OAuth settings][airtrail-auth]: hiding the form does not disable [password login][airtrail-password] for accounts with a password; claim-based role mapping (`OAUTH_ROLE_*`) is supported but not configured. [MCP authentication][airtrail-mcp]. [v3.16.0][airtrail-release] (not pinned) fixes a settings save that could re-enable auto-register | - | 2027-01-01 |
| [Bitwarden Lite 2026.11.3][bitwarden] | svlnas | `rtr: N-bitwarden`; `admin-rtr: A-bitwarden` | Admin E+P; main none | Native vault/client auth; `BW_ENABLE_SSO=false` | Retain native client auth/admin gate; owner licensing decision before OIDC | [Lite][bitwarden-auth], [image source at the pinned revision][bitwarden-image], [SSO requirements][bitwarden-sso]: Enterprise organization required; SSO does not remove vault unlock. SCIM provisioning closed as not planned ([#1386][i1386]) | - | 2027-01-01 |
| [changedetection 0.71.4][changedetection] | svlnas | `rtr: A` | E+P | Optional app password; runtime setting not inspected. Its MCP OAuth 2.1 server (0.70.1 and later) authenticates with that password, not Pocket ID | Keep FA for UI and API | [Auth decorator][changedetection-auth], [MCP OAuth][changedetection-mcp]; native OIDC or header support not established | [#1924][pr1924] | 2027-01-01 |
| [Dawarich 1.25.0][dawarich] | svlnas | `rtr: A-dawarich`; `auth-rtr: A-dawarich`; `mobile-rtr: N`; `ingest-rtr: N`; `api-trek: I-dawarich` | Main and auth E+P; other splits none | **Native Pocket ID OIDC implemented** (PKCE, `OIDC_AUTO_REGISTER=false`); email/password login kept as break-glass, registration off; mobile proxy token; ingest and TREK routes need a Dawarich API key | Implemented: FA plus native Pocket ID OIDC; owner decides when to remove the password break-glass | [OIDC config][dawarich-auth], [Devise][dawarich-devise], [account linking][dawarich-link]: linking an existing email needs a verified email and an extra confirmation step. Upstream [Freika/dawarich#3474](https://github.com/Freika/dawarich/issues/3474) closed as completed | - | 2027-01-01 |
| [Dozzle v11.6.3][dozzle] | svlnas | `rtr: A`; `mcp-rtr: N-mobile,dozzle-mcp-strip` | Main E+P; MCP none | **Native Pocket ID OIDC implemented** (`DOZZLE_AUTH_PROVIDER=oidc`, 8 h sessions); no password login in OIDC mode. MCP needs a header secret plus a static `DOZZLE_MCP_TOKEN` bearer | Implemented (selected 2026-12-10): FA plus native Pocket ID OIDC | [OIDC][dozzle-auth], [role handling][dozzle-roles]: a missing or empty role claim rejects login; `groups` is not read by default (`dozzle_roles` is); a claim naming no known role signs in with log viewing only. The [MCP][dozzle-mcp] bearer is static, not user-bound and does not expire. v11.6.5 and v11.6.6 (not pinned) include authentication and session fixes | [#1925][pr1925], [#1378][i1378] | 2027-01-01 |
| [draw.io 32.8.8][drawio] | svlnas | `rtr: A` | E+P | No per-user app login | Keep FA | [Image documentation][drawio-auth]: cloud-storage OAuth is not app login | - | 2027-01-01 |
| [echo-server 43][echo] | svlnas | `rtr: A` | E+P | Diagnostic request echo; `JWT_HEADER=Authorization` decodes bearer tokens without verifying them ([#1650][pr1650]) | Keep FA | [Upstream purpose][echo-auth]; [unverified decode][echo-code] is not authentication, and echoed headers are not native identity | - | 2027-01-01 |
| [ESPHome 2026.12.1][esphome] | svlnas | `rtr: A-esphome` | E+P | Device Builder 1.30.2 login from `ESPHOME_USERNAME`/`ESPHOME_PASSWORD` ([#1318][pr1318]); per the [service README][esphome-readme] it also protects `POST /api/mcp` and direct `iot-backend` access; runtime unverified | Keep FA plus native login | [Username/password][esphome-auth]; no OIDC or header identity established | - | 2027-01-01 |
| [Excalidraw 2026.12.21][excalidraw] (self-built) | svlnas | `rtr: A` | E+P | Static client; no native login | Keep FA | [Image build][excalidraw-image] and [nginx config][excalidraw-nginx] serve static files only; [Excalidraw+][excalidraw-auth] SSO is not this artifact | - | 2027-01-01 |
| [Frigate 0.18.4][frigate] | svlnas | `rtr: A-frigate` | E+P | Route targets unauthenticated port `5000`, which ignores identity headers and grants admin ([port behavior][frigate-ports]); [starter config][frigate-config] only | Keep FA; evaluate trusted headers via port `8971` | [Header and role mapping][frigate-auth]: no OIDC; on `8971`, `role_map` can map proxy groups to Frigate roles. 0.18.4 includes the fix for [GHSA-mfpr-ww27-42p4][frigate-ghsa]. Review routing, proxy trust, roles, monitoring and the `surveillance` profile before changing | [#1565][i1565] (MQTT users) | 2027-01-01 |
| [Gatus v5.38.0][gatus] | svlnas | `rtr: N` | none | Public dashboard; no [tracked security block][gatus-config]; webhook token is separate | Not selected; visibility undecided before FA plus native Pocket ID OIDC | [Native `security.oidc`][gatus-auth] ([code][gatus-code]): `allowed-subjects` matches `sub` case-insensitively, and an empty list admits every subject; no group or trusted-header auth. v5.38 added OIDC diagnostics only | - | 2027-01-01 |
| [Home Assistant 2026.12.2][home-assistant] | svlnas | `rtr: N-home-assistant`; `webhook-rtr: N-home-assistant` | none | Native accounts/MFA/tokens; Companion uses native auth; webhook IDs are the credential on `webhook-rtr`; runtime settings unverified | Retain native auth; third-party OIDC evaluation only | [Core providers][ha-auth] include no OIDC or header provider. Community [hass-oidc-auth][ha-community] ([v1.4.0 Pocket ID guide][ha-pocket]) is an unevaluated third-party dependency; Companion/API and security review needed | - | 2027-01-01 |
| [Homepage v2.10.0][homepage] | svlnas | `rtr: N` | none | Only `HOMEPAGE_ALLOWED_HOSTS` tracked; no native auth variables | Not selected; visibility undecided before FA plus native Pocket ID OIDC | [Native password/OIDC][homepage-auth] since v2.0.0: OIDC replaces the password when both are set; no claim-based authorization. Visibility, client/group, fallback and Gatus probe behavior need review | [#159][i159] | 2027-01-01 |
| [Immich v3.4.3][immich] | svlnas | `rtr: A-immich`; `mobile-rtr: N-immich`; `api-trek: I-immich` | Main E+P; mobile and internal none | [Entra OAuth template][immich-config] (auto-launch, auto-register, password login off) with `roleClaim: immich_role` ([#1330][pr1330]); mobile native tokens; TREK reads with an Immich API key | Keep browser FA; native Pocket ID with recovery plan | [One OAuth issuer][immich-auth]; [email linking][immich-code] does not check `email_verified` and fails when the account already has an OAuth ID. Pocket ID can send `immich_role` through group custom claims; Entra does not. v4 (not pinned) adds passkeys | [#1145][pr1145], [#1191][pr1191] | 2027-01-01 |
| [jwt-gate 0.1.0][jwt-gate] | svlnas | `victoria-metrics-metadata`, `victoria-logs-metadata`: `N-mobile`, `GET` on `/.well-known/oauth-protected-resource/mcp` only | none | ForwardAuth validator for Pocket ID access tokens (RFC 9068) on the Victoria MCP routes; no user login ([config][jwt-gate-config]) | Retain; depends on Pocket ID | [Token checks][jwt-gate-token] (type, key ID, issuer, audience, lifetime, scope) and [ForwardAuth handler][jwt-gate-gate]. The metadata routes are reachable without a token from the `N-mobile` subnets. v0.1.1 not pinned | [#1923][pr1923] | 2027-01-01 |
| [Karakeep 0.36.0][karakeep] | svlnas | `rtr: A`; `mobile-rtr: N,karakeep-mobile-strip`; `api-openclaw: I-karakeep` | Main E+P; mobile and internal none | Local accounts/API keys; mobile proxy token; OpenClaw uses a `bookmarks:read` key; sign-in origins restricted ([#1308][pr1308]); no OIDC configured | Keep FA/device auth; native Pocket ID OIDC candidate | [OIDC settings][karakeep-auth] ([auth code][karakeep-code]), [Pocket ID guide][karakeep-pocket]: `DISABLE_SIGNUPS` also blocks OIDC sign-up; linking an existing email needs the dangerous-linking opt-in, which ignores email verification; the first user becomes admin; no group-to-role mapping. Duplicate-account report [karakeep-app/karakeep#2217](https://github.com/karakeep-app/karakeep/issues/2217) is still open (filed against v0.29.1) | - | 2027-01-01 |
| [Memos 26.11.3][memos] | svlnas | `rtr: A-memos` | E+P | Native accounts; `MEMOS_INSTANCE_URL` set; identity-provider settings live in the UI and were not inspected | Keep FA; native custom OAuth2 provider candidate, not headers | [SSO service][memos-auth] and [OAuth2 provider][memos-oauth2]: identity is keyed by the configured identifier claim (the [Pocket ID guide][memos-pocket] uses `preferred_username`); existing users link manually; full OIDC discovery not established. [26.11.3][memos-release] restricts SSO redirects when an instance URL is set. Trusted-header requests [usememos/memos#5082](https://github.com/usememos/memos/issues/5082) and [usememos/memos#4202](https://github.com/usememos/memos/issues/4202) closed not planned | [#760][i760], [#1843][pr1843] | 2027-01-01 |
| [MeTube 2026.12.17][metube] | svlnas | `rtr: A-metube` | E+P | No built-in login | Keep FA | [Upstream explicitly delegates authentication to the proxy][metube-auth] | - | 2027-01-01 |
| [OpenClaw 2026.12.14][openclaw] | svlnas | `rtr: A-openclaw`; `mobile-rtr: N-mobile` | Main E+P; mobile none | Documented trusted-proxy identity; mobile native pairing; runtime not read | Retain combined FA and trusted identity | [Trusted-proxy mode][openclaw-auth]: trusted proxy and `allowUsers` required; [email-shaped identities match case-insensitively][openclaw-allowusers] (documented since v2026.12.8), other identities exactly. Mobile proxy token not on baseline | [#1183][pr1183], [#1190][pr1190], [#1336][pr1336] | 2027-01-01 |
| [Outline 1.13.0][outline] | svlnas | `rtr: A` | E+P | Native Azure plugin; `EMAIL_LOGIN_DISABLED=true` | Keep FA and Azure; add Pocket ID OIDC | [Generic OIDC][outline-auth] ([router][outline-code]) can run next to the [Azure plugin][outline-azure]. [Provisioning][outline-provision] links a new provider to an existing user only when the email matches and is verified (tightened in 1.13.0) | [#1145][pr1145], [#1842][pr1842] | 2027-01-01 |
| [Plex 1.43.5.11079-b3b13e506][plex] | svlnas | `rtr: N-plex` | none | Plex accounts and native clients | Retain native client authentication | [Plex accounts][plex-auth]; Google/Apple sign-in is not arbitrary OIDC; a browser gate needs client-specific review | - | 2027-01-01 |
| [Pocket ID v2.19.3-distroless][pocket-id] | svlnas | `rtr: N-pocket-id` | none | Native passkeys; production identity provider; also issues the access tokens jwt-gate validates | Retain independent passkey/recovery access; upgrade to v3.5.0 or later | [Provider model][pocket-auth]. The pin is affected by [GHSA-hc9r-cfgp-8fg8][pocket-ghsa] (medium, double-clickjacking), patched in [v3.5.0][pocket-v350]; no v2 patch exists. [#1578][pr1578] targets v3.3.0, which is still affected ([v3 upgrade guide][pocket-v3]). Wrapping Pocket ID in Forward Auth creates a login loop | [#1578][pr1578], [#941][i941] | 2027-01-01 |
| [SQLite Web 0.8.2][sqlite-web] | svlnas | `rtr: A` | E+P | Read-only `-r`; optional shared password not explicitly enabled | Keep FA | [Optional password][sqlite-auth] is not OIDC; read-only does not protect confidentiality | - | 2027-01-01 |
| [Traefik DHI 3.7.21][traefik] | svlnas | `rtr: A`; `svlnas-rtr: middlewares-redirect-to-nas-mgmt` | Dashboard E+P; redirect none | Dashboard has middleware auth, not native accounts | Keep FA for dashboard | [Dashboard security][traefik-auth]; the NAS redirect does not protect the destination TrueNAS UI | [#1348][pr1348], [#1280][pr1280] | 2027-01-01 |
| [Traefik Forward Auth 4.17.0][tfa] | svlnas | `rtr: N` | Not gated; portal offers E+P | [Entra ID and Pocket ID portal][tfa-config]; allowed domains restricted to the base domain ([#1335][pr1335]) | Retain chooser and independent callback route | [Pocket ID provider][tfa-auth]. [Authorization conditions][tfa-conditions] such as `Group()` could use [Pocket ID group claims][tfa-profile], but none are configured. Never self-wrap. v4.17.1 (dependency updates only) not pinned | - | 2027-01-01 |
| [TREK 5.3.1][trek] | svlnas | `rtr: N-trek`; `register-deny: trek-deny-all`; `api-trek-export`, `api-openclaw`, `api-dawarich: I-trek` | none | **Native Pocket ID OIDC only** (`OIDC_ONLY=true`, usernames from `preferred_username`); no local password login; internal consumers use a read-only API key or short-lived machine-client tokens | **Accepted interim deviation** (owner, 2027-01-01): no outer FA until [#1280][pr1280] merges; claim-based admin mapping (`OIDC_ADMIN_*`) not configured | [OIDC guide][trek-auth]: the first user becomes admin, and SSO auto-provisioning is a separate admin setting. `register-deny` blocks only native registration, as defense in depth after GHSA-g6cr-f6rq-3vcv (fixed in 5.3.0). A Pocket ID outage locks out every user. [Static MCP tokens][trek-mcp] have full access and no expiry | [#1280][pr1280], [#1880][i1880], [#1378][i1378] | 2027-01-01 |
| [TubeSync v0.19.4][tubesync] | svlnas | `rtr: A` | E+P | Optional `HTTP_USER` / `HTTP_PASS` not explicit in Compose | **New candidate, not selected:** FA plus native Pocket ID OIDC after moving the pin to v0.20.2 or later | [Basic auth][tubesync-auth] only at v0.19.4. [v0.20.2][tubesync-release] adds OIDC: full access for every admitted user; the client group and `sub` allowlist gate only OIDC sign-in, and [Basic auth bypasses both][tubesync-middleware]; the monitor probes `/` while `/healthcheck` stays open; FA plus callback untested | - | 2027-01-01 |
| [UniFi 10.6.106][unifi] | svlnas | `rtr: N`; `users-self-rtr: N,unifi-users-self-path`; `guest-rtr: N` | none | Native admin accounts; `users-self-rtr` rewrites the iOS app's `/api/users/self` check ([#1743][pr1743]); separate guest portal; runtime unverified | Retain native/guest flows; review admin gate separately | [Standalone application artifact][unifi-auth]; identity-provider sign-in is documented for [UniFi OS Server][unifi-os] only (low confidence); do not import Identity Enterprise SAML claims | - | 2027-01-01 |
| [Victoria: VictoriaMetrics v1.159.0, VictoriaLogs v1.56.0][victoria] | svlnas | `metrics-rtr: A`; `logs-rtr: A`; `metrics-mcp-rtr`, `logs-mcp-rtr`: `N-mobile` plus jwt-gate | UI/query E+P; MCP none | No native login configured; the MCP servers (mcp-victoriametrics v1.23.0, mcp-victorialogs v1.12.0) need a Pocket ID access token with `read:metrics` or `read:logs`, and jwt-gate then supplies the inner `MCP_AUTH_TOKEN` | Keep FA for UI/query; keep jwt-gate for MCP | [Shared-secret flags][victoria-auth] (`-httpAuth.*`, `*AuthKey`) are not OIDC; see also [VictoriaLogs security][victorialogs-auth]. [vmauth][vmauth-auth] documents JWT verification and OIDC browser login but would add a component. The metrics router allowlists VMUI and read-only query paths | - | 2027-01-01 |

### svlazext Overrides

| Service / pinned version (override Compose) | Host | Router(s) / chain(s) | FA providers | Native app auth / tracked state | Target / selection | Blocker / upstream evidence | In flight | Checked |
| - | - | - | - | - | - | - | - | - |
| [AdGuard v1.0.2][adguard-ext] | svlazext | `rtr: A` | E | Shared template has `users: []`; runtime unverified | Keep Entra-only FA | [Native users setting][adguard-auth]; OIDC not established; monitor removed by override | - | 2027-01-01 |
| [Traefik DHI 3.7.21][traefik-ext] | svlazext | `rtr: A` | E | Dashboard middleware authentication | Keep Entra-only FA | [Dashboard security][traefik-auth]; override removes NAS redirect and monitor | - | 2027-01-01 |
| [Traefik Forward Auth 4.17.0][tfa-ext] | svlazext | `rtr: N` | Not gated; portal offers E | [Separate Entra-only template][tfa-ext-config] | Retain independent Entra portal | [Provider support][tfa-auth] does not mean Pocket ID is configured here; never self-wrap | - | 2027-01-01 |

### Non-Browser Infrastructure and Shared Files

| Service / pinned version (source) | Host | Router(s) / chain(s) | FA providers | Native auth / endpoint | Target / selection | Blocker / upstream evidence | In flight | Checked |
| - | - | - | - | - | - | - | - | - |
| [_bootstrap: BusyBox 1.38.0, Alpine 3.25][bootstrap] | svlnas | none | none | One-shot setup, no user endpoint | No browser SSO | Repository-owned setup; [Compose startup model][compose-order], not an identity consumer | - | 2027-01-01 |
| [Cloudflared 2026.12.2][cloudflared] | svlnas base; disabled on svlazext | none | none | Tunnel connector, not a local login UI | Protect routed apps, not the connector | [Tunnel model][cloudflared-auth]; remote dashboard policy is outside this review | [#1378][i1378] | 2027-01-01 |
| [Matter Server 8.1.0][matter-server] | svlnas | none; host-network binding | none | WebSocket API and dashboard on `MATTER_LISTEN_ADDRESS`; no login | Keep restricted network access | [Matter integration][matter-auth]; browser OIDC does not secure the device protocol. The Python upstream repository is archived | - | 2027-01-01 |
| [Mosquitto DHI 2.1.4][mosquitto] | svlnas | none; MQTT `1883` published | none | **Authentication required** ([#1580][pr1580]): [anonymous access off][mosquitto-config], password file built from SOPS secrets, per-user [ACLs][mosquitto-acl]. Anonymous access only on the loopback listener `1884`, for `$SYS/broker/uptime` | Keep native MQTT credentials and ACLs | [MQTT authentication][mosquitto-auth], not browser SSO; no admin web route | [#1565][i1565] | 2027-01-01 |
| [shared: no application version][shared] | Shared consumers | none | none | Shared config/environment inputs, no independent endpoint or Compose | No standalone SSO | Repository-only directory; auth belongs to consumers such as [Karakeep][karakeep], not an upstream app | - | 2027-01-01 |
| [trek-export: DHI Python 3.14][trek-export] | svlnas | none | none | Exporter; reads TREK through `api-trek-export` with a read-only TREK API key; no user endpoint | No browser SSO | Repository-owned exporter; TREK enforces the key ([Internal API gateway](ARCHITECTURE.md#internal-api-gateway)) | - | 2027-01-01 |
| [Vector 0.64.0][vector] | svlnas | Monitor routers only | none | Three instances (containers, journal, syslog); unauthenticated gRPC API on container port `8686`; syslog input published on host loopback `5514` only | Keep network-restricted | [Vector API][vector-auth] has no authentication; not an identity consumer | - | 2027-01-01 |
| [vmagent 1.158.0, node-exporter 1.13.1][vmagent] | svlnas | Monitor router only | none | Scraper bound to loopback and one fixed network address; no `-httpAuth.*` configured | Keep network-restricted | [Shared-secret flags][vmagent-auth] only; not an identity consumer | - | 2027-01-01 |
| [Warehouse: Postgres 18.7][warehouse] | svlnas | none; no host port | none | [`pg_hba.conf`][warehouse-hba]: local trust, `postgres` rejected over TCP, SCRAM for other roles | Keep database roles and passwords | Not a browser app; an mTLS route for read-only access is proposed | [#1349][pr1349] | 2027-01-01 |
| [wmbusmeters release-3.1.1][wmbusmeters] | svlnas | none | none | Meter reader; no published browser route | No browser SSO | [Reader changes][wmbus-auth]; MQTT access reviewed separately | [#1565][i1565] | 2027-01-01 |

## Split-Router Review Notes

- **AirTrail and Dozzle MCP:** each `mcp-rtr` matches only the exact `/api/mcp`
    path with `GET` or `POST` and a header secret, on `N-mobile`; the strip
    middleware removes the header before forwarding. The app credential still
    applies: an AirTrail API key, or Dozzle's static `DOZZLE_MCP_TOKEN`. Dozzle's
    `/oauth/*` and `/.well-known/*` paths fall through to the Forward Auth router.
    [#1925][pr1925] keeps the Dozzle header secret out of the container.
    Detailed boundaries: [Dozzle](ARCHITECTURE.md#dozzle-mcp-router) and
    [AirTrail](ARCHITECTURE.md#airtrail-mcp-router).
- **Dawarich:** `auth-rtr` carries the OIDC callback and `/auth/account_link`
    under Forward Auth, with access logs off. Mobile requires
    `X-Dawarich-Proxy-Token` plus an allowlisted path; health is token-only, and
    user-data routes also need a Dawarich API key. Ingestion permits only `POST`
    to the three exact OwnTracks/Overland/Traccar paths with native API-key
    authentication. `api-trek` allows six `GET` paths for TREK with a Host
    rewrite; Dawarich still requires its API key.
    [Detailed boundary](ARCHITECTURE.md#dawarich-split-authentication-routers).
- **Home Assistant:** `webhook-rtr` serves `/api/webhook/` without Forward Auth;
    the webhook ID is the credential, and access logs are off.
- **Immich:** the mobile router matches its separate host and uses native app
    tokens/OAuth callbacks. No proxy-token requirement is present at the
    baseline; [#1191][pr1191] is proposed protection, not an active layer.
    `api-trek` gives TREK read access with an Immich API key.
- **Karakeep:** mobile requires a proxy token and an explicit method/path
    allowlist; `karakeep-mobile-strip` removes that token before forwarding.
    Native API keys protect user data. `api-openclaw` gives OpenClaw read access
    with a `bookmarks:read` key.
    [Detailed boundary](ARCHITECTURE.md#karakeep-network-and-access-model).
- **OpenClaw:** mobile uses `N-mobile`, identity-header stripping and native
    pairing. [#1183][pr1183] proposes a proxy token; it is not on the baseline.
    Browser trusted-proxy identity is documented, not runtime-verified.
    [Trust boundary](ARCHITECTURE.md#trusted-proxy-identity-openclaw).
- **TREK:** no route uses Forward Auth. `register-deny` answers native
    registration with a deny-all allowlist; OIDC provisioning is unaffected.
    Three `I-trek` internal routes serve trek-export, OpenClaw (`/oauth/token`
    and `/mcp`) and Dawarich. [Access model](ARCHITECTURE.md#trek-network-and-access-model).
- **UniFi:** `users-self-rtr` rewrites `GET /api/users/self` to `/api/self` for
    the iOS app; UniFi's own authentication still applies.
- **Victoria MCP:** `N-mobile` plus jwt-gate ForwardAuth, which requires a Pocket
    ID access token with the route's audience and `read:metrics` or `read:logs`
    scope, then replaces the bearer with the inner `MCP_AUTH_TOKEN`. The jwt-gate
    metadata routes are reachable without a token from the `N-mobile` subnets.
    [#1923][pr1923] adjusts the ForwardAuth settings.
    [Detailed boundary](ARCHITECTURE.md#victoria-mcp-routers).

Internal API routes follow the [internal API gateway](ARCHITECTURE.md#internal-api-gateway)
controls.

## In-Flight Work

Status snapshot for **2027-01-01**; links are live. Open work is not
implemented baseline behavior, and merged work is not proof of deployment.

| Item | Snapshot | Next blocker / scope |
| - | - | - |
| [#1145][pr1145] (closes [#1144][i1144]) | OPEN, draft | Immich and Outline native Pocket ID; owner client/group/secret setup and account migration review |
| [#1191][pr1191] (closes [#1188][i1188]) | OPEN | Immich mobile proxy header; not on baseline |
| [#1183][pr1183] (closes [#1182][i1182]) | OPEN | OpenClaw mobile proxy header; not on baseline |
| [#1190][pr1190] (closes [#1189][i1189]) | OPEN | OpenClaw migration documentation, including TFA redeploy |
| [#1280][pr1280] (closes [#1279][i1279]) | OPEN | Outer gate on every route; moves TREK behind Forward Auth with an exception registry, ending its accepted interim deviation |
| [#1348][pr1348] | OPEN | Holds TCP routers to the outer-gate policy |
| [#1578][pr1578] (closes [#1569][i1569]) | OPEN, draft | Pocket ID v3 upgrade; targets v3.3.0, which GHSA-hc9r-cfgp-8fg8 still affects (patched in v3.5.0) |
| [#1842][pr1842] (closes [#1841][i1841]) | OPEN | Outline header-gated MCP route |
| [#1843][pr1843] (closes [#1840][i1840]) | OPEN | Memos header-gated MCP route |
| [#1336][pr1336] (closes [#1293][i1293]) | OPEN | OpenClaw read-only Outline MCP through the internal API gateway |
| [#1923][pr1923] (closes [#1921][i1921]) | OPEN | jwt-gate ForwardAuth: `trustForwardHeader` and a response limit |
| [#1924][pr1924] (closes [#1920][i1920]) | OPEN | changedetection trusts `X-Forwarded-*` only from Traefik |
| [#1925][pr1925] (closes [#1922][i1922]) | OPEN | Dozzle MCP header secret kept out of the container |
| [#1349][pr1349] (closes [#1347][i1347]) | OPEN | Warehouse mTLS Postgres route for read-only workstation access |
| [#1565][i1565] | OPEN | MQTT users for wmbusmeters and Frigate before activation |
| [#1880][i1880] | OPEN | Move TREK's desktop MCP route off the deprecated static API token |
| [#1378][i1378] | OPEN | ChatGPT access to self-hosted MCP servers through a Cloudflare Workers OAuth proxy |
| [#941][i941] | OPEN | Original Pocket ID evaluation issue |
| [#760][i760] | OPEN | This repository's Memos trusted-header tracking, not native OIDC; upstream declined header support, so revisit the proposed approach |
| [#159][i159] | OPEN | Cross-application OAuth tracking |
| [#1179][i1179] | OPEN | Future secret-backed header verifier, not implemented |

Closed since 2026-12-10: [#1386][i1386] (SCIM, not planned), [#1387][i1387]
(Pocket ID access tokens for internal APIs and MCP, completed through jwt-gate),
[#1298][i1298] (Immich role sync, completed through [#1330][pr1330]),
[#1301][i1301] (ESPHome Device Builder credentials, completed through
[#1318][pr1318]) and [#789][i789] (Open Archiver, retired).

## Monthly Maintenance

The monthly reminder/recheck is maintained externally. This register does not
claim a repository workflow performs the review.

- [ ] Enumerate service directories and host assignments/overrides; include new
        stacks, disabled/profile-gated stacks, split routers, and monitor exceptions,
        and remove retired stacks, linking their [Retired Services](RETIRED-SERVICES.md)
        entry.
- [ ] Compare each reviewed image pin with release notes and tagged auth docs/code.
        Separate newly introduced support from older support not yet configured here.
- [ ] Recheck issue/PR status and the tracked baseline. Record deployment evidence
        separately; a merge alone is insufficient.
- [ ] Update **only rows actually checked**, with an ISO date and supporting
        upstream/local sources. When reviewing a new revision, refresh that row's
        source-SHA links; preserve unchecked rows' dates and source revisions rather
        than silently relabeling them through the initial global baseline.
        Record evidence gaps when version-specific proof is missing.
- [ ] Distinguish source evidence, authorized runtime inspection, and user/device
        tests. Never copy credentials, tokens, private claims, or runtime data here.
- [ ] Record changed/no-change findings and the next actionable blocker in the
        row or linked issue. Confirm ownership of visibility, client/group, migration,
        fallback, logout, recovery, and device checks before seeking per-app rollout approval.
- [ ] Keep capability, candidate selection, rollout authorization, and deployed
        state distinct. Record owner decisions before selecting another candidate.
        No candidate is currently selected; Dozzle, selected under the policy
        confirmed on 2026-12-10, is implemented.
- [ ] Keep this page the single comparison source; link to it from service/access
        documentation instead of maintaining competing auth matrices.

[servers]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/servers.yaml
[chains]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik/config/rules/middlewares-chains.yml
[middlewares]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik/config/rules/middlewares.yml
[traefik-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik/config/traefik.yml
[tfa-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik-forward-auth/config/config.yaml
[tfa-ext-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik-forward-auth/config/config.svlazext.yaml
[adguard-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/adguard/config/conf/AdGuardHome.yaml
[frigate-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/frigate/config/config.yml
[gatus-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/gatus/config/config.yaml
[immich-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/immich/config/immich.yaml
[mosquitto-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/mosquitto/config/mosquitto.conf
[mosquitto-acl]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/mosquitto/config/acl.conf
[jwt-gate-config]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/jwt-gate/config/jwt-gate.json
[warehouse-hba]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/warehouse/config/postgres/pg_hba.conf
[esphome-readme]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/esphome/README.md
[bootstrap]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/_bootstrap/compose.yaml
[adguard]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/adguard/compose.yaml
[adguard-ext]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/adguard/compose.svlazext.yaml
[airtrail]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/airtrail/compose.yaml
[bitwarden]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/bitwarden/compose.yaml
[changedetection]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/changedetection/compose.yaml
[cloudflared]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/cloudflared/compose.yaml
[dawarich]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/dawarich/compose.yaml
[dozzle]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/dozzle/compose.yaml
[drawio]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/drawio/compose.yaml
[echo]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/echo-server/compose.yaml
[esphome]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/esphome/compose.yaml
[excalidraw]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/excalidraw/compose.yaml
[frigate]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/frigate/compose.yaml
[gatus]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/gatus/compose.yaml
[home-assistant]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/home-assistant/compose.yaml
[homepage]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/homepage/compose.yaml
[immich]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/immich/compose.yaml
[jwt-gate]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/jwt-gate/compose.yaml
[karakeep]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/karakeep/compose.yaml
[matter-server]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/matter-server/compose.yaml
[memos]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/memos/compose.yaml
[metube]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/metube/compose.yaml
[mosquitto]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/mosquitto/compose.yaml
[openclaw]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/openclaw/compose.yaml
[outline]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/outline/compose.yaml
[plex]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/plex/compose.yaml
[pocket-id]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/pocket-id/compose.yaml
[shared]: https://github.com/DevSecNinja/truenas-apps/tree/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/shared
[sqlite-web]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/sqlite-web/compose.yaml
[traefik]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik/compose.yaml
[traefik-ext]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik/compose.svlazext.yaml
[tfa]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik-forward-auth/compose.yaml
[tfa-ext]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/traefik-forward-auth/compose.svlazext.yaml
[trek]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/trek/compose.yaml
[trek-export]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/trek-export/compose.yaml
[tubesync]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/tubesync/compose.yaml
[unifi]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/unifi/compose.yaml
[vector]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/vector/compose.yaml
[victoria]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/victoria/compose.yaml
[vmagent]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/vmagent/compose.yaml
[warehouse]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/warehouse/compose.yaml
[wmbusmeters]: https://github.com/DevSecNinja/truenas-apps/blob/83617afd5fd4d2b84e69ed9d7b22613576e8cfba/services/wmbusmeters/compose.yaml
[tubesync-release]: https://github.com/meeb/tubesync/releases/tag/v0.20.2
[tubesync-feature]: https://github.com/meeb/tubesync/pull/1699
[tubesync-oidc]: https://github.com/meeb/tubesync/blob/v0.20.2/README.md?plain=1#L184-L191
[tubesync-oidc-guide]: https://github.com/meeb/tubesync/wiki/OpenID-Connect
[tubesync-settings]: https://github.com/meeb/tubesync/blob/v0.20.2/tubesync/tubesync/local_settings.py.container#L189-L198
[tubesync-middleware]: https://github.com/meeb/tubesync/blob/v0.20.2/tubesync/common/middleware.py#L23-L36
[tubesync-auth]: https://github.com/meeb/tubesync/wiki/Environment-Variables#authentication
[adguard-auth]: https://adguard-dns.io/kb/adguard-home/configuration/#users
[adguard-code]: https://github.com/AdguardTeam/AdGuardHome/blob/v1.0.2/internal/home/authhttp.go#L462-L471
[airtrail-auth]: https://github.com/johanohly/AirTrail/blob/v3.15.1/docs/content/docs/features/oauth.mdx?plain=1#L28-L58
[airtrail-password]: https://github.com/johanohly/AirTrail/blob/v3.15.1/src/routes/api/users/login/+server.ts#L44-L57
[airtrail-mcp]: https://github.com/johanohly/AirTrail/blob/v3.15.1/docs/content/docs/api/model-context-protocol.mdx?plain=1#L32-L60
[airtrail-release]: https://github.com/johanohly/AirTrail/releases/tag/v3.16.0
[bitwarden-auth]: https://bitwarden.com/help/install-and-deploy-lite/
[bitwarden-image]: https://github.com/bitwarden/self-host/blob/0bf377499f05e0ce68b7a900f864016e53334fdd/bitwarden-lite/Dockerfile
[bitwarden-sso]: https://bitwarden.com/help/about-sso/
[changedetection-auth]: https://github.com/dgtlmoon/changedetection.io/blob/0.71.4/changedetectionio/auth_decorator.py
[changedetection-mcp]: https://github.com/dgtlmoon/changedetection.io/blob/0.71.4/changedetectionio/blueprint/mcp/oauth/__init__.py
[compose-order]: https://docs.docker.com/compose/how-tos/startup-order/
[cloudflared-auth]: https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/
[dawarich-auth]: https://github.com/Freika/dawarich/blob/1.25.0/lib/oidc_config.rb
[dawarich-devise]: https://github.com/Freika/dawarich/blob/1.25.0/config/initializers/devise.rb
[dawarich-link]: https://github.com/Freika/dawarich/blob/1.25.0/app/services/auth/find_or_create_oauth_user.rb#L98-L153
[dozzle-auth]: https://github.com/amir20/dozzle/blob/v11.6.3/docs/guide/authentication/oidc.md
[dozzle-roles]: https://github.com/amir20/dozzle/blob/v11.6.3/internal/auth/roles.go
[dozzle-mcp]: https://github.com/amir20/dozzle/blob/v11.6.3/docs/guide/mcp.md
[drawio-auth]: https://github.com/jgraph/docker-drawio/blob/v32.8.8/README.md
[echo-auth]: https://github.com/mendhak/docker-http-https-echo/blob/43/README.md
[echo-code]: https://github.com/mendhak/docker-http-https-echo/blob/43/index.js#L161-L168
[esphome-auth]: https://github.com/esphome/device-builder/blob/1.30.2/README.md#username--password-authentication
[excalidraw-image]: https://github.com/DevSecNinja/excalidraw-image/blob/e43894cf207f5850a8dd84d8fb28222a2ca8fae8/Dockerfile#L39-L60
[excalidraw-nginx]: https://github.com/DevSecNinja/excalidraw-image/blob/e43894cf207f5850a8dd84d8fb28222a2ca8fae8/image/nginx.conf
[excalidraw-auth]: https://plus.excalidraw.com/docs/sdk/development#self-hosting
[frigate-auth]: https://github.com/blakeblackshear/frigate/blob/v0.18.4/docs/docs/configuration/authentication.md?plain=1#L178-L263
[frigate-ports]: https://github.com/blakeblackshear/frigate/blob/v0.18.4/docs/docs/configuration/authentication.md?plain=1#L278-L294
[frigate-ghsa]: https://github.com/blakeblackshear/frigate/security/advisories/GHSA-mfpr-ww27-42p4
[gatus-auth]: https://github.com/TwiN/gatus/blob/v5.38.0/README.md#oidc
[gatus-code]: https://github.com/TwiN/gatus/blob/v5.38.0/security/oidc.go
[ha-auth]: https://github.com/home-assistant/core/tree/2026.12.2/homeassistant/auth/providers
[ha-community]: https://github.com/christiaangoossens/hass-oidc-auth
[ha-pocket]: https://github.com/christiaangoossens/hass-oidc-auth/blob/v1.4.0/docs/provider-configurations/pocket-id.md
[homepage-auth]: https://github.com/gethomepage/homepage/blob/v2.10.0/docs/installation/index.md#security--authentication
[immich-auth]: https://github.com/immich-app/immich/blob/v3.4.3/docs/docs/administration/oauth.md
[immich-code]: https://github.com/immich-app/immich/blob/v3.4.3/server/src/services/auth.service.ts
[karakeep-auth]: https://github.com/karakeep-app/karakeep/blob/v0.36.0/docs/docs/03-configuration/01-environment-variables.md
[karakeep-code]: https://github.com/karakeep-app/karakeep/blob/v0.36.0/apps/web/server/auth.ts
[karakeep-pocket]: https://github.com/pocket-id/website/blob/469c6f576c522f6e9787a9b2556a40437aa6bf5a/src/content/docs/docs/client-examples/karakeep.md
[matter-auth]: https://www.home-assistant.io/integrations/matter/
[memos-auth]: https://github.com/usememos/memos/blob/26.11.3/server/api/auth_service_sso.go
[memos-oauth2]: https://github.com/usememos/memos/blob/26.11.3/provider/idp/oauth2/oauth2.go
[memos-pocket]: https://github.com/pocket-id/website/blob/469c6f576c522f6e9787a9b2556a40437aa6bf5a/src/content/docs/docs/client-examples/memos.md
[memos-release]: https://github.com/usememos/memos/releases/tag/26.11.3
[metube-auth]: https://github.com/alexta69/metube/wiki/Reverse-proxy-configurations#why-no-built-in-authentication
[mosquitto-auth]: https://github.com/eclipse-mosquitto/mosquitto/blob/v2.1.4/www/pages/documentation/authentication-methods.md
[openclaw-auth]: https://github.com/openclaw/openclaw/blob/v2026.12.14/docs/gateway/trusted-proxy-auth.md
[openclaw-allowusers]: https://github.com/openclaw/openclaw/blob/v2026.12.14/docs/gateway/trusted-proxy-auth.md?plain=1#L141-L142
[outline-auth]: https://docs.getoutline.com/s/hosting/doc/oidc-8CPBm6uC0I
[outline-code]: https://github.com/outline/outline/blob/v1.13.0/plugins/oidc/server/auth/oidcRouter.ts
[outline-azure]: https://github.com/outline/outline/blob/v1.13.0/plugins/azure/server/index.ts
[outline-provision]: https://github.com/outline/outline/blob/v1.13.0/server/commands/userProvisioner.ts#L175-L233
[plex-auth]: https://support.plex.tv/articles/201862428-plex-accounts/
[pocket-auth]: https://pocket-id.org/docs/introduction
[pocket-ghsa]: https://github.com/pocket-id/pocket-id/security/advisories/GHSA-hc9r-cfgp-8fg8
[pocket-v350]: https://github.com/pocket-id/pocket-id/releases/tag/v3.5.0
[pocket-v3]: https://pocket-id.org/docs/setup/upgrade-to-v3
[sqlite-auth]: https://github.com/coleifer/sqlite-web/blob/0.8.2/README.md
[traefik-auth]: https://github.com/traefik/traefik/blob/v3.7.21/docs/content/reference/install-configuration/api-dashboard.md
[tfa-auth]: https://github.com/ItalyPaleAle/traefik-forward-auth/blob/v4.17.0/docs/content/providers/pocket-id.md
[tfa-conditions]: https://github.com/ItalyPaleAle/traefik-forward-auth/blob/v4.17.0/docs/content/docs/authorization-conditions.md
[tfa-profile]: https://github.com/ItalyPaleAle/traefik-forward-auth/blob/v4.17.0/pkg/user/profile.go#L116-L119
[trek-auth]: https://github.com/liketrek/TREK/blob/v5.3.1/wiki/OIDC-SSO.md?plain=1#L52-L99
[trek-mcp]: https://github.com/liketrek/TREK/blob/v5.3.1/wiki/MCP-Setup.md?plain=1#L101-L161
[unifi-auth]: https://docs.linuxserver.io/images/docker-unifi-network-application/
[unifi-os]: https://help.ui.com/hc/en-us/articles/34210126298775-Self-Hosting-UniFi
[vector-auth]: https://github.com/vectordotdev/vector/blob/v0.64.0/website/content/en/docs/reference/api.md
[victoria-auth]: https://github.com/VictoriaMetrics/VictoriaMetrics/blob/v1.159.0/docs/victoriametrics/victoria_metrics_common_flags.md
[victorialogs-auth]: https://github.com/VictoriaMetrics/VictoriaLogs/blob/v1.56.0/docs/victorialogs/security-and-lb.md
[vmauth-auth]: https://github.com/VictoriaMetrics/VictoriaMetrics/blob/v1.159.0/docs/victoriametrics/vmauth.md
[vmagent-auth]: https://github.com/VictoriaMetrics/VictoriaMetrics/blob/v1.158.0/docs/victoriametrics/vmagent_common_flags.md
[jwt-gate-token]: https://github.com/DevSecNinja/jwt-gate/blob/v0.1.0/internal/gate/token.go#L38-L108
[jwt-gate-gate]: https://github.com/DevSecNinja/jwt-gate/blob/v0.1.0/internal/gate/gate.go#L88-L143
[wmbus-auth]: https://github.com/wmbusmeters/wmbusmeters/blob/3.1.1/CHANGES
[i159]: https://github.com/DevSecNinja/truenas-apps/issues/159
[i760]: https://github.com/DevSecNinja/truenas-apps/issues/760
[i789]: https://github.com/DevSecNinja/truenas-apps/issues/789
[i941]: https://github.com/DevSecNinja/truenas-apps/issues/941
[i1144]: https://github.com/DevSecNinja/truenas-apps/issues/1144
[i1179]: https://github.com/DevSecNinja/truenas-apps/issues/1179
[i1182]: https://github.com/DevSecNinja/truenas-apps/issues/1182
[i1188]: https://github.com/DevSecNinja/truenas-apps/issues/1188
[i1189]: https://github.com/DevSecNinja/truenas-apps/issues/1189
[i1279]: https://github.com/DevSecNinja/truenas-apps/issues/1279
[i1293]: https://github.com/DevSecNinja/truenas-apps/issues/1293
[i1298]: https://github.com/DevSecNinja/truenas-apps/issues/1298
[i1301]: https://github.com/DevSecNinja/truenas-apps/issues/1301
[i1347]: https://github.com/DevSecNinja/truenas-apps/issues/1347
[i1378]: https://github.com/DevSecNinja/truenas-apps/issues/1378
[i1386]: https://github.com/DevSecNinja/truenas-apps/issues/1386
[i1387]: https://github.com/DevSecNinja/truenas-apps/issues/1387
[i1565]: https://github.com/DevSecNinja/truenas-apps/issues/1565
[i1569]: https://github.com/DevSecNinja/truenas-apps/issues/1569
[i1765]: https://github.com/DevSecNinja/truenas-apps/issues/1765
[i1840]: https://github.com/DevSecNinja/truenas-apps/issues/1840
[i1841]: https://github.com/DevSecNinja/truenas-apps/issues/1841
[i1880]: https://github.com/DevSecNinja/truenas-apps/issues/1880
[i1920]: https://github.com/DevSecNinja/truenas-apps/issues/1920
[i1921]: https://github.com/DevSecNinja/truenas-apps/issues/1921
[i1922]: https://github.com/DevSecNinja/truenas-apps/issues/1922
[pr1145]: https://github.com/DevSecNinja/truenas-apps/pull/1145
[pr1183]: https://github.com/DevSecNinja/truenas-apps/pull/1183
[pr1190]: https://github.com/DevSecNinja/truenas-apps/pull/1190
[pr1191]: https://github.com/DevSecNinja/truenas-apps/pull/1191
[pr1280]: https://github.com/DevSecNinja/truenas-apps/pull/1280
[pr1308]: https://github.com/DevSecNinja/truenas-apps/pull/1308
[pr1318]: https://github.com/DevSecNinja/truenas-apps/pull/1318
[pr1330]: https://github.com/DevSecNinja/truenas-apps/pull/1330
[pr1335]: https://github.com/DevSecNinja/truenas-apps/pull/1335
[pr1336]: https://github.com/DevSecNinja/truenas-apps/pull/1336
[pr1348]: https://github.com/DevSecNinja/truenas-apps/pull/1348
[pr1349]: https://github.com/DevSecNinja/truenas-apps/pull/1349
[pr1364]: https://github.com/DevSecNinja/truenas-apps/pull/1364
[pr1385]: https://github.com/DevSecNinja/truenas-apps/pull/1385
[pr1578]: https://github.com/DevSecNinja/truenas-apps/pull/1578
[pr1580]: https://github.com/DevSecNinja/truenas-apps/pull/1580
[pr1648]: https://github.com/DevSecNinja/truenas-apps/pull/1648
[pr1650]: https://github.com/DevSecNinja/truenas-apps/pull/1650
[pr1743]: https://github.com/DevSecNinja/truenas-apps/pull/1743
[pr1842]: https://github.com/DevSecNinja/truenas-apps/pull/1842
[pr1843]: https://github.com/DevSecNinja/truenas-apps/pull/1843
[pr1923]: https://github.com/DevSecNinja/truenas-apps/pull/1923
[pr1924]: https://github.com/DevSecNinja/truenas-apps/pull/1924
[pr1925]: https://github.com/DevSecNinja/truenas-apps/pull/1925
