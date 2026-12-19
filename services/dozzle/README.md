# Dozzle

Dozzle is a lightweight, real-time container log viewer with a web-based interface.

## Why

When debugging container issues, tailing logs via `docker logs` on the CLI is slow and cumbersome — especially when you need to compare logs across multiple containers. Dozzle provides an instant, searchable web UI for all container logs without storing anything on disk. It's read-only by design, so there's no risk of it modifying your environment.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/dozzle/compose.yaml)

## Access

| URL                                  | Description                                                             |
| ------------------------------------ | ----------------------------------------------------------------------- |
| `https://logs.${DOMAINNAME}`         | Web UI (Traefik Forward Auth, then Pocket ID OIDC)                      |
| `https://logs.${DOMAINNAME}/api/mcp` | MCP endpoint for agents (header secret plus bearer token, LAN/VPN only) |

## Architecture

- **Image**: [amir20/dozzle](https://github.com/amir20/dozzle) (scratch-based Go binary)
- **User/Group**: `3109:3109` (`svc-app-dozzle`)
- **Networks**: `dozzle-frontend` (Traefik-facing), `dozzle-backend` (internal — Docker socket proxy)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware on `dozzle-rtr`, followed by Dozzle's own Pocket ID OIDC login (see [Authentication and Authorization](#authentication-and-authorization)); a second router, `dozzle-mcp-rtr`, serves the MCP endpoint with a header secret and `chain-no-auth-mobile@file`, and Dozzle checks a bearer token behind it (see [MCP Server](#mcp-server))

### Services

| Container             | Role                                                                                                                                               |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| `dozzle-init`         | One-shot init: with `DOZZLE_AUTH_PROVIDER=oidc`, validates the OIDC and MCP secrets (see [Secrets](#secrets)), then chowns `./data` to `3109:3109` |
| `dozzle`              | Log viewer web UI with Pocket ID OIDC login and read-only MCP server; connects to Docker via socket proxy                                          |
| `dozzle-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access (`CONTAINERS=1`, `EVENTS=1`, `INFO=1`, `NETWORKS=1`, `ALLOW_LOGS=1`, `POST=0`)              |
| `dozzle-dccd-runs`    | Tails the DCCD run log (`/dccd/runs.log`, read-only, no network) so Dozzle shows each svlnas run; see [DCCD Run Records](#dccd-run-records)        |

### Docker Socket Proxy

Dozzle never mounts the Docker socket directly. A dedicated [LinuxServer socket-proxy](https://github.com/linuxserver/docker-socket-proxy) instance provides read-only API access on the internal backend network. This limits the blast radius if Dozzle were compromised.

Dozzle streams container logs through `/containers/{id}/logs`. Since socket-proxy 3.4.3 the proxy denies that path unless `ALLOW_LOGS=1` is set, even with `CONTAINERS=1`, so the proxy enables it. The other `ALLOW_*` options stay off.

The proxy also sets `NETWORKS=1`. Dozzle v11.6.0's network panel calls Docker NetworkInspect (`GET /networks/{name}`), and without the flag the proxy answers 403 (seen for `adguard-backend` and `adguard-frontend`). Upstream's minimal socket-proxy example lists only `CONTAINERS`, `INFO` and `EVENTS`. Access stays read-only because `POST=0` blocks every network change.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `DOZZLE_AUTH_OIDC_CLIENT_ID`: Client ID of the dedicated Pocket ID client **Dozzle**; see [Pocket ID Client Setup](#pocket-id-client-setup)
- `DOZZLE_AUTH_OIDC_CLIENT_SECRET`: Client secret of the same Pocket ID client
- `DOZZLE_MCP_PROXY_TOKEN`: header secret for the MCP router (64 random bytes, 128 lowercase hex characters); see [MCP Server](#mcp-server)
- `DOZZLE_MCP_TOKEN`: inner `Authorization: Bearer` token for the MCP endpoint (32 random bytes, 64 lowercase hex characters); see [Two Tokens](#two-tokens)

With `DOZZLE_AUTH_PROVIDER=oidc`, `dozzle-init` fails if `DOMAINNAME`, either OIDC value or `DOZZLE_MCP_TOKEN` is empty or `CHANGE_ME`, or if `DOZZLE_MCP_TOKEN` is not at least 32 letters or digits. `dozzle` waits for `dozzle-init` to complete successfully, so a missing secret means Dozzle does not start at all.

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/dozzle` in TrueNAS
2. Create a `svc-app-dozzle` group (GID 3109) and user (UID 3109) on the TrueNAS host
3. Create the Pocket ID client and store the secrets ([Pocket ID Client Setup](#pocket-id-client-setup), [Secrets Setup](#secrets-setup)); `dozzle-init` fails without them
4. Deploy — Dozzle auto-discovers all running containers via the socket proxy
5. Verify log streaming (also after any socket-proxy upgrade):
    - Open `https://logs.${DOMAINNAME}`, pick a running container, and confirm log lines stream.
    - `docker logs dozzle-docker-proxy` shows no `403` responses for `/containers/<id>/logs` requests.

## Authentication and Authorization

Dozzle signs users in with its native OIDC provider against Pocket ID. Traefik Forward Auth stays in front of the whole host.

| Setting             | Value                                                                         |
| ------------------- | ----------------------------------------------------------------------------- |
| Provider            | `oidc` (`DOZZLE_AUTH_PROVIDER`, set to the same value on `dozzle-init`)       |
| Issuer              | `https://id.${DOMAINNAME}` (`DOZZLE_AUTH_OIDC_ISSUER`, discovered at login)   |
| Provider name       | `Pocket ID` (`DOZZLE_AUTH_OIDC_NAME`)                                         |
| Client type         | Confidential, PKCE S256                                                       |
| Callback URL        | `https://logs.${DOMAINNAME}/api/auth/callback`                                |
| Logout callback URL | `https://logs.${DOMAINNAME}/login`                                            |
| Scopes              | `openid profile email` (always requested by Dozzle)                           |
| Session TTL         | `8h` (`DOZZLE_AUTH_TTL`)                                                      |
| Credentials         | `DOZZLE_AUTH_OIDC_CLIENT_ID` and `DOZZLE_AUTH_OIDC_CLIENT_SECRET` from `.env` |

### Layers

1. Traefik Forward Auth (`chain-auth@file` on `dozzle-rtr`) gates the whole host, including `/login`, `/api/auth/callback` and Dozzle's OAuth endpoints. The user signs in there with Entra ID or Pocket ID.
2. Dozzle then signs the user in with Pocket ID OIDC and applies the roles and filters from Pocket ID claims.

The OIDC flow works through Forward Auth because the browser returns from Pocket ID with the Forward Auth session cookie for `logs.${DOMAINNAME}` already set.

```mermaid
flowchart LR
    Browser --> FA["Forward Auth: Entra ID or Pocket ID"]
    FA --> Login["Dozzle /login"]
    Login --> Pocket["Pocket ID: id.${DOMAINNAME}"]
    Pocket --> Callback["Dozzle /api/auth/callback"]
    Callback --> Claims{"dozzle_roles claim set?"}
    Claims -->|No| Reject["Login refused"]
    Claims -->|Yes| UI["Dozzle UI with roles and filters"]
```

Under `oidc`, Pocket ID owns users, roles and filters, and Dozzle does not read `users.yml`. There is no password form: a wrong callback URL or an expired client secret locks everyone out of the UI until fixed (see [Recovery: Disconnect from the IdP](#recovery-disconnect-from-the-idp)). Dozzle refuses to start without the issuer, client ID and client secret. Discovery runs at login, not at startup, so a Pocket ID outage does not stop Dozzle from starting but blocks UI sign-in.

### Roles and Filters

Dozzle reads claims from the ID token or userinfo, not from the access token. Pocket ID custom claims ship with the `profile` scope, which Dozzle always requests.

| Claim            | Owner value | Effect                                                                             |
| ---------------- | ----------- | ---------------------------------------------------------------------------------- |
| `dozzle_roles`   | `download`  | The owner can download logs; `notifications`, `cloud` and `update` are not granted |
| `dozzle_filters` | Unset       | Every container is visible, as before the switch                                   |

- **Roles:** Dozzle reads `dozzle_roles`, then `resource_access.<client-id>.roles`, then `roles`, and deliberately never `groups`. A login without the claim, or with an empty one, is refused and logged as `OIDC login rejected: no roles claim found ...`. Valid names are `shell`, `actions`, `update`, `download`, `notifications`, `cloud`, `all` and `none`; a `^` prefix subtracts a role. Dozzle accepts a plain string or an array.
- **Shell and actions:** off globally. `DOZZLE_ENABLE_SHELL` and `DOZZLE_ENABLE_ACTIONS` are unset and the socket proxy has `POST=0`, so even a `shell` role grants nothing.
- **Filters:** `dozzle_filters` uses the `users.yml` syntax (`name=web`, `label=com.example.app`). Without the claim the user sees every container; a filter that does not parse fails the login. Filters hide whole containers but cannot strip labels from a visible container, and they do not apply to the [MCP static token](#two-tokens).
- **Placement:** set claims in Pocket ID under **Administration → Users** or **Administration → User Groups**, in **Custom Claims**. A user's own claim beats a group's. When several groups set the same claim, the winner is undefined, so put `dozzle_*` claims on one group only.
- **Scope:** claims belong to users and groups, not to clients. `dozzle_roles` therefore also appears in ID tokens for other Pocket ID clients the owner uses, which is harmless.
- **Restricted users:** before adding a future user to the group, give that user a user-level `dozzle_filters` claim.

### Sessions and Logout

- Dozzle's session cookie carries the roles and filters from login. Changes in Pocket ID take effect at the next Dozzle login. `DOZZLE_AUTH_TTL=8h` bounds that delay; the default, `session`, lasts until the browser closes.
- Removing a user from the allowed group, or disabling the Dozzle client in Pocket ID, blocks that user's next Dozzle login, within 8 hours.
- Dozzle keys the user profile directory under `/data` on the `sub` claim. The new profile replaces the old no-auth default profile, so UI preferences may reset once.
- Logout clears Dozzle's session and signs the user out of Pocket ID through its `end_session_endpoint` with the ID token, so Pocket ID does not ask to confirm. The Forward Auth session is separate and stays.
- Right after logout, the login page shows instead of redirecting to Pocket ID. At any other time `/login?direct=1` reaches it, which helps against a redirect loop.

### Double Login

Under `oidc`, Dozzle's login page skips its button and redirects straight to Pocket ID. Expected behaviour, not yet verified live:

| Forward Auth sign-in | Dozzle sign-in                                                                                                                             |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| Pocket ID            | Redirects only, no second prompt: Pocket ID already has a session, **Skip Consent Screen** is on and **Requires Re-Authentication** is off |
| Entra ID             | Pocket ID asks for a passkey once; later Dozzle logins are silent while the Pocket ID session lasts                                        |

After the 8-hour TTL the redirect repeats, silently while the Pocket ID session is alive. Pocket ID's global **Session Duration** in **Application Configuration** sets that lifetime.

### Server-Side Reachability

Dozzle reaches `https://id.${DOMAINNAME}` server-side through Docker DNS, which uses the UniFi gateway, not Unbound. The gateway needs the `id.<DOMAINNAME>` record pointing to `${IP_SVLNAS}`, the same requirement as for Traefik Forward Auth (see [Traefik Forward Auth OIDC Client](pocket-id.md#traefik-forward-auth-oidc-client) and [Manual Infrastructure Records](../INFRASTRUCTURE.md#manual-infrastructure-records)). `dozzle-frontend` is a non-internal bridge, so egress exists. This is unverified until the first deploy.

### Pocket ID Client Setup

1. In Pocket ID (`https://id.${DOMAINNAME}`), open **Administration → Clients → Add client** and set:

    - Name: `Dozzle`
    - **Callback URLs**: `https://logs.${DOMAINNAME}/api/auth/callback`
    - **Logout Callback URLs**: `https://logs.${DOMAINNAME}/login`
    - **Public Client**: off
    - **PKCE**: on
    - **Requires Re-Authentication**: off
    - **Skip Consent Screen**: on. Pocket ID recommends this only for trusted first-party clients, which Dozzle is here.
    - **Logo**, **Light** slot (shown on the light theme): paste `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/dozzle.svg` (gold) into **Search icons or paste an image URL** and choose **Use as light logo**.
    - **Logo**, **Dark** slot (shown on the dark theme): paste `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/dozzle-light.svg` (white) and choose **Use as dark logo**.

    If a URL is rejected, use the PNG versions: `https://cdn.jsdelivr.net/gh/selfhst/icons/png/dozzle.png` and `https://cdn.jsdelivr.net/gh/selfhst/icons/png/dozzle-light.png`. The logos come from selfh.st because dashboard-icons has only `dozzle.svg`, with no light variant.
2. Create the client and copy the Client ID and Client secret. Pocket ID shows the secret only once.
3. Set **Client Launch URL** to `https://logs.${DOMAINNAME}` and save.
4. On the **Access** tab, in the **Allowed User Groups** card, choose **Selected user groups** (not **All Users**, which lets any Pocket ID user sign in) and tick only an owner-only group, for example a new `dozzle-users` group that contains only the owner (create it under **Administration → User Groups** first). New clients start in **Selected user groups** mode with no group ticked, which denies everyone, so tick the group before the first login.
5. Open **Administration → User Groups**, select that group and, under **Custom Claims**, add the key `dozzle_roles` with the value `download`. Save. Do not put `dozzle_*` claims on any other group.

### Secrets Setup

Before merging, store the three secrets from the worktree on the workstation:

```powershell
Set-Location <your worktree>
mise install
Invoke-SopsOp -File services/dozzle/secret.sops.env -Variable DOZZLE_AUTH_OIDC_CLIENT_ID,DOZZLE_AUTH_OIDC_CLIENT_SECRET
Invoke-SopsOp -Mode Generate -File services/dozzle/secret.sops.env -Variable DOZZLE_MCP_TOKEN=32
```

The first command prompts for each value and writes it SOPS-encrypted. The second stores 32 random bytes as 64 lowercase hex characters, which are letters and digits only, as the `dozzle-init` check requires. Use letters and digits only for any generated secret. Verify that the values are encrypted, then commit the re-encrypted file to the PR branch.

To read `DOZZLE_MCP_TOKEN` for the client, open the decrypted file in VS Code with `Invoke-SopsOp -File services/dozzle/secret.sops.env`. Copy the value, close the file without changes and store the value in the password manager.

### Switchover Order

Follow this order so the MCP client never meets a 401 (see [Two Tokens](#two-tokens)):

1. Create the Pocket ID client, group and claim ([Pocket ID Client Setup](#pocket-id-client-setup)). This has no effect on Dozzle yet.
2. Store the three secrets ([Secrets Setup](#secrets-setup)) and commit the re-encrypted file to the PR branch.
3. Before merging, add `"Authorization": "Bearer <DOZZLE_MCP_TOKEN value>"` next to the existing `X-Dozzle-Mcp-Token` header in the Copilot app's Dozzle MCP entry (see [Client Configuration](#client-configuration)). Dozzle still runs without an auth provider and ignores the bearer, so MCP keeps working. Reconnect the server and confirm that an agent can call `list_hosts`. If the client fails with the extra header, remove it and do not merge.
4. Merge and deploy on svlnas:

    ```sh
    dccd-app dozzle
    ```

    While Dozzle restarts, Traefik has no Dozzle router and answers 404, not 401. Avoid MCP calls during the deploy. If a secret is missing, `dozzle-init` fails and Dozzle does not start, which gives no 401 either.
5. Verify:

    - Open `https://logs.${DOMAINNAME}` and pass Forward Auth. Sign in with Pocket ID there for the seamless path. Dozzle signs you in without a second prompt and the menu shows your name.
    - `sudo docker logs dozzle` shows the issuer and claim paths at startup and `Token created ... roles=["download"]` at login.
    - An agent can call `list_containers` and `get_container_logs`.
    - The curl checks in [Verification](#verification) return the Forward Auth redirect or 401 without the header secret, and 401 from Dozzle with the header secret but without the bearer.
    - The Gatus `/healthcheck` check stays green.

    If the callback shows an error, check that Dozzle reaches `id.${DOMAINNAME}` (see [Server-Side Reachability](#server-side-reachability)).

### Recovery: Disconnect from the IdP

1. Set `DOZZLE_AUTH_PROVIDER=none` on both `dozzle` and `dozzle-init` in `compose.yaml`. `tests/dozzle/mcp.bats` requires the two values to be equal, and the test that pins `oidc` must be updated in the same PR.
2. Merge and run `dccd-app dozzle` on svlnas.

The UI is then protected by Forward Auth only, as before the switch. Dozzle ignores the `DOZZLE_AUTH_OIDC_*` values and `DOZZLE_MCP_TOKEN` and logs a startup warning. The MCP router keeps working, and the client may keep sending the bearer, which Dozzle ignores. `dozzle-init` skips validation under `none`, so this also recovers from a lost or broken secret.

To revoke UI access at the IdP instead, remove the user from the group or disable the Dozzle client in Pocket ID. This takes effect at the next Dozzle login, within 8 hours.

### Client Secret Rotation

1. Create a new client secret for the Dozzle client in Pocket ID.
2. Store it with `Invoke-SopsOp -File services/dozzle/secret.sops.env -Variable DOZZLE_AUTH_OIDC_CLIENT_SECRET`.
3. Deploy with `dccd-app dozzle`.

### Upstream Documentation

- [Dozzle OIDC authentication (v11.6.0)](https://github.com/amir20/dozzle/blob/v11.6.0/docs/guide/authentication/oidc.md)
- [Dozzle MCP server (v11.6.0)](https://github.com/amir20/dozzle/blob/v11.6.0/docs/guide/mcp.md)
- [amir20/dozzle#5605](https://github.com/amir20/dozzle/pull/5605): static MCP token with an auth provider

## MCP Server

Dozzle's built-in [MCP server](https://github.com/amir20/dozzle/blob/main/docs/guide/mcp.md) lets agents in the GitHub Copilot app read container logs and stats without shell access to the host or the Docker CLI. `DOZZLE_ENABLE_MCP=true` enables it on the existing `dozzle` container. There is no second instance and no container filter; the owner chose this scope on 2026-12-14. The server uses Streamable HTTP at `/api/mcp` and offers five read-only tools, available since v11.4.2:

<!-- dprint-ignore -->
!!! danger "Owner's desktop client only"
    The tokens are for the owner's GitHub Copilot app on the desktop. Never configure them for OpenClaw, Hermes, Paperclip or any other automated or shared agent: every caller sees all container logs and labels.

| Tool                    | Purpose                                                    |
| ----------------------- | ---------------------------------------------------------- |
| `get_container_logs`    | Read the logs of a container                               |
| `get_container_stats`   | Read CPU and memory history                                |
| `list_containers`       | List names, images and state; labels with `include_labels` |
| `list_hosts`            | List the Docker hosts Dozzle is connected to               |
| `search_container_logs` | Search container logs                                      |

### How the Gate Works

Two gates protect `/api/mcp`. Traefik's header secret on `dozzle-mcp-rtr` is the outer gate, unchanged since 2026-12-14. Dozzle's static bearer token is the inner gate (see [Two Tokens](#two-tokens)). The Copilot app cannot complete Forward Auth, but it can send custom headers on MCP requests. The `dozzle-mcp-rtr` router (priority 110) matches only when all of these hold:

- Host is `logs.${DOMAINNAME}` and the path is exactly `/api/mcp`
- Method is `POST` or `GET`
- `X-Dozzle-Mcp-Token` equals `${DOZZLE_MCP_PROXY_TOKEN}` and is 128 lowercase hex characters

Dozzle's MCP handler is stateless and answers with JSON, so every call is a `POST`. A `GET` only gets `405`, which tells the client the server offers no SSE stream; routing it keeps that answer clean instead of a Forward Auth redirect. `DELETE` ends sessions, which a stateless server never issues, so it is not routed.

The `dozzle-monitor` router on the internal monitoring entrypoint only serves `GET /healthcheck` for Gatus, so nothing on that entrypoint reaches the UI, the API or the MCP endpoint.

After a match, `chain-no-auth-mobile@file` applies the `mobile-ipallowlist` source allowlist (LAN and VPN), strips identity headers, rate limits and sets secure headers. The `dozzle-mcp-strip` middleware then removes `X-Dozzle-Mcp-Token`, so Dozzle never sees the header secret. `Authorization` passes through unchanged; Traefik's access log drops that header field. Dozzle then requires `Authorization: Bearer <DOZZLE_MCP_TOKEN>` and answers a missing or wrong bearer with 401 and an OAuth challenge. Any request without the right header secret, on another path or with another method falls through to `dozzle-rtr` and Forward Auth.

Under `oidc`, Dozzle also serves its own MCP OAuth authorization server: `/.well-known/oauth-authorization-server`, `/.well-known/oauth-protected-resource`, `/.well-known/oauth-protected-resource/api/mcp`, `/api/oauth/register` (dynamic client registration), `/api/oauth/token` and `/api/oauth/authorize`, plus `/api/auth/login` and `/api/auth/callback`. None of them has its own router, so they are reachable only through `dozzle-rtr` behind Forward Auth. Dozzle-native MCP OAuth is rejected as a gate: under the outer-gate rule from [#1280](https://github.com/DevSecNinja/truenas-apps/pull/1280) it is app-native, not an outer gate. Edge-validated Pocket ID tokens for MCP wait on the running [#1280](https://github.com/DevSecNinja/truenas-apps/pull/1280)/[#1387](https://github.com/DevSecNinja/truenas-apps/issues/1387) spike. A client that starts OAuth discovery therefore hits the Forward Auth redirect and fails closed without ever getting a token.

```mermaid
flowchart LR
    Client["Copilot app"] --> Match{"dozzle-mcp-rtr: header secret, path and method match?"}
    Match -->|No| FA["dozzle-rtr: Forward Auth"]
    Match -->|Yes| Source{"LAN or VPN source?"}
    Source -->|No| Deny["403"]
    Source -->|Yes| Bearer{"Dozzle, header secret stripped: bearer valid?"}
    Bearer -->|No| Unauth["401"]
    Bearer -->|Yes| Tools["MCP tools"]
```

### Two Tokens

| Secret                   | Header                  | Checked by                 | Role                                                                                                     |
| ------------------------ | ----------------------- | -------------------------- | -------------------------------------------------------------------------------------------------------- |
| `DOZZLE_MCP_PROXY_TOKEN` | `X-Dozzle-Mcp-Token`    | Traefik (`dozzle-mcp-rtr`) | Outer gate of the header-secret type from [#1280](https://github.com/DevSecNinja/truenas-apps/pull/1280) |
| `DOZZLE_MCP_TOKEN`       | `Authorization: Bearer` | Dozzle                     | Inner gate, honoured because an auth provider is set                                                     |

- The outer secret is named `DOZZLE_MCP_PROXY_TOKEN` so Dozzle does not read it as its own token. Its header is a custom one rather than `Authorization`, because the repository's outer-gate rule recognises a header secret only as an exact ``Header(`Name`, `${VAR}`)`` matcher with a SOPS-encrypted `VAR`.
- Dozzle honours `DOZZLE_MCP_TOKEN` only with `--auth-provider simple` or `oidc` (upstream [amir20/dozzle#5605](https://github.com/amir20/dozzle/pull/5605)). It must be at least 32 characters without whitespace, or Dozzle fails at startup; `dozzle-init` additionally requires letters and digits only.
- The static token runs with no user, so it sees every container the global `--filter` allows. There is no global filter, which leaves exposure unchanged (see [Data Exposure](#data-exposure)).
- With provider `none`, Dozzle ignores `DOZZLE_MCP_TOKEN`, logs a warning, and `/api/mcp` needs no bearer.

<!-- dprint-ignore -->
!!! warning "The bearer must be valid from the first request"
    With a static `Authorization: Bearer` header, a 401 may make the Copilot client start OAuth discovery and hard-fail ([github/copilot-cli#3100](https://github.com/github/copilot-cli/issues/3100)). Copilot also drops custom headers on discovery requests ([github/copilot-cli#5674](https://github.com/github/copilot-cli/issues/5674)) and on the `initialize` after login ([github/copilot-cli#4681](https://github.com/github/copilot-cli/issues/4681)), which is why stacking OAuth on the header gate does not work. Follow the [Switchover Order](#switchover-order) and the bearer rotation order in [Rotate or Revoke](#rotate-or-revoke) so the client never meets a 401.

### Fail-Closed Guard

If `DOZZLE_MCP_PROXY_TOKEN` is missing at deploy, the header matcher renders with an empty value:

```text
Header(`X-Dozzle-Mcp-Token`, ``)
```

The ``HeaderRegexp(`X-Dozzle-Mcp-Token`, `^[0-9a-f]{128}$`)`` matcher requires a 128-character value at the same time, which makes the router unmatchable. Every request then goes to Forward Auth. The repository does not use `${VAR:?}` for this because CI renders compose files without `.env`. A missing `DOZZLE_MCP_TOKEN` or OIDC value is caught earlier: `dozzle-init` fails and Dozzle does not start.

### Data Exposure

<!-- dprint-ignore -->
!!! warning "Accepted by the owner on 2026-12-14"
    - Agents can read the logs of every container (each answer capped at 1 MB, default window the last 5 minutes), CPU and memory history, names, images and state.
    - `list_containers` with `include_labels` returns container labels. These include the Karakeep and Dawarich mobile proxy tokens, because their routers interpolate them into labels.
    - The static `DOZZLE_MCP_TOKEN` runs with no user, so Pocket ID roles and `dozzle_filters` do not apply to it. It sees every container and its labels, which leaves the exposure unchanged from 2026-12-14.
    - Tool output is sent to the model provider behind the Copilot app, so log content leaves the home network.
    - To revoke access, rotate or remove the secrets and redeploy (see [Rotate or Revoke](#rotate-or-revoke)).

### Socket Proxy Dependency

The log tools read `/containers/{id}/logs` through `dozzle-docker-proxy`, so they rely on its `ALLOW_LOGS=1` setting (see [Docker Socket Proxy](#docker-socket-proxy)). Without it, `get_container_logs`, `search_container_logs` and the UI log view fail, while `list_containers` and stats still work.

### Startup Warning

Dozzle logs this warning at startup:

```text
"env":"DOZZLE_MCP_PROXY_TOKEN" ... "Unexpected environment variable"
```

The `.env` file is loaded into the container, and the variable name has the `DOZZLE_` prefix. The warning is harmless and expected. The `DOZZLE_AUTH_OIDC_*` variables and `DOZZLE_MCP_TOKEN` are real Dozzle settings and do not cause this warning.

### Owner Setup

Generate the header secret once, from the repository root on a workstation with the SOPS age key, before merging:

```powershell
Invoke-SopsOp -Mode Generate -File services/dozzle/secret.sops.env -Variable DOZZLE_MCP_PROXY_TOKEN=64
```

This stores 64 random bytes as 128 lowercase hex characters. On other platforms, follow [Generating Random SOPS Secrets](../CONTRIBUTING.md#generating-random-sops-secrets) with `DOZZLE_MCP_PROXY_TOKEN=64`. The OIDC values and `DOZZLE_MCP_TOKEN` are stored separately (see [Secrets Setup](#secrets-setup)).

To read the value for the client, open the decrypted file in VS Code:

```powershell
Invoke-SopsOp -File services/dozzle/secret.sops.env
```

Copy the `DOZZLE_MCP_PROXY_TOKEN` value, close the file without changes and store the value in the password manager.

### Client Configuration

Add an MCP server entry to the Copilot app's global MCP settings, or to `~/.copilot/mcp-config.json` for the Copilot CLI. Replace `<domain>` with the `DOMAINNAME` value and the header values with the decrypted tokens:

```json
{
    "mcpServers": {
        "dozzle": {
            "type": "http",
            "url": "https://logs.<domain>/api/mcp",
            "headers": {
                "X-Dozzle-Mcp-Token": "<DOZZLE_MCP_PROXY_TOKEN value>",
                "Authorization": "Bearer <DOZZLE_MCP_TOKEN value>"
            },
            "tools": ["*"]
        }
    }
}
```

When switching an existing entry, add the `Authorization` header before the Pocket ID change is deployed (step 3 of [Switchover Order](#switchover-order)).

The client must be on the LAN (`192.168.2.0/24`) or the corporate/VPN range (`192.168.10.0/24`) allowed by `mobile-ipallowlist`. A request with the right header secret from any other source gets a 403.

### Verification

After deploying with `dccd-app dozzle` on svlnas, set `domain` to the `DOMAINNAME` value and send a request without the header secret:

```sh
domain='<domain>'
curl -s -o /dev/null -w '%{http_code}\n' -X POST "https://logs.${domain}/api/mcp"
```

The result must be the Forward Auth redirect or 401, never 200. From the LAN or VPN, send the header secret without the bearer:

```sh
read -rsp 'DOZZLE_MCP_PROXY_TOKEN: ' proxy_token && echo
curl -s -o /dev/null -w '%{http_code}\n' -X POST -H "X-Dozzle-Mcp-Token: ${proxy_token}" "https://logs.${domain}/api/mcp"
unset proxy_token
```

The result must be 401 from Dozzle, which proves the inner gate. Then check:

1. In the Copilot app, an agent can call `list_containers` and `get_container_logs`.
2. `sudo docker logs dozzle` shows no errors beyond the [startup warning](#startup-warning).

The full check list after the Pocket ID switch is step 5 of [Switchover Order](#switchover-order).

### Rotate or Revoke

**Header secret (`DOZZLE_MCP_PROXY_TOKEN`):**

1. Replace `DOZZLE_MCP_PROXY_TOKEN`: unset it and generate it again with `Invoke-SopsOp`, or edit it through the [SOPS workflow](../CONTRIBUTING.md#generating-random-sops-secrets).
2. Deploy with `dccd-app dozzle`.
3. Update the header value in every client.

The old header secret stops working when the deployment takes effect.

**Bearer token (`DOZZLE_MCP_TOKEN`):** any change gives the old bearer a 401, which may trigger [github/copilot-cli#3100](https://github.com/github/copilot-cli/issues/3100). Rotate in this order:

1. Disable the Dozzle MCP server in the Copilot app.
2. Replace `DOZZLE_MCP_TOKEN`: unset it with `Invoke-SopsOp -Mode Unset` and generate it again with the command in [Secrets Setup](#secrets-setup), or edit it through the [SOPS workflow](../CONTRIBUTING.md#generating-random-sops-secrets).
3. Deploy with `dccd-app dozzle`.
4. Update the `Authorization` header in the client, then re-enable the server.

The OIDC client secret has its own procedure (see [Client Secret Rotation](#client-secret-rotation)).

To disable the MCP server entirely, remove `DOZZLE_ENABLE_MCP` and the `dozzle-mcp-rtr` and `dozzle-mcp-strip` labels from `compose.yaml`, then deploy. Removing only `DOZZLE_MCP_PROXY_TOKEN` also closes the agent route, because the [guard](#fail-closed-guard) makes the router unmatchable; `/api/mcp` then stays reachable only behind Forward Auth. Removing `DOZZLE_MCP_TOKEN` instead makes `dozzle-init` fail, which stops Dozzle entirely.

### Validation Evidence

Disposable rootless Podman runs on 2026-12-14 (Dozzle v11.5.0, then v11.6.0), done without an auth provider, used the real `compose.yaml` with a test override: upstream Traefik v3.7.19 with the `https` and `monitoring` entrypoints, the Podman socket, a Forward Auth stub that denies every request, and a marker container. In this list, "the token" means the `DOZZLE_MCP_PROXY_TOKEN` header secret.

- No token, a wrong token, an empty header, the token on `/api/version` and `/`, and `PUT` or `DELETE` with the token all got the stub's 403.
- `GET /api/mcp` with the token got Dozzle's 405 (no SSE stream).
- On the monitoring entrypoint, `GET /healthcheck` returned 200, while `/`, `/api/version`, `/api/mcp` and `POST /healthcheck` returned 404.
- With the token, `initialize`, `tools/list` (all five tools), `list_containers`, `get_container_logs` and `search_container_logs` worked.
- The token header and a spoofed `X-Forwarded-User` never reached the backend (checked with a whoami container).
- With an empty secret, requests with an empty header, no header or the old token were all rejected.
- The MCP server is stateless and issues no `Mcp-Session-Id`.

Static checks on 2026-12-16: `tests/dozzle/mcp.bats` has 13 tests that run in CI. They check that:

- MCP is enabled, the provider is `oidc` with the Pocket ID issuer and the 8h TTL (never forward-proxy), and `dozzle-init` validates the secrets for the same provider value.
- The OIDC and MCP credentials are not inline in `compose.yaml`, shell and actions stay disabled, and the socket proxy keeps `POST=0`.
- The MCP router rule has the exact path, the header secret and the length guard, and only the method group uses `||`.
- The MCP router is https-only, LAN/VPN-gated, strips the header secret and passes `Authorization` through (only one middleware label is defined and no label mentions `Authorization`).
- The monitoring router keeps its scope and the UI router keeps Forward Auth on the whole host.
- Only `/api/mcp` and `/healthcheck` are routed without Forward Auth, with no `PathPrefix` or `PathRegexp` and no OAuth, `.well-known` or `/api/auth` paths, and no file in `services/traefik/config` routes to Dozzle.
- `DOZZLE_MCP_PROXY_TOKEN`, `DOZZLE_MCP_TOKEN`, `DOZZLE_AUTH_OIDC_CLIENT_ID` and `DOZZLE_AUTH_OIDC_CLIENT_SECRET` are SOPS-encrypted.

Mutation checks on the same day confirmed that the tests catch an added unauthenticated `/.well-known` router, a provider set to `none`, and a stripped `Authorization` header.

A disposable rootless Podman run on 2026-12-16 used Dozzle v11.6.0 with `DOZZLE_AUTH_PROVIDER=oidc`, an unreachable test issuer and the pinned socket proxy (`POST=0`), without Traefik or Pocket ID:

- Dozzle started and logged the issuer and the claim paths, which confirms that discovery waits until login.
- `POST /api/mcp` without a bearer, or with a wrong one, got 401 with `WWW-Authenticate: Bearer resource_metadata=".../.well-known/oauth-protected-resource", scope="mcp"`.
- With the right bearer, `initialize`, `tools/list` (all five tools) and `list_containers` worked, and `GET /api/mcp` got 405.
- The bearer on `/api/version` got 401, so it only opens `/api/mcp`.
- `/healthcheck` stayed 200 without a login; `/` redirected to `/login`; `POST /api/token` got 405 (no password login under `oidc`); `/api/auth/login` with the unreachable issuer redirected to `/login?error=oauth` instead of looping.
- The rendered `dozzle-init` script, run in the pinned busybox image, passed with valid values, failed on a missing, short or non-alphanumeric `DOZZLE_MCP_TOKEN` and on a `CHANGE_ME` client secret, and skipped validation with `DOZZLE_AUTH_PROVIDER=none`.

<!-- dprint-ignore -->
!!! warning "Not yet validated live"
    No live Pocket ID login and no run through Traefik with OIDC have been done yet. The double-login behaviour, the custom claims, server-side reachability of `id.${DOMAINNAME}` and both gates together stay unverified until the checks in [Switchover Order](#switchover-order) pass.

## DCCD Run Records

DCCD runs as a host cron job and Dozzle reads only container logs, so DCCD's run records would not appear in Dozzle. `dozzle-dccd-runs` closes that gap: it runs `tail -n 20 -F /dccd/runs.log`, and its stdout is the run log. The Dozzle UI and the MCP tools (`search_container_logs`, `get_container_logs` on container `dozzle-dccd-runs`) then show which commit each svlnas run applied. The record fields and host-side checks are in the root README under [Checking the Applied Commit](https://github.com/DevSecNinja/truenas-apps/blob/main/README.md#checking-the-applied-commit).

- **Isolation**: the pinned busybox image from `dozzle-init`, UID `3109`, `network_mode: none`, read-only root, `cap_drop: ALL`, 16 MiB memory limit. Its only mount is `../../.dccd` on `/dccd`, read-only; no Docker socket.
- **Health**: `test -r /dccd/runs.log`.
- **Rotation**: DCCD renames `runs.log` to `runs.log.1` at 1000 lines; busybox `tail -F` reopens the new file by name.
- **Duplicates**: after a restart the container replays the last 20 records, so a record can appear twice. The `ts` field identifies the run.
- **svlazext**: Dozzle connects only to svlnas's Docker, so svlazext records stay in its journal and `runs.log`. Adding svlazext to Dozzle (for example with a Dozzle agent) is a separate follow-up.

The trade-off is one extra always-running container of about 1 MiB on svlnas, in exchange for deploy visibility in Dozzle. It needs no new secret, UID or TrueNAS Custom App change; it ships inside the existing dozzle Custom App through `dccd-all` or the normal cron run.

## Upgrade Notes

No special upgrade procedures. Image updates are managed by Renovate.
