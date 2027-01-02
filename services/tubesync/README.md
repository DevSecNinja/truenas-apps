# TubeSync

TubeSync is a YouTube channel and playlist synchronization tool that automatically downloads new videos from subscribed channels.

## Why

If you follow specific YouTube channels and want their content available in your Plex library for offline viewing on any device, TubeSync automates the entire workflow. Subscribe to channels, and new videos are downloaded automatically and organized in a Plex-compatible folder structure. Unlike MeTube (which handles individual on-demand downloads), TubeSync runs continuously and keeps your library in sync with YouTube.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/tubesync/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://tubesync.${DOMAINNAME}` | Web UI (Traefik forward-auth, then [Pocket ID sign-in](#pocket-id-sign-in)) |

## Pocket ID Sign-In

TubeSync v0.20.2 signs users in with native Pocket ID OIDC, behind Forward
Auth. It is a confidential client that uses the authorization code flow with
PKCE (S256) and requests only the `openid` scope.

| Setting | Value |
| - | - |
| Issuer | `https://id.${DOMAINNAME}` (`TUBESYNC_OIDC_ISSUER`, must start with `https://`) |
| Public URL | `https://tubesync.${DOMAINNAME}` (`TUBESYNC_OIDC_PUBLIC_URL`) |
| Callback URL | `https://tubesync.${DOMAINNAME}/oidc/callback` (built from the public URL) |
| Launch URL | `https://tubesync.${DOMAINNAME}` |
| Client ID and secret | `TUBESYNC_OIDC_CLIENT_ID`, `TUBESYNC_OIDC_CLIENT_SECRET` (SOPS) |
| Allowed subjects | `TUBESYNC_OIDC_ALLOWED_SUBJECTS` (SOPS, comma-separated Pocket ID user IDs) |
| PKCE | On (S256) |
| Scope | `openid` |
| Session lifetime | 8 hours (upstream `OIDC_SESSION_AGE`) |
| HTTP basic password | Unset (`HTTP_USER` and `HTTP_PASS` absent) |

The compose file sets only the issuer and the public URL. TubeSync reads the
client ID, the secret and the allowed subjects straight from `.env`. Discovery
(`<issuer>/.well-known/openid-configuration`) runs at each sign-in, not at
boot. The `tubesync` container must reach `https://id.${DOMAINNAME}` for
discovery and the token exchange.

### Authentication Tiers

1. Traefik Forward Auth (`chain-auth@file`) gates every browser route,
    including `/oidc/callback`.
2. TubeSync then requires its own Pocket ID session.

The callback works through Forward Auth because the browser returns from
Pocket ID already holding the Forward Auth session cookie for
`tubesync.${DOMAINNAME}`. If the Forward Auth session expired during the flow,
reload TubeSync and start again.

Without a TubeSync session, TubeSync answers as follows:

| Request | Response |
| - | - |
| Page navigation | 302 to `/oidc/login?next=...` |
| Other requests (images, WebSocket) | 401 |
| `/oidc/login`, `/oidc/callback`, `/oidc/logout` | Served without a session |
| `/healthcheck` | Served without a session, only to `127.0.0.1` |

### Who Gets Access

TubeSync has no user accounts. After a valid sign-in it keeps the issuer and
subject (`sub`) in the Django session for 8 hours and checks them against the
settings on every request. There are no roles: every signed-in user gets full
access. Two controls decide who can sign in:

- **Allowed User Groups** on the Pocket ID client. Pocket ID refuses users
    outside these groups.
- `TUBESYNC_OIDC_ALLOWED_SUBJECTS`. TubeSync refuses any `sub` that is not in
    the list with "This account can not access TubeSync." (HTTP 403) and logs
    the refused `sub`.

Set both. The group limit can widen by accident, for example when someone joins
the owner's group or the client is switched to **All users**. The allowlist
still limits TubeSync to the listed accounts. Because the check runs on every
request, removing a subject and redeploying also ends that user's current
session, as long as at least one subject remains.

