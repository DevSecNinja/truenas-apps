# Dozzle

Dozzle is a lightweight, real-time container log viewer with a web-based interface.

## Why

When debugging container issues, tailing logs via `docker logs` on the CLI is slow and cumbersome — especially when you need to compare logs across multiple containers. Dozzle provides an instant, searchable web UI for all container logs without storing anything on disk. It's read-only by design, so there's no risk of it modifying your environment.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/dozzle/compose.yaml)

## Access

| URL                                  | Description                                           |
| ------------------------------------ | ----------------------------------------------------- |
| `https://logs.${DOMAINNAME}`         | Web UI (Traefik forward-auth)                         |
| `https://logs.${DOMAINNAME}/api/mcp` | MCP endpoint for agents (header secret, LAN/VPN only) |

## Architecture

- **Image**: [amir20/dozzle](https://github.com/amir20/dozzle) (scratch-based Go binary)
- **User/Group**: `3109:3109` (`svc-app-dozzle`)
- **Networks**: `dozzle-frontend` (Traefik-facing), `dozzle-backend` (internal — Docker socket proxy)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware on `dozzle-rtr`; a second router, `dozzle-mcp-rtr`, serves the MCP endpoint with a header secret and `chain-no-auth-mobile@file` (see [MCP Server](#mcp-server))

### Services

| Container             | Role                                                                                                                                  |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| `dozzle-init`         | One-shot init: chowns `./data` to `3109:3109`                                                                                         |
| `dozzle`              | Log viewer web UI and read-only MCP server; connects to Docker via socket proxy                                                       |
| `dozzle-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access (`CONTAINERS=1`, `EVENTS=1`, `INFO=1`, `NETWORKS=1`, `ALLOW_LOGS=1`, `POST=0`) |

### Docker Socket Proxy

Dozzle never mounts the Docker socket directly. A dedicated [LinuxServer socket-proxy](https://github.com/linuxserver/docker-socket-proxy) instance provides read-only API access on the internal backend network. This limits the blast radius if Dozzle were compromised.

Dozzle streams container logs through `/containers/{id}/logs`. Since socket-proxy 3.4.3 the proxy denies that path unless `ALLOW_LOGS=1` is set, even with `CONTAINERS=1`, so the proxy enables it. The other `ALLOW_*` options stay off.

The proxy also sets `NETWORKS=1`. Dozzle v11.6.0's network panel calls Docker NetworkInspect (`GET /networks/{name}`), and without the flag the proxy answers 403 (seen for `adguard-backend` and `adguard-frontend`). Upstream's minimal socket-proxy example lists only `CONTAINERS`, `INFO` and `EVENTS`. Access stays read-only because `POST=0` blocks every network change.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `DOZZLE_MCP_PROXY_TOKEN`: header secret for the MCP router (64 random bytes, 128 lowercase hex characters); see [MCP Server](#mcp-server)

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/dozzle` in TrueNAS
2. Create a `svc-app-dozzle` group (GID 3109) and user (UID 3109) on the TrueNAS host
3. Deploy — Dozzle auto-discovers all running containers via the socket proxy
4. Verify log streaming (also after any socket-proxy upgrade):
    - Open `https://logs.${DOMAINNAME}`, pick a running container, and confirm log lines stream.
    - `docker logs dozzle-docker-proxy` shows no `403` responses for `/containers/<id>/logs` requests.

## MCP Server

Dozzle's built-in [MCP server](https://github.com/amir20/dozzle/blob/main/docs/guide/mcp.md) lets agents in the GitHub Copilot app read container logs and stats without shell access to the host or the Docker CLI. `DOZZLE_ENABLE_MCP=true` enables it on the existing `dozzle` container. There is no second instance and no container filter; the owner chose this scope on 2026-12-14. The server uses Streamable HTTP at `/api/mcp` and offers five read-only tools, available since v11.4.2:

<!-- dprint-ignore -->
!!! danger "Owner's desktop client only"
    The token is for the owner's GitHub Copilot app on the desktop. Never configure it for OpenClaw, Hermes, Paperclip or any other automated or shared agent: every caller sees all container logs and labels.

| Tool                    | Purpose                                                    |
| ----------------------- | ---------------------------------------------------------- |
| `get_container_logs`    | Read the logs of a container                               |
| `get_container_stats`   | Read CPU and memory history                                |
| `list_containers`       | List names, images and state; labels with `include_labels` |
| `list_hosts`            | List the Docker hosts Dozzle is connected to               |
| `search_container_logs` | Search container logs                                      |

### How the Gate Works

Dozzle runs without an auth provider here; Forward Auth on `dozzle-rtr` is the only gate. The Copilot app cannot complete Forward Auth, but it can send a custom header on MCP requests. The `dozzle-mcp-rtr` router (priority 110) matches only when all of these hold:

- Host is `logs.${DOMAINNAME}` and the path is exactly `/api/mcp`
- Method is `POST` or `GET`
- `X-Dozzle-Mcp-Token` equals `${DOZZLE_MCP_PROXY_TOKEN}` and is 128 lowercase hex characters

Dozzle's MCP handler is stateless and answers with JSON, so every call is a `POST`. A `GET` only gets `405`, which tells the client the server offers no SSE stream; routing it keeps that answer clean instead of a Forward Auth redirect. `DELETE` ends sessions, which a stateless server never issues, so it is not routed.

The `dozzle-monitor` router on the internal monitoring entrypoint only serves `GET /healthcheck` for Gatus, so nothing on that entrypoint reaches the UI, the API or the MCP endpoint.

After a match, `chain-no-auth-mobile@file` applies the `mobile-ipallowlist` source allowlist (LAN and VPN), strips identity headers, rate limits and sets secure headers. The `dozzle-mcp-strip` middleware then removes `X-Dozzle-Mcp-Token`, so Dozzle never sees the token. Any request without the right token, on another path or with another method falls through to `dozzle-rtr` and Forward Auth.

```mermaid
flowchart LR
    Client["Copilot app"] --> Match{"dozzle-mcp-rtr: token, path and method match?"}
    Match -->|No| FA["dozzle-rtr: Forward Auth"]
    Match -->|Yes| Source{"LAN or VPN source?"}
    Source -->|No| Deny["403"]
    Source -->|Yes| Dozzle["Dozzle /api/mcp, token stripped"]
```

### Why Not `DOZZLE_MCP_TOKEN`

Dozzle's own static token `DOZZLE_MCP_TOKEN` only works with `--auth-provider simple` or `oidc`. Without an auth provider, Dozzle ignores it and `/api/mcp` is open to anything that reaches the container (upstream [amir20/dozzle#5605](https://github.com/amir20/dozzle/pull/5605)). Traefik enforces the token instead:

- The secret is named `DOZZLE_MCP_PROXY_TOKEN` so Dozzle does not read it as its own token.
- The header is a custom one rather than `Authorization: Bearer`, because the repository's outer-gate rule ([#1280](https://github.com/DevSecNinja/truenas-apps/pull/1280)) recognises a header secret only as an exact ``Header(`Name`, `${VAR}`)`` matcher with a SOPS-encrypted `VAR`.

### Fail-Closed Guard

If `DOZZLE_MCP_PROXY_TOKEN` is missing at deploy, the header matcher renders with an empty value:

```text
Header(`X-Dozzle-Mcp-Token`, ``)
```

The ``HeaderRegexp(`X-Dozzle-Mcp-Token`, `^[0-9a-f]{128}$`)`` matcher requires a 128-character value at the same time, which makes the router unmatchable. Every request then goes to Forward Auth. The repository does not use `${VAR:?}` for this because CI renders compose files without `.env`.

### Data Exposure

<!-- dprint-ignore -->
!!! warning "Accepted by the owner on 2026-12-14"
    - Agents can read the logs of every container (each answer capped at 1 MB, default window the last 5 minutes), CPU and memory history, names, images and state.
    - `list_containers` with `include_labels` returns container labels. These include the Karakeep and Dawarich mobile proxy tokens, because their routers interpolate them into labels.
    - Tool output is sent to the model provider behind the Copilot app, so log content leaves the home network.
    - To revoke access, rotate or remove the secret and redeploy (see [Rotate or Revoke](#rotate-or-revoke)).

### Socket Proxy Dependency

The log tools read `/containers/{id}/logs` through `dozzle-docker-proxy`, so they rely on its `ALLOW_LOGS=1` setting (see [Docker Socket Proxy](#docker-socket-proxy)). Without it, `get_container_logs`, `search_container_logs` and the UI log view fail, while `list_containers` and stats still work.

### Startup Warning

Dozzle logs this warning at startup:

```text
"env":"DOZZLE_MCP_PROXY_TOKEN" ... "Unexpected environment variable"
```

The `.env` file is loaded into the container, and the variable name has the `DOZZLE_` prefix. The warning is harmless and expected.

### Owner Setup

Generate the token once, from the repository root on a workstation with the SOPS age key, before merging:

```powershell
Invoke-SopsOp -Mode Generate -File services/dozzle/secret.sops.env -Variable DOZZLE_MCP_PROXY_TOKEN=64
```

This stores 64 random bytes as 128 lowercase hex characters. On other platforms, follow [Generating Random SOPS Secrets](../CONTRIBUTING.md#generating-random-sops-secrets) with `DOZZLE_MCP_PROXY_TOKEN=64`.

To read the value for the client, open the decrypted file in VS Code:

```powershell
Invoke-SopsOp -File services/dozzle/secret.sops.env
```

Copy the `DOZZLE_MCP_PROXY_TOKEN` value, close the file without changes and store the value in the password manager.

### Client Configuration

Add an MCP server entry to the Copilot app's global MCP settings, or to `~/.copilot/mcp-config.json` for the Copilot CLI. Replace `<domain>` with the `DOMAINNAME` value and the header value with the decrypted token:

```json
{
    "mcpServers": {
        "dozzle": {
            "type": "http",
            "url": "https://logs.<domain>/api/mcp",
            "headers": { "X-Dozzle-Mcp-Token": "<DOZZLE_MCP_PROXY_TOKEN value>" },
            "tools": ["*"]
        }
    }
}
```

The client must be on the LAN (`192.168.2.0/24`) or the corporate/VPN range (`192.168.10.0/24`) allowed by `mobile-ipallowlist`. A request with the right token from any other source gets a 403.

### Verification

After deploying with `dccd-app dozzle` on svlnas, set `domain` to the `DOMAINNAME` value and send a request without the header:

```sh
domain='<domain>'
curl -s -o /dev/null -w '%{http_code}\n' -X POST "https://logs.${domain}/api/mcp"
```

The result must be the Forward Auth redirect or 401, never 200. Then check:

1. In the Copilot app, an agent can call `list_containers` and `get_container_logs`.
2. `sudo docker logs dozzle` shows no errors beyond the [startup warning](#startup-warning).

### Rotate or Revoke

1. Replace `DOZZLE_MCP_PROXY_TOKEN`: unset it and generate it again with `Invoke-SopsOp`, or edit it through the [SOPS workflow](../CONTRIBUTING.md#generating-random-sops-secrets).
2. Deploy with `dccd-app dozzle`.
3. Update the header value in every client.

The old token stops working when the deployment takes effect. To disable the MCP server entirely, remove `DOZZLE_ENABLE_MCP` and the `dozzle-mcp-rtr` and `dozzle-mcp-strip` labels from `compose.yaml`, then deploy. Removing only the secret also closes the agent route, because the [guard](#fail-closed-guard) makes the router unmatchable; `/api/mcp` then stays reachable only behind Forward Auth.

### Validation Evidence

Disposable rootless Podman runs on 2026-12-14 (Dozzle v11.5.0, then v11.6.0) used the real `compose.yaml` with a test override: upstream Traefik v3.7.19 with the `https` and `monitoring` entrypoints, the Podman socket, a Forward Auth stub that denies every request, and a marker container.

- No token, a wrong token, an empty header, the token on `/api/version` and `/`, and `PUT` or `DELETE` with the token all got the stub's 403.
- `GET /api/mcp` with the token got Dozzle's 405 (no SSE stream).
- On the monitoring entrypoint, `GET /healthcheck` returned 200, while `/`, `/api/version`, `/api/mcp` and `POST /healthcheck` returned 404.
- With the token, `initialize`, `tools/list` (all five tools), `list_containers`, `get_container_logs` and `search_container_logs` worked.
- The token header and a spoofed `X-Forwarded-User` never reached the backend (checked with a whoami container).
- With an empty secret, requests with an empty header, no header or the old token were all rejected.
- The MCP server is stateless and issues no `Mcp-Session-Id`.

`tests/dozzle/mcp.bats` checks the router rule, middlewares, the monitoring router's scope, the UI router's Forward Auth and the secret's SOPS encryption statically in CI.

## Upgrade Notes

No special upgrade procedures. Image updates are managed by Renovate.
