# Outline

Outline is a modern knowledge base and wiki with real-time collaboration, Markdown support, and two sign-in providers: Azure AD (Microsoft Entra ID) and Pocket ID.

## Why

Team knowledge scattered across documents, chat messages, and emails is hard to find and maintain. Outline provides a clean, searchable wiki with structured collections, real-time collaborative editing, and full-text search. Self-hosting means your documentation stays private and under your control, with authentication handled by your existing Microsoft Entra ID tenant and, optionally, the self-hosted [Pocket ID](pocket-id.md) passkey provider.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/outline/compose.yaml)

## Access

| URL                          | Description                                                                  |
| ---------------------------- | ---------------------------------------------------------------------------- |
| `https://docs.${DOMAINNAME}` | Web UI (Traefik forward-auth + Outline's own Azure AD and Pocket ID sign-in) |

## Architecture

- **Images**: [outlinewiki/outline](https://github.com/outline/outline), [postgres](https://hub.docker.com/_/postgres), [pgautoupgrade](https://github.com/pgautoupgrade/docker-pgautoupgrade), [redis](https://hub.docker.com/_/redis), [tiredofit/db-backup](https://github.com/tiredofit/docker-db-backup)
- **User/Group**: `1000:1000` (image-internal `node` user — Outline does not support PUID/PGID)
- **Networks**: `outline-frontend` (Traefik-facing), `outline-backend` (internal — Postgres, Redis)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware

### User/Group Exception

The `outlinewiki/outline` image does not support custom PUID/PGID — it runs as the image-internal `node` user (UID/GID 1000). UID 3120 (`svc-app-outline`) is used only for the db-backup sidecar. The `outline-init` container pre-chowns `./data/data` to UID 1000 so the node process can write to the bind-mount. See the [upstream discussion](https://github.com/outline/outline/discussions/9452).

### Services

| Container             | Role                                                                                                                                                        |
| --------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `outline-init`        | One-shot init: chowns `./data/data` to `1000:1000` (node user)                                                                                              |
| `outline`             | Wiki application (Node.js)                                                                                                                                  |
| `outline-db-upgrade`  | One-shot: pgautoupgrade for automatic Postgres major version upgrades                                                                                       |
| `outline-db`          | PostgreSQL database                                                                                                                                         |
| `outline-db-backup`   | One-shot nightly backup sidecar (restarted by `dccd.sh`)                                                                                                    |
| `outline-db-exporter` | `postgres_exporter` sidecar — exposes Postgres metrics on `outline-backend:9187` for Alloy to scrape (reuses `OUTLINE_DB_PASSWORD`; no host port published) |
| `outline-redis`       | Redis — session/cache store (ephemeral, `--save ""` disables persistence)                                                                                   |

### Database Backup

`outline-db-backup` uses `tiredofit/db-backup` in `MODE=MANUAL` with `MANUAL_RUN_FOREVER=FALSE`. Backups are ZSTD-compressed, SHA1-checksummed, AES-encrypted with `DB_ENC_PASSPHRASE`, and retained for 48 hours.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `OUTLINE_SECRET_KEY` / `OUTLINE_UTILS_SECRET` — application secrets
- `OUTLINE_DB_PASSWORD` — PostgreSQL password
- `OUTLINE_REDIS_PASSWORD` — Redis password
- `OUTLINE_AZURE_CLIENT_ID` / `OUTLINE_AZURE_CLIENT_SECRET` / `OUTLINE_AZURE_RESOURCE_APP_ID` / `OUTLINE_AZURE_TENANT_ID` — Microsoft Entra ID OIDC credentials
- `OUTLINE_POCKET_ID_CLIENT_ID` / `OUTLINE_POCKET_ID_CLIENT_SECRET` — Pocket ID OIDC client credentials. Empty values disable the Pocket ID plugin and Outline stays Entra-only
- `DB_ENC_PASSPHRASE` — encryption passphrase for database backups
- `NOTIFICATIONS_EMAIL_*` — SMTP settings for mention notifications and invitations

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/outline` in TrueNAS
2. Create a `svc-app-outline` group (GID 3120) and user (UID 3120) on the TrueNAS host (used by db-backup only)
3. Register an Azure AD application for OIDC authentication and populate the `OUTLINE_AZURE_*` secrets
4. Generate `OUTLINE_SECRET_KEY` and `OUTLINE_UTILS_SECRET` (e.g. `openssl rand -hex 32`)
5. Deploy — Outline runs database migrations automatically on first start
6. Optional: add Pocket ID as a second sign-in provider (see [Pocket ID Sign-In](#pocket-id-sign-in))

## Pocket ID Sign-In

Outline's Azure plugin and generic OIDC plugin are separate and coexist, so the sign-in page shows two
buttons. Only one generic OIDC provider is supported. Azure stores the Entra object id as the
authentication `providerId`, while OIDC stores the Pocket ID `sub`.

The OIDC endpoints are set manually in `compose.yaml` (`/authorize`, `/api/oidc/token`,
`/api/oidc/userinfo` on `https://id.<DOMAINNAME>`) instead of issuer discovery. Discovery failure is
fatal at Outline startup, so manual endpoints keep a Pocket ID outage from stopping Outline at boot.
PKCE is not used in manual mode, so **PKCE must be off** on the Pocket ID client.

### Pocket ID Client

Create the client manually in the Pocket ID admin UI. Use one client per app, and never reuse the Entra
or Traefik Forward Auth credentials. See the [Pocket ID client pattern](pocket-id.md#outline-oidc-client).

| Setting             | Value                                                                    |
| ------------------- | ------------------------------------------------------------------------ |
| Client name         | `Outline`                                                                |
| Client type         | Confidential, PKCE off                                                   |
| Callback URL        | `https://docs.<DOMAINNAME>/auth/oidc.callback` (exact)                   |
| Allowed User Groups | `outline-users` (create it and add only the intended users first)        |
| Scopes              | `openid profile email`                                                   |
| Credentials         | `OUTLINE_POCKET_ID_CLIENT_ID` and `OUTLINE_POCKET_ID_CLIENT_SECRET` only |

Also required before the first login:

- In Pocket ID, open **Admin → Users → the user → Mark as verified**. Outline links an existing user by email only when `email_verified` is `true`; otherwise it shows `email address has not been verified`
- Access is restricted by the Pocket ID client group `outline-users`. Outline v1.11.0 only shows the **Require invites** setting on cloud-hosted workspaces, so it is not available here. After deploying, test denial with a Pocket ID user outside `outline-users`: Pocket ID must refuse the login
- Confirm `outline` can reach `https://id.<DOMAINNAME>` from inside the container (Docker's default DNS, same caveat as Traefik Forward Auth)

### Account Linking

The first Pocket ID login finds no authentication record, matches the existing user by email
(case-insensitive), and adds a second authentication row. No data is lost and Entra login keeps working.

<!-- dprint-ignore -->
!!! warning "Email linking is an approved exception"
    Linking by email alone is accepted here because of the per-app `outline-users` group, the
    admin-controlled verified flag, and the sole intended user. See
    [Pocket ID](pocket-id.md#optional-per-app-cutover-and-rollback).

<!-- dprint-ignore -->
!!! danger "Verify emails before first login"
    If the Pocket ID email differs from the email stored in Outline, Outline creates a **new duplicate
    user** and the data stays on the old user.

### Migration Runbook

Do not select token columns of `user_authentications`, and do not paste secret values.

1. **Pre-flight**
    - Confirm a fresh `outline-db-backup`
    - Confirm the Pocket ID email equals the Outline email (case-insensitive)
2. **Pocket ID and secrets**
    - Create the client and `outline-users` group, and mark the user as verified
    - Add `OUTLINE_POCKET_ID_CLIENT_ID` and `OUTLINE_POCKET_ID_CLIENT_SECRET` with `sops services/outline/secret.sops.env`
3. **Read-only check before.** Confirm names with `\d users` and `\d user_authentications` first:
    ```sh
    docker exec outline-db psql -U outline -d outline -c "SELECT u.email, ap.name, left(ua.\"providerId\",8) AS id_prefix FROM users u JOIN user_authentications ua ON ua.\"userId\"=u.id JOIN authentication_providers ap ON ap.id=ua.\"authenticationProviderId\" WHERE u.\"deletedAt\" IS NULL;"
    docker exec outline-db psql -U outline -d outline -c 'SELECT count(*) FROM users WHERE "deletedAt" IS NULL;'
    docker exec outline-db psql -U outline -d outline -c 'SELECT count(*) FROM documents WHERE "deletedAt" IS NULL;'
    ```
4. **Deploy** with `dccd-app outline`
5. **Verify.** Sign in via the Pocket ID button and expect the same account and documents. Re-run the checks and expect:
    - The same user count
    - One user with two authentication rows (`azure` and `oidc`)
    - The same document count

    A second user for the same person means the emails differ. Stop and use the rollback below
6. **Entra check.** Confirm the Entra button still logs into the same account
7. **Authorization test.** Confirm a Pocket ID user outside `outline-users` is denied

### Rollback

1. Clear `OUTLINE_POCKET_ID_CLIENT_ID` and `OUTLINE_POCKET_ID_CLIENT_SECRET` (or remove the `OIDC_*` env lines from `compose.yaml`) and redeploy with `dccd-app outline`. The Entra authentication row is untouched
2. Delete any duplicate user in **Settings → Members** after confirming it owns no documents

## Upgrade Notes

PostgreSQL major version upgrades are handled automatically by `outline-db-upgrade` (pgautoupgrade). Outline application migrations run automatically on startup — check the [Outline changelog](https://github.com/outline/outline/releases) before deploying major version bumps.