<!-- dprint-ignore -->
!!! warning "An empty allowlist allows everyone"
    TubeSync v0.20.2 treats an empty `TUBESYNC_OIDC_ALLOWED_SUBJECTS` as no
    limit. Removing the last subject therefore revokes nothing: every Pocket ID
    user the client allows can sign in, and existing sessions stay valid. To
    lock out the only listed user, replace the value with a placeholder that
    is no Pocket ID user ID, such as `revoked`, and redeploy. Every session
    then fails the check on its next request.

The Django admin (`/admin`) keeps its own separate accounts. v0.20.2 does not
map OIDC users to admin accounts.

**Sign out** (`/oidc/logout`) ends only the TubeSync session. Pocket ID and
Forward Auth stay signed in. Leave **Logout Callback URLs** empty on the Pocket
ID client.

### No HTTP Basic Password

`HTTP_USER` and `HTTP_PASS` stay unset on purpose. When they are set, TubeSync
falls back to that password for requests that carry an `Authorization` header
and while the provider is offline. The password always works and bypasses both
OIDC and the subject allowlist. `tests/tubesync/oidc.bats` fails when either
variable appears in the compose file or in `secret.sops.env`.

### When Pocket ID Is Down

`/oidc/login` returns 503 ("The login provider is not available") and the
container log records the failure. With no basic password there is no
fallback: new sign-ins need Pocket ID and Forward Auth restored. An existing
TubeSync session does not contact Pocket ID and keeps working until it
expires. Scheduled syncs and downloads do not depend on a signed-in user.

### Startup Check

