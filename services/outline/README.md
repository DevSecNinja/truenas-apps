# Outline

Outline is a modern knowledge base and wiki with real-time collaboration, Markdown support, and two sign-in providers: Azure AD (Microsoft Entra ID) and Pocket ID.

## Why

Team knowledge scattered across documents, chat messages, and emails is hard to find and maintain. Outline provides a clean, searchable wiki with structured collections, real-time collaborative editing, and full-text search. Self-hosting means your documentation stays private and under your control, with authentication handled by your existing Microsoft Entra ID tenant or the self-hosted [Pocket ID](pocket-id.md) passkey provider (see [Pocket ID Sign-In](#pocket-id-sign-in)).

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/outline/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://docs.${DOMAINNAME}` | Web UI (Traefik forward-auth + Outline's own Azure AD auth) |

## Architecture

- **Images**: [outlinewiki/outline](https://github.com/outline/outline), [postgres](https://hub.docker.com/_/postgres), [pgautoupgrade](https://github.com/pgautoupgrade/docker-pgautoupgrade), [redis](https://hub.docker.com/_/redis), [tiredofit/db-backup](https://github.com/tiredofit/docker-db-backup)
- **User/Group**: `1000:1000` (image-internal `node` user — Outline does not support PUID/PGID)
- **Networks**: `outline-frontend` (Traefik-facing), `outline-backend` (internal — Postgres, Redis)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware

### User/Group Exception

The `outlinewiki/outline` image does not support custom PUID/PGID — it runs as the image-internal `node` user (UID/GID 1000). UID 3120 (`svc-app-outline`) is used only for the db-backup sidecar. The `outline-init` container pre-chowns `./data/data` to UID 1000 so the node process can write to the bind-mount. See the [upstream discussion](https://github.com/outline/outline/discussions/9452).

### Services

| Container | Role |
| - | - |
| `outline-init` | One-shot init: chowns `./data/data` to `1000:1000` (node user) |
| `outline` | Wiki application (Node.js) |
| `outline-db-upgrade` | One-shot: pgautoupgrade for automatic Postgres major version upgrades |
| `outline-db` | PostgreSQL database |
| `outline-db-backup` | One-shot nightly backup sidecar (restarted by `dccd.sh`) |
| `outline-db-exporter` | `postgres_exporter` sidecar: exposes Postgres metrics on `outline-backend:9187` for vmagent to scrape as job `postgres_outline` (reuses `OUTLINE_DB_PASSWORD`; no host port published) |
| `outline-redis` | Redis — session/cache store (ephemeral, `--save ""` disables persistence) |

### Database Backup

`outline-db-backup` uses `tiredofit/db-backup` in `MODE=MANUAL` with `MANUAL_RUN_FOREVER=FALSE`. Backups are ZSTD-compressed, SHA1-checksummed, AES-encrypted with `DB_ENC_PASSPHRASE`, and retained for 48 hours.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `OUTLINE_SECRET_KEY` / `OUTLINE_UTILS_SECRET` — application secrets
- `OUTLINE_DB_PASSWORD` — PostgreSQL password
- `OUTLINE_REDIS_PASSWORD` — Redis password
- `OUTLINE_AZURE_CLIENT_ID` / `OUTLINE_AZURE_CLIENT_SECRET` / `OUTLINE_AZURE_RESOURCE_APP_ID` / `OUTLINE_AZURE_TENANT_ID` — Microsoft Entra ID OIDC credentials
- `DB_ENC_PASSPHRASE` — encryption passphrase for database backups
- `NOTIFICATIONS_EMAIL_*` — SMTP settings for mention notifications and invitations
- `OUTLINE_POCKET_ID_CLIENT_ID` / `OUTLINE_POCKET_ID_CLIENT_SECRET`: Pocket ID `Outline` client credentials. Required, because `OIDC_LOGOUT_URI` is always set and sign-out breaks without them; see [Pocket ID Sign-In](#pocket-id-sign-in)

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/outline` in TrueNAS
2. Create a `svc-app-outline` group (GID 3120) and user (UID 3120) on the TrueNAS host (used by db-backup only)
3. Register an Azure AD application for OIDC authentication and populate the `OUTLINE_AZURE_*` secrets, then create the Pocket ID client and populate `OUTLINE_POCKET_ID_*` (see [Owner Setup](#owner-setup) steps 1 to 3)
4. Generate `OUTLINE_SECRET_KEY` and `OUTLINE_UTILS_SECRET` (e.g. `openssl rand -hex 32`)
5. Deploy — Outline runs database migrations automatically on first start

## Pocket ID Sign-In

Outline's Azure plugin and its generic OIDC plugin run side by side, so the
sign-in page shows a **Microsoft** and a **Pocket ID** button. Traefik Forward
Auth stays the outer gate on `docs.${DOMAINNAME}`; Pocket ID adds a second
login inside Outline. Outline supports one generic OIDC provider. Facts below
were checked against the upstream source at tag `v1.13.0`, the pinned image
version (`plugins/oidc/server/auth/oidc.ts`, `oidcRouter.ts`,
`server/commands/userProvisioner.ts`, `teamProvisioner.ts`,
`app/stores/AuthStore.ts`).

### How It Works

- **Endpoints:** `compose.yaml` sets the Pocket ID endpoints by hand
    (`/authorize`, `/api/oidc/token`, `/api/oidc/userinfo`,
    `/api/oidc/end-session` on `https://id.${DOMAINNAME}`). With
    `OIDC_ISSUER_URL` instead, a failed discovery request at startup is fatal
    and would stop Outline, including Entra sign-in, whenever Pocket ID is down.
    Outline does not send PKCE with manual endpoints, so **PKCE is off** on the
    Pocket ID client. The client is confidential and the flow still checks
    `state`.
- **Off switch:** the plugin only registers when both
    `OUTLINE_POCKET_ID_CLIENT_ID` and `OUTLINE_POCKET_ID_CLIENT_SECRET` are set.
    Empty values leave Outline Entra-only, but `OIDC_LOGOUT_URI` still sends
    sign-out to `/auth/oidc.logout`, which is then not mounted, so sign-out ends
    on an error page. Store both values before merging.
- **Workspace:** the first Pocket ID sign-in adds an `oidc` authentication
    provider, keyed on the hostname `id.${DOMAINNAME}`, to the existing
    workspace. This needs the email domain to be allowed (no
    **Allowed domains** set, or the domain listed).
- **Existing accounts:** Outline looks up the Pocket ID `sub` first. Without a
    match it looks for a user with the same email (case-insensitive) and links
    it only when `email_verified` is `true`; otherwise sign-in fails with
    "Your email address has not been verified by Pocket ID". The linked user
    keeps its Entra authentication, so both buttons reach the same account.
- **New accounts:** a Pocket ID user with no matching Outline user gets a new
    account with the workspace's default role. Only members of the Pocket ID
    group on the `Outline` client can get that far.
- **Logout:** Outline sends the user to Pocket ID's end-session endpoint with
    `id_token_hint`, `client_id` and `post_logout_redirect_uri` set to
    `https://docs.${DOMAINNAME}`, which ends the Pocket ID session for this
    client and returns to Outline. After an Entra sign-in, logout also goes
    to Pocket ID's end-session endpoint, without a token, and Pocket ID shows
    its own sign-out page instead.
    The Forward Auth session is separate and stays.

The explicit identity mapping is the owner's **Mark as verified** in Pocket ID,
done after comparing the Pocket ID email with the Outline account email.
Pocket ID resets `email_verified` when users change their own email, so a
changed address cannot link to another account. Do not turn on Pocket ID's
**Emails verified by default**: it would mark unchecked addresses as verified
for every client and make Outline link by email alone.

`outline` reaches `https://id.${DOMAINNAME}` server-side for the token and
userinfo calls. `outline-frontend` is a non-internal bridge and Docker DNS uses
the UniFi gateway, which needs the `id.${DOMAINNAME}` record described in
[Pocket ID](pocket-id.md#traefik-forward-auth-oidc-client).

### Owner Setup

1. In Pocket ID (`https://id.${DOMAINNAME}`), open **Administration → Clients →
    Add client** and set:

    - Name: `Outline`
    - **Callback URLs**: `https://docs.${DOMAINNAME}/auth/oidc.callback`
    - **Logout Callback URLs**: `https://docs.${DOMAINNAME}`
    - **PKCE**: off (see [How It Works](#how-it-works))
    - **Public Client**: off
    - **Logo**, **Light** slot (shown on the light theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/outline.svg` (dark
        glyph) into **Search icons or paste an image URL** and choose **Use as
        light logo**.
    - **Logo**, **Dark** slot (shown on the dark theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/outline-light.svg`
        (white, the variant the Homepage tile uses) and choose **Use as dark
        logo**.

    If a URL is rejected, use the PNG versions under `/png/` instead:
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/outline.png` and
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/outline-light.png`.

    Create the client and copy the Client ID and Client secret. Pocket ID shows
    the secret only once. Set **Client Launch URL** to
    `https://docs.${DOMAINNAME}` and save. On the **Access** tab, under
    **Allowed User Groups**, tick only a dedicated group such as
    `outline-users` with the intended users (not **All users**) and save.
2. For every Pocket ID user who will sign in to Outline, first compare the
    Pocket ID email with the Outline account email (**Settings → Members**) and
    correct the Pocket ID email if they differ, then mark it verified **before their first sign-in**: open
    **Administration → Users**, select the user, click **Mark as verified**
    (newer Pocket ID releases show an **Email address is verified** checkbox
    instead), and click **Save**. Verify new users too. Outline 1.13.0 needs
    the flag only to link an existing account or to pass an **Allowed domains**
    list, and verifying now avoids a failed link later. With differing emails,
    Outline creates a second, empty account instead of linking.
3. Before merging, store both values from the repository root on the
    workstation:

    ```powershell
    mise install sops
    Invoke-SopsOp -File services/outline/secret.sops.env -Variable OUTLINE_POCKET_ID_CLIENT_ID,OUTLINE_POCKET_ID_CLIENT_SECRET
    ```

    The command opens the file in the editor with both keys added as empty
    lines; fill them in and close the editor. It writes the values
    SOPS-encrypted to `secret.sops.env`. Commit the re-encrypted file to the PR
    branch.
4. After merging, deploy on svlnas with `dccd-app outline`.
5. Verify:

    - Open `https://docs.${DOMAINNAME}`, pass Forward Auth, click
        **Pocket ID**, and confirm you land in your existing account with its
        documents.
    - Sign out and confirm Pocket ID returns you to Outline's sign-in page.
    - Sign in with **Microsoft** and confirm it reaches the same account. Sign
        out and confirm Pocket ID's sign-out page appears.
    - Confirm a Pocket ID user outside the allowed group is refused by
        Pocket ID.
    - Check **Settings → Members** for a duplicate account; see
        [Rollback](#rollback) if one appeared.

### Rollback

Revert the Outline compose change and redeploy with `dccd-app outline`. The
Entra authentication of every user is untouched, and the extra `oidc`
authentication rows stay unused. Delete a duplicate account in
**Settings → Members** only after confirming it owns no documents.

## Upgrade Notes

PostgreSQL major version upgrades are handled automatically by `outline-db-upgrade` (pgautoupgrade). Outline application migrations run automatically on startup — check the [Outline changelog](https://github.com/outline/outline/releases) before deploying major version bumps.
