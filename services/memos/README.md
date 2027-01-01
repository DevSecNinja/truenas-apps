# Memos

[Memos](https://usememos.com/) is a private, self-hosted note-taking and knowledge service.

## Why

Memos provides a lightweight place to capture and organize notes while keeping the database and uploaded assets on the TrueNAS host.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/memos/compose.yaml)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/memos/secret.sops.env)
- [config/pocket-id.json](https://github.com/DevSecNinja/truenas-apps/blob/main/services/memos/config/pocket-id.json)

## Access

| URL | Auth | Description |
| - | - | - |
| `https://memos.${DOMAINNAME}` | Traefik Forward Auth + Memos account (Pocket ID or password) | Web UI; see [Pocket ID Sign-In](#pocket-id-sign-in) |
| `POST`/`GET` `https://memos.${DOMAINNAME}/mcp` | Header secret and `chain-no-auth-mobile@file` (LAN/VPN), then Memos access token | Built-in MCP server for the owner's desktop Copilot app; see [MCP Server](#mcp-server) |

Traefik applies `chain-auth-memos@file` before requests reach Memos, which then uses its own account authentication.
The MCP route is the one exception on the `https` entrypoint; see [MCP Server](#mcp-server).

## Pocket ID Sign-In

Memos 26.11.3 signs users in with Pocket ID. The identity provider is declared
in [`config/pocket-id.json`](https://github.com/DevSecNinja/truenas-apps/blob/main/services/memos/config/pocket-id.json)
through Memos' declarative configuration, added in Memos 26.10.0 (upstream
[design document](https://github.com/usememos/memos/blob/26.11.3/docs/design/declarative-configuration.md)),
and not in the Memos UI.

| Setting | Value |
| - | - |
| Provider | `identity-providers/pocket-id`, type `OAUTH2`, title `Pocket ID` (button **Sign in with Pocket ID**) |
| Configuration | `./config` mounted read-only at `/etc/memos/config` (`MEMOS_CONFIG_DIR`) |
| Authorization URL | `https://id.${DOMAINNAME}/authorize` (`MEMOS_OIDC_AUTH_URL`) |
| Token URL | `https://id.${DOMAINNAME}/api/oidc/token` (`MEMOS_OIDC_TOKEN_URL`) |
| Userinfo URL | `https://id.${DOMAINNAME}/api/oidc/userinfo` (`MEMOS_OIDC_USERINFO_URL`) |
| Client credentials | `MEMOS_OIDC_CLIENT_ID` and `MEMOS_OIDC_CLIENT_SECRET` from `secret.sops.env` (confidential client) |
| Scopes | `openid`, `profile`, `email` |
| Field mapping | Identifier `sub`, display name `name`, email `email` |
| Callback URL | `https://memos.${DOMAINNAME}/auth/callback` |
| Launch URL | `https://memos.${DOMAINNAME}` |
| PKCE | S256, sent by the browser |
| Logout | No RP-initiated logout |

Every URL and credential in the JSON file is a whole-string `${env:NAME}`
reference, and the file holds no secret and no domain. The three endpoint URLs
are set in `compose.yaml` and were checked against Pocket ID v2.19.3
(`well_known_controller.go`).

Memos accepts only the callback URL above as redirect URI, because
`MEMOS_INSTANCE_URL` is set. The `memos` container makes the token and
userinfo calls server-side to `https://id.${DOMAINNAME}` over
`memos-frontend`, in the same way Dawarich reaches Pocket ID. Signing out ends
only the Memos session; Pocket ID and Forward Auth stay signed in.

### Authentication Tiers

1. Traefik Forward Auth (`chain-auth-memos@file` on `memos-rtr`) gates every
    browser route, including the callback `/auth/callback` and the admin
    sign-in page `/auth/admin`.
2. Memos then signs the user in with Pocket ID, or with a password while
    password sign-in stays on.

The sign-in works through Forward Auth because the browser returns from Pocket
ID in the same session and already holds the Forward Auth session cookie for
`memos.${DOMAINNAME}`. If that session expired during the flow, reload Memos
and start again. The MCP route has its own gates; see
[MCP Server](#mcp-server).

### Declarative Configuration

`MEMOS_CONFIG_APPLY` defaults to `startup`: at every start Memos migrates the
database, applies `/etc/memos/config`, and only then serves. The first start
with the new provider logs:

```text
applied configuration dir=/etc/memos/config serial=N digest=... changes="[create identity-providers/pocket-id]"
```

A start with nothing to change writes nothing.

Only the identity provider is declared. Instance settings, including the two
in [Password and Registration](#password-and-registration), stay managed in
the UI on purpose. Declaring a setting group manages the whole group and would
reset its other fields to their defaults.

The provider is **Managed by configuration**. **Settings → SSO** shows it
read-only: **Edit** is disabled and **Delete** is hidden.

| Task | How |
| - | - |
| Change the provider | Edit `config/pocket-id.json` and deploy. The `config.sha256=${CONFIG_HASH:-}` label makes dccd recreate Memos when `./config` changes, because Memos reads the directory only at startup. |
| Rotate the client secret | Create a new client secret in Pocket ID, store it with `Invoke-SopsOp` as in [Pocket ID Client Setup](#pocket-id-client-setup) and deploy. Memos applies the new value at the next start. |
| Remove the provider | Add a `removed` entry for `identity-providers/pocket-id` as the design document describes ("Removal is explicit"). Deleting the block alone is a plan error that stops startup, on purpose. `memos-init` also keeps requiring both credentials until its check is removed from `compose.yaml`. |

Both checks fail closed and stop the deployment instead of starting Memos
without the provider:

- `memos-init` exits before the `chown` when `MEMOS_OIDC_CLIENT_ID` or
    `MEMOS_OIDC_CLIENT_SECRET` is empty or `CHANGE_ME`, with
    `ERROR: Memos Pocket ID client credentials are empty or CHANGE_ME`. Memos
    does not start.
- Memos stops when planning or applying the configuration fails. An unset
    variable gives:

    ```text
    failed to apply the declarative configuration: invalid configuration: pocket-id.json: identityProviders[0].config.oauth2Config.clientId: environment variable MEMOS_OIDC_CLIENT_ID is not set
    ```

    The message names the reference, never its value.

### Account Linking

Memos resolves a Pocket ID sign-in only by provider and `sub`, through its
`user_identity` table. It never matches by email or username. The Pocket ID
`sub` is the Pocket ID user ID.

A first sign-in with a `sub` that no account has linked creates a **new**
Memos account. Its username is the `sub` when that is a valid username, and a
random UUID otherwise. The email is dropped if another account already holds
it. With **Disallow user registration** on, Memos refuses that sign-in
instead.

Link the existing account before the first Pocket ID sign-in:

1. Sign in to Memos with the account's password.
2. Open **Settings → My Account → SSO Accounts** and click **Link** next to
    **Pocket ID**.
3. Complete the Pocket ID sign-in.

The row then shows **Linked** with the external UID, which is the Pocket ID
user ID. From then on, **Sign in with Pocket ID** opens the existing account.

### Password and Registration

Both settings are instance settings under **Settings → System** and are not
declared in `./config`.

| Setting | Recommendation |
| - | - |
| **Disallow password auth** | Turn on only after the Pocket ID sign-in and the link work. It blocks password sign-in for role **User** only. Admins keep password sign-in at `https://memos.${DOMAINNAME}/auth/admin`, which is the break-glass. |
| **Disallow user registration** | Decide explicitly. On: Memos also refuses Pocket ID sign-ins without a link, instead of creating an account. Off: every Pocket ID user allowed on the client gets a new account at the first sign-in. Pocket ID's **Allowed User Groups** limit who can reach the client at all. |

### Pocket ID Client Setup

1. In Pocket ID (`https://id.${DOMAINNAME}`, v2.19.3), open **Administration →
    OIDC Clients → Add client** and set:

    - **Name**: `Memos`
    - **Callback URLs**: `https://memos.${DOMAINNAME}/auth/callback`
    - **PKCE**: on
    - **Public Client**: off. Memos is a confidential client and requires the
        secret.
    - **Logout Callback URLs**: leave empty. Memos 26.11.3 has no RP-initiated
        logout.
    - **Logo**, **Light** and **Dark** slots: paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/png/memos.png` into
        **Search icons or paste an image URL** and choose **Use as light
        logo**, then paste it again and choose **Use as dark logo**. This
        colour PNG (a white cockatiel on a dark circle) is the only official
        Memos logo on selfh.st and reads on both themes. selfh.st has no Memos
        SVG and no `-light` or `-dark` variant (checked on 2027-01-01).

    Create the client and copy the Client ID and Client secret. Pocket ID shows
    the secret only once. Set **Client Launch URL** to
    `https://memos.${DOMAINNAME}` and save. On the **Access** tab, under
    **Allowed User Groups**, tick only the owner's group (not **All users**)
    and save.

    For consistency with the other clients, mark the email address of each
    user who will sign in as verified: open **Administration → Users**, select
    the user, click **Mark as verified** and **Save**. Memos itself does not
    use `email` or `email_verified` for linking.
2. Before merging, on the pull request branch, store both values from the
    repository root on a workstation with the SOPS age key. `Invoke-SopsOp`
    comes from the dotfiles `DotfilesHelpers` module:

    ```powershell
    mise install sops
    Invoke-SopsOp -File services/memos/secret.sops.env -Variable MEMOS_OIDC_CLIENT_ID,MEMOS_OIDC_CLIENT_SECRET
    ```

    The command prompts for each value and writes it SOPS-encrypted to
    `secret.sops.env`. Commit the re-encrypted file to the PR branch.
3. After merging, deploy on svlnas:

    ```sh
    dccd-app memos
    ```

4. Link the owner's account as in [Account Linking](#account-linking).
5. In a private browser window, open `https://memos.${DOMAINNAME}`, pass
    Forward Auth, click **Sign in with Pocket ID**, and confirm that you land
    in the existing account.
6. Optionally turn on **Disallow password auth**; see
    [Password and Registration](#password-and-registration).

### Sign-In Verification

On svlnas, after the deployment:

```sh
sudo docker logs memos 2>&1 | grep 'applied configuration'
```

The first start with the provider shows
`changes="[create identity-providers/pocket-id]"`. Then check that
**Settings → SSO** lists **Pocket ID** as managed by configuration, and
complete steps 4 and 5 of [Pocket ID Client Setup](#pocket-id-client-setup).

Static checks in `tests/memos/sso.bats` run in CI only (`tests/memos/.ci-only`):

- The provider name, type and `${env:...}` references in
    `config/pocket-id.json`, and the three endpoint URLs in `compose.yaml`.
- The `sub` identifier mapping.
- `MEMOS_CONFIG_DIR` and the read-only `./config` mount.
- The `memos-init` credential check, for empty and `CHANGE_ME` values.
- `MEMOS_OIDC_CLIENT_ID` and `MEMOS_OIDC_CLIENT_SECRET` are SOPS-encrypted.

Runtime evidence with Podman, the pinned `memos:26.11.3` digest, a read-only
root filesystem and this JSON file mounted `:ro`: Memos created the provider at
startup, and a missing `MEMOS_OIDC_CLIENT_ID` stopped startup with the error
above. Not verified: a real Pocket ID round trip and the link flow.

### Sign-In Troubleshooting

| Symptom | Cause | Fix |
| - | - | - |
| `memos-init` exits with `ERROR: Memos Pocket ID client credentials are empty or CHANGE_ME` | A client credential is missing from `secret.sops.env` | Store both values with step 2 of [Pocket ID Client Setup](#pocket-id-client-setup) and deploy |
| Memos stops with `failed to apply the declarative configuration` | The message names the file, field and cause, such as an unset variable or a provider removed without a `removed` entry | Fix the named variable or entry and deploy |
| Pocket ID rejects the redirect URI | The client's callback URL differs | Set it to exactly `https://memos.${DOMAINNAME}/auth/callback` |
| Pocket ID denies access to the client | The user is not in an allowed group | Add the user to a group under **Allowed User Groups**, or leave access denied on purpose |
| Pocket ID sign-in opens a new, empty account | The `sub` was not linked to the existing account | In the new account, click **Unlink** under **Settings → My Account → SSO Accounts**. Then link the existing account as in [Account Linking](#account-linking), and delete the empty account as an admin under **Settings → Member** |
| Memos refuses a Pocket ID sign-in | **Disallow user registration** is on and the `sub` is not linked | Link the account first |
| **Edit** is disabled for Pocket ID under **Settings → SSO** | Expected: the provider is managed by configuration | Edit `config/pocket-id.json` and deploy |
| Forward Auth sign-in appears again or the callback fails | The Forward Auth session expired during the flow | Reload Memos and start again |

## Architecture

- **Image**: `docker.io/neosmemo/memos:26.11.3`
- **User/Group**: `3129:3129` (`svc-app-memos`)
- **Network**: `memos-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik with `chain-auth-memos@file` middleware (`chain-auth` with `middlewares-memos-secure-headers`, whose Permissions-Policy allows `microphone=(self)` for audio memos and `geolocation=(self)` for inserting the current location, see [Permissions-Policy](../ARCHITECTURE.md#permissions-policy))
- **Storage**: `./data` is mounted at `/var/opt/memos`; the tracked `./config` is mounted read-only at `/etc/memos/config`
- **Init image**: `docker.io/library/busybox:1.38.0`

### Services

| Container | Role |
| - | - |
| `memos-init` | One-shot init: rejects empty or `CHANGE_ME` Pocket ID client credentials, then chowns `./data` to `3129:3129` |
| `memos` | Non-root Memos application using SQLite |
| `memos-db-backup` | One-shot `tiredofit/db-backup` sidecar — see [Database Backup](#database-backup) |

### Volumes

| Host path | Container path | Purpose |
| - | - | - |
| `./data` | `/var/opt/memos` | SQLite database and locally uploaded assets |
| `./config` (`:ro`) | `/etc/memos/config` | Declarative configuration (`MEMOS_CONFIG_DIR`); see [Pocket ID Sign-In](#pocket-id-sign-in) |
| `./data` (`:ro`) | `/memos-data` | Read-only source for `memos-db-backup` |
| `./backups/db-backup` | `/backup` | Encrypted, compressed database backup output |

## MCP Server

Memos' built-in MCP server lets agents in the GitHub Copilot app read and
write the token user's notes. It is always on at `/mcp`: no setting or
environment variable enables or disables it. It uses stateless Streamable HTTP
with JSON responses, offers only tools (no prompts or resources), and accepts
protocol versions `2026-07-28` down to `2024-11-05`. Facts below were checked
on 2026-12-30 against the upstream source at tag `26.11.3`, the pinned image
version (`server/mcp/README.md`, `server/mcp/service.go`,
`server/mcp/origin.go`, `server/mcp/catalog.go`,
`web/src/components/CreateAccessTokenDialog.tsx`), and against
[`github.com/modelcontextprotocol/go-sdk`](https://github.com/modelcontextprotocol/go-sdk)
`v1.8.0` from its `go.mod`.

<!-- dprint-ignore -->
!!! danger "Owner's desktop client only"
    The header secret and the Memos access token are for the owner's GitHub
    Copilot app on the desktop. Never configure them for OpenClaw, Hermes,
    Paperclip or any other automated or shared agent: every caller reads and
    can change the token user's notes.

The catalogue has 34 curated tools, 16 read and 18 write:

| Resource | Read tools | Write tools |
| - | - | - |
| Memos | `memo_list_memos`, `memo_get_memo` | `memo_create_memo`, `memo_update_memo`, `memo_delete_memo` |
| Memo attachments | `memo_list_memo_attachments` | `memo_set_memo_attachments` |
| Memo reactions | `memo_list_memo_reactions` | `memo_upsert_memo_reaction`, `memo_delete_memo_reaction` |
| Memo relations | `memo_list_memo_relations` | `memo_set_memo_relations` |
| Attachments | `attachment_list_attachments`, `attachment_get_attachment` | `attachment_create_attachment`, `attachment_delete_attachment` |
| Current user and memo views | `auth_get_current_user`, `user_list_memo_views` | None |
| Spaces | `space_list_spaces`, `space_get_space` | `space_create_space`, `space_update_space`, `space_delete_space` (also deletes every memo placed in the space) |
| Space members | `space_list_space_members`, `space_get_space_member` | `space_update_space_member`, `space_delete_space_member` |
| Space invitations | `space_list_space_invitations`, `space_list_user_space_invitations`, `space_get_space_invitation` | `space_create_space_invitation`, `space_accept_space_invitation`, `space_decline_space_invitation`, `space_delete_space_invitation` |

Tools that map to `GET` are annotated read-only; `DELETE` tools and the `set`
and `update` overrides are annotated destructive. Annotations are hints for the
client, not authorization. The catalogue has no instance-admin or user-admin
operations.

### How the Gate Works

Memos' `/mcp` does no authorization of its own. Each tool call becomes the
matching `/api/v1/...` REST request, run in-process against Memos' own API
handler with the caller's `Authorization: Bearer <token>` header. Authorization
is therefore exactly the REST API's. The Copilot app cannot complete Forward
Auth, but it can send custom headers. Two gates apply.

**Outer gate (Traefik).** The `memos-mcp-rtr` router (priority 110) matches
only when all of these hold:

- Host is `memos.${DOMAINNAME}` and the path is exactly `/mcp`
- Method is `POST` or `GET`
- `X-Memos-Mcp-Token` equals `${MEMOS_MCP_PROXY_TOKEN}` and is 128 lowercase
    hex characters

After a match, `chain-no-auth-mobile@file` applies the `mobile-ipallowlist`
source allowlist (LAN and VPN), strips identity headers, rate limits and sets
secure headers. The `memos-mcp-strip` middleware then removes
`X-Memos-Mcp-Token`, so Memos never sees the header secret. Any request
without the right header, on another path or with another method falls through
to `memos-rtr` and Forward Auth. Because `memos-rtr` matches the whole host,
such requests reach Forward Auth rather than a 404. The REST API under
`/api/v1` has no router of its own and stays behind Forward Auth; MCP reaches
it in-process.

**Inner gate (Memos).** `Authorization: Bearer <Memos access token>` passes
through Traefik untouched, and Memos runs every tool call as the token's user.
Without a token, a call gets only what the REST API allows anonymous callers,
such as public reads; the outer gate keeps anonymous callers away from `/mcp`.
An invalid token or a missing permission comes back as an MCP tool error such
as "401 Unauthorized: ..." rather than an HTTP 401.

Memos also checks `Origin` (`isAllowedMCPOrigin`). A request without an
`Origin` header passes, and so does an `Origin` whose host matches the
request's `Host` or `MEMOS_INSTANCE_URL` (`https://memos.${DOMAINNAME}`). Any
other `Origin` gets 403. Desktop MCP clients normally omit `Origin`. Request
bodies are capped at 256 MiB.

`POST` carries every MCP call. In stateless mode the SDK answers `GET` and
`DELETE` with 405. `GET` is routed so a client that probes for an SSE stream
gets the expected 405 instead of a Forward Auth redirect; `DELETE` is not
routed.

```mermaid
flowchart LR
    Client["Copilot app"] --> Match{"memos-mcp-rtr: header secret, path and method match?"}
    Match -->|No| FA["memos-rtr: Forward Auth"]
    Match -->|Yes| Source{"LAN or VPN source?"}
    Source -->|No| Deny["403"]
    Source -->|Yes| Origin{"Memos: Origin absent or allowed?"}
    Origin -->|No| Forbidden["403"]
    Origin -->|Yes| Tools["MCP tools: run as /api/v1 requests with the access token"]
```

### Why a Header Secret

Memos' REST and MCP endpoints offer no Forward Auth-compatible sign-in for the
Copilot app, and Memos has no OAuth for MCP clients. The edge still needs an
outer gate, and the repository's outer-gate rule
([#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280)) recognises a
header secret only as an exact ``Header(`Name`, `${VAR}`)`` matcher with a
SOPS-encrypted `VAR`. The design follows the Dozzle precedent: a header-secret
router ([#1359](https://github.com/DevSecNinja/truenas-apps/pull/1359)) with
a bearer credential as the inner gate
([#1412](https://github.com/DevSecNinja/truenas-apps/pull/1412)).

### Fail-Closed Guard

If `MEMOS_MCP_PROXY_TOKEN` is missing at deploy, the header matcher renders
with an empty value:

```text
Header(`X-Memos-Mcp-Token`, ``)
```

The ``HeaderRegexp(`X-Memos-Mcp-Token`, `^[0-9a-f]{128}$`)`` matcher requires
a 128-character value at the same time, which makes the router unmatchable.
Every request then goes to Forward Auth. `memos-init` does not check
`MEMOS_MCP_PROXY_TOKEN`, so a missing value only closes the MCP route and does
not stop Memos.

### Copilot MCP Token

Memos access tokens have no scopes. A token acts with the full rights of the
user who created it, read and write. The only way to narrow what an agent can
do is the account that owns the token:

| Option | What the agent can do | Trade-off |
| - | - | - |
| Dedicated user (least privilege, recommended when the agent only needs shared notes) | A non-admin Memos user with instance role **User**, for example `copilot`, with its own token. It sees its own memos, memos others set to **Protected** or **Public** visibility, and the spaces it is a member of. Its rights inside a shared space follow its separate space role, not the instance role: invite it as a **Space user** ("can view and contribute"), never as a **Space admin**, because a space admin can run `space_delete_space`, which deletes every memo placed in that space, including other members' memos. | Cannot read the owner's private memos |
| Owner's own token | Reads the owner's private memos, and can also edit and delete every memo, attachment and space the owner owns, including `space_delete_space`, which deletes the space's memos | Full read and write reach over the owner's data; accept only deliberately |

Either way:

- Set the description to `Copilot MCP`.
- Set **Expiration** to **90 Days**, never **Never**.
- Create one token per app, so each can be revoked alone.
- Review the token's last-used time.
- Recover from an unwanted write with the ZFS layers and `memos-db-backup`;
    see [Database Backup](#database-backup).

### Data Exposure

<!-- dprint-ignore -->
!!! warning "What the Copilot MCP token exposes"
    - The token user's memos (private, protected and public, as that user can see them), attachments, reactions, relations, saved memo views and space membership data.
    - Tool output is sent to the model provider behind the Copilot app, so this data leaves the home network.
    - The write tools can change or delete that data.
    - The header secret sits in container labels, like the other MCP header secrets in this repository. `docker inspect` and Dozzle's MCP `list_containers` with `include_labels` can read it (see [Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint)). The Memos access token is the real inner gate for that reason.
    - To revoke access, see [Rotate or Revoke](#rotate-or-revoke).

### Logging and Metrics

The router enables access logs and metrics. The global access log keeps only
status codes 400 to 599. `accessLog.fields.headers` keeps only `User-Agent`
and `Content-Type` and drops `Authorization`; unlisted headers, including
`X-Memos-Mcp-Token`, are dropped by default. Neither the header secret nor the
access token is logged. Denied calls are logged with router
`memos-mcp-rtr@docker`, and successful calls are counted in
`traefik_router_requests_total{router="memos-mcp-rtr@docker"}`. Token failures
come back as MCP tool errors rather than HTTP errors, so the access log does
not record them.

### Owner Setup

Generate the header secret once, from the repository root on a workstation
with the SOPS age key, on the pull request branch before merge.
`Invoke-SopsOp` comes from the dotfiles `DotfilesHelpers` module:

```powershell
Invoke-SopsOp -Mode Generate -File services/memos/secret.sops.env -Variable MEMOS_MCP_PROXY_TOKEN=64
```

This stores 64 random bytes as 128 lowercase hex characters. On other
platforms, follow
[Generating Random SOPS Secrets](../CONTRIBUTING.md#generating-random-sops-secrets)
with `MEMOS_MCP_PROXY_TOKEN=64`.

To read the value for the client, open the decrypted file in VS Code:

```powershell
Invoke-SopsOp -File services/memos/secret.sops.env
```

Copy the `MEMOS_MCP_PROXY_TOKEN` value, close the file without changes and
store the value in the password manager.

After the merge has deployed (DCCD, within an hour), create the access token in
Memos:

1. Choose the account from [Copilot MCP Token](#copilot-mcp-token). For the
    dedicated user, first create a non-admin user with role **User** as an
    admin under **Settings → Member → Create**.
2. Sign in as that account, open **Settings → Access Tokens** and choose
    **Create**.
3. Set **Description** to `Copilot MCP` and **Expiration** to **90 Days**.
4. Copy the token when it is shown. Memos shows it only once (and copies it to
    the clipboard). Store it in the password manager.

### Client Configuration

Add an MCP server entry to the Copilot app's global MCP settings, or to
`~/.copilot/mcp-config.json` for the Copilot CLI. Replace `<domain>` with the
`DOMAINNAME` value and the placeholders with the header secret and the access
token:

```json
{
    "mcpServers": {
        "memos": {
            "type": "http",
            "url": "https://memos.<domain>/mcp",
            "headers": {
                "X-Memos-Mcp-Token": "<MEMOS_MCP_PROXY_TOKEN value>",
                "Authorization": "Bearer <Memos access token>"
            },
            "tools": ["*"]
        }
    }
}
```

The client must be on the LAN (`192.168.2.0/24`) or the corporate/VPN range
(`192.168.10.0/24`) allowed by `mobile-ipallowlist`. A request with the right
header and token from any other source gets a 403.

### Verification

After the merge has deployed (DCCD, within an hour), set `domain` to the
`DOMAINNAME` value and send a request without the header:

```sh
domain='<domain>'
curl -s -o /dev/null -w '%{http_code}\n' -X POST "https://memos.${domain}/mcp"
```

The result must be the Forward Auth redirect or 401, never 200. Then check in
the Copilot app:

1. An agent can call `auth_get_current_user`, which returns the token's user.
2. An agent can call `memo_list_memos`.

### Rotate or Revoke

Header secret:

1. Replace `MEMOS_MCP_PROXY_TOKEN` manually with
    `sops edit services/memos/secret.sops.env`, as the
    [SOPS workflow](../CONTRIBUTING.md#generating-random-sops-secrets)
    requires for rotation. Enter a new value of 64 random bytes as 128
    lowercase hex characters (for example from `openssl rand -hex 64`).
2. Merge the change; DCCD deploys it within an hour.
3. Update the header value in every client.

The old value stops working when the deployment takes effect. Removing only
the secret also closes the agent route, because the
[guard](#fail-closed-guard) makes the router unmatchable.

Access token: delete it under **Settings → Access Tokens**, which takes effect
immediately. Create a new token as in [Owner Setup](#owner-setup) and update
the `Authorization` value in the client. Do the same before the 90-day
expiration.

To disable the MCP route entirely, remove the `memos-mcp-rtr` and
`memos-mcp-strip` labels from `compose.yaml`, then deploy. Memos itself cannot
turn MCP off, so `/mcp` then stays reachable only behind Forward Auth.

### Validation Evidence

Static only. `tests/memos/mcp.bats` checks in CI:

- The router rule: host, exact `/mcp` path, the header secret, the 128-hex
    length guard and the `POST`/`GET` method group.
- The `https` entrypoint, priority 110, the `chain-no-auth-mobile@file` chain
    with `memos-mcp-strip`, the `memos` service, and access logs and metrics.
- `Authorization` pass-through: the strip middleware is the only middleware
    and no label touches `Authorization`.
- The UI router `memos-rtr` keeps `chain-auth-memos@file` on the whole host.
- Only `/mcp` and `/healthz` skip Forward Auth; no router exposes `/api/`.
- `MEMOS_MCP_PROXY_TOKEN` is SOPS-encrypted.

No disposable runtime test of the Memos route was run. The router pattern is
identical to AirTrail's, which was validated at runtime in run `atmcp-5c1e`
(see [AirTrail Validation Evidence](airtrail.md#validation-evidence)). Not
covered: a real Copilot app client against production.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

| Variable | Purpose |
| - | - |
| `DOMAINNAME` | Existing user-supplied deployment domain used for Traefik routing |
| `DB_ENC_PASSPHRASE` | Encrypts the `memos-db-backup` SQLite backup (GPG, via `tiredofit/db-backup`) |
| `MEMOS_MCP_PROXY_TOKEN` | Header secret for the MCP router (64 random bytes as 128 lowercase hex characters), generated by the owner with `Invoke-SopsOp` before merge; see [Owner Setup](#owner-setup) |
| `MEMOS_OIDC_CLIENT_ID` | Pocket ID client ID, read through `${env:MEMOS_OIDC_CLIENT_ID}` in `config/pocket-id.json`; entered by the owner with `Invoke-SopsOp` before merge, see [Pocket ID Client Setup](#pocket-id-client-setup) |
| `MEMOS_OIDC_CLIENT_SECRET` | Pocket ID client secret, read through `${env:MEMOS_OIDC_CLIENT_SECRET}` in `config/pocket-id.json`; entered by the owner with `Invoke-SopsOp` before merge, see [Pocket ID Client Setup](#pocket-id-client-setup) |

The Memos application itself does not require any application-generated random
secrets. `DB_ENC_PASSPHRASE` is generated once for the backup sidecar following
the repository's `sops-secrets` SOPS secrets skill, and `MEMOS_MCP_PROXY_TOKEN`
is generated once for the Traefik MCP router. The Pocket ID client credentials
are issued by Pocket ID. `memos-init` rejects an empty or `CHANGE_ME`
`MEMOS_OIDC_CLIENT_ID` or `MEMOS_OIDC_CLIENT_SECRET`, which stops the
deployment. It does not check `MEMOS_MCP_PROXY_TOKEN`, so a missing value only
closes the MCP route through the [fail-closed guard](#fail-closed-guard) and
does not stop Memos.

## Database Backup

The `memos-db-backup` sidecar (`tiredofit/db-backup`) produces an
application-consistent SQLite backup that is independent of the broader
`./data` coverage described below:

| Property | Value |
| - | - |
| Cadence | One-shot — runs whenever a full `dccd.sh`/`dccd-all` deployment starts it (`MODE=MANUAL`, exits after one run); cadence follows the operator's deployment/cron schedule (documented as every 15 minutes with `-f` on TrueNAS) rather than an intrinsic in-container or nightly schedule |
| Source | `/memos-data/memos_prod.db` (`./data` mounted `:ro`), read via the SQLite Online Backup API — produces a binary database file copy, not a plain-text SQL dump |
| Compression | ZSTD |
| Checksum | SHA1 sidecar file |
| Encryption | GPG, via `DB_ENC_PASSPHRASE` |
| Retention | 2880 minutes (48 hours) |
| Output | `services/memos/backups/db-backup/` |

`dccd-all` runs the default `dccd.sh -B` backup-freshness check, which
verifies `memos-db-backup` exited `0` and finished within the last 48 hours —
see [Backup Strategy § Application-Level Database Backups](../BACKUP.md#application-level-database-backups)
for the full freshness-check mechanics.

Memos 0.30 defaults attachment storage to SQLite blobs rather than local
files, so a single consistent `memos_prod.db` backup captures both notes and
uploaded attachments as of that backup — there is no separate attachment
directory to restore alongside it under this default configuration. If the
storage driver is later changed to local disk or S3, revisit this section and
the volumes above.

**Restore guidance:** see [Backup Strategy § Restore a Database Dump](../BACKUP.md#restore-a-database-dump)
for the full decrypt → decompress → restore procedure, including the
WAL/SHM cleanup and `chown 3129:3129` ownership-restore steps specific to
Memos (the application runs as the non-root `svc-app-memos` account).

**Broader `./data` coverage:** the entire `./data` directory (database plus
any non-blob assets) is also covered by the host's [ZFS snapshot, replication,
and off-site layers](../BACKUP.md#layer-1-zfs-periodic-snapshots) like every
other app's bind-mounted state on `vm-pool`. The `memos-db-backup` sidecar
exists in addition to that coverage — it provides a portable, encrypted,
engine-consistent backup that can be restored independently of the host's
ZFS state.

## First-Run Setup

The aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh` on `svlnas`.

1. After the changes merge, pull them and decrypt the SOPS files with the
    app-scoped alias:

    ```sh
    dccd-app memos
    ```

    Because the `memos` TrueNAS Custom App does not exist yet, dccd will report
    that its TrueNAS app config directory is missing and skip deployment. This is
    expected for the first pass. Do not start with `dccd-all`: Traefik already
    references the frontend network that the new Custom App will create.
2. From the updated TrueNAS checkout, run the host preparation helper:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh memos
    ```

    The idempotent helper creates or verifies the `truenas-apps.json`-declared
    Memos group and user, creates the child ZFS dataset without discarding the
    existing checkout, and sets the app directory ownership and mode. The Memos
    registry entry does not request administrative auxiliary group membership.
3. In the TrueNAS UI, create a Custom App named `memos` with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/memos/compose.yaml
    services: {}
    ```

4. Run the canonical final deployment:

    ```sh
    dccd-all
    ```

    This deploys Memos and applies its dependent AdGuard and Traefik changes
    through the normal TrueNAS ordering, decrypts secrets, and runs the default
    backup freshness check. Confirm that `memos-init` completes and Memos is
    healthy. `memos-init` fails until both Pocket ID client credentials are
    stored; see [Pocket ID Client Setup](#pocket-id-client-setup).
5. Open `https://memos.${DOMAINNAME}`, create the first Memos account, configure
    the registration and access policy in the admin settings, and verify access.
    Then link the account to Pocket ID as in
    [Account Linking](#account-linking).

## Upgrade Notes

Image updates are managed by Renovate; the initial tag-only adoption will receive
a digest pin automatically. Before major upgrades, snapshot `./data` and review
the [upstream release notes](https://github.com/usememos/memos/releases).