TubeSync fails closed. When the issuer is set but the client ID or secret is
missing, it refuses to start with `ImproperlyConfigured` ("OpenID Connect
requires an issuer, a client ID and a client secret"). The container
healthcheck then fails and the `dccd` deploy fails, which prevents a missing
secret from leaving TubeSync open.

### Owner Setup

1. In Pocket ID (`https://id.${DOMAINNAME}`, v2.19.3), open **Administration →
    OIDC Clients → Add client** and set:

    - Name: `TubeSync`
    - **Callback URLs**: `https://tubesync.${DOMAINNAME}/oidc/callback`
    - **PKCE**: on
    - **Public Client**: off
    - **Logout Callback URLs**: leave empty. Signing out ends only the TubeSync
        session.
    - **Logo**, **Light** slot (shown on the light theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/tubesync.svg` (navy
        `#011627` glyph) into **Search icons or paste an image URL** and choose
        **Use as light logo**.
    - **Logo**, **Dark** slot (shown on the dark theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/tubesync-light.svg`
        (white) and choose **Use as dark logo**. The Homepage tile uses the
        same variant (`sh-tubesync-light`).

    If Pocket ID rejects an SVG URL, use the PNG versions instead:
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/tubesync.png` and
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/tubesync-light.png`. All
    four logo URLs returned HTTP 200 on 2027-01-01.

    Create the client and copy the Client ID and Client secret. Pocket ID shows
    the secret only once. Set **Client Launch URL** to
    `https://tubesync.${DOMAINNAME}` and save. On the **Access** tab, under
    **Allowed User Groups**, tick only the owner's group (not **All users**)
    and save.
2. Open **Administration → Users** and select the owner. Mark the email
    address as verified (**Mark as verified**, or the **Email address is
    verified** checkbox on newer releases) and click **Save**. This is the
    house rule for every new client; TubeSync itself only uses `sub`. On the
    same page, copy the owner's user ID. This is the `sub` value for
    `TUBESYNC_OIDC_ALLOWED_SUBJECTS`.
3. Before merging, from the repository root on the workstation (PowerShell),
    store the three values:

    ```powershell
    mise install sops
    Invoke-SopsOp -File services/tubesync/secret.sops.env -Variable TUBESYNC_OIDC_CLIENT_ID,TUBESYNC_OIDC_CLIENT_SECRET,TUBESYNC_OIDC_ALLOWED_SUBJECTS
    ```

    The command prompts for each value and writes it SOPS-encrypted to
    `secret.sops.env`. To allow more than one user, enter their IDs
    comma-separated. Commit the re-encrypted file to the PR branch.
    `tests/tubesync/oidc.bats` fails until all three values are stored.
4. After the PR merges, deploy on svlnas. The digest soak is waived and the
    MariaDB client findings are accepted for this digest; see
    [Upstream Dependency Maintenance](#upstream-dependency-maintenance).

    ```sh
    dccd-app tubesync
    ```

5. Open `https://tubesync.${DOMAINNAME}`, pass Forward Auth, and confirm the
    redirect to Pocket ID. Sign in and confirm you land on the TubeSync
    dashboard. Check that the TubeSync monitor in Gatus turns green. There is
    no local password to disable, because HTTP basic auth stays unset.

### Verification

Pre-merge test with Podman, the pinned v0.20.2 digest, the compose capability
set and the compose `PUID`/`PGID`:

| Check | Result |
| - | - |
| Start with all OIDC settings | Started and stayed running |
| `GET /` | 302 to `/oidc/login?next=%2F` |
| `GET /sources` | 302 to `/oidc/login` |
| `GET /healthcheck` from `127.0.0.1` | 200 |
| Request with `Sec-Fetch-Mode: cors` | 401 |
| `/oidc/login` against an unreachable issuer | 503, with a clear log line |
| Issuer set without client ID and secret | Refused to start |

Not verified before merge: a sign-in round trip against the real Pocket ID.

### Troubleshooting

| Symptom | Cause | Fix |
| - | - | - |
| Pocket ID reports a redirect URI mismatch | The client's callback URL differs from the one TubeSync builds from `TUBESYNC_OIDC_PUBLIC_URL` | Set the callback to exactly `https://tubesync.${DOMAINNAME}/oidc/callback` |
| 503 "The login provider is not available" | Discovery against `TUBESYNC_OIDC_ISSUER` failed | Check Pocket ID in Gatus and that the `tubesync` container can reach `https://id.${DOMAINNAME}`; see [When Pocket ID Is Down](#when-pocket-id-is-down) |
| 403 "This account can not access TubeSync." | The user's `sub` is not in `TUBESYNC_OIDC_ALLOWED_SUBJECTS` | Read the refused `sub` in the container log. If the user should have access, add the ID with step 3 of [Owner Setup](#owner-setup) and redeploy |
| Container exits at startup, deploy fails, log shows `ImproperlyConfigured` | `TUBESYNC_OIDC_CLIENT_ID` or `TUBESYNC_OIDC_CLIENT_SECRET` is missing from `.env` | Store both with step 3 of [Owner Setup](#owner-setup) and redeploy |
| Pocket ID refuses the user before returning to TubeSync | The user is not in the client's **Allowed User Groups** | Add the user to an allowed group only if they should use TubeSync |
| Forward Auth sign-in appears again or the callback fails | The Forward Auth session expired during the flow | Reload TubeSync and start again |

## Architecture

- **Image**: [meeb/tubesync](https://github.com/meeb/tubesync) (s6-overlay init system)
- **User/Group**: `PUID=3118` / `PGID=3200` (`svc-app-tubesync:media`)
- **Networks**: `tubesync-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware
- **Sign-in**: Pocket ID OIDC behind Forward Auth (see [Pocket ID Sign-In](#pocket-id-sign-in))
- **Downloads**: `/mnt/archive-pool/content/media/youtube/tubesync`

### Health Checks

| Check | Target | Passes when |
| - | - | - |
| Container healthcheck | `curl -f http://127.0.0.1:4848/healthcheck` | The endpoint returns success; it skips OIDC and runs a database `SELECT` |
| Gatus (`tubesync-monitor`) | `/` with `GET` on the `monitoring` entrypoint | `[STATUS] == 302` (redirect to `/oidc/login`) and response time under 1000 ms |

TubeSync's healthcheck firewall answers `/healthcheck` only from `127.0.0.1`,
which rules it out for Gatus through Traefik. Gatus ignores redirects, so it
sees the 302 that TubeSync sends to every unauthenticated page navigation. The
redirect does not contact Pocket ID, which means this monitor stays green while
Pocket ID is down; Pocket ID has its own monitor. The container healthcheck
covers the database.

### Root-Start Exceptions

TubeSync's s6-overlay `tubesync-config-init` service runs as root at startup: it sets the `app` user's UID/GID from `PUID`/`PGID`, then `chown`s and `chmod`s `/run/app` (mode 0700) and `/config` directories (mode 0755). Service startup scripts finish root-level setup before dropping privileges to `app`. See [Architecture](../ARCHITECTURE.md) for the full rationale:

- **`read_only` is omitted**: the init service writes to the root filesystem during startup
- **`user:` is omitted**: the init service requires root for privilege management and to re-permission `/config`
- **`cap_add`**: `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID`, `SETPCAP` — `FOWNER` allows init to `chmod` app-owned files; `DAC_OVERRIDE` lets root startup services create `/config/state/hat` under app-owned mode 0755 directories and access `/run/app` (mode 0700). `CHOWN` and `FOWNER` alone do not bypass those access permissions

`cap_drop: ALL` and `no-new-privileges` remain enabled. These startup capabilities do not replace running the application as `PUID`/`PGID`.

### Restart Permission Errors

`Permission denied` errors for `/config/state/hat` or `/run/app` can occur when the deployed container lacks `DAC_OVERRIDE`, even though startup runs as root. Redeploy the changed Compose configuration through `dccd` to recreate the container with the added capability; `docker restart` alone cannot apply capability changes. This fix does not require a recursive permission reset or deleting data.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

| Variable | Purpose |
| - | - |
| `DOMAINNAME` | Base domain for Traefik routing and the OIDC URLs |
| `TUBESYNC_OIDC_ALLOWED_SUBJECTS` | Comma-separated Pocket ID user IDs (`sub`) allowed to use TubeSync |
| `TUBESYNC_OIDC_CLIENT_ID` | Pocket ID client ID |
| `TUBESYNC_OIDC_CLIENT_SECRET` | Pocket ID client secret |

The owner enters the three OIDC values; see [Owner Setup](#owner-setup).
`HTTP_USER` and `HTTP_PASS` must not be added; see
[No HTTP Basic Password](#no-http-basic-password).

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/tubesync` in TrueNAS
2. Create a `svc-app-tubesync` group (GID 3118) and user (UID 3118, primary group `media` GID 3200) on the TrueNAS host
3. Create the Pocket ID client and store the OIDC secrets ([Owner Setup](#owner-setup) steps 1 to 3)
4. Deploy and add YouTube channels/playlists in the web UI

## Upgrade Notes

Image updates are managed by Renovate. Releases since v0.19.4:

| Version | Notes |
| - | - |
| v0.20.0 | Released 2026-12-21. Bulma theme with dark mode, Python 3.15, Django 6.0.11. HTTP basic auth now also covers the web-logs location (no effect here, basic auth stays unset) |
| v0.20.1 | Bug fixes |
| v0.20.2 | Released 2026-12-28. OIDC sign-in ([meeb/tubesync#1699](https://github.com/meeb/tubesync/pull/1699)) and fixes |

## Upstream Dependency Maintenance

Review of the v0.20.2 update per
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance),
dated 2027-01-01.

- **Artifact:**
    `ghcr.io/meeb/tubesync:v0.20.2@sha256:e6073aeab387f12a972279b2cb43940dabb97240b48cd61e6189a66a127b8f77`,
    a multi-arch index built 2026-12-28. The `linux/amd64` manifest is
    `sha256:13d79b457a4f4e5c4d96ef216b4637c89678fc4b52d374816110aed43cd52c3d`.
    Debian 13 (`debian:13-slim`) base, Python packages resolved at build time.
- **Source:** the project's own image, built by its
    [CI workflow](https://github.com/meeb/tubesync/blob/v0.20.2/.github/workflows/ci.yaml).
- **Dependency tracking:** no Renovate or Dependabot configuration upstream.
    Dependencies are kept current by a manual process instead: the image build
    upgrades Debian packages
    ([#1682](https://github.com/meeb/tubesync/pull/1682), 2026-12-13) and runs
    `npm audit fix` ([#1688](https://github.com/meeb/tubesync/pull/1688),
    2026-12-20), the Python packages are unpinned and resolved at build time
    (each release lists the installed versions, for example Django 6.0.11 in
    [v0.20.0](https://github.com/meeb/tubesync/releases/tag/v0.20.0)), and a
    weekly scheduled CI run rebuilds the image.
- **Effective delivery:** three releases in eight days (v0.20.0 on
    2026-12-21, v0.20.1 on 2026-12-24, v0.20.2 on 2026-12-28), with maintainer
    fixes merged up to 2026-12-31. A release tag is a point-in-time build;
    Debian fixes published after 2026-12-28 reach it only in a later release.
- **Published policies:** no security policy, supported-version statement or
    end-of-life policy found in the repository. Recorded as a gap.
- **Trivy:** Trivy 0.77.0 on 2027-01-01, `linux/amd64`, HIGH and CRITICAL:
    132 raw entries in 50 CVEs, no CRITICAL. 6 entries in 3 CVEs are fixable:
    CVE-2026-101679, CVE-2026-101775 and CVE-2026-101796, each reported on
    `libmariadb3` and `mariadb-common` `1:11.8.9+ds-0+deb13u1` (fixed in
    `1:11.8.10+ds-0+deb13u1`). The previous pin v0.19.4 has the same three
    plus five more fixable CVEs (8 in total), so the update removes findings
    and adds none. With the [accepted exception](#accepted-exception), Trivy
    reports 0 fixable HIGH/CRITICAL for this digest.
- **Gaps:** `linux/arm64` was not scanned; svlnas is amd64.
- **Flag:** **partial**, confidence **medium**: delivery is frequent and
    dependencies are refreshed at each build, but no bot tracks them and a
    release's Debian packages are not refreshed between releases.
- **Decision:** **approved** for this exact digest under the owner's
    [soak waiver](#soak-waiver) and the [accepted exception](#accepted-exception).

### Accepted Exception

The owner approved option A of D352 in chat on 2027-01-01 at 14:46, verbatim:

> "Thats fine for both. D352 A"

Option A was a narrow `.trivyignore.yaml` exception for the three fixable HIGH
MariaDB client findings in this digest, expiring at the next TubeSync release
or on 2027-03-31, whichever comes first. The entries are pinned to this
image's Trivy result target and the exact package versions, so the next
release's digest, a rebuild or a new finding is reported again.

```text
Status:            APPROVED
Image:             ghcr.io/meeb/tubesync:v0.20.2@sha256:e6073aeab387f12a972279b2cb43940dabb97240b48cd61e6189a66a127b8f77 (linux/amd64 sha256:13d79b457a4f4e5c4d96ef216b4637c89678fc4b52d374816110aed43cd52c3d)
Covers:            CVE-2026-101679, CVE-2026-101775, CVE-2026-101796 in the Debian packages libmariadb3 and mariadb-common 1:11.8.9+ds-0+deb13u1
Does not cover:    any other finding, package version or image digest
Impact:            Oracle MySQL client and replication advisories: at most denial of service, changed data or takeover of a MySQL process over a MySQL connection
Exposure:          private; the only router (tubesync-rtr) is behind Forward Auth and Pocket ID, svlnas only, no published ports
Reachability:      Not reachable: the Python processes load libmariadb3 because the image imports the mysqlclient driver, but TubeSync uses SQLite (DATABASE_CONNECTION unset) and never opens a MySQL connection or runs replication
Exploitation:      Not in CISA KEV; EPSS 0.0048, 0.0034 and 0.0031 (2026-12-31)
Likelihood:        low
Risk:              low
Compensating:      Forward Auth and Pocket ID on the only route, cap_drop ALL with the documented init capabilities, no-new-privileges
Expiry:            the next TubeSync release or 2027-03-31, whichever comes first
Approved by:       DevSecNinja (D352)
Approval date:     2027-01-01
Review date:       2027-03-31
```

### Soak Waiver

v0.20.2 was built on 2026-12-28, so the normal 14-day soak would end on
2027-01-11. v0.20.2 is the first release with OIDC sign-in, so no soaked
digest offers it.

The owner granted a one-time waiver on **2027-01-01 at 14:44**: "Tubesync and
outline, fine to proceed without soak as a nexception for now." For TubeSync
it covers exactly this digest:

```text
ghcr.io/meeb/tubesync:v0.20.2@sha256:e6073aeab387f12a972279b2cb43940dabb97240b48cd61e6189a66a127b8f77
```

The waiver does not relax the vulnerability gate and does not apply to later
digests. Later Renovate updates soak for the normal 14 days.
