# Authentication Register

This is the maintained inventory of authentication layers, Pocket ID candidates,
and integration blockers. [Architecture](ARCHITECTURE.md#forward-auth-login-providers)
describes the routing patterns; this page owns the cross-service comparison.

## Scope and Evidence

- Initial baseline: repository HEAD `2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5`.
    Versions below identify the main application image, not every sidecar.
    Compose links preserve the full tag/digest and router rules for each row's reviewed revision.
- Coverage: **34 service directories: 33 Compose stacks plus `shared/`**.
    Four additional host-override rows give **38 inventory rows**.
    [Server assignments][servers] list AdGuard, Alloy, Traefik, and Traefik Forward
    Auth on `svlazext`; Cloudflared is commented out there. Base rows describe
    `svlnas` configuration, not confirmed deployment or TrueNAS enrollment.
- **Checked means source/docs reviewed on 2026-12-10, not a login or device test.**
    Secret files, dotenv, runtime data, backups, and UI/database settings were not
    inspected. "Not configured in tracked files" does not mean disabled at runtime.
    Starter templates can differ from their runtime copies.
- "Not established" identifies an evidence limit, not a categorical claim that
    upstream can never support SSO. Documented capability is not rollout approval.

## Can More Apps Use Pocket ID?

**Yes: Homepage and Dozzle have verified, newly introduced native OIDC support.**
Both pinned versions include it; neither has native OIDC configured in tracked files.

**Dozzle alone is selected as the next candidate**, using outer Forward Auth
plus native Pocket ID OIDC. This PR records that selection only; it implements
no authentication integration. No other candidate is selected by this decision.
Homepage and Gatus visibility remain undecided.

- **Homepage:** password/OIDC arrived in [v2.0.0 on 2026-08-14][homepage-release],
    following [the feature merge on 2026-06-12][homepage-feature].
    [Pinned v2.8.0 documentation][homepage-auth] confirms support.
    There is currently no Forward Auth gate; `HOMEPAGE_ALLOWED_HOSTS` validates
    hosts, not users. Enabling `HOMEPAGE_AUTH_ENABLED` and OIDC issuer/client settings
    requires an **owner decision to change public visibility**, client/group setup,
    and review of the health check and Gatus root-path response expectations.
    Auto-login is optional. Any user allowed by the IdP client can sign in;
    this is not claim-based application permissions.
- **Dozzle:** [v11.0.0 on 2026-09-11][dozzle-release] introduced OIDC;
    [v11.1.0 on 2026-09-14][dozzle-provider-release] added the standalone `oidc`
    provider with claim-based roles. Native OIDC is the selected app identity
    mechanism; supported forward-proxy identity is not selected. Review role
    claims, recovery and non-FA routes before a separately authorized rollout.
- **Existing native candidates:** Dawarich, Karakeep, Memos, and Gatus support
    OAuth/OIDC, but integration is not configured in tracked files. Gatus first
    needs a public/private decision. Immich and Outline already use Entra natively;
    Pocket ID work is in [PR #1145][pr1145]. These are not newly introduced features.
- **Conditional or separate evaluation:** Frigate supports trusted headers only
    through its authenticated backend, not the current route. Bitwarden and Open
    Archiver have licensing/package blockers. Home Assistant OIDC requires a
    third-party evaluation, not a core setting. OpenClaw already has documented
    trusted-proxy identity and is not a new candidate.

## Confirmed Target Policy

**Confirmed by the owner on 2026-12-10.** This target policy is not per-app
rollout authorization and does not change tracked or deployed configuration.
Visibility changes and each integration still require separate approval.
Pocket ID remains a pilot evaluation under [#941][i941], not an approved
production dependency.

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
    integrations, not an equal alternative for the selected Dozzle integration.
- A group restricting client sign-in does **not** assign application roles.
    Review claims, account mapping, existing data ownership, logout, recovery,
    and actual browser/mobile/device behavior before accepting an integration.
- Native Pocket-ID-only login remains a Pocket ID dependency even when the outer
    gate still accepts Entra ID. Retain a supported native fallback where pilot
    failure would lock users out; do not assume Entra at the proxy is that fallback.
- Forward Auth success or a proxy-token header is not automatically application
    identity. Trusted-header apps need an explicit trusted-proxy boundary,
    overwritten identity headers, and stripping on routes that bypass that boundary.
- Preserve native mobile/API authentication. Review path/method scope, callbacks,
    WebSockets, token protection, and header stripping separately for split routers.
    The future secret-backed verifier [#1179][i1179] is not implemented.
- Never put Pocket ID or Traefik Forward Auth behind their own auth chain:
    that creates a login/recovery loop. Existing public endpoints require an owner
    decision before adding either layer.

## Inventory Conventions

| Shorthand                                                   | Meaning                                                                                                                                  |
| ----------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| `rtr`, `mobile-rtr`, `admin-rtr`, `ingest-rtr`, `guest-rtr` | Prefix with the linked Compose directory name, for example `immich-mobile-rtr`. Explicit names are used for exceptions.                  |
| `A`, `N`                                                    | `chain-auth@file`, `chain-no-auth@file`.                                                                                                 |
| `A-<name>`, `N-<name>`                                      | `chain-auth-<name>@file`, `chain-no-auth-<name>@file`. These are real chain variants, not additional identity providers.                 |
| `E+P`, `E`, `none`                                          | Forward Auth offers Entra ID plus Pocket ID, Entra ID only, or is not applied on that route. This says nothing about native login.       |
| Public                                                      | No app/proxy login required by tracked configuration; not evidence of Internet exposure or current runtime behavior.                     |
| Keep FA                                                     | Retain the current browser gate. Native identity integration is not established by this review.                                          |
| `-` in In flight                                            | No repository-specific app item recorded here; cross-app tracking remains [#159][i159]. Upstream reports are identified by project name. |

Chain definitions are in [shared middleware chains][chains]. Provider templates
are [svlnas][tfa-config] and [svlazext][tfa-ext-config]. Service links below are
the repository's Compose sources; external evidence links describe upstream
support or the remaining question. Override rows inherit the base image pin.
The **Target / selection** column describes intended architecture or remaining
evaluation, not rollout authorization. Only Dozzle is selected as the next
candidate; other targets remain conditional, and existing issue/PR tracking is unchanged.

### Monitoring Convention

For browser stacks below, the base Compose normally adds `<directory>-monitor`
on the `monitoring` entrypoint using `N`. This entrypoint is not host-published
and has `monitoring-ipallowlist@file`, scoped to the Gatus frontend network
([entrypoint][traefik-config], [middleware][middlewares]). These are internal
monitoring routes, **not public auth bypasses**; they still reach native app auth.

Exceptions, rather than a repeated monitor entry in every row:

- No monitor router: changedetection, Open Archiver, Pocket ID, or Gatus itself
    (automatic Gatus self-monitoring is disabled). The non-browser/shared table has none.
- Bitwarden uses `N-bitwarden` for `bitwarden-monitor`.
- OpenClaw adds `middlewares-strip-identity-headers@file` after `N`.
- UniFi also has `unifi-guest-monitor`, using `N`.
- `svlazext` label overrides remove the AdGuard, Traefik, and Forward Auth
    monitors; Alloy explicitly retains `alloy-monitor` with `N`.

### svlnas Browser and Identity Services

| Service / pinned version (Compose)                     | Host   | Router(s) / chain(s)                                     | FA providers                 | Native app auth / tracked state                                                                                               | Target / selection                                                                   | Blocker / upstream evidence                                                                                                                                                                                                                                                                                                                                             | In flight                            | Checked    |
| ------------------------------------------------------ | ------ | -------------------------------------------------------- | ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------ | ---------- |
| [AdGuard v0.107.79][adguard]                           | svlnas | `rtr: A`                                                 | E+P                          | [Template][adguard-config] has `users: []`; runtime unverified                                                                | Keep FA                                                                              | [Empty users disables native auth][adguard-auth]; native OIDC not established                                                                                                                                                                                                                                                                                           | -                                    | 2026-12-10 |
| [Alloy DHI 1.18.1][alloy]                              | svlnas | `rtr: A`                                                 | E+P                          | Debug UI; no native login configured in Compose                                                                               | Keep FA                                                                              | [Debug UI options][alloy-auth]; native OIDC not established                                                                                                                                                                                                                                                                                                             | -                                    | 2026-12-10 |
| [Bitwarden Lite 2026.11.0][bitwarden]                  | svlnas | `rtr: N-bitwarden`; `admin-rtr: A-bitwarden`             | Admin E+P; main none         | Native vault/client auth; `BW_ENABLE_SSO=false`                                                                               | Retain native client auth/admin gate; owner licensing decision before OIDC           | [Lite][bitwarden-auth], [tagged image][bitwarden-image], [SSO requirements][bitwarden-sso]: Enterprise organization licence required; OIDC login does not remove vault encryption/unlock requirements                                                                                                                                                                   | -                                    | 2026-12-10 |
| [changedetection 0.60.9][changedetection]              | svlnas | `rtr: A`                                                 | E+P                          | Optional app password / `SALTED_PASS` supported; runtime setting not inspected                                                | Keep FA for UI and API                                                               | [Tagged auth decorator][changedetection-auth]; native OIDC/header support not established; no API bypass                                                                                                                                                                                                                                                                | -                                    | 2026-12-10 |
| [Dawarich 1.16.0][dawarich]                            | svlnas | `rtr: A-dawarich`; `mobile-rtr: N`; `ingest-rtr: N`      | Main E+P; splits none        | Local password/API key; mobile proxy token; ingest API-key-only; no OIDC tracked                                              | Keep FA/device auth; pilot native Pocket ID OIDC                                     | [OIDC config][dawarich-auth], [Devise][dawarich-devise], [Pocket ID guide][dawarich-pocket]: review auto-registration, existing-email linking and default app role separately from client group; account-link report [Freika/dawarich#3474](https://github.com/Freika/dawarich/issues/3474)                                                                             | -                                    | 2026-12-10 |
| [Dozzle v11.3.2][dozzle]                               | svlnas | `rtr: A`                                                 | E+P                          | Only `DOZZLE_NO_ANALYTICS` configured; no auth provider tracked                                                               | **Selected next:** outer FA plus native Pocket ID OIDC; no implementation in this PR | [OIDC][dozzle-auth], [Pocket ID guide][dozzle-pocket]: `dozzle_roles` or supported role claim required; missing claim rejects login, groups ignored. Review client/group, recovery and non-FA routes. Supported [header mode][dozzle-headers] is not selected                                                                                                           | -                                    | 2026-12-10 |
| [drawio 31.7.0][drawio]                                | svlnas | `rtr: A`                                                 | E+P                          | No per-user app login configured                                                                                              | Keep FA                                                                              | [Image documentation][drawio-auth]: cloud-storage OAuth is not app login                                                                                                                                                                                                                                                                                                | -                                    | 2026-12-10 |
| [echo-server 42][echo]                                 | svlnas | `rtr: A`                                                 | E+P                          | Diagnostic request echo, not an account system                                                                                | Keep FA                                                                              | [Upstream purpose][echo-auth]; echoed headers do not establish native identity                                                                                                                                                                                                                                                                                          | -                                    | 2026-12-10 |
| [ESPHome 2026.11.1][esphome]                           | svlnas | `rtr: A`                                                 | E+P                          | Device Builder 1.28.1; optional local password unverified                                                                     | Keep FA                                                                              | [Username/password options][esphome-auth] (`ESPHOME_USERNAME` / `ESPHOME_PASSWORD`); no OIDC established                                                                                                                                                                                                                                                                | -                                    | 2026-12-10 |
| [Excalidraw latest@f7ee194addd6][excalidraw]           | svlnas | `rtr: A`                                                 | E+P                          | Self-hosted client; no native login configured                                                                                | Keep FA                                                                              | [Self-hosting scope][excalidraw-auth]; Excalidraw+ SSO is not this artifact; no semantic version tag                                                                                                                                                                                                                                                                    | -                                    | 2026-12-10 |
| [Frigate 0.18.3][frigate]                              | svlnas | `rtr: A`                                                 | E+P                          | Route targets unauthenticated port `5000`, ignoring identity headers with admin access; [starter config][frigate-config] only | Keep FA; evaluate trusted headers via authenticated backend                          | [Auth documentation][frigate-auth]: no OIDC/SAML/LDAP; trusted headers require port `8971`. Review routing, proxy trust, roles, monitoring and `surveillance` profile before changing                                                                                                                                                                                   | -                                    | 2026-12-10 |
| [Gatus v5.37.0][gatus]                                 | svlnas | `rtr: N`                                                 | none                         | Public dashboard; no [tracked security block][gatus-config]; webhook token is separate                                        | Not selected; visibility undecided before FA plus native Pocket ID OIDC              | [Native `security.oidc`][gatus-auth], [tagged implementation][gatus-code]: `allowed-subjects` matches `sub`, not groups; no trusted-header auth. Existing support, not a new feature                                                                                                                                                                                    | -                                    | 2026-12-10 |
| [Home Assistant 2026.12.0][home-assistant]             | svlnas | `rtr: N-home-assistant`                                  | none                         | Native accounts/MFA/tokens; Companion uses native auth; runtime settings unverified                                           | Retain native auth; third-party OIDC evaluation only                                 | [Pinned core providers][ha-auth] include `homeassistant`, `command_line`, `trusted_networks`, not OIDC. Community [hass-oidc-auth][ha-community] and its [Pocket ID guide][ha-pocket] are current docs, not a pinned/tested integration here; security/dependency and Companion/API review needed, not approved for addition                                            | -                                    | 2026-12-10 |
| [Homepage v2.8.0][homepage]                            | svlnas | `rtr: N`                                                 | none                         | Only allowed-host validation tracked; no native auth variables                                                                | Not selected; visibility undecided before FA plus native Pocket ID OIDC              | [Native support][homepage-auth] is new since v2.0.0; visibility, client/group, fallback, root-path probes need review                                                                                                                                                                                                                                                   | [#159][i159]                         | 2026-12-10 |
| [Immich v3.2.4][immich]                                | svlnas | `rtr: A-immich`; `mobile-rtr: N-immich`                  | Main E+P; mobile none        | [Entra OAuth template][immich-config]; `passwordLogin.enabled=false`; mobile native tokens                                    | Keep browser FA; pilot native Pocket ID with recovery plan                           | [Single OAuth provider/mobile callback][immich-auth]; client/group, account migration and fallback; proxy token not on baseline                                                                                                                                                                                                                                         | [#1145][pr1145], [#1191][pr1191]     | 2026-12-10 |
| [Karakeep 0.35.0][karakeep]                            | svlnas | `rtr: A`; `mobile-rtr: N,karakeep-mobile-strip`          | Main E+P; mobile none        | Local accounts/API keys; mobile proxy token; no native OIDC configured                                                        | Keep FA/device auth; pilot native Pocket ID OIDC                                     | [OIDC settings][karakeep-auth], [Pocket ID guide][karakeep-pocket]: review `DISABLE_SIGNUPS`; preserve bookmarks/API keys. Existing-email linking needs dangerous-email-account-linking opt-in, not blanket enablement; group-role mapping not established; duplicate-account report [karakeep-app/karakeep#2217](https://github.com/karakeep-app/karakeep/issues/2217) | -                                    | 2026-12-10 |
| [Memos 0.31.0][memos]                                  | svlnas | `rtr: A`                                                 | E+P                          | Native account; UI identity-provider settings not inspected                                                                   | Keep FA; pilot native custom OAuth2/OIDC provider, not headers                       | [Tagged SSO][memos-auth], [Pocket ID guide][memos-pocket]: existing users manually link in Account Settings; identity keyed by `sub`. Trusted-header requests [usememos/memos#5082](https://github.com/usememos/memos/issues/5082) and [usememos/memos#4202](https://github.com/usememos/memos/issues/4202) closed not planned                                          | [#760][i760] (local header tracking) | 2026-12-10 |
| [MeTube 2026.11.24][metube]                            | svlnas | `rtr: A`                                                 | E+P                          | No built-in login                                                                                                             | Keep FA                                                                              | [Upstream explicitly delegates authentication to the proxy][metube-auth]                                                                                                                                                                                                                                                                                                | -                                    | 2026-12-10 |
| [Open Archiver derivative 831954bc4caa][open-archiver] | svlnas | `rtr: A,open-archiver-access`                            | E+P chooser, then role gate  | Local auth/MFA per service docs; blocked candidate, not approved for deployment                                               | Retain role gate/native auth; enterprise integration remains blocked                 | [Enterprise OIDC/SAML guide][oa-auth]: paid feature licence and enterprise component required; inclusion in exact derivative not established. Independently, [role is not group][tfa-conditions]: chooser access does not satisfy `Role("open-archiver-access")`                                                                                                        | [#789][i789]                         | 2026-12-10 |
| [OpenClaw 2026.12.2][openclaw]                         | svlnas | `rtr: A`; `mobile-rtr: N-mobile`                         | Main E+P; mobile none        | Documented trusted-proxy setup; mobile native pairing; runtime not read                                                       | Retain combined FA and trusted identity                                              | [Supported trusted-proxy mode][openclaw-auth]; exact user allowlist and trusted proxy required; mobile proxy token not on baseline                                                                                                                                                                                                                                      | [#1183][pr1183], [#1190][pr1190]     | 2026-12-10 |
| [Outline 1.11.0][outline]                              | svlnas | `rtr: A`                                                 | E+P                          | Native Azure plugin; `EMAIL_LOGIN_DISABLED=true`                                                                              | Keep FA and Azure fallback; add Pocket ID OIDC                                       | [Generic OIDC][outline-auth] and [tagged router][outline-code]; client/group and verified-email/account migration review                                                                                                                                                                                                                                                | [#1145][pr1145]                      | 2026-12-10 |
| [Plex 1.43.3.10896-cb3ebc72d][plex]                    | svlnas | `rtr: N-plex`                                            | none                         | Plex accounts and native clients                                                                                              | Retain native client authentication                                                  | [Plex accounts][plex-auth]; Google/Apple sign-in is not arbitrary OIDC; a browser gate needs client-specific review                                                                                                                                                                                                                                                     | -                                    | 2026-12-10 |
| [Pocket ID v2.19.3-distroless][pocket-id]              | svlnas | `rtr: N`                                                 | none                         | Native passkeys; identity provider                                                                                            | Retain independent passkey/recovery access                                           | [Provider model][pocket-auth]; pilot clearance and recovery acceptance; wrapping in FA creates a loop                                                                                                                                                                                                                                                                   | [#941][i941]                         | 2026-12-10 |
| [SQLite Web 0.8.2][sqlite-web]                         | svlnas | `rtr: A`                                                 | E+P                          | Read-only `-r`; optional shared password not explicitly enabled                                                               | Keep FA                                                                              | [Optional password][sqlite-auth] is not OIDC; read-only does not protect confidentiality                                                                                                                                                                                                                                                                                | -                                    | 2026-12-10 |
| [Traefik DHI 3.7.19][traefik]                          | svlnas | `rtr: A`; `svlnas-rtr: middlewares-redirect-to-nas-mgmt` | Dashboard E+P; redirect none | Dashboard has middleware auth, not native accounts                                                                            | Keep FA for dashboard                                                                | [Dashboard security][traefik-auth]; NAS redirect does not protect the destination TrueNAS UI                                                                                                                                                                                                                                                                            | -                                    | 2026-12-10 |
| [Traefik Forward Auth 4.16.0][tfa]                     | svlnas | `rtr: N`                                                 | Not gated; portal offers E+P | [Tracked Entra/Pocket ID portal][tfa-config]                                                                                  | Retain chooser and independent callback route                                        | [Native Pocket ID provider][tfa-auth]; client/group and pilot recovery acceptance; never self-wrap                                                                                                                                                                                                                                                                      | [#941][i941]                         | 2026-12-10 |
| [TubeSync v0.19.3][tubesync]                           | svlnas | `rtr: A`                                                 | E+P                          | Optional `HTTP_USER` / `HTTP_PASS` not explicit in Compose                                                                    | Keep FA                                                                              | [Optional Basic auth][tubesync-auth] is not OIDC; dotenv uninspected                                                                                                                                                                                                                                                                                                    | -                                    | 2026-12-10 |
| [UniFi 10.6.101][unifi]                                | svlnas | `rtr: N`; `guest-rtr: N`                                 | none                         | Native admin accounts; separate captive guest policy, runtime unverified                                                      | Retain native/guest flows; review admin gate separately                              | [Standalone application artifact][unifi-auth]; OIDC unverified; do not import Identity Enterprise SAML claims                                                                                                                                                                                                                                                           | -                                    | 2026-12-10 |

### svlazext Overrides

| Service / pinned version (override Compose) | Host     | Router(s) / chain(s) | FA providers               | Native app auth / tracked state                     | Target / selection              | Blocker / upstream evidence                                                              | In flight | Checked    |
| ------------------------------------------- | -------- | -------------------- | -------------------------- | --------------------------------------------------- | ------------------------------- | ---------------------------------------------------------------------------------------- | --------- | ---------- |
| [AdGuard v0.107.79][adguard-ext]            | svlazext | `rtr: A`             | E                          | Shared template has `users: []`; runtime unverified | Keep Entra-only FA              | [Native users setting][adguard-auth]; OIDC not established; monitor removed by override  | -         | 2026-12-10 |
| [Alloy DHI 1.18.1][alloy-ext]               | svlazext | `rtr: A`             | E                          | Debug UI; no native login configured in Compose     | Keep Entra-only FA              | [Debug UI options][alloy-auth]; OIDC not established; monitor retained                   | -         | 2026-12-10 |
| [Traefik DHI 3.7.19][traefik-ext]           | svlazext | `rtr: A`             | E                          | Dashboard middleware authentication                 | Keep Entra-only FA              | [Dashboard security][traefik-auth]; override removes NAS redirect and monitor            | -         | 2026-12-10 |
| [Traefik Forward Auth 4.16.0][tfa-ext]      | svlazext | `rtr: N`             | Not gated; portal offers E | [Separate Entra-only template][tfa-ext-config]      | Retain independent Entra portal | [Provider support][tfa-auth] does not mean Pocket ID is configured here; never self-wrap | -         | 2026-12-10 |

### Non-Browser Infrastructure and Shared Files

| Service / pinned version (source)                    | Host                              | Router(s) / chain(s)       | FA providers | Native auth / endpoint                                                  | Target / selection                      | Blocker / upstream evidence                                                                                     | In flight | Checked    |
| ---------------------------------------------------- | --------------------------------- | -------------------------- | ------------ | ----------------------------------------------------------------------- | --------------------------------------- | --------------------------------------------------------------------------------------------------------------- | --------- | ---------- |
| [_bootstrap: BusyBox 1.38.0, Alpine 3.24][bootstrap] | svlnas                            | none                       | none         | One-shot setup, no user endpoint                                        | No browser SSO                          | Repository-owned setup; [Compose startup model][compose-order], not an identity consumer                        | -         | 2026-12-10 |
| [Cloudflared 2026.10.1][cloudflared]                 | svlnas base; disabled on svlazext | none                       | none         | Tunnel connector, not a local login UI                                  | Protect routed apps, not the connector  | [Tunnel model][cloudflared-auth]; remote dashboard policy is outside this review                                | -         | 2026-12-10 |
| [Matter Server 8.1.0][matter-server]                 | svlnas                            | none; host-network binding | none         | Local/LAN WebSocket API and control dashboard; no OIDC tracked          | Keep restricted network access          | [Matter integration][matter-auth]; direct endpoint exists, but browser OIDC does not secure the device protocol | -         | 2026-12-10 |
| [Mosquitto DHI 2.1.2][mosquitto]                     | svlnas                            | none; MQTT published       | none         | [Template permits anonymous MQTT][mosquitto-config]; runtime unverified | Review MQTT credentials/ACLs separately | [MQTT authentication][mosquitto-auth], not browser SSO; no admin web route                                      | -         | 2026-12-10 |
| [shared: no application version][shared]             | Shared consumers                  | none                       | none         | Shared config/environment inputs, no independent endpoint or Compose    | No standalone SSO                       | Repository-only directory; auth belongs to consumers such as [Karakeep][karakeep], not an upstream app          | -         | 2026-12-10 |
| [wmbusmeters 3.1.0][wmbusmeters]                     | svlnas                            | none                       | none         | Meter reader; no published browser route                                | No browser SSO                          | [Reader purpose][wmbus-auth]; review device/MQTT access separately                                              | -         | 2026-12-10 |

## Split-Router Review Notes

- **Dawarich:** mobile requires `X-Dawarich-Proxy-Token` plus an allowlisted path.
    Health is token-only; user-data routes also need a Dawarich API key.
    Ingestion permits only `POST` to the three exact OwnTracks/Overland/Traccar
    paths with native API-key authentication. [Detailed boundary](ARCHITECTURE.md#dawarich-split-authentication-routers).
- **Immich:** the mobile router matches its separate host and uses native app
    tokens/OAuth callbacks. No proxy-token requirement is present at the baseline.
    [#1191][pr1191] is proposed protection, not an active layer.
- **Karakeep:** mobile requires a proxy token and an explicit method/path allowlist;
    `karakeep-mobile-strip` removes that token before forwarding. Native API keys
    protect user data; discovery/login procedures are distinct.
    [Detailed boundary](ARCHITECTURE.md#karakeep-network-and-access-model).
- **OpenClaw:** mobile currently uses an IP allowlist, identity-header stripping,
    and native pairing. [#1183][pr1183] proposes a proxy token; it is not on the
    baseline. Browser trusted-proxy identity is documented, not runtime-verified.
- **Open Archiver:** the extra `Role("open-archiver-access")` gate is an Entra
    authorization requirement, not just another login screen. The shared chooser's
    Pocket ID group does not establish that role. The derivative pin is
    `831954bc4caac4edee212c2bf07cbabca6267c35`; the current [Dockerfile][oa-dockerfile]
    names upstream revision `2082eba984ca771c23c2a7c60fc9284794e24b9b`.
    Source changes are not proof that this derivative was rebuilt. Deployment,
    image clearance, and [network activation](ARCHITECTURE.md#open-archiver-network-and-access-model)
    remain blocked independently of SSO licensing/packaging. The [enterprise guide][oa-auth]
    documents JIT, email linking and group-role mapping; it does not prove that
    the enterprise component ships in the exact pinned derivative.

## In-Flight Work

Status snapshot supplied for **2026-12-10**; links are live. Open work is not
implemented baseline behavior, and merged work is not proof of deployment.

| Item                                    | Snapshot    | Next blocker / scope                                                                                                                 |
| --------------------------------------- | ----------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| [#1145][pr1145] (closes [#1144][i1144]) | OPEN, draft | Immich and Outline native Pocket ID; owner client/group/secret setup and account migration review                                    |
| [#1191][pr1191] (closes [#1188][i1188]) | OPEN        | Immich mobile proxy header; not on baseline                                                                                          |
| [#1183][pr1183] (closes [#1182][i1182]) | OPEN        | OpenClaw mobile proxy header; not on baseline                                                                                        |
| [#1190][pr1190] (closes [#1189][i1189]) | OPEN        | OpenClaw migration documentation, including TFA redeploy                                                                             |
| [#941][i941]                            | OPEN        | Pocket ID pilot evaluation and recovery acceptance                                                                                   |
| [#760][i760]                            | OPEN        | This repository's Memos trusted-header tracking, not native OIDC; upstream declined header support, so revisit the proposed approach |
| [#159][i159]                            | OPEN        | Cross-application OAuth tracking                                                                                                     |
| [#1179][i1179]                          | OPEN        | Future secret-backed header verifier, not implemented                                                                                |

## Monthly Maintenance

The monthly reminder/recheck is maintained externally. This register does not
claim a repository workflow performs the review.

- [ ] Enumerate service directories and host assignments/overrides; include new
        stacks, disabled/profile-gated stacks, split routers, and monitor exceptions.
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
        state distinct. Record owner decisions before selecting another candidate;
        Dozzle alone is selected next under the policy confirmed on 2026-12-10.
- [ ] Keep this page the single comparison source; link to it from service/access
        documentation instead of maintaining competing auth matrices.

[servers]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/servers.yaml
[chains]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik/config/rules/middlewares-chains.yml
[middlewares]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik/config/rules/middlewares.yml
[traefik-config]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik/config/traefik.yml
[tfa-config]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik-forward-auth/config/config.yaml
[tfa-ext-config]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik-forward-auth/config/config.svlazext.yaml
[adguard-config]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/adguard/config/conf/AdGuardHome.yaml
[frigate-config]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/frigate/config/config.yml
[gatus-config]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/gatus/config/config.yaml
[immich-config]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/immich/config/immich.yaml
[mosquitto-config]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/mosquitto/config/mosquitto.conf
[oa-dockerfile]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/open-archiver/image/Dockerfile
[bootstrap]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/_bootstrap/compose.yaml
[adguard]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/adguard/compose.yaml
[adguard-ext]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/adguard/compose.svlazext.yaml
[alloy]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/alloy/compose.yaml
[alloy-ext]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/alloy/compose.svlazext.yaml
[bitwarden]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/bitwarden/compose.yaml
[changedetection]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/changedetection/compose.yaml
[cloudflared]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/cloudflared/compose.yaml
[dawarich]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/dawarich/compose.yaml
[dozzle]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/dozzle/compose.yaml
[drawio]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/drawio/compose.yaml
[echo]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/echo-server/compose.yaml
[esphome]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/esphome/compose.yaml
[excalidraw]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/excalidraw/compose.yaml
[frigate]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/frigate/compose.yaml
[gatus]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/gatus/compose.yaml
[home-assistant]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/home-assistant/compose.yaml
[homepage]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/homepage/compose.yaml
[immich]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/immich/compose.yaml
[karakeep]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/karakeep/compose.yaml
[matter-server]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/matter-server/compose.yaml
[memos]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/memos/compose.yaml
[metube]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/metube/compose.yaml
[mosquitto]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/mosquitto/compose.yaml
[open-archiver]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/open-archiver/compose.yaml
[openclaw]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/openclaw/compose.yaml
[outline]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/outline/compose.yaml
[plex]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/plex/compose.yaml
[pocket-id]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/pocket-id/compose.yaml
[shared]: https://github.com/DevSecNinja/truenas-apps/tree/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/shared
[sqlite-web]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/sqlite-web/compose.yaml
[traefik]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik/compose.yaml
[traefik-ext]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik/compose.svlazext.yaml
[tfa]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik-forward-auth/compose.yaml
[tfa-ext]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/traefik-forward-auth/compose.svlazext.yaml
[tubesync]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/tubesync/compose.yaml
[unifi]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/unifi/compose.yaml
[wmbusmeters]: https://github.com/DevSecNinja/truenas-apps/blob/2c9ae4889b7ef3cbcde828d4dd9782bcd72ccaa5/services/wmbusmeters/compose.yaml
[homepage-release]: https://github.com/gethomepage/homepage/releases/tag/v2.0.0
[homepage-feature]: https://github.com/gethomepage/homepage/pull/6769
[homepage-auth]: https://github.com/gethomepage/homepage/blob/v2.8.0/docs/installation/index.md#security--authentication
[adguard-auth]: https://adguard-dns.io/kb/adguard-home/configuration/#users
[alloy-auth]: https://grafana.com/docs/alloy/latest/reference/cli/run/
[bitwarden-auth]: https://bitwarden.com/help/install-and-deploy-lite/
[bitwarden-image]: https://github.com/bitwarden/self-host/blob/v2026.11.0/bitwarden-lite/Dockerfile
[bitwarden-sso]: https://bitwarden.com/help/about-sso/
[changedetection-auth]: https://github.com/dgtlmoon/changedetection.io/blob/0.60.9/changedetectionio/auth_decorator.py
[compose-order]: https://docs.docker.com/compose/how-tos/startup-order/
[cloudflared-auth]: https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/
[dawarich-auth]: https://github.com/Freika/dawarich/blob/1.16.0/lib/oidc_config.rb
[dawarich-devise]: https://github.com/Freika/dawarich/blob/1.16.0/config/initializers/devise.rb
[dawarich-pocket]: https://github.com/pocket-id/website/blob/main/src/content/docs/docs/client-examples/dawarich.md
[dozzle-auth]: https://github.com/amir20/dozzle/blob/v11.3.2/docs/guide/authentication/oidc.md
[dozzle-headers]: https://github.com/amir20/dozzle/blob/v11.3.2/docs/guide/authentication/forward-proxy.md
[dozzle-pocket]: https://github.com/pocket-id/website/blob/main/src/content/docs/docs/client-examples/dozzle.md
[dozzle-release]: https://github.com/amir20/dozzle/releases/tag/v11.0.0
[dozzle-provider-release]: https://github.com/amir20/dozzle/releases/tag/v11.1.0
[drawio-auth]: https://github.com/jgraph/docker-drawio/blob/v31.7.0/README.md
[echo-auth]: https://github.com/mendhak/docker-http-https-echo/tree/42
[esphome-auth]: https://github.com/esphome/device-builder/blob/1.28.1/README.md#username--password-authentication
[excalidraw-auth]: https://docs.excalidraw.com/docs/introduction/development#self-hosting
[frigate-auth]: https://github.com/blakeblackshear/frigate/blob/v0.18.3/docs/docs/configuration/authentication.md
[gatus-auth]: https://github.com/TwiN/gatus/blob/v5.37.0/README.md#oidc
[gatus-code]: https://github.com/TwiN/gatus/blob/v5.37.0/security/oidc.go
[ha-auth]: https://github.com/home-assistant/core/tree/2026.12.0/homeassistant/auth/providers
[ha-community]: https://github.com/christiaangoossens/hass-oidc-auth
[ha-pocket]: https://github.com/christiaangoossens/hass-oidc-auth/blob/main/docs/provider-configurations/pocket-id.md
[immich-auth]: https://github.com/immich-app/immich/blob/v3.2.4/docs/docs/administration/oauth.md
[karakeep-auth]: https://github.com/karakeep-app/karakeep/blob/v0.35.0/docs/docs/03-configuration/01-environment-variables.md
[karakeep-pocket]: https://github.com/pocket-id/website/blob/main/src/content/docs/docs/client-examples/karakeep.md
[matter-auth]: https://www.home-assistant.io/integrations/matter/
[memos-auth]: https://github.com/usememos/memos/blob/v0.31.0/server/api/v1/auth_service_sso.go
[memos-pocket]: https://github.com/pocket-id/website/blob/main/src/content/docs/docs/client-examples/memos.md
[metube-auth]: https://github.com/alexta69/metube/wiki/Reverse-proxy-configurations#why-no-built-in-authentication
[mosquitto-auth]: https://mosquitto.org/documentation/authentication-methods/
[oa-auth]: https://github.com/LogicLabs-OU/OpenArchiver/blob/2082eba984ca771c23c2a7c60fc9284794e24b9b/docs/enterprise/sso/guide.md
[openclaw-auth]: https://github.com/openclaw/openclaw/blob/v2026.12.2/docs/gateway/trusted-proxy-auth.md
[outline-auth]: https://docs.getoutline.com/s/hosting/doc/oidc-8CPBm6uC0I
[outline-code]: https://github.com/outline/outline/blob/v1.11.0/plugins/oidc/server/auth/oidcRouter.ts
[plex-auth]: https://support.plex.tv/articles/201862428-plex-accounts/
[pocket-auth]: https://pocket-id.org/docs/introduction
[sqlite-auth]: https://github.com/coleifer/sqlite-web/blob/0.8.2/README.md
[traefik-auth]: https://doc.traefik.io/traefik/reference/install-configuration/api-dashboard/
[tfa-auth]: https://github.com/ItalyPaleAle/traefik-forward-auth/blob/v4.16.0/docs/content/providers/pocket-id.md
[tfa-conditions]: https://github.com/ItalyPaleAle/traefik-forward-auth/blob/v4.16.0/docs/content/docs/authorization-conditions.md
[tubesync-auth]: https://github.com/meeb/tubesync/wiki/Environment-Variables#authentication
[unifi-auth]: https://docs.linuxserver.io/images/docker-unifi-network-application/
[wmbus-auth]: https://github.com/wmbusmeters/wmbusmeters/tree/3.1.0
[i159]: https://github.com/DevSecNinja/truenas-apps/issues/159
[i760]: https://github.com/DevSecNinja/truenas-apps/issues/760
[i789]: https://github.com/DevSecNinja/truenas-apps/issues/789
[i941]: https://github.com/DevSecNinja/truenas-apps/issues/941
[i1144]: https://github.com/DevSecNinja/truenas-apps/issues/1144
[i1179]: https://github.com/DevSecNinja/truenas-apps/issues/1179
[i1182]: https://github.com/DevSecNinja/truenas-apps/issues/1182
[i1188]: https://github.com/DevSecNinja/truenas-apps/issues/1188
[i1189]: https://github.com/DevSecNinja/truenas-apps/issues/1189
[pr1145]: https://github.com/DevSecNinja/truenas-apps/pull/1145
[pr1183]: https://github.com/DevSecNinja/truenas-apps/pull/1183
[pr1190]: https://github.com/DevSecNinja/truenas-apps/pull/1190
[pr1191]: https://github.com/DevSecNinja/truenas-apps/pull/1191
