# Outline

Outline is a modern knowledge base and wiki with real-time collaboration, Markdown support, and Azure AD (Microsoft Entra ID) authentication.

## Why

Team knowledge scattered across documents, chat messages, and emails is hard to find and maintain. Outline provides a clean, searchable wiki with structured collections, real-time collaborative editing, and full-text search. Self-hosting means your documentation stays private and under your control, with authentication handled by your existing Microsoft Entra ID tenant.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/outline/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://docs.${DOMAINNAME}` | Web UI (Traefik forward-auth + Outline's own Azure AD auth) |
| `POST` or `GET` `https://docs.${DOMAINNAME}/mcp` | [Copilot app MCP](#mcp-server): header secret and `chain-no-auth-mobile@file` (LAN/VPN), then Outline API key |

## Architecture

- **Images**: [outlinewiki/outline](https://github.com/outline/outline), [postgres](https://hub.docker.com/_/postgres), [pgautoupgrade](https://github.com/pgautoupgrade/docker-pgautoupgrade), [redis](https://hub.docker.com/_/redis), [tiredofit/db-backup](https://github.com/tiredofit/docker-db-backup)
- **User/Group**: `1000:1000` (image-internal `node` user — Outline does not support PUID/PGID)
- **Networks**: `outline-frontend` (Traefik-facing), `outline-backend` (internal — Postgres, Redis)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware; the [MCP route](#mcp-server) on exactly `/mcp` uses a header secret and `chain-no-auth-mobile@file` instead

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

## MCP Server

Outline's built-in
[MCP server](https://docs.getoutline.com/s/guide/doc/mcp-6j9jtENNKL) lets
agents in the GitHub Copilot app read the wiki. It is mounted at `/mcp`
(`server/services/web.ts`) and uses Streamable HTTP. `POST` carries every MCP
call; Outline replies with JSON to 2026-era clients and with SSE on the `POST`
response to 2025-era clients. Outline registers tools per API key, so the
key's scopes decide which tools exist in `tools/list`. Every call also runs
with the key owner's own Outline permissions. Facts below were checked against
the upstream source at tag `v1.13.0`, the pinned image version
(`server/routes/mcp/index.ts`, `server/mcp/index.ts`,
`server/models/ApiKey.ts`, `shared/helpers/AuthenticationHelper.ts`,
`server/routes/discovery/mcp.ts`, `app/scenes/Settings/AI.tsx`,
`app/scenes/ApiKeyNew/index.tsx`) and the
[upstream MCP guide](https://docs.getoutline.com/s/guide/doc/mcp-6j9jtENNKL).

<!-- dprint-ignore -->
!!! danger "Owner's desktop client only"
    The header secret and the API key are for the owner's GitHub Copilot app
    on the desktop. Never configure them for OpenClaw, Hermes, Paperclip or
    any other automated or shared agent: every caller reads every document
    the key's user can see.

A key with scope `read` gets only these eight read tools:

| Tool | Reads |
| - | - |
| `list_collections` | Collections |
| `list_documents` | Documents |
| `list_collection_documents` | Documents in one collection |
| `fetch` | One document, collection, user, attachment or template by ID; each type checks its own `.info` scope, which `read` covers. For an attachment it returns metadata and a short-lived signed URL to any workspace member, whatever their document access; with this deployment's local storage that URL points to `/api/files.get`, which stays behind Forward Auth, so the agent cannot download the file |
| `list_comments` | Comments |
| `get_document_changes` | Document revisions |
| `list_templates` | Templates |
| `list_users` | Workspace members |

A key with no scopes (blank, which means full access) or with `write` gets
every tool, including these 12 write tools. Outline does not register them
for a `read` key, so they are absent from its `tools/list`:

| Object | Write tools |
| - | - |
| Attachments | `create_attachment` |
| Collections | `create_collection`, `update_collection`, `delete_collection` |
| Comments | `create_comment`, `update_comment`, `delete_comment` |
| Documents | `create_document`, `move_document`, `update_document`, `delete_document`, `restore_document` |

### How the Gate Works

Outline's `/mcp` authenticates from `Authorization: Bearer`, which carries an
Outline API key (Outline also accepts its own OAuth access tokens). The
Copilot app cannot complete Forward Auth, but it can send custom headers. Two
gates apply.

**Outer gate (Traefik).** The `outline-mcp-rtr` router (priority 110) matches
only when all of these hold:

- Host is `docs.${DOMAINNAME}` and the path is exactly `/mcp`
- Method is `POST` or `GET`
- `X-Outline-Mcp-Token` equals `${OUTLINE_MCP_PROXY_TOKEN}` and is 128
    lowercase hex characters

After a match, `chain-no-auth-mobile@file` applies the `mobile-ipallowlist`
source allowlist (LAN and VPN), strips identity headers, rate limits and sets
secure headers. The `outline-mcp-strip` middleware then removes
`X-Outline-Mcp-Token`, so Outline never sees the header secret. Any request
without the right header, on another path or with another method falls through
to `outline-rtr` and Forward Auth. Because `outline-rtr` matches the whole
host, such requests reach Forward Auth rather than a 404. That includes
sub-paths of `/mcp`, which Outline would answer with 404. Outline's own rate
limiter is off in this deployment (`RATE_LIMITER_ENABLED=false`), so the
`middlewares-rate-limit` middleware in the chain is the rate limit that
applies.

**Inner gate (Outline).** `Authorization: Bearer <Outline API key>` passes
through Traefik untouched. Outline then applies these checks:

- The key must be valid and not expired; otherwise Outline answers 401 with a
    `WWW-Authenticate` challenge that points to its OAuth protected-resource
    metadata.
- A scoped key needs at least one valid scope to call `/mcp`
    (`ApiKey.canAccess`). The scopes then decide which tools are registered.
- Every tool call runs with the key owner's own permissions (Outline
    policies), so the key sees only what its user can see.
- The workspace preference **Settings → AI → MCP server** must be enabled. It
    is on by default and needs no environment variable; when it is off,
    `POST /mcp` returns 404.
- A request whose `Origin` header is not Outline's `URL` origin
    (`https://docs.${DOMAINNAME}`) gets 403 "Invalid Origin". Requests without
    `Origin` pass, and desktop MCP clients normally send none.

`GET` and `DELETE` on `/mcp` return 405 with `Allow: POST` and need no key.
`GET` is routed so that a client probing for an SSE stream gets that 405
instead of a Forward Auth redirect. `DELETE` is not routed.

```mermaid
flowchart LR
    Client["Copilot app"] --> Match{"outline-mcp-rtr: header secret, path and method match?"}
    Match -->|No| FA["outline-rtr: Forward Auth"]
    Match -->|Yes| Source{"LAN or VPN source?"}
    Source -->|No| Deny["403"]
    Source -->|Yes| Key{"Outline: valid API key?"}
    Key -->|No| Unauth["401"]
    Key -->|Yes| Tools["MCP tools: registered per key scopes, user permissions per call"]
```

### Why a Header Secret and Not Outline OAuth

Outline also supports OAuth for MCP clients, including dynamic client
registration. Its OAuth endpoints (`/oauth/*`,
`/.well-known/oauth-authorization-server` and
`/.well-known/oauth-protected-resource[/mcp]`) stay behind Forward Auth, which
the Copilot app cannot pass. The edge still needs an outer gate, and the
repository's outer-gate rule
([#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280)) recognises a
header secret only as an exact ``Header(`Name`, `${VAR}`)`` matcher with a
SOPS-encrypted `VAR`. The design follows the Dozzle precedent: a header-secret
router ([#1359](https://github.com/DevSecNinja/truenas-apps/pull/1359)) with
a bearer credential as the inner gate
([#1412](https://github.com/DevSecNinja/truenas-apps/pull/1412)).

With a wrong, expired or missing key, Outline answers 401 with an OAuth
`WWW-Authenticate` challenge. A client that then tries OAuth discovery reaches
only Forward Auth and fails without harm. Keep the key in the client current.

### Fail-Closed Guard

If `OUTLINE_MCP_PROXY_TOKEN` is missing at deploy, the header matcher renders
with an empty value:

```text
Header(`X-Outline-Mcp-Token`, ``)
```

The ``HeaderRegexp(`X-Outline-Mcp-Token`, `^[0-9a-f]{128}$`)`` matcher
requires a 128-character value at the same time, which makes the router
unmatchable. Every request then goes to Forward Auth. `outline-init` only
chowns `./data/data` and never checks secrets: a missing value only closes
the MCP route and must not stop Outline.

### Copilot MCP Key

The API key named **Copilot MCP** gets Scopes exactly `read` and a 90-day
expiration. Rotate it when it expires. With `read`, Outline registers only the
eight read tools listed under [MCP Server](#mcp-server).

<!-- dprint-ignore -->
!!! warning "Never leave Scopes blank"
    A blank **Scopes** field means full access: the key gets every tool,
    including the write tools. Enter `read` explicitly.

Outline's scope grammar accepts `*`, `read`, `write`, `create`,
`<namespace>:read|write|create` or `/api/<namespace>.<method>`. A scoped key
may call `/mcp` as long as it holds at least one valid scope.

The key acts as the user who created it and sees every collection and
document that user can see. For a narrower view, the owner can create the key
from a separate Outline account that has access to selected collections only.
Outline sign-in is Microsoft Entra ID only here (`EMAIL_LOGIN_DISABLED=true`),
so that account needs its own Entra ID account. A restricted account narrows
documents, collections and comments, but not attachment metadata: `fetch`
returns the name, type, size and signed URL of any attachment in the workspace
to any member who passes its ID.

Keep this key separate from any other Outline API key so it can be revoked
alone. The write tools stay unavailable until the owner deliberately creates a
key with write scope, which is a separate, later decision.

### Data Exposure

<!-- dprint-ignore -->
!!! warning "What the Copilot MCP key exposes"
    - Every document, collection, comment, revision history and template the key's user can read, the metadata and signed URL of any workspace attachment through `fetch` (the download itself stays behind Forward Auth), and the workspace member list through `list_users`.
    - Tool output is sent to the model provider behind the Copilot app, so this data leaves the home network.
    - The header secret sits in container labels, like the Karakeep, Dawarich, Dozzle and AirTrail tokens. `docker inspect` and Dozzle's MCP `list_containers` with `include_labels` can read it (see [Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint)). The Outline API key is the real inner gate for that reason.
    - To revoke access, see [Rotate or Revoke](#rotate-or-revoke).

### Logging and Metrics

The router enables access logs and metrics. The global access log keeps only
status codes 400 to 599. `accessLog.fields.headers` keeps only `User-Agent`
and `Content-Type` and drops `Authorization`; unlisted headers, including
`X-Outline-Mcp-Token`, are dropped by default. Neither the header secret nor
the API key is logged. Denied calls are logged with router
`outline-mcp-rtr@docker`, and successful calls are counted in
`traefik_router_requests_total{router="outline-mcp-rtr@docker"}`.

### Owner Setup

Generate the header secret once, from the repository root on a workstation
with the SOPS age key, on the pull request branch before merge.
`Invoke-SopsOp` comes from the dotfiles `DotfilesHelpers` module:

```powershell
Invoke-SopsOp -Mode Generate -File services/outline/secret.sops.env -Variable OUTLINE_MCP_PROXY_TOKEN=64
```

This stores 64 random bytes as 128 lowercase hex characters. On other
platforms, follow
[Generating Random SOPS Secrets](../CONTRIBUTING.md#generating-random-sops-secrets)
with `OUTLINE_MCP_PROXY_TOKEN=64`. Until the value exists, the SOPS check in
`tests/outline/mcp.bats` fails.

To read the value for the client, open the decrypted file in VS Code:

```powershell
Invoke-SopsOp -File services/outline/secret.sops.env
```

Copy the `OUTLINE_MCP_PROXY_TOKEN` value, close the file without changes and
store the value in the password manager.

After the merge has deployed (DCCD, within an hour), set up Outline:

1. Open **Settings → AI** and check that **MCP server** is **Enabled** (the
    default).
2. Open **Settings → API & Access** and choose **New API key**.
3. Name it `Copilot MCP`, enter `read` under **Scopes** and choose 90 days
    under **Expiration**; see [Copilot MCP Key](#copilot-mcp-key).
4. Copy the key when it is shown. Outline shows it only once.

### Client Configuration

Add an MCP server entry to the Copilot app's global MCP settings, or to
`~/.copilot/mcp-config.json` for the Copilot CLI. Replace `<domain>` with the
`DOMAINNAME` value and the placeholders with the header secret and the API
key:

```json
{
    "mcpServers": {
        "outline": {
            "type": "http",
            "url": "https://docs.<domain>/mcp",
            "headers": {
                "X-Outline-Mcp-Token": "<OUTLINE_MCP_PROXY_TOKEN value>",
                "Authorization": "Bearer <Outline API key>"
            },
            "tools": ["*"]
        }
    }
}
```

The client must be on the LAN (`192.168.2.0/24`) or the corporate/VPN range
(`192.168.10.0/24`) allowed by `mobile-ipallowlist`. A request with the right
header and key from any other source gets a 403.

### Verification

After the merge has deployed (DCCD, within an hour), set `domain` to the
`DOMAINNAME` value and send a request without the header:

```sh
domain='<domain>'
curl -s -o /dev/null -w '%{http_code}\n' -X POST "https://docs.${domain}/mcp"
```

The result must be the Forward Auth redirect or 401, never 200. Then check in
the Copilot app:

1. An agent can call `list_collections` and `list_documents`.
2. `tools/list` shows no `create_document`, `update_document` or
    `delete_document`.

### Rotate or Revoke

Header secret:

1. Replace `OUTLINE_MCP_PROXY_TOKEN` manually with
    `sops edit services/outline/secret.sops.env`, as the
    [SOPS workflow](../CONTRIBUTING.md#generating-random-sops-secrets)
    requires for rotation. Enter a new value of 64 random bytes as 128
    lowercase hex characters (for example from `openssl rand -hex 64`).
2. Merge the change; DCCD deploys it within an hour.
3. Update the header value in every client.

The old value stops working when the deployment takes effect. Removing only
the secret also closes the agent route, because the
[guard](#fail-closed-guard) makes the router unmatchable.

API key: revoke it under **Settings → API & Access**, which takes effect
immediately. Create a new key with Scopes `read` and update the
`Authorization` value in the client. Do the same when the 90-day key expires.

To disable the MCP route entirely, remove the `outline-mcp-rtr` and
`outline-mcp-strip` labels from `compose.yaml`, then deploy. `/mcp` then stays
reachable only behind Forward Auth. Alternatively, turn off
**Settings → AI → MCP server**; Outline then answers 404 on `/mcp`.

### Validation Evidence

Static only. `tests/outline/mcp.bats` checks in CI:

- The router rule: host, exact `/mcp` path, header secret, length guard and
    the `POST`/`GET` method group.
- The `https` entrypoint, priority 110, the LAN/VPN chain with the strip
    middleware, the `outline-svc` service, and access logs and metrics.
- `Authorization` pass-through: the strip middleware is the only middleware
    label, and no label touches `Authorization`.
- `outline-rtr` keeps `chain-auth@file` on the whole host.
- Only `/mcp` and `/_health` routes skip Forward Auth; no router matches the
    OAuth or `.well-known` paths.
- `OUTLINE_MCP_PROXY_TOKEN` is SOPS-encrypted.

No disposable runtime test of the Outline route was run. Outline sign-in needs
Microsoft Entra ID, so an API key cannot be created in a throwaway stack. The
router pattern is identical to AirTrail's, which was validated at runtime in
run `atmcp-5c1e`; see [AirTrail Validation Evidence](airtrail.md#validation-evidence).
Outline's own behaviour behind the route (key checks, per-key tool
registration, the Origin check) was checked in the upstream source only.

Not covered: a real Copilot app client against production.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `OUTLINE_SECRET_KEY` / `OUTLINE_UTILS_SECRET` — application secrets
- `OUTLINE_DB_PASSWORD` — PostgreSQL password
- `OUTLINE_REDIS_PASSWORD` — Redis password
- `OUTLINE_AZURE_CLIENT_ID` / `OUTLINE_AZURE_CLIENT_SECRET` / `OUTLINE_AZURE_RESOURCE_APP_ID` / `OUTLINE_AZURE_TENANT_ID` — Microsoft Entra ID OIDC credentials
- `OUTLINE_MCP_PROXY_TOKEN`: header secret for the MCP router (64 random bytes as 128 lowercase hex characters), generated by the owner with `Invoke-SopsOp` before merge; a missing value only closes the MCP route. See [MCP Server](#mcp-server) and [Owner Setup](#owner-setup)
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
