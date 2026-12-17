# Outline

Outline is a modern knowledge base and wiki with real-time collaboration, Markdown support, and Azure AD (Microsoft Entra ID) authentication.

## Why

Team knowledge scattered across documents, chat messages, and emails is hard to find and maintain. Outline provides a clean, searchable wiki with structured collections, real-time collaborative editing, and full-text search. Self-hosting means your documentation stays private and under your control, with authentication handled by your existing Microsoft Entra ID tenant.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/outline/compose.yaml)

## Access

| URL                                    | Description                                                                                                                                                                                                    |
| -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `https://docs.${DOMAINNAME}`           | Web UI (Traefik forward-auth + Outline's own Azure AD auth)                                                                                                                                                    |
| `http://outline.internal-api:8446/mcp` | MCP endpoint for OpenClaw's read-only `outline` agent: `POST` only, `internal-api` entrypoint only, Viewer user's scoped API key (see [OpenClaw MCP access (internal API)](#openclaw-mcp-access-internal-api)) |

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

## OpenClaw MCP access (internal API)

OpenClaw's read-only `outline` agent uses the MCP server built into Outline 1.11.0 (source-derived, `server/routes/mcp`; no new image or package). It reaches Outline through a separate router, `outline-api-openclaw`, attached only to Traefik's `internal-api` entrypoint (`:8446`, not published) of the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway). It does not change the public router above.

| Setting      | Value                                                                                                                                                                                                   |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| OpenClaw URL | `http://outline.internal-api:8446/mcp`                                                                                                                                                                  |
| Match        | ``Host(`outline.internal-api`)``, ``ClientIP(`172.30.100.40/29`)`` (the `api-openclaw` subnet), `POST` only and exactly ``Path(`/mcp`)``                                                                |
| Service      | `outline-svc`, the same service as the public router                                                                                                                                                    |
| Middlewares  | `chain-internal-api-outline@file` (encoded-characters check, identity header strip, rate limit and `middlewares-secure-headers`, which sets `X-Forwarded-Proto: https`) and `outline-internal-api-host` |
| Source       | Entrypoint-level `internal-api-ipallowlist@file`; only `openclaw` and `traefik` join the `api-openclaw` network                                                                                         |

`FORCE_HTTPS=true` makes Outline refuse a plain-HTTP `POST` without `X-Forwarded-Proto: https`, which the chain supplies. `outline-internal-api-host` rewrites `Host` and `X-Forwarded-Host` to `docs.${DOMAINNAME}`, so the issuer and URLs in responses use the public name. The router skips forward-auth, but Outline still requires an API key on every request. Outline itself does not join `api-openclaw`, and the REST API under `/api` is not routed.

- **Viewer user**: the key belongs to a dedicated Outline user with the Viewer role. Sign-in is Entra ID only (`EMAIL_LOGIN_DISABLED=true`), so this user is a second Entra account invited to Outline. Guest is not an option, because Guests cannot create API keys.
- **Collection visibility**: a non-guest member, including a Viewer, reads every collection that is not private (shared with the whole workspace), plus the private collections it is a member of (source-derived, `server/policies/collection.ts`). To keep a collection away from the agent, make it private (no workspace-wide access) and do not add the Viewer to it. Add the Viewer as a member with Can view only to the private collections it should read.
- **Key scopes**: the key `openclaw-readonly` is created by that user under **Settings > API Keys** with the space-separated scopes `documents.list documents.info collections.list collections.info collections.documents`. Outline registers only the MCP tools a key's scopes grant (source-derived), so the session holds `list_documents`, `list_collections`, `list_collection_documents` and `fetch` (documents and collections only), and no write tools. Never create the key without scopes: such a key exposes every tool, limited only by the Viewer role.
- **MCP preference**: MCP is a workspace preference in Outline Settings and is on by default (source-derived). The integration depends on it. The optional workspace MCP guidance an admin sets is sent to MCP clients and reaches the agent.
- **Side effects**: read calls still record search history, the last-active time of the user and the key, and an MCP flag on the user (source-derived). Document content is not changed.
- **Observability**: the router has access logs and metrics enabled. Failed calls it handles (for example `401` for a wrong key) appear in Traefik's logs under `outline-api-openclaw`, and off-list requests appear as `404` from the `api-openclaw` source address. OpenClaw's MCP client also opens an optional `GET /mcp` stream, which the `POST`-only router answers with `404`; those lines are expected. See [Internal API observability](../ARCHITECTURE.md#internal-api-observability).

See [OpenClaw: Outline Access](openclaw.md#outline-access-read-only) for the read-only layers, agent configuration, validation, setup steps and key rotation.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `OUTLINE_SECRET_KEY` / `OUTLINE_UTILS_SECRET` — application secrets
- `OUTLINE_DB_PASSWORD` — PostgreSQL password
- `OUTLINE_REDIS_PASSWORD` — Redis password
- `OUTLINE_AZURE_CLIENT_ID` / `OUTLINE_AZURE_CLIENT_SECRET` / `OUTLINE_AZURE_RESOURCE_APP_ID` / `OUTLINE_AZURE_TENANT_ID` — Microsoft Entra ID OIDC credentials
- `DB_ENC_PASSPHRASE` — encryption passphrase for database backups
- `NOTIFICATIONS_EMAIL_*` — SMTP settings for mention notifications and invitations

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/outline` in TrueNAS
2. Create a `svc-app-outline` group (GID 3120) and user (UID 3120) on the TrueNAS host (used by db-backup only)
3. Register an Azure AD application for OIDC authentication and populate the `OUTLINE_AZURE_*` secrets
4. Generate `OUTLINE_SECRET_KEY` and `OUTLINE_UTILS_SECRET` (e.g. `openssl rand -hex 32`)
5. Deploy — Outline runs database migrations automatically on first start

## Upgrade Notes

PostgreSQL major version upgrades are handled automatically by `outline-db-upgrade` (pgautoupgrade). Outline application migrations run automatically on startup — check the [Outline changelog](https://github.com/outline/outline/releases) before deploying major version bumps.
