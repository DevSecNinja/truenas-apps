# OpenClaw

OpenClaw is a self-hosted personal AI assistant and gateway for local and cloud model providers.

## Why

OpenClaw provides a private gateway for AI assistant workflows while keeping state in a TrueNAS-hosted dataset. The default model provider for this deployment is **GitHub Copilot**, authenticated with the interactive device login (no SOPS secret). **Azure OpenAI / Azure AI Foundry** is kept as an optional extra provider, configured as a custom provider in `openclaw.json` (`models.providers.azure-openai`) with `${AZURE_OPENAI_API_KEY}` / `${AZURE_OPENAI_ENDPOINT}` substitution. Local model providers such as Ollama or LM Studio remain reachable via `host.docker.internal`. No GPU passthrough is configured for this stack.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/compose.yaml)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/secret.sops.env)
- [config/](https://github.com/DevSecNinja/truenas-apps/tree/main/services/openclaw/config) (tracked agent and MCP configuration, see [Agent and MCP Configuration as Code](#agent-and-mcp-configuration-as-code))
- [config-check/](https://github.com/DevSecNinja/truenas-apps/tree/main/services/openclaw/config-check) (`check.mjs` pre-start check and `migrate.jq` one-time migration filter)
- [ops-watch/collector/](https://github.com/DevSecNinja/truenas-apps/tree/main/services/openclaw/ops-watch/collector) (`collector.py`, see [ops-watch Collector (Shadow Mode)](#ops-watch-collector-shadow-mode))

## Access

| URL | Description |
| - | - |
| `https://openclaw.${DOMAINNAME}` | Web UI / gateway (Traefik forward-auth with Entra ID or Pocket ID; the forwarded email is the OpenClaw identity) |
| `https://openclaw-mobile.${DOMAINNAME}` | iOS app endpoint (`mobile-ipallowlist` WireGuard and corporate subnets and rate limit, no forward-auth; gateway bootstrap token + device pairing) |

Traefik forward-auth is the access gate on the main hostname. Its provider
chooser lets you sign in with Entra ID or Pocket ID (see
[Traefik Forward Auth](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/README.md)). OpenClaw runs in
[trusted-proxy auth](#trusted-proxy-authentication) mode: it trusts the
`X-Forwarded-User` header that forward-auth sets (the `email` claim, which is
the same for both providers) and no longer uses a shared gateway token. The
iOS app uses a single-use setup-code bootstrap token (10 minute expiry) plus
device pairing approval instead.

<!-- dprint-ignore -->
!!! warning "The mobile hostname skips Entra"
    `openclaw-mobile.${DOMAINNAME}` uses `chain-no-auth-mobile@file`. The
    hostname is restricted by the shared `mobile-ipallowlist` (the WireGuard
    subnet `192.168.2.0/24` and the corporate network `192.168.10.0/24`) and by
    Traefik rate limiting, but it does not require Entra sign-in. Any client in
    those subnets can reach the gateway authentication surface without Entra.
    The host resolves only through the internal Unbound record, and there is no
    public DNS record.

    Traefik preserves real client IPs on `svlnas`. This was verified: a request
    from the phone appeared as `192.168.2.4` in the Traefik access log. Recheck
    this if the network path or proxy setup changes.

## Architecture

- **Image**: [openclaw/openclaw](https://github.com/openclaw/openclaw)
- **User/Group**: `3127:3127` (`svc-app-openclaw`)
    - **Networks**: `openclaw-frontend` (Traefik-facing), `openclaw-home-assistant` (internal, shared only with Home Assistant, see [Home Assistant Access (Read-Only)](#home-assistant-access-read-only)), `api-openclaw` (internal [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) consumer network, `172.30.100.40/29`, shared only with Traefik, see [Karakeep Access (Read-Only)](#karakeep-access-read-only) and [TREK Access (Read-Only)](#trek-access-read-only)). `openclaw-mcp-egress` is used only by `openclaw-mcp-install` to reach the npm registry. `api-ops-watch` (internal, `172.30.100.192/29`) is not a gateway network: only `ops-watch-collector` joins it, see [ops-watch Collector (Shadow Mode)](#ops-watch-collector-shadow-mode)
- **Reverse proxy**: Traefik with `chain-auth-openclaw@file` middleware on the main router (`chain-auth` with an [encoded-characters exemption](../ARCHITECTURE.md#encoded-characters-in-request-paths) for `%2F` in Control UI plugin deep links and `middlewares-openclaw-secure-headers`, whose [Permissions-Policy](../ARCHITECTURE.md#permissions-policy) allows camera and microphone; forward-auth provider chooser: Entra ID or Pocket ID), and the strict `chain-no-auth-mobile@file` (encoded-characters check, `mobile-ipallowlist` for the WireGuard and corporate subnets, rate limit, secure headers) on the `openclaw-mobile-rtr` router for the iOS app

- **State**: `./data` is mounted at `/home/node/.openclaw`
- **Agent and MCP config**: `./config` is mounted read-only at `/opt/openclaw-config`, and `OPENCLAW_INCLUDE_ROOTS=/opt/openclaw-config` lets `openclaw.json` include it. `openclaw-config-check` must pass before the gateway starts. See [Agent and MCP Configuration as Code](#agent-and-mcp-configuration-as-code)
- **Root filesystem**: read-only. Writable scratch space is provided by two tmpfs mounts:
    - `/tmp`, also used for SQLite snapshot staging via `XDG_CACHE_HOME=/tmp/.cache`
    - `/home/node` (owner `3127:3127`, mode `0700`). It is the traversable parent for the `./data` bind mount at `/home/node/.openclaw`, because the image's own `/home/node` is not reachable for UID `3127`. It also holds the ephemeral `~/.config` (legacy auth-profile secret key directory), which is intentionally not persisted because the Copilot token lives in the `./data` store.
- **Init image**: `docker.io/library/busybox:1.38.0`

### Services

| Container | Role |
| - | - |
| `openclaw-init` | One-shot init: chowns the paths in `./data` and `./backups` whose owner is not `3127:3127`, and hands the top `./mcp` directory (non-recursive) to `3127:3127`. Logs one `N paths under /data and /backups had another owner` line instead of every file name; a non-zero count on every deploy means something keeps writing as another user. Keeps `CHOWN` and `DAC_OVERRIDE`, and fails the deploy if the chown fails |
| `openclaw-mcp-install` | One-shot: installs the locked Karakeep MCP server from `./karakeep-mcp` into `./mcp/karakeep` and the locked TREK MCP bridge from `./trek-mcp` into `./mcp/trek` as `3127:3127`. Each install is skipped while its tracked files are unchanged; a failed install fails the deploy and keeps the previous install of that server, and does not stop the other one. See [Karakeep Access (Read-Only)](#karakeep-access-read-only) and [TREK Access (Read-Only)](#trek-access-read-only) |
| `openclaw-config-check` | One-shot, required dependency of the gateway: runs `config-check/check.mjs` with the gateway image as `3127:3127`, without a network and with a read-only root. Checks the `$include` pointers, validates `openclaw.json` and fails on a missing MCP server variable. A failure fails the deploy and the gateway does not start on that config. See [Pre-start config check](#pre-start-config-check) |
| `openclaw` | OpenClaw gateway process with persistent state under `/home/node/.openclaw` |
| `ops-watch-init` | One-shot, `network_mode: none`, keeps `CHOWN`, `FOWNER` and `DAC_OVERRIDE`, mounts only `./ops-watch/data` at `/ops`. Sets `/ops` and `state/` to `3153:3153` mode `0700`, and `report/` to `3153:3127` mode `2750` (setgid) with files `0640`. See [ops-watch Collector (Shadow Mode)](#ops-watch-collector-shadow-mode) |
| `ops-watch-collector` | Scheduler as `3153:3153` (`svc-app-ops-watch`): one run per day with fixed queries against VictoriaLogs and VictoriaMetrics, writing a redacted report to `./ops-watch/data/report`. Only network `api-ops-watch`. See [ops-watch Collector (Shadow Mode)](#ops-watch-collector-shadow-mode) |

### Volumes

| Host path | Container path | Purpose |
| - | - | - |
| `./data` | `/home/node/.openclaw`; `/opt/openclaw-data` (`:ro`) in `openclaw-config-check` | OpenClaw gateway config, conversation history, and workspace data |
| `./config` | `/opt/openclaw-config` (`:ro`) in `openclaw` and `openclaw-config-check` | Tracked agent and MCP configuration, included from `openclaw.json` |
| `./config-check` | `/opt/openclaw-config-check` (`:ro`) in `openclaw-config-check` | Tracked pre-start check (`check.mjs`) and migration filter (`migrate.jq`) |
| `./mcp` | `/opt/openclaw-mcp` (`:ro`) | Locked MCP server installs, written by `openclaw-mcp-install` (mounted read-write at `/mcp` there). Regenerated from the tracked lockfile and gitignored |
| `./ops-watch/collector` | `/app` (`:ro`) in `ops-watch-collector` | Tracked collector code, read on every run |
| `./ops-watch/data` | `/ops` in `ops-watch-init` | Parent of the collector's state and reports, prepared by `ops-watch-init` |
| `./ops-watch/data/report` | `/report` in `ops-watch-collector` | Daily reports (`3153:3127`, setgid `2750`, files `0640`) |
| `./ops-watch/data/state` | `/state` in `ops-watch-collector` | Scheduler heartbeat and last-run date (`3153:3153`, `0700`) |

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

| Variable | Purpose |
| - | - |
| `DOMAINNAME` | Base domain for Traefik routing |
| `AZURE_OPENAI_API_KEY` | Optional. Azure OpenAI / Foundry API key, referenced from `openclaw.json` |
| `AZURE_OPENAI_ENDPOINT` | Optional. Azure OpenAI / Foundry endpoint URL, referenced from `openclaw.json` |
| `COPILOT_GITHUB_TOKEN` | Optional headless Copilot fallback; not set by default |
| `HOME_ASSISTANT_TOKEN` | Optional. Long-lived token of the dedicated non-admin Home Assistant user `openclaw`, referenced from `config/mcp-servers.json5` (`mcp.servers.homeassistant.headers`). Created and stored by `scripts/openclaw-ha-token.sh`, never committed in plaintext. See [Home Assistant Access (Read-Only)](#home-assistant-access-read-only) |
| `KARAKEEP_API_KEY` | Optional. `bookmarks:read`-only Karakeep API key of the owner's account, referenced from `config/mcp-servers.json5` (`mcp.servers.karakeep.env`). Entered with `Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable KARAKEEP_API_KEY`, never committed in plaintext. See [Karakeep Access (Read-Only)](#karakeep-access-read-only) |
| `OPENCLAW_STORAGE_PASSPHRASE` | Encrypts the local backup archives in `./backups`. Generated once with `scripts/generate-sops-secrets.sh` (32 bytes). Losing it makes the archives unreadable, so store a recoverable copy in the password manager. See [Database Backup](#database-backup) |
| `OPS_WATCH_VICTORIA_TOKEN` | Pending owner. 64 lowercase hex characters, the same value as in `services/victoria/secret.sops.env`. Compose interpolates it only into `ops-watch-collector`, which sends it as `X-Ops-Watch-Token` to the Victoria internal-api routers. Unlike the four MCP variables, `openclaw-config-check` does not check it; while it is missing, the collector writes a `disabled` report. See [ops-watch secret](#ops-watch-secret) |
| `TREK_CLIENT_ID` | Optional. Client ID of the TREK OAuth 2.1 machine client limited to read scopes, referenced from `config/mcp-servers.json5` (`mcp.servers.trek.env`). See [TREK Access (Read-Only)](#trek-access-read-only) |
| `TREK_CLIENT_SECRET` | Optional. Client secret of the same read-scopes machine client, referenced from `config/mcp-servers.json5` (`mcp.servers.trek.env`). Entered with `Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable TREK_CLIENT_SECRET`, never committed in plaintext. See [TREK Access (Read-Only)](#trek-access-read-only) |

The four MCP variables (`HOME_ASSISTANT_TOKEN`, `KARAKEEP_API_KEY`,
`TREK_CLIENT_ID` and `TREK_CLIENT_SECRET`) are required once `openclaw.json`
includes `config/mcp-servers.json5`: `openclaw-config-check` fails the deploy
while one of them is missing or empty. See
[Pre-start config check](#pre-start-config-check).

GitHub Copilot needs no secret in `secret.sops.env`. The device login stores its
token in the protected SQLite store under `./data`. OpenClaw ignores the generic
`GH_TOKEN` and `GITHUB_TOKEN` variables, so only `COPILOT_GITHUB_TOKEN` works as
an environment fallback.

<!-- dprint-ignore -->
!!! warning "Copilot token is not encrypted at rest"
    The token in `./data` is protected only by dataset permissions. Treat
    snapshots and backups of the dataset as sensitive. See
    [Backup](../BACKUP.md).

## First-Run Setup

The aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh` on `svlnas`. Run all commands on `svlnas`.
The container name is `openclaw`.

### 1. Provisioning

1. Pull the changes and decrypt the SOPS files with the app-scoped alias:

    ```sh
    dccd-app openclaw
    ```

    Because the `openclaw` TrueNAS Custom App does not exist yet, dccd reports
    that its app config directory is missing and skips deployment. This is
    expected for the first pass.
2. Run the host preparation helper:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh openclaw
    ```

3. In the TrueNAS UI, create a Custom App named `openclaw` with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/openclaw/compose.yaml
    services: {}
    ```

4. Provision the trusted-proxy auth settings offline with the
    [offline provisioning](#offline-provisioning) procedure. The gateway
    binds to the LAN interface and refuses to start without authentication,
    and this deployment has no shared token, so the settings must exist
    before the first start.
5. Run the canonical final deployment:

    ```sh
    dccd-all
    ```

    Confirm that `openclaw-init` completes and that `openclaw` starts.

### 2. GitHub Copilot login (default provider)

The login needs a TTY, hence `-it`:

```sh
sudo docker exec -it openclaw node dist/index.js models auth login --provider github-copilot --method device --set-default
```

1. Open the URL printed by the command.
2. Enter the one-time code with the GitHub account that has Copilot.
3. Optionally pick a specific model. List the options first:

    ```sh
    sudo docker exec openclaw node dist/index.js models list
    sudo docker exec openclaw node dist/index.js models set github-copilot/<model>
    ```

4. Verify that the login survives a restart:

    ```sh
    sudo docker restart openclaw
    sudo docker exec openclaw node dist/index.js models status
    sudo docker exec openclaw node dist/index.js infer model run --prompt "Reply with OK" --json
    ```

    `models status` shows the auth overview and confirms that a profile is
    present. `models list` only shows the model inventory, so it cannot prove
    that the saved credentials work. The last command sends a real request and
    may consume Copilot tokens or premium requests. Only a successful response
    proves that the credentials survived the restart.

Model availability depends on the Copilot plan and organisation policy. The
commands in this section are upstream-derived and untested on this host.

### 3. Control UI configuration (trusted-proxy auth)

The gateway runs with `--bind lan` behind Traefik, so it needs explicit allowed
origins, the proxy IP and the trusted-proxy auth settings. Traefik has the
fixed address `172.30.100.30` on `openclaw-frontend` (pinned in
`services/traefik/compose.yaml` and `services/openclaw/compose.yaml`), which is
the only trusted proxy.

OpenClaw refuses to start on a LAN bind without authentication, and this
deployment sets no shared token. The settings therefore cannot be applied
with `docker exec` after a deploy: the container exits before it is
reachable. Write them offline instead, while the gateway is stopped. With no
running gateway, `config` commands write `openclaw.json` directly.

#### Offline provisioning

Run on `svlnas` after `dccd-app openclaw` has decrypted `.env`. Substitute
`<DOMAINNAME>` with the real base domain, `<EMAIL>` with your email exactly as
the identity provider returns it (the same value for Entra ID and Pocket ID)
and `<email-lowercase>` with its lowercase form (`allowUsers` is an exact,
case-sensitive match, so both spellings are listed):

```sh
cd /mnt/vm-pool/apps/services/openclaw
# Existing deployments only. A fresh install has no container yet.
sudo docker stop openclaw
sudo install -d -o 3127 -g 3127 -m 0700 data
OPENCLAW_IMAGE=$(grep -m1 -o 'ghcr.io/openclaw/openclaw:[^[:space:]]*' compose.yaml)
openclaw_offline() {
    sudo docker run --rm -i --network none --read-only \
        --user 3127:3127 --cap-drop ALL --security-opt no-new-privileges \
        --tmpfs /tmp --tmpfs /home/node:uid=3127,gid=3127,mode=0700 \
        -e HOME=/home/node -e XDG_CACHE_HOME=/tmp/.cache --env-file .env \
        -v "${PWD}/data:/home/node/.openclaw" \
        -v /mnt/vm-pool/apps/services/openclaw/config:/opt/openclaw-config:ro \
        -e OPENCLAW_INCLUDE_ROOTS=/opt/openclaw-config \
        "${OPENCLAW_IMAGE}" node dist/index.js "$@"
}
openclaw_offline config patch --stdin <<'EOF'
{
  gateway: {
    mode: "local",
    controlUi: { allowedOrigins: ["https://openclaw.<DOMAINNAME>"] },
    trustedProxies: ["172.30.100.30"],
    auth: {
      mode: "trusted-proxy",
      token: null,
      trustedProxy: {
        userHeader: "x-forwarded-user",
        requiredHeaders: ["x-forwarded-proto", "x-forwarded-host"],
        allowUsers: ["<EMAIL>", "<email-lowercase>"],
      },
    },
  },
}
EOF
openclaw_offline config get gateway.auth
```

`token: null` removes any shared token persisted in `openclaw.json`, because
OpenClaw also refuses to start in trusted-proxy mode while a token is set.
Leave `deviceAutoApprove` unset (off), so new browsers still need an explicit
`devices approve`. The next deploy starts the gateway with these settings.

<!-- dprint-ignore -->
!!! warning "Existing deployments: migration order"
    The fixed subnet changes the IPAM of the existing `openclaw-frontend`
    network, so Compose must recreate it. Compose only disconnects containers
    from its own project, and Traefik is attached from the `traefik` project,
    so a plain `dccd-app openclaw` cannot remove the network. The new
    `secret.sops.env` no longer has a token, so the gateway cannot start until
    the offline settings exist. If scheduled dccd already redeployed OpenClaw,
    the container has exited; the same steps recover it. Run on `svlnas`:

    1. `dccd-app openclaw` to pull the changes and decrypt `.env`. OpenClaw
        may fail to start at this point; that is expected.
    2. The [offline provisioning](#offline-provisioning) commands above.
    3. The network migration and redeploy:

        ```sh
        sudo docker network disconnect openclaw-frontend traefik
        dccd-app openclaw
        dccd-app traefik
        sudo docker network inspect openclaw-frontend --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}'
        sudo docker inspect traefik --format '{{(index .NetworkSettings.Networks "openclaw-frontend").IPAddress}}'
        ```

    The last two commands must print `172.30.100.24/29` and `172.30.100.30`.
    OpenClaw is unreachable through Traefik from step 1 until the Traefik
    redeploy. Other Traefik routes keep working. A fresh install does not need
    the network migration.

#### Verify the running gateway

1. Confirm that the gateway started with the trusted-proxy settings:

    ```sh
    sudo docker inspect openclaw --format '{{.State.Health.Status}}'
    ```

2. Confirm the effective config and the audit finding:

    ```sh
    sudo docker exec openclaw node dist/index.js config get gateway.auth
    sudo docker exec openclaw node dist/index.js security audit
    ```

    The audit reports a CRITICAL `gateway.trusted_proxy_auth` reminder. That is
    intentional: access control is now delegated to Traefik forward-auth.

<!-- dprint-ignore -->
!!! warning "Confirm the config paths on first run"
    The `gateway.*` config paths come from the upstream documentation and have
    not been verified against this image version. Confirm them with
    `sudo docker exec openclaw node dist/index.js config get gateway` before
    relying on them.

### 4. Open the Control UI and pair the browser

1. Open `https://openclaw.${DOMAINNAME}` and sign in on the forward-auth page
    with Entra ID or Pocket ID. No gateway token is needed. OpenClaw reads your
    identity from the forwarded header.
2. Approve the pending browser device:

    ```sh
    sudo docker exec openclaw node dist/index.js devices list
    sudo docker exec openclaw node dist/index.js devices approve <id>
    ```

3. Complete the onboarding in the Control UI.
4. Sign out of forward-auth, sign in with the other provider, and confirm
    that the same identity is accepted.

#### Trusted-proxy authentication

- **Identity**: forward-auth sets `X-Forwarded-User` from the `email` claim
    (`services/traefik-forward-auth/config/config.yaml`). Entra ID and
    Pocket ID return the same email for the same person, so either provider
    yields one OpenClaw user. Keep Pocket ID sign-ups closed and email changes
    admin-only, because the email is the identity key.
- **Access gate**: `allowUsers` is the authorisation list in OpenClaw. The
    gates in front of it are the Pocket ID OIDC client group restriction and the
    Entra enterprise-app assignment. No extra `?if=` condition is used on the
    middleware: Entra ID has no group claim here (only app roles), so a
    uniform `Group()` condition does not work for both providers.
- **Spoofing**: every shared chain, including `chain-auth-openclaw`, strips
    the identity headers (`middlewares-strip-identity-headers`) before
    forward-auth runs. Forward-auth then sets `X-Forwarded-User` from its
    response. The mobile router (`chain-no-auth-mobile`) and the
    `openclaw-monitor` router strip them too, so a client on any OpenClaw
    route cannot become a proxy user. OpenClaw only accepts the header
    from `172.30.100.30` (`gateway.trustedProxies`) and rejects loopback and
    its own interface addresses.
- **No shared token**: OpenClaw refuses to start in this mode while
    `OPENCLAW_GATEWAY_TOKEN` or `gateway.auth.token` is set, so the variable was
    removed from compose and `secret.sops.env`. A token cannot be used as a
    fallback in this mode.
- **Break-glass rollback** (for example forward-auth is down or the
    identity header is rejected). Run on `svlnas`; this edits the config on the
    host, so it works while the gateway rejects every request:

    ```sh
    sudo cp /mnt/vm-pool/apps/services/openclaw/data/openclaw.json /mnt/vm-pool/apps/services/openclaw/data/openclaw.json.bak
    sudo docker exec openclaw node dist/index.js config set gateway.auth.mode token
    ```

    Then set a temporary token: add `OPENCLAW_GATEWAY_TOKEN` to
    `secret.sops.env` (`scripts/generate-sops-secrets.sh`, see the
    `sops-secrets` skill), expose it in the compose environment, and run
    `dccd-app openclaw`. If `config set` fails because the gateway refuses the
    CLI, restore the previous file from the `.bak` copy and set `"mode": "token"`
    under `gateway.auth` in `openclaw.json` with an editor, then restart.
- **Local CLI**: `docker exec` commands reach the gateway over loopback,
    which trusted-proxy auth rejects. Upstream routes this through the local
    device identity or `gateway.auth.password`. If a command such as
    `devices list` fails with an auth error, set a password
    (`OPENCLAW_GATEWAY_PASSWORD` in `secret.sops.env`) as the internal caller
    credential. This is **unverified** on this host.
- **HTTP headers**: Traefik owns the response security headers
    (`middlewares-openclaw-secure-headers`: HSTS, frame, nosniff, referrer,
    permissions policy and CSP). It is a copy of `middlewares-secure-headers`
    whose Permissions-Policy allows `camera=(self)` and `microphone=(self)`
    for the Control UI's chat camera capture and Talk mode, and whose CSP
    adds `img-src blob:` for the agent avatars (see [Agent profiles](#agent-profiles)). Traefik replaces
    the gateway's own Permissions-Policy
    (`camera=(self), microphone=*, geolocation=*, clipboard-write=*`):
    `geolocation` is denied (location lookup is IP-based), and
    `clipboard-write`, which Traefik does not list, keeps the browser default.
    See [Permissions-Policy](../ARCHITECTURE.md#permissions-policy).
    The gateway has one configurable response header,
    `gateway.http.securityHeaders.strictTransportSecurity`, and upstream says
    to set HSTS at the proxy when the proxy terminates TLS, so it is left unset
    here to avoid a second, different HSTS policy. The gateway's other
    response headers (`X-Content-Type-Options`, `Referrer-Policy`,
    `Permissions-Policy`, and for the Control UI a CSP and `X-Frame-Options`)
    are fixed in code, not configurable. Identity and request headers are
    covered by `userHeader`, `requiredHeaders` and the strip middleware above.

<!-- dprint-ignore -->
!!! warning "iOS app behaviour is unverified"
    The iOS app uses `openclaw-mobile.${DOMAINNAME}`, where the identity header is
    stripped, so it cannot authenticate as a proxy user. Upstream says
    bootstrap and paired-device credentials use their own WebSocket paths, but
    this has not been tested. Test on a real phone (a new pairing and an
    already-paired device) before relying on the removed token, and keep the
    rollback above at hand.

### 5. Optional: iOS app

The OpenClaw iOS app connects directly to the gateway over WebSocket (`wss`).
It cannot complete the Entra forward-auth browser redirect, so it uses the
separate `openclaw-mobile.${DOMAINNAME}` hostname. See [Access](#access) for the
tradeoff.

Prerequisites:

- The phone is connected through WireGuard (subnet `192.168.2.0/24`) or is on
    the corporate network (`192.168.10.0/24`), with AdGuard as its DNS server so `openclaw-mobile.${DOMAINNAME}` resolves. The
    record is internal only.
- The OpenClaw iOS app is installed from the App Store.

1. Set the public origin and the device-pair URL. Substitute `<DOMAINNAME>` with
    the real base domain, then restart and generate the setup code:

    ```sh
    sudo docker exec openclaw node dist/index.js config set --batch-json '[{"path":"gateway.publicOrigin","value":"https://openclaw-mobile.<DOMAINNAME>"},{"path":"plugins.entries.device-pair.config.publicUrl","value":"wss://openclaw-mobile.<DOMAINNAME>"}]'
    sudo docker restart openclaw
    sudo docker exec openclaw node dist/index.js qr --json
    ```

    Without these settings, `openclaw qr` fails with
    "Gateway is only bound to loopback". The bind in the config is loopback. The
    `--bind lan` flag is only on the command line, so the config does not
    reflect it.
2. In the `qr --json` output, check that:
    - `urlSource` is `plugins.entries.device-pair.config.publicUrl`
    - `gatewayUrl` is `wss://openclaw-mobile.<DOMAINNAME>`
3. In the iOS app, open **Settings > Gateway** and either scan the QR code or
    paste the setup code. For the ASCII QR code, run:

    ```sh
    sudo docker exec openclaw node dist/index.js qr
    ```

4. If the device is still pending, approve it:

    ```sh
    sudo docker exec openclaw node dist/index.js devices list
    sudo docker exec openclaw node dist/index.js devices approve <requestId>
    ```

The setup code is single-use and expires after 10 minutes. Generate a new one
if it expires. Because the connection uses `wss`, the app gets Full access
rather than Limited access.

<!-- dprint-ignore -->
!!! note "Allowlist ranges and reuse"
    `mobile-ipallowlist` in `services/traefik/config/rules/middlewares.yml` is
    the single place to add more LAN or VPN subnets. It currently allows the
    WireGuard subnet `192.168.2.0/24` and the corporate network
    `192.168.10.0/24`. Other mobile endpoints that cannot
    complete Entra forward-auth reuse it by setting their router middleware to
    `chain-no-auth-mobile@file`. Traefik hot-reloads the rules through the file
    provider, so editing them needs no Traefik redeploy. `dccd-app openclaw`
    recreates the `openclaw` container to pick up the router label.

<!-- dprint-ignore -->
!!! warning "Confirm the config paths on first run"
    The `gateway.publicOrigin` and `plugins.entries.device-pair.config.publicUrl`
    paths were derived from the upstream source and documentation. They have
    not been verified on `svlnas`. Confirm them with
    `sudo docker exec openclaw node dist/index.js config get gateway` and
    `sudo docker exec openclaw node dist/index.js config get plugins.entries.device-pair`.

### 6. Optional: Azure OpenAI / Foundry

Add a `models.providers.azure-openai` entry to `./data/openclaw.json` that
references `${AZURE_OPENAI_API_KEY}` and `${AZURE_OPENAI_ENDPOINT}`, populate
both variables in `secret.sops.env`, then redeploy. Follow the upstream custom
provider schema for the remaining fields.

### 7. Optional: GitHub Copilot memory search embeddings

Memory search needs an embedding provider. Without `memory.search.provider`
(or with `auto`), embeddings default to OpenAI, and this deployment has no
OpenAI key. Set the provider to `github-copilot` to reuse the GitHub token from
the device login in [step 2](#2-github-copilot-login-default-provider). No extra
key is needed, and `COPILOT_GITHUB_TOKEN` is not required here.

<!-- dprint-ignore -->
!!! warning "Data handling"
    Embeddings send the text of memory files and indexed sessions to the GitHub
    Copilot embeddings endpoint. This is a data-handling choice. Only enable it
    if sending that content to GitHub Copilot is acceptable.

1. Set the provider and restart. `config set` routes through the running
    gateway, but restart anyway to be safe:

    ```sh
    sudo docker exec openclaw node dist/index.js config set memory.search.provider github-copilot
    sudo docker restart openclaw
    ```

2. Wait for the gateway to be ready. After `docker restart openclaw` the
    gateway runs startup SQLite maintenance. CLI commands can fail for a short
    while with `StateDatabaseAccessError` ("OpenClaw state ... is undergoing
    offline maintenance by sqlite-maintenance process"). This is transient, so
    wait and retry. This loop returns when the CLI works again:

    ```sh
    until sudo docker exec openclaw node dist/index.js config get memory.search.provider >/dev/null 2>&1; do sleep 10; done; echo ready
    ```

    To inspect the gateway, run `sudo docker logs --tail 20 openclaw`.
3. Confirm the setting:

    ```sh
    sudo docker exec openclaw node dist/index.js config get memory.search
    ```

4. Rebuild the memory index. Switching `memory.search.provider` or
    `memory.search.model` (for example from keyword-only `fts-only`) makes the
    existing index incompatible. Until it is rebuilt, `memory search --json`
    returns `"results": []` with `"stale": true` and a warning like "Memory
    index is stale: index was built for model fts-only, expected
    text-embedding-3-small". Treat an empty result as authoritative only when
    `stale` is absent.

    Upstream, `memory index` and `memory status --index` refuse to run while
    the gateway owns the state directory. Only `memory search` routes through
    the running gateway. The Control UI offers only a readiness test (**Memory >
    Overview > Test**) and no reindex. The rebuild therefore runs in a one-off
    container with the same image and hardening as the compose service, while
    the gateway is stopped:

    ```sh
    sudo docker stop openclaw
    sudo docker run --rm --user 3127:3127 --read-only --cap-drop ALL --security-opt no-new-privileges=true --memory 2g --pids-limit 100 --tmpfs /tmp --tmpfs /home/node:uid=3127,gid=3127,mode=0700 -e HOME=/home/node -e XDG_CACHE_HOME=/tmp/.cache -v /mnt/vm-pool/apps/services/openclaw/data:/home/node/.openclaw -v /mnt/vm-pool/apps/services/openclaw/config:/opt/openclaw-config:ro -e OPENCLAW_INCLUDE_ROOTS=/opt/openclaw-config "$(sudo docker inspect --format '{{.Config.Image}}' openclaw)" node dist/index.js memory index --force --agent main --verbose
    sudo docker start openclaw
    ```

    - The image reference is read from the stopped container, so it always
        matches the deployed digest.
    - The bind mount and tmpfs mounts mirror `compose.yaml`. The `/home/node`
        tmpfs is required, see the
        [`EACCES` troubleshooting entry](#eacces-on-openclawjson-or-chown-data-permission-denied).
        The read-only `./config` mount and `OPENCLAW_INCLUDE_ROOTS` let the
        one-off container load the included agent and MCP config, see
        [Agent and MCP Configuration as Code](#agent-and-mcp-configuration-as-code).
    - Success is exit code `0` and verbose output that names provider
        `github-copilot`. The `Model:` line shows the provider-level label
        `github-copilot`, not the `text-embedding-3-small` name, so confirm the
        result with `memory search` in the next step.
    - A full rebuild builds a replacement database and publishes it
        atomically. A failed rebuild keeps the old index, and searches keep
        reading the old index until then.
    - Never delete `openclaw-agent.sqlite` to reset the index.

    Do not run the rebuild while a dccd deployment may be pending. A deploy can
    restart the gateway, and the one-off container refuses to run if a gateway
    owns the state directory.

5. Verify that a search works. `memory search` routes through the running
    gateway, so it works while the gateway is up:

    ```sh
    sudo docker exec openclaw node dist/index.js memory search "OpenClaw" --json
    ```

    A result without a provider error and without a `stale` field confirms
    that embeddings work. In the Control UI, **Memory > Overview > Test** also
    checks embedding readiness.
6. Optional: override the auto-discovered embedding model. Changing the model
    makes the index stale again, so repeat the rebuild in step 4 afterwards:

    ```sh
    sudo docker exec openclaw node dist/index.js config set memory.search.model text-embedding-3-small
    sudo docker restart openclaw
    ```

<!-- dprint-ignore -->
!!! note "Cost and usage"
    The rebuild sends every indexed chunk (memory files and indexed sessions,
    400-token chunks) to the Copilot `/embeddings` endpoint once. Upstream docs
    state no price or quota for Copilot embeddings, and the CLI itself warns
    "Rebuilding may call the configured embedding provider and can incur
    provider cost". Treat it as usage against the Copilot subscription. Later
    syncs embed only changed chunks, and the embedding cache reuses vectors for
    unchanged chunks with the same provider, model and chunk hash, so the full
    cost is mostly one time. Provider rate limits are retried up to five
    attempts per embedding operation. Permanent quota errors stop the rebuild
    without replacing the index.

How it works: OpenClaw resolves the GitHub token, validates Copilot access, and
queries the Copilot `/models` endpoint (10 second deadline) to discover
embedding models. It prefers `text-embedding-3-small`, then
`text-embedding-3-large`, then `text-embedding-ada-002`, and sends requests to
the Copilot `/embeddings` endpoint. Model availability depends on the GitHub
plan. If discovery fails or no embedding model is available, OpenClaw reports an
error instead of silently choosing another provider. It uses
`memory.search.fallback` only when that is explicitly configured, and this
repository does not set it.

To roll back to keyword-only search, set the provider to `none` and restart:

```sh
sudo docker exec openclaw node dist/index.js config set memory.search.provider none
sudo docker restart openclaw
```

<!-- dprint-ignore -->
!!! note "Backup and rebuild"
    The embeddings index and cache are derived data stored in the existing
    SQLite stores under `./data`, so they fall under the snapshot-only backup
    exception in [Database Backup](#database-backup). Rebuild the index with
    the one-off container in step 4 above, while the gateway is stopped.
    `memory status --deep`, `memory index` and `memory reset` refuse to run
    while the gateway owns the state directory. Never delete
    `openclaw-agent.sqlite` to reset the index.

The commands in this section are upstream-derived. `config set`, `memory search`
and the one-off rebuild were run on `svlnas` and worked. For example, the
rebuild printed `Provider: github-copilot`, `Model: github-copilot` and
`Memory index updated (main): 6 files indexed`.

### 8. Verify

- `sudo docker ps` shows `openclaw` as `healthy`
- The Gatus and Homepage entries for OpenClaw appear
- The Copilot login survives a restart: the `infer model run` request from
    step 2.4 returns a successful response
- If the iOS app is set up, `qr --json` reports `gatewayUrl` as
    `wss://openclaw-mobile.<DOMAINNAME>` (step 5.2) and the app shows the
    gateway as connected
- If memory search embeddings are enabled, `memory search` returns results
    without a provider error and without a `stale` field after the rebuild
    (step 7)
- Take a dataset snapshot of `vm-pool/apps/services/openclaw` once the setup is
    complete

## Agent and MCP Configuration as Code

The agents' tool policies, the global isolation settings and the MCP servers
of the [Home Assistant](#home-assistant-access-read-only),
[Karakeep](#karakeep-access-read-only) and [TREK](#trek-access-read-only)
integrations are tracked in `services/openclaw/config/`. `openclaw.json`
includes them with OpenClaw's `$include` directive, so a pull request is the
way to change them.

<!-- dprint-ignore -->
!!! warning "Validated with synthetic data only"
    The includes, the write refusals and the pre-start check were tested with
    the pinned OpenClaw 2026.12.10 on rootless podman with synthetic data (see
    [Config as code validation](#config-as-code-validation)). They have not
    been run on `svlnas`, against the real `openclaw.json`, or through the
    Control UI.

### Include design

```mermaid
flowchart LR
    REPO["services/openclaw/config"] -->|"read-only mount"| ROOT["/opt/openclaw-config"]
    JSON["./data/openclaw.json"] -->|"$include pointers"| ROOT
    JSON --> CHK["openclaw-config-check"]
    CHK -->|"exit 0 required"| GW["openclaw gateway"]
    JSON -->|"load"| GW
```

- **Tracked files**: JSON5 files under `services/openclaw/config/`, one per managed path. Secrets appear only as `${VAR}` references, resolved by OpenClaw from the gateway environment.
- **Include root**: the gateway mounts `./config` read-only at `/opt/openclaw-config` and sets `OPENCLAW_INCLUDE_ROOTS=/opt/openclaw-config`. The include root lets `openclaw.json` include files outside OpenClaw's config directory, and OpenClaw never writes to those files.
- **Pointers**: at each managed path `openclaw.json` holds only `{ "$include": "/opt/openclaw-config/<file>" }`, and `agents.ownership` is `"explicit"`. Everything else stays in `openclaw.json` as OpenClaw wrote it: `bindings`, `gateway.*`, channels, models, `agents.defaults.model`, and the `main` agent's identity, description, `recommendedPrompts`, workspace and `agentDir`. The `home-assistant`, `karakeep` and `trek` agents are tracked as a whole, see [Agent profiles](#agent-profiles).
- **Recreate on change**: the gateway label `config.watch=config,config-check,karakeep-mcp,trek-mcp` makes `dccd.sh` hash these paths into `config.sha256`, so a merged change to a tracked file recreates the gateway, which then loads the new includes.
- **Gate**: `openclaw-config-check` is a required `service_completed_successfully` dependency of the gateway, see [Pre-start config check](#pre-start-config-check).

### Managed paths

| Path in `openclaw.json` | Tracked file | Content |
| - | - | - |
| `mcp.servers` | `config/mcp-servers.json5` | The `homeassistant`, `karakeep` and `trek` MCP servers with their tool filters; secrets as `${VAR}` references |
| `tools.agentToAgent` | `config/policy/agent-to-agent.json5` | `{ enabled: false }` |
| `tools.sessions` | `config/policy/sessions.json5` | `{ visibility: "self" }` |
| `agents.defaults.systemAgent` | `config/policy/system-agent.json5` | `{ agentId: "main" }` |
| `agents.entries.main.tools` | `config/agents/main-tools.json5` | Deny list: `homeassistant__*`, `karakeep__*`, `trek__*`, `group:runtime`, `group:fs`, `group:automation`, `gateway`, `secrets`, `terminal` |
| `agents.entries.home-assistant` | `config/agents/home-assistant.json5` | The whole `home-assistant` agent: workspace, `agentDir`, the [profile](#agent-profiles) and `tools` as a nested include of the unchanged `home-assistant-tools.json5` |
| `agents.entries.karakeep` | `config/agents/karakeep.json5` | The whole `karakeep` agent: no workspace or `agentDir` (OpenClaw's default paths, as before), the [profile](#agent-profiles) and `tools` as a nested include of the unchanged `karakeep-tools.json5` |
| `agents.entries.trek` | `config/agents/trek.json5` | The whole `trek` agent: workspace, `agentDir`, the [profile](#agent-profiles), the seven `trek__*` tools as allow list and a deny list of the same groups plus `homeassistant__*` and `karakeep__*` ([MCP servers per agent](#mcp-servers-per-agent)) |

The tool policies of the `home-assistant` and `karakeep` agents are nested
includes: the agent file includes them with a relative path such as
`tools: { $include: "./home-assistant-tools.json5" }`, which resolves next to
the agent file. They are not pointers in `openclaw.json`.

| Included from | Tracked file | Content |
| - | - | - |
| `config/agents/home-assistant.json5` | `config/agents/home-assistant-tools.json5` | Allow the two Home Assistant read tools; deny the web, ui, runtime, fs, automation, nodes, sessions, messaging and media groups, the `Hass*` tools, and the other integrations' `karakeep__*` and `trek__*` |
| `config/agents/karakeep.json5` | `config/agents/karakeep-tools.json5` | Allow `karakeep__search-bookmarks` and `karakeep__get-bookmark`; deny the same groups and the other integrations' `homeassistant__*` and `trek__*` |

`agents.ownership` is a string and cannot be included. The migration sets it
to `"explicit"`, and the pre-start check enforces that value.

### MCP servers per agent

Before each agent turn, OpenClaw 2026.12.10 starts every MCP server in
`mcp.servers` for that session and waits for it to initialize, up to its
default MCP connect timeout of 30 s. It skips only a server whose tools the
agent denies with a `<server>__*` glob in `tools.deny`. An allow list does not
prevent the start; it only filters the tools afterwards (source-derived,
`loadSessionMcpConfig` and `createMcpServerToolDenyMatcher`).

`main` already denied all three servers. The integration agents only
allow-listed their own tools, so every new chat of each of them started all
three servers and waited for the slowest. A Karakeep question took about 35 s
while the Karakeep API answered in 182 ms, see
[A chat waits about 30 s before the first answer](#a-chat-waits-about-30-s-before-the-first-answer).
Each integration agent now also denies the other two servers. The allow lists
are unchanged, and the newly denied tools were never allowed.

| Agent | Deny list in | MCP server started per turn |
| - | - | - |
| `main` | `config/agents/main-tools.json5` | None |
| `home-assistant` | `config/agents/home-assistant-tools.json5` | `homeassistant` |
| `karakeep` | `config/agents/karakeep-tools.json5` | `karakeep` |
| `trek` | `config/agents/trek.json5` | `trek` |

A new MCP server must be denied as `<server>__*` in
`config/agents/main-tools.json5` and in the deny list of every integration
agent other than its own; otherwise every turn of those agents starts it.
`tests/openclaw/config-as-code.bats` checks that every integration agent
denies every other server in `config/mcp-servers.json5` as `<server>__*`, and
not its own. The [validation](#config-as-code-validation) has the before and
after measurement.

### Agent profiles

The `home-assistant`, `karakeep` and `trek` agents take their name,
description, starter prompts and avatar setting from their tracked agent file.
A profile changes presentation only; the tool policies are unchanged.

| Agent | Name | Theme | Description | Starter prompts | Avatar (fallback emoji) |
| - | - | - | - | - | - |
| `home-assistant` | `Home Assistant` | `calm, precise, read-only` | `Read-only home insights` | `Give me a current overview of my home`, `Which exposed sensors are unavailable?`, `Are any lights still on right now?` | `config/avatars/home-assistant.png`, the bundled frontend logo (house) |
| `karakeep` | `Karakeep` | `concise, helpful, read-only` | `Read-only search of your saved bookmarks` | `Show my most recently saved bookmarks`, `What did I save this week?`, `Find my bookmarks about home automation` | `config/avatars/karakeep.svg`, the colour-scheme aware favicon (bookmark) |
| `trek` | `TREK` | `organised, punctual, read-only` | `Read-only trips and flights` | `What are my upcoming trips?`, `When do I need to leave for my next flight?`, `What is the status of my next flight?` | `config/avatars/trek.svg` (airplane) |

Supported fields in OpenClaw 2026.12.10 (from `openclaw config schema`):

- `identity.name`: the display name, at most 50 characters.
- `identity.theme`: persona metadata, not a UI colour.
- `identity.emoji`: the fallback when the avatar cannot be shown.
- `identity.avatar`: a workspace-relative path, an http(s) URL or a data URI.
- `description` (entry level): shown on the chat welcome screen.
- `recommendedPrompts` (entry level): up to three, each at most 128 code points. The Control UI shows them on the chat welcome screen only while the agent has no other recent sessions; otherwise it lists up to five of that agent's recent sessions in their place. Archive or delete old chats to see the prompts again.

All three logos are bundled: each `identity.avatar` is the file under
`config/avatars/` as a `data:<mime>;base64,` URI:

- **Local file, rejected**: the path must resolve (realpath) inside the agent's workspace in the OpenClaw-owned `./data`. A file in the read-only include root `/opt/openclaw-config` is refused with `outside_workspace`.
- **Third-party URL, rejected**: browsers would fetch the logo at runtime.
- **Data URI, chosen**: the logo stays in the tracked repository, and nothing is fetched at runtime.

The Home Assistant logo file comes from the Home Assistant frontend, licensed
Apache-2.0; the licence text is bundled next to it as
`config/avatars/LICENSE.home-assistant-frontend.txt`. The logo itself is a trademark of the Open Home Foundation: the
[logo notice](https://github.com/home-assistant/assets/blob/8d4090f492d60841a0db4b3b26585184b29333ba/logo/README.md)
says it "is not available for commercial use without express written
permission". This repository uses it for personal, non-commercial use only.
The house emoji remains the fallback when the avatar cannot be shown. The
earlier design read the logo from the owner-placed workspace file
`./data/workspace-ha/avatars/home-assistant.png`; that file is now unused and
may stay or be deleted.

The gateway serves the avatar to the Control UI at the same-origin route
`GET /avatar/<agentId>`, which needs Control UI read auth (401 without). A PNG
is re-encoded to a 128 px PNG thumbnail; an SVG is served as is
(`image/svg+xml`). The Control UI fetches that route and shows the image as a
`blob:` URL, so the Traefik CSP for OpenClaw (`middlewares-openclaw-secure-headers`)
has `img-src 'self' data: blob: https:`. Without `blob:` the browser blocks
the image and the picker falls back to the emoji. An agent without an avatar,
such as `main`, returns 404.

Logo provenance, pinned to commit SHAs and checked on 2026-12-28:

| File | Source | Format | sha256 | Licence |
| - | - | - | - | - |
| `config/avatars/home-assistant.png` | `https://raw.githubusercontent.com/home-assistant/frontend/f1f84dc71dc7c48007d7dda23eb4cc6f67f75eac/public/static/icons/favicon-192x192.png` | 192x192 PNG | `543f7c9d823e3899723a0a4aab472ab18e64436a2ba150e980be6995c7ae4d12` | Apache-2.0 (file, text in `config/avatars/LICENSE.home-assistant-frontend.txt`); Open Home Foundation trademark, personal non-commercial use |
| `config/avatars/karakeep.svg` | `https://raw.githubusercontent.com/karakeep-app/karakeep/7fb406c24d0febae30c328a0049f33084ceb3804/apps/web/public/favicon.svg` | SVG | `746aa07dbd3a4bbc6d5c2d7f6ee74cee71e12172503702ed8816527dc74cac83` | AGPL-3.0 (text in `config/avatars/LICENSE.karakeep.txt`) |
| `config/avatars/trek.svg` | `https://raw.githubusercontent.com/mauriceboe/TREK/3b5ff5b8261f376fbd7ac2bf0e0c8b3c1217338b/client/public/icons/icon.svg` | SVG | `0d65f15269f844d1608bdb31e016211b6f5c42cea775df995611b43fcdc2c714` | AGPL-3.0 (text in `config/avatars/LICENSE.trek.txt`) |

Each `LICENSE.*.txt` is the upstream licence file, byte-identical, from the same pinned commit as the logo (`LICENSE.md` of home-assistant/frontend, `LICENSE` of karakeep-app/karakeep and mauriceboe/TREK). The repository's own MIT licence does not cover these files. `tests/openclaw/config-as-code.bats` checks that every bundled logo has its licence file.

- **Home Assistant**: from [home-assistant/frontend](https://github.com/home-assistant/frontend), licensed Apache-2.0. The 192 px favicon of the frontend. The logo is an Open Home Foundation trademark, used for personal, non-commercial use only (see above).
- **Karakeep**: from [karakeep-app/karakeep](https://github.com/karakeep-app/karakeep), licensed AGPL-3.0. The web favicon, byte-identical to upstream, is the Karakeep glyph without a tile. A `prefers-color-scheme` media query in the SVG makes it white in dark mode and black in light mode, following the browser or operating system colour scheme, not a separate OpenClaw theme setting. Chosen on 2026-12-28 at the owner's request: "Lets use the non-black logo for karakeep as I often use dark mode." It is the only official variant legible in both modes. Rejected: `apps/web/app/apple-icon.png` (white glyph on a black tile, the previous avatar) and `apps/browser-extension/public/logo-128-darkmode.png` (white glyph on transparent, invisible on a light theme).
- **TREK**: from [mauriceboe/TREK](https://github.com/mauriceboe/TREK), licensed AGPL-3.0. The app icon, a white glyph on a dark slate tile.

To refresh a bundled logo (all three agents the same way):

1. Replace the file under `config/avatars/` with the new logo from a URL pinned to a commit, and update the provenance table above.
2. From the repository root, print the new data URI and paste it into `identity.avatar` of the agent file. Use the prefix `data:image/svg+xml;base64,` for the SVGs (`karakeep.svg`, `trek.svg`) and `data:image/png;base64,` for the PNG (`home-assistant.png`):

    ```sh
    printf 'data:image/svg+xml;base64,%s\n' "$(base64 -w0 services/openclaw/config/avatars/karakeep.svg)"
    printf 'data:image/png;base64,%s\n' "$(base64 -w0 services/openclaw/config/avatars/home-assistant.png)"
    ```

3. Open a pull request. `tests/openclaw/config-as-code.bats` fails if the data URI of any of the three agents and its file differ, and if `karakeep.svg` loses its dark-mode rule with a white fill.

Owner steps after this change (or any later logo update): the
`home-assistant` and `karakeep` entries on `svlnas` are already whole-agent
includes, so only a deploy is needed, with no migration rerun. After the
merge, run the deploy below or wait for the next scheduled DCCD. The
`config.watch` hash recreates the gateway, which loads the new files. Then
hard-reload the Control UI.

```sh
dccd-app openclaw
```

### Why includes, not a merge

Chosen: `$include` with an external, read-only include root. A deploy-time
merge of the tracked files into `openclaw.json` was rejected.

- The repository files are authoritative at runtime. The gateway reads them on every load, and `openclaw.json` holds no copy that can drift.
- OpenClaw refuses every write to an included path instead of flattening it into `openclaw.json`, so a CLI or Control UI change cannot silently override the repository (see [Write behaviour](#write-behaviour)).
- A merge script would rewrite `openclaw.json`, a file OpenClaw owns, while the gateway may be running. OpenClaw watches that file and keeps last-known-good copies of it.

Variant rejected: a read-only bind mount of the tracked files inside `./data`.
The includes work there too, but a write to an included path then fails with a
misleading `EROFS` message that asks to fix the file's ownership.

### Write behaviour

| Write | Result |
| - | - |
| A path inside an include, for example `agents.entries.trek`, `mcp.servers.trek`, `agents.entries.main.tools.deny` or `tools.agentToAgent` | Refused: "Config mutation cannot update external $include target /opt/openclaw-config/agents/trek.json5; edit the included file directly or move it under the config directory." `openclaw.json` stays byte-identical. Through the running gateway (`config.patch`) the same refusal returns as `UNAVAILABLE` |
| Any change to `agents.entries`, also to a root-owned field (validated with the `home-assistant` description under the first migration's tools-only pointer), and `agents add` | Refused: "Config write would flatten $include-owned config at agents; edit that include file directly or remove the $include first." The file is unchanged; `agents add` leaves an empty workspace directory behind |
| Other paths, for example `agents.defaults.model.primary`, `session.dmScope` or `gateway.mode` | Applied, and the `$include` pointers are kept |
| `doctor --fix --non-interactive` | Runs and keeps the includes |

New agents and changes to existing agents therefore go through the
repository. Agent edits in the Control UI write `agents.entries` too and are
expected to be refused in the same way (not tested through the Control UI).
`scripts/openclaw-ha-agent-profile.sh` writes no config and only edits the
Home Assistant workspace files, see
[Config as code limits](#config-as-code-limits).

### Pre-start config check

`openclaw-config-check` runs `config-check/check.mjs` before Compose starts the
gateway:

- **Container**: the gateway image, user `3127:3127`, `network_mode: none`, read-only root with a `/tmp` tmpfs, the same `.env`, `HOME=/tmp/openclaw-check` and `OPENCLAW_INCLUDE_ROOTS=/opt/openclaw-config`. It mounts `./data` at `/opt/openclaw-data`, `./config` and `./config-check`, all read-only.
- **Scratch copy**: it copies only `openclaw.json` into a scratch HOME on `/tmp`. The running gateway owns `./data`, and OpenClaw refuses a second process there ("GatewayLockNamespaceError ... Run this command inside the Gateway container").
- **Before the migration, fail closed**: while `openclaw.json` has no `$include` into `/opt/openclaw-config`, the tracked deny lists are not in force. The check then reads the `${VAR}` names from `config/mcp-servers.json5` (`HOME_ASSISTANT_TOKEN`, `KARAKEEP_API_KEY`, `TREK_CLIENT_ID`, `TREK_CLIENT_SECRET`) and fails if any of them is set and not empty, so the gateway never starts with MCP credentials but without the tracked policy. It prints the variable names, never their values. Only a host without any MCP secret passes, with a warning.
- **Pointers**: each of the 8 managed paths must be exactly `{ "$include": "/opt/openclaw-config/<file>" }`. Once any pointer is present, the baseline pointers (`mcp.servers`, `tools.agentToAgent`, `tools.sessions`, `agents.defaults.systemAgent`, `agents.entries.main.tools`) and the pointer of every existing tracked agent are required, and `agents.ownership` must be `"explicit"`. An existing `home-assistant` or `karakeep` entry that still has the first migration's tools-only pointer (`tools` is `{ "$include": "/opt/openclaw-config/agents/<agent>-tools.json5" }`) passes with a warning, because the tracked tool policy is still enforced; any other form of an existing entry fails with `agents.entries.<agent> must be exactly { "$include": ... }`. Only a tracked agent that does not exist yet may wait for the next migration run.
- **JSON5**: `openclaw.json` is parsed with the JSON5 parser of the image, as OpenClaw does.
- **Validation**: `openclaw config validate --json` must report a valid config.
- **MCP variables**: a missing or empty `${VAR}` of an MCP server fails the check. OpenClaw 2026.12.10 only warns about it ("Missing env var ... feature using this value will be unavailable") and starts without that server.

| `openclaw.json` state | Result |
| - | - |
| No `$include` into `/opt/openclaw-config` at all (not migrated yet), and a variable of `config/mcp-servers.json5` is set | Fails with `openclaw-config-check: FAILED, Compose will not start the gateway` and `openclaw.json does not include the tracked agent and MCP config yet, but MCP secrets are set (<names>); the gateway stays stopped until the one-time migration (README)` |
| Not migrated yet, and no variable of `config/mcp-servers.json5` is set | Passes with `openclaw-config-check: WARNING: openclaw.json does not include the tracked agent and MCP config yet and no MCP secret is set; run the one-time migration (README) before adding MCP secrets` and `openclaw-config-check: OK (0 of 8 managed includes, config valid)` |
| Migrated, and only a tracked agent that does not exist yet lacks its pointer | Passes with `openclaw-config-check: WARNING: not wired in yet, rerun the migration (README): <paths>` |
| Migrated, with the first migration's tools-only pointers for `home-assistant` and `karakeep` (before the [agent profiles rerun](#rerun-after-the-agent-profiles-change)) | Passes with `openclaw-config-check: WARNING: only the tools are included, rerun the migration (README) to apply the tracked agent profile: agents.entries.home-assistant, agents.entries.karakeep` and `openclaw-config-check: OK (6 of 8 managed includes, config valid)` |
| A baseline pointer is missing, an existing tracked agent has neither its pointer nor the tools-only pointer, or a managed path is set without its exact pointer (partial migration, a non-canonical form such as an array, or edited back by hand) | Fails with `openclaw-config-check: FAILED, Compose will not start the gateway` and one line per path |
| All 8 pointers and `agents.ownership` `"explicit"` | Passes with `openclaw-config-check: OK (8 of 8 managed includes, config valid)` |
| Invalid config or a missing MCP variable, in any of the states above | Fails |

Read the result with `sudo docker logs openclaw-config-check`. A failed check
fails the deploy (Docker Compose 5.8.1):

- **Gateway definition unchanged**: the running gateway is left alone.
- **Gateway definition changed** (new image or `config.sha256`): Compose has already replaced the container, and the new one is not started (it stays `created`). After an image bump or a tracked config change the gateway is therefore down until the cause is fixed. Without the check, the gateway would have crash-looped or started without the integration in the same situation.

The check is a startup gate, not the policy review. OpenClaw watches the
included files, so a merged change that DCCD pulls (also during a deployment
of another app) can reach the running gateway by hot reload before the next
OpenClaw deploy runs the check. OpenClaw rejects an invalid edit and keeps the
last good runtime ("Invalid edits leave the last good runtime active", hot
reload docs). The policy content itself (the `main` deny list, the allow lists
against the tool filters, the `${VAR}` references) is enforced by
`tests/openclaw/config-as-code.bats` in CI before the merge, and the pointers
live in `openclaw.json`, which a pull does not change. Turning hot reload off
(`gateway.reload.mode`) would close the window but also defer every Control UI
change to a restart, so it is not set.

### One-time migration

The migration replaces the managed paths in the live `openclaw.json` with the
pointers, using `config-check/migrate.jq`. The filter changes only the 8
managed paths and `agents.ownership`, and is idempotent. Run all steps on
`svlnas` with the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh` sourced.
The live config has the `home-assistant` and `karakeep` agents and servers but
no `trek` agent or server; the migration adds both. `TREK_CLIENT_ID` and
`TREK_CLIENT_SECRET` are already deployed.

Until the migration has run, every OpenClaw deploy fails on purpose. The
deployed `.env` holds the MCP secrets, and the
[pre-start config check](#pre-start-config-check) refuses to start a gateway
with those secrets while `openclaw.json` lacks the pointers to the tracked deny
lists. The first deploy after the merge recreates the gateway, so OpenClaw is
down from step 2 until the deploy in step 4. In that window DCCD reports the
`openclaw` deploy as failed and Gatus shows OpenClaw red.

1. Before merging, pause scheduled DCCD, so a scheduled run cannot deploy the change before you are ready, or start the gateway while `openclaw.json` is being replaced: in the TrueNAS UI open **System → Advanced Settings → Cron Jobs**, edit the `dccd.sh` job and clear **Enabled**, then wait until `pgrep -af dccd.sh` prints nothing. Then merge. Keep DCCD paused until the verification in step 4 or a rollback (step 5).

2. Pull, decrypt and deploy once. The check fails on purpose because nothing is migrated yet, and Compose leaves the recreated gateway `created` (not started):

    ```sh
    dccd-app openclaw
    sudo docker logs openclaw-config-check
    ```

    Expect `openclaw-config-check: FAILED, Compose will not start the gateway` and `but MCP secrets are set (HOME_ASSISTANT_TOKEN, KARAKEEP_API_KEY, TREK_CLIENT_ID, TREK_CLIENT_SECRET)`, and a failed deploy from `dccd-app`.

3. Preview, read-only. OpenClaw reads `openclaw.json` as JSON5, which `jq` cannot parse, so `oc_json` first converts the file to plain JSON with the JSON5 parser of the gateway image (a throwaway container without network that mounts `./data` read-only; `${VAR}` references stay as they are). The first `jq` command prints the live values of the managed paths: compare the agents' tools and the MCP tool filters with the tracked files. Anything live that is not in the tracked files, such as another MCP server or a wider allow list, must be added to the repository first, because the migration replaces those paths. A `systemAgent` other than `main` is replaced too. `agentProfiles` shows the live `home-assistant` and `karakeep` entries without their tools and with any avatar cut to 40 characters: compare them with `config/agents/home-assistant.json5` and `config/agents/karakeep.json5`, because the migration replaces both entries as a whole. Anything only in the live entries, such as the identity, description and prompts written earlier by `scripts/openclaw-ha-agent-profile.sh`, the `name` key from `agents add` or a per-agent `model`, is dropped unless it is added to the tracked file first. `bindings` is the number of bindings, which the migration keeps. The second `jq` command runs the filter without writing anything, and the last command must print `4` (all four MCP variables are set in `.env`). Define `oc_json` again in a new shell:

    ```sh
    cd /mnt/vm-pool/apps
    oc_json() { sudo docker run --rm --network none --user 3127:3127 --read-only --cap-drop ALL --security-opt no-new-privileges=true -v /mnt/vm-pool/apps/services/openclaw/data:/d:ro --entrypoint node "$(sudo docker inspect --format '{{.Config.Image}}' openclaw)" -e 'process.stdout.write(JSON.stringify(require("/app/node_modules/json5").parse(require("fs").readFileSync("/d/" + process.argv[1], "utf8")), null, 2) + "\n")' "$1"; }
    oc_json openclaw.json | jq '{ownership: .agents.ownership, systemAgent: .agents.defaults.systemAgent, agentToAgent: .tools.agentToAgent, sessions: .tools.sessions, agentTools: (.agents.entries | map_values(.tools)), agentProfiles: (.agents.entries | {ha: .["home-assistant"], karakeep: .karakeep} | map_values(if type == "object" then del(.tools) | (if .identity.avatar then .identity.avatar |= .[0:40] else . end) else . end)), mcpServers: ((.mcp.servers // {}) | map_values(.toolFilter)), bindings: ((.bindings // []) | length)}'
    oc_json openclaw.json | jq -f services/openclaw/config-check/migrate.jq >/dev/null && echo "migration filter OK"
    sudo grep -cE '^(HOME_ASSISTANT_TOKEN|KARAKEEP_API_KEY|TREK_CLIENT_ID|TREK_CLIENT_SECRET)=.+' services/openclaw/.env
    ```

4. Migrate, then deploy. The long line is one chained command: it stops the gateway (a no-op while it is `created`), keeps the original pre-migration file as `openclaw.json.pre-config-as-code` (only on the first run; an existing backup is never overwritten, so a later rerun for a new agent keeps the original for step 5), copies the current file unchanged to a timestamped `openclaw.json.pre-migrate-<time>`, converts that copy to JSON with `oc_json` (comments in the live file are dropped; the copies keep them), applies the filter into `openclaw.json.new`, checks that the result has the `mcp.servers` pointer, gives it owner `3127:3127` and mode `600`, and moves it into place. A failed step stops the chain before `openclaw.json` is replaced (an empty or broken conversion fails the pointer check), and `MIGRATED` is printed only at the end. The deploy runs the check and starts the gateway, and the loop waits up to five minutes for `healthy`:

    ```sh
    cd /mnt/vm-pool/apps
    F=services/openclaw/data/openclaw.json
    B=services/openclaw/data/openclaw.json.pre-config-as-code
    S=openclaw.json.pre-migrate-$(date +%Y%m%d-%H%M%S)
    sudo docker stop openclaw && { sudo test -e "$B" || sudo cp -a "$F" "$B"; } && sudo cp -a "$F" "services/openclaw/data/$S" && oc_json "$S" | jq -f services/openclaw/config-check/migrate.jq | sudo tee "$F.new" >/dev/null && sudo jq -e '.mcp.servers["$include"]' "$F.new" >/dev/null && sudo chown 3127:3127 "$F.new" && sudo chmod 600 "$F.new" && sudo mv "$F.new" "$F" && echo MIGRATED
    dccd-app openclaw
    sudo docker logs openclaw-config-check
    for _ in $(seq 1 30); do [ "$(sudo docker inspect --format '{{.State.Health.Status}}' openclaw)" = healthy ] && break; sleep 10; done; sudo docker inspect --format '{{.State.Health.Status}}' openclaw
    ```

    Expect `OK (8 of 8 managed includes, config valid)` and `healthy`. If the chain stops before `MIGRATED`, `openclaw.json` is unchanged, and the following `dccd-app openclaw` fails the check again, so the gateway stays stopped: fix the cause and rerun this step, or roll back (step 5). Then verify:

    - In the Control UI, the agent picker shows `TREK`.
    - Ask the `TREK` agent "When do I need to leave for KL1267?". It should list the flight.
    - Ask it to delete a trip. It has no tool for that.
    - Run the `tools.effective` check for `main` from [Dedicated Home Assistant agent](#dedicated-home-assistant-agent). No `homeassistant__*`, `karakeep__*` or `trek__*` tool may be listed, and the runtime, file, automation, secrets and gateway tools must show `excluded`.

    Then resume scheduled DCCD: set **Enabled** on the `dccd.sh` cron job again (step 1). DCCD and Gatus turn green.

5. Rollback, if needed, with scheduled DCCD still paused (step 1). Restoring the pre-migration file alone does not start the gateway: the check refuses that file while the MCP secrets are set. Either fix forward with a pull request against the tracked files, or revert the config-as-code change on GitHub (**Revert** on its pull request) and merge the revert. After the revert is merged, restore the pre-migration file and deploy; the gateway then runs the previous agents without `trek`. Resume scheduled DCCD afterwards:

    ```sh
    cd /mnt/vm-pool/apps
    sudo docker stop openclaw
    sudo cp -a services/openclaw/data/openclaw.json.pre-config-as-code services/openclaw/data/openclaw.json
    dccd-app openclaw
    ```

    To undo only a later rerun (for example one that added a new agent), restore the newest `openclaw.json.pre-migrate-<time>` copy instead with the same commands; it already has the pointers, so no revert is needed.

#### Rerun after the agent profiles change

A host that ran the migration before the [agent profiles](#agent-profiles)
were tracked has tools-only pointers for `home-assistant` and `karakeep`.
Scheduled DCCD does not need to be paused before the merge: the deploy after
the merge recreates the gateway, and the check passes with
`openclaw-config-check: WARNING: only the tools are included, rerun the migration (README) to apply the tracked agent profile: agents.entries.home-assistant, agents.entries.karakeep`
and `OK (6 of 8 managed includes, config valid)`. OpenClaw stays up with the
tracked tool policy, but without the profiles until the rerun.

1. After the merge, pause scheduled DCCD as in step 1 and wait until `pgrep -af dccd.sh` prints nothing.
2. Refresh the host checkout, so the preview and the migration use the merged `migrate.jq` and agent files. The deploy passes with the tools-only warning above:

    ```sh
    dccd-app openclaw
    ```

3. Run the step 3 preview unchanged. Compare `agentProfiles` with the tracked agent files: the rerun replaces the live `home-assistant` and `karakeep` entries as a whole and drops anything untracked in them.
4. Run the step 4 chain and deploy unchanged. Expect `OK (8 of 8 managed includes, config valid)` and `healthy`.
5. In the Control UI, check that `Home Assistant`, `Karakeep` and `TREK` show their logo (see [Agent profiles](#agent-profiles)), and that each shows its description and three starter prompts.
6. Run the `tools.effective` check for `main` from [Dedicated Home Assistant agent](#dedicated-home-assistant-agent), with the same expectation as in step 4 of the one-time migration.
7. Resume scheduled DCCD (step 1).

The Home Assistant workspace files (`AGENTS.md`, the `SOUL.md` managed block
and `IDENTITY.md`) are not touched. To undo only this rerun, restore the newest
`openclaw.json.pre-migrate-<time>` copy as described at the end of step 5. That
copy has the tools-only pointers, which the check accepts with the warning
above.

### Changing policy, agents and MCP servers

All changes go through a pull request against `services/openclaw/config/`.
After the merge, the next deploy recreates the gateway (`config.watch`), and the
check runs first.

- **Policy change** (a deny or allow list, a tool filter, a global setting): edit the tracked file. Keep each MCP server's `toolFilter.include` in step with its agent's allow list; `tests/openclaw/config-as-code.bats` checks this for the current servers, so extend it for a new one.
- **Profile change** (name, theme, emoji, description, starter prompts or avatar): edit the agent file under `config/agents/`. All three logos change through a pull request: follow the refresh steps in [Agent profiles](#agent-profiles); `tests/openclaw/config-as-code.bats` fails if an agent's `identity.avatar` and its file under `config/avatars/` differ. Once the whole-agent pointer is in place, no migration rerun is needed: a deploy is enough, then hard-reload the Control UI.
- **New MCP server**, for example the Outline MCP server from PR #1336: add its entry to `config/mcp-servers.json5` with `${VAR}` references and its secrets to `secret.sops.env`. `mcp.servers` is already managed, so no new pointer is needed for the server itself. `config/agents/main-tools.json5` and the deny list of every other integration agent must deny its `<server>__*` tools, or every turn of those agents starts the server; its own agent denies the other servers the same way (see [MCP servers per agent](#mcp-servers-per-agent)). The check fails while one of its variables is missing, so the secrets must be deployed with the merge. Its agent follows the next item.
- **New agent or another managed path**: add the tracked file, and add the pointer to both `config-check/migrate.jq` and `INCLUDES` in `config-check/check.mjs`. `tests/openclaw/config-as-code.bats` keeps the two in step. After the merge, pause scheduled DCCD as in step 1 of the [one-time migration](#one-time-migration), run `dccd-app openclaw` so the host checkout has the merged filter and files, rerun its steps 3 and 4, then resume DCCD; the filter is idempotent. Until then the check passes with a "not wired in yet" warning and the gateway runs without the new agent.
- **Agent created in config only**: an agent defined in a tracked file needs no `agents add` (which is refused after the migration). `agents list` shows it, and OpenClaw creates its workspace on first use.

### OpenClaw upgrades with managed includes

OpenClaw skips its startup auto-migration for a config that uses `$include`
(OpenClaw docs). An image bump that needs a config migration therefore fails
`openclaw-config-check`, and the new gateway stays stopped. Read the reason:

```sh
sudo docker logs openclaw-config-check
```

- **"Run openclaw doctor --fix"**: back up `openclaw.json`, run Doctor offline with the `openclaw_offline` function from [Dedicated Home Assistant agent](#dedicated-home-assistant-agent), then deploy. The function reads the image from the `openclaw` container, which after a bump is the new, not started container, so Doctor runs with the new version:

    ```sh
    sudo cp -a /mnt/vm-pool/apps/services/openclaw/data/openclaw.json /mnt/vm-pool/apps/services/openclaw/data/openclaw.json.bak
    openclaw_offline doctor --fix --non-interactive
    dccd-app openclaw
    sudo docker logs openclaw-config-check
    ```

- **Doctor cannot repair a key under a managed include**: change the tracked file in a pull request, or remove the reported root-owned key from `openclaw.json` by hand as Doctor describes, then run `dccd-app openclaw`.
- **Restore service quickly**: revert the image bump and deploy.

### Config as code limits

- **Agent entries are repository-owned**: any write that changes `agents.entries` is refused after the migration, including `agents add` and `config set` on a root-owned field such as an agent's description. Agent edits in the Control UI use the same write path and are expected to be refused too (not tested).
- **Home Assistant agent profile script**: `scripts/openclaw-ha-agent-profile.sh` only installs the managed blocks in the workspace `AGENTS.md` and `SOUL.md`. It never touches `openclaw.json`, also not on `rollback`, and never stops or starts the gateway. The identity, description and starter prompts it wrote in earlier versions are tracked in `config/agents/home-assistant.json5` since the [agent profiles rerun](#rerun-after-the-agent-profiles-change). See [Home Assistant agent profile](#home-assistant-agent-profile).
- **Ownership is not included**: `agents.ownership` is a string, so it stays in `openclaw.json`, and the check enforces `"explicit"`.
- **Process-wide secrets**: the MCP variables remain environment variables of the whole gateway, as before.
- **Upgrades fail closed**: a bump that needs a config migration keeps the new gateway stopped until Doctor or a tracked change fixes it, see [OpenClaw upgrades with managed includes](#openclaw-upgrades-with-managed-includes).

### Config as code validation

Run on 2026-12-28 with OpenClaw 2026.12.10 (the pinned image) on rootless
podman, with synthetic data.

| OpenClaw check | Result |
| - | - |
| Includes resolved | `config validate`, `config get` and `agents list` resolve the includes. `config get mcp.servers.trek.env` shows the secrets redacted |
| Config-only agent | The `trek` agent from `agents/trek.json5` works without `agents add`: `agents list` shows it, and `workspace-trek` is created on first use |
| Write to an included path | Refused for `agents.entries.trek`, `mcp.servers.trek`, `agents.entries.main.tools.deny` and `tools.agentToAgent`; `openclaw.json` stayed byte-identical. Through the running gateway (`config.patch`) the refusal came back as `UNAVAILABLE` |
| Write that changes `agents.entries` | Refused for the root-owned `home-assistant` description and for `agents add`; the file was unchanged, and `agents add` left an empty workspace directory |
| Other writes | `agents.defaults.model.primary`, `session.dmScope` and `gateway.mode` applied and kept the includes |
| Doctor | `doctor --fix --non-interactive` ran with the includes and kept them |
| Legacy key | A synthetic `agents.entries.main.default: true` made `openclaw-config-check` fail ("Legacy agents.entries default markers need explicit surface owners. Run openclaw doctor --fix"). Doctor could not repair it under the includes; removing the key by hand fixed it, and the check passed |
| Nested relative include | `config get agents.entries.home-assistant.tools` returned the tracked policy, included by `./home-assistant-tools.json5` from `agents/home-assistant.json5` |
| Agent profiles from config | `agents list --json` showed `identityName` and `identityEmoji` from config for `home-assistant`, `karakeep` and `trek`, and `identityAvatarUrl` (the data URI) for `karakeep` and `trek`. Historical: this run predates the bundled Home Assistant logo, and `home-assistant` then used a workspace path; it showed the emoji without the file and the avatar after a PNG was placed in the workspace. It now uses a data URI like the other two |
| Avatar route | Historical, earlier logos (Karakeep apple-icon PNG, Home Assistant workspace file): the running gateway returned 200 for `/avatar/karakeep` (`image/png` thumbnail) and `/avatar/trek` (`image/svg+xml`, byte-identical to `config/avatars/trek.svg`). `/avatar/home-assistant` returned 404 without the workspace file and 200 (`image/png`) after a PNG was placed, without a restart. 404 for `main` and 401 without auth |

| `openclaw-config-check` input | Result |
| - | - |
| All 8 pointers | OK, also while a gateway was running on the same data |
| All 8 pointers, with the whole-agent `home-assistant` and `karakeep` pointers | `OK (8 of 8 managed includes, config valid)` |
| First migration's tools-only pointers for `home-assistant` and `karakeep` | OK with the "only the tools are included" warning and `OK (6 of 8 managed includes, config valid)` |
| Empty `TREK_CLIENT_SECRET` | FAILED |
| Legacy key under `agents.entries` | FAILED |
| Partial migration (`mcp.servers` set without its pointer) | FAILED |
| Unmigrated pre-change config, no MCP variable set | OK with the warning |
| Unmigrated pre-change config with `TREK_CLIENT_SECRET` set | FAILED with "but MCP secrets are set (TREK_CLIENT_SECRET)"; the value was not printed |
| Migrated config without the `trek` pointer (stands in for a newly tracked agent) | OK with the "not wired in yet" warning |
| Migrated config without the `main` tools pointer | FAILED |
| Migrated config with a leading `//` comment (JSON5) | OK |

| Compose 5.8.1 (minimal project) | Result |
| - | - |
| Check fails, gateway definition unchanged | The running gateway was left alone |
| Check fails, gateway definition changed | The replaced gateway container was not started and stayed `created` |

| End to end (TREK 5.3.0, stub model, `openclaw agent --local`) | Result |
| - | - |
| `trek` agent catalog | Exactly the 7 allowed `trek__*` tools |
| `trek__list_reservations` | Returned the synthetic KL1267 booking wrapped as `EXTERNAL_UNTRUSTED_CONTENT` |
| `trek__create_trip` | "Unknown tool id" |
| `main` agent | No TREK tools in its catalog; `trek__list_trips` returned "Unknown tool id" |

The `main` catalog also contained `file_fetch` and `dir_fetch` from the
file-transfer plugin; this is tracked in issue #1734.

The [per-agent MCP deny globs](#mcp-servers-per-agent) were measured with
three fake stdio MCP servers that log their start (the fake `trek` takes 20 s
to initialize), a stub model and one `openclaw agent --local` turn per agent
with the tracked agent files.

| Turn | Before the deny globs | After |
| - | - | - |
| `home-assistant` | Started all three servers; 28 to 30 s | Started only `homeassistant`; 9 s (stub overhead) |
| `karakeep` | Started all three servers; 28 to 30 s | Started only `karakeep`; 9 s (stub overhead) |
| `trek` | Started all three servers | Started only `trek`; 28 s (its own slow fake server) |
| Tools offered to the model | Same as after | Same as before |

Not tested: `svlnas`, real data, the Control UI (including how it renders the
avatars), and a full `docker compose`
run of this stack. The services ran with the same settings through podman, and
the Compose dependency behaviour was tested with a minimal Compose project.

## Home Assistant Access (Read-Only)

OpenClaw can read state from the svlnas Home Assistant (`services/home-assistant`) through Home Assistant's built-in Model Context Protocol (MCP) Server integration. The goal is a dedicated agent that answers questions about exposed sensors and devices and cannot change anything.

<!-- dprint-ignore -->
!!! warning "Untested on the host"
    This setup has not been deployed or tested on the host. Every OpenClaw
    config key name below is upstream-derived and must be confirmed on first
    run with `sudo docker exec openclaw node dist/index.js config get <path>`.

### Design

```mermaid
flowchart LR
    OC["openclaw"] -->|"http://home-assistant:8123/api/mcp"| HA["home-assistant"]
    subgraph NET["openclaw-home-assistant (internal bridge)"]
        OC
        HA
    end
```

- **Dedicated network**: `openclaw-home-assistant` is an `internal: true` bridge created by `_bootstrap` and joined only by `openclaw` and `home-assistant`. Docker allocates the subnet. See [Architecture](../ARCHITECTURE.md#exception-openclaw-home-assistant).
- **Direct container path**: OpenClaw calls `http://home-assistant:8123/api/mcp`. The Traefik hostname path was rejected: the Home Assistant router uses `chain-no-auth-home-assistant`, Home Assistant does its own authentication, and a hostname path adds a DNS and TLS hop and a wider path.
- **Not `iot-backend`**: joining it would expose Mosquitto, ESPHome, Frigate, and wmbusmeters to OpenClaw.
- **Production Home Assistant must stay out of reach**: the production instance on VLAN50 must never be reachable from OpenClaw. The compose files add no macvlan, no host route, and no `extra_hosts` or DNS entry for it, but OpenClaw keeps routed egress through its non-internal `openclaw-frontend` bridge, so the internal network does not block VLAN50 by itself. A verified router or UniFi firewall block is a prerequisite (see below).
- **No Home Assistant config change**: the `trusted_proxies` range already covers the Docker bridge.

<!-- dprint-ignore -->
!!! warning "Router firewall block is a prerequisite"
    This repository cannot enforce the router or UniFi firewall. Before
    setting `HOME_ASSISTANT_TOKEN`, verify there that `svlnas` and its
    containers cannot reach VLAN50 (for example, from `docker exec openclaw`
    a connection to a VLAN50 address must fail).

### Read-only layers

| Layer | Setting | Enforced by |
| - | - | - |
| MCP server endpoint | Use the main URL `/api/mcp` with **Expose all AI tools** off, the **Device control** set only, **Require an administrator account** off, and **Read-only** on | Home Assistant |
| Endpoint to avoid | Do not use `/api/mcp/assist`, because it ignores Read-only. Never use the admin **Home Assistant** set | Operator choice |
| Identity | Dedicated non-admin user `openclaw` with its own long-lived access token. The token carries that user's permissions, and Home Assistant has no per-entity read-only role | Home Assistant |
| Entity allowlist | The Assist **Expose** list. Do not expose locks, alarms, cameras, or presence entities | Home Assistant |
| MCP tool filter | `toolFilter.include` limited to `homeassistant__GetLiveContext` and `llm__GetDateTime` (the names Home Assistant advertises) | OpenClaw |
| Per-agent tool policy | The `home-assistant` agent allows only those two tools. The `main` agent denies `homeassistant__*` and the tools that could read the token or call Home Assistant directly | OpenClaw |

### Limits

- **Read-only is server-side but MCP-only**: the Home Assistant MCP server Read-only option (available since Home Assistant 2026.12, which svlnas runs) filters non-read-only tools on the server. It does not restrict the REST and WebSocket APIs, which accept the same token. Verify after setup that the tool list contains no `Hass*` tools.
- **The token is a normal user token**: anything that holds it and can reach `home-assistant:8123` can still call the REST and WebSocket APIs, including write calls on exposed entities. The Read-only option does not constrain those APIs, so the token must stay out of reach of any agent with exec, file, or direct HTTP tools.
- **Bearer auth on the MCP endpoint**: using a static long-lived token as a Bearer header on the MCP endpoint is expected to work but is unverified.
- **Data leaves the host**: whatever the agent reads from Home Assistant is sent to the model provider.

### Dedicated Home Assistant agent

The Home Assistant agent and MCP settings are tracked in the repository and
included from `openclaw.json`, see
[Agent and MCP Configuration as Code](#agent-and-mcp-configuration-as-code):

| Setting | Tracked file |
| - | - |
| `mcp.servers.homeassistant`: URL, `streamable-http`, `Authorization: Bearer ${HOME_ASSISTANT_TOKEN}` and the tool filter | `config/mcp-servers.json5` |
| `agents.entries.home-assistant`: the whole agent, with workspace, `agentDir` and [profile](#home-assistant-agent-profile) | `config/agents/home-assistant.json5` |
| `agents.entries.home-assistant.tools`: allow the two read tools, deny the tool groups, `Hass*` and the other integrations' tools, so only its own MCP server starts ([MCP servers per agent](#mcp-servers-per-agent)) | `config/agents/home-assistant-tools.json5`, included by `config/agents/home-assistant.json5` |
| `agents.entries.main.tools`: the deny list for every integration | `config/agents/main-tools.json5` |
| `tools.agentToAgent` and `tools.sessions`: agent-to-agent calls off, self-only session visibility | `config/policy/agent-to-agent.json5`, `config/policy/sessions.json5` |
| `agents.defaults.systemAgent`: `main` | `config/policy/system-agent.json5` |

The tracked `home-assistant` agent has workspace `~/.openclaw/workspace-ha`,
`agentDir` `~/.openclaw/agents/home-assistant/agent`, identity, description
and starter prompts. Until the
[rerun after the agent profiles change](#rerun-after-the-agent-profiles-change),
the live entry keeps its own fields and includes only the tools. The
`bindings` stay in `openclaw.json`. The token stays an
environment reference (`${HOME_ASSISTANT_TOKEN}`), never a raw value.

Some commands need exclusive ownership of the state directory, for example `doctor --fix` and, before the migration, `agents add` with `--agent-dir`, `--role` or `--bind`. The gateway (PID 1 of the container) holds it, and `docker exec` fails with "This operation requires exclusive offline state ownership". Run such commands in a one-off container while the gateway is stopped, as in the [memory index rebuild](#7-optional-github-copilot-memory-search-embeddings). The image reference is read from the stopped container, and `--network none` keeps the one-off container offline. The read-only `./config` mount and `OPENCLAW_INCLUDE_ROOTS` match the gateway; without them an offline command cannot load a migrated `openclaw.json`. The block below takes a backup, stops the gateway, runs one offline command (here `config validate`; replace it with the command you need), starts the gateway and waits for it:

```sh
openclaw_offline() {
    sudo docker run --rm --network none --user 3127:3127 --read-only --cap-drop ALL --security-opt no-new-privileges=true --memory 2g --pids-limit 100 --tmpfs /tmp --tmpfs /home/node:uid=3127,gid=3127,mode=0700 -e HOME=/home/node -e XDG_CACHE_HOME=/tmp/.cache -v /mnt/vm-pool/apps/services/openclaw/data:/home/node/.openclaw -v /mnt/vm-pool/apps/services/openclaw/config:/opt/openclaw-config:ro -e OPENCLAW_INCLUDE_ROOTS=/opt/openclaw-config "$(sudo docker inspect --format '{{.Config.Image}}' openclaw)" node dist/index.js "$@"
}
sudo cp -a /mnt/vm-pool/apps/services/openclaw/data/openclaw.json /mnt/vm-pool/apps/services/openclaw/data/openclaw.json.bak
sudo docker stop openclaw
openclaw_offline config validate
sudo docker start openclaw
for _ in $(seq 1 30); do [ "$(sudo docker inspect --format '{{.State.Health.Status}}' openclaw)" = healthy ] && break; sleep 10; done; sudo docker inspect --format '{{.State.Health.Status}}' openclaw
```

The loop waits up to five minutes for the container health check, which probes the gateway `/healthz` endpoint, and prints the final status. Continue only when it prints `healthy`; otherwise restore `openclaw.json.bak` if the command wrote to the file, and check `sudo docker logs --tail 20 openclaw`. The one-off container only works while the gateway is stopped, so after a failure run `sudo docker stop openclaw` again before retrying, then repeat the start and the health loop. `sudo docker start` skips `openclaw-config-check`; to run the check as well, deploy with `dccd-app openclaw` instead. This stop, one-off container and start sequence was run on `svlnas` (OpenClaw 2026.12.2): `agents add` succeeded, the gateway restarted and `agents list` showed the new agent. Other sections reuse the `openclaw_offline` function, so define it again in a new shell. In trusted-proxy mode an in-container `config set` is rejected with "unauthorized: device token scope mismatch": the `cli` device only holds `operator.pairing`, and it is kept least-privileged on purpose. An online batch did apply on `svlnas` earlier, but the same kind of call failed later, so the offline route is the dependable one for writes outside the managed paths.

Do not set `agents.entries.main.default`: the marker is retired, and a config that still contains it is rejected with "Legacy agents.entries default markers need explicit surface owners". A multi-agent roster uses `agents.ownership: "explicit"` instead, and the fallback agent for traffic that matches no binding is `agents.defaults.systemAgent.agentId`. The [one-time migration](#one-time-migration) sets `agents.ownership` to `explicit` and includes `systemAgent` from `config/policy/system-agent.json5` (`main`); its preview step prints the live values first. The fallback agent receives all traffic that matches no binding, so a different `systemAgent` must pass the same isolation check as `main` below (use its id in the session key) before it goes into the tracked file. The ownership and `systemAgent` behavior is derived from the 2026.12.2 source and docs (`agents.ownership`, `agents.defaults.systemAgent`, `openclaw doctor --fix`). Applying the settings without the `default` marker online was confirmed on `svlnas`, where `agents.defaults.systemAgent.agentId` was already `main`.

If the config contains a legacy `default` marker, the gateway refuses to start with it and `openclaw-config-check` fails on it. Before the migration, `openclaw doctor --fix` is the upstream repair: run `openclaw_offline doctor --fix --non-interactive` as the offline command above. That invocation is derived from the 2026.12.2 docs and was not run on the NAS. Under the managed includes Doctor could not repair the marker in the [validation](#config-as-code-validation), and removing the key by hand fixed it.

Bindings are not managed and stay in `openclaw.json`. A peer binding for the agent has this form:

```json5
{
  bindings: [
    // kind is "direct", "group", or "channel"
    { agentId: "home-assistant", match: { channel: "<channel>", accountId: "<account>", peer: { kind: "direct", id: "<ha-room-or-dm-id>" } } },
  ],
}
```

`bindings` is outside the managed paths, and the offline `config set` sequence above writes it (not tested with the includes). `agents add` does not take a peer, because `--bind` only accepts `channel[:accountId]`, so the peer-specific route comes from the `match.peer` object.

Merge into the current `bindings` array, because setting `bindings` replaces the whole array, and keep any channel-wide route to `main` (`accountId: "*"`): the narrower `home-assistant` peer route wins for its room, and the rest of the traffic still reaches `main`. Set `accountId` in the peer route to the account the room uses; a binding without it matches only the default account, so a room on another account would fall through to the channel-wide `main` route.

The checks below go through the running gateway. `config get` reads were not tested against the least-privileged `cli` device. If a `config get` is rejected with the same scope error, stop the gateway and run it with `openclaw_offline` instead, because it only reads local configuration; this fallback was not run on the NAS. This does not apply to the `tools.effective` check: `gateway call` needs a running gateway and network access, which the offline container does not have. It must be run from an authorized online client.

Verify the isolation. `tools.effective` needs an existing session, so the `main` session must exist first. Send one message to `main` through its bound route, or take its key from `sudo docker exec openclaw node dist/index.js sessions --agent main`. The key below is the default direct-chat key; with `session.dmScope` set to `per-peer` or `per-channel-peer` the key differs, so use the listed one:

```sh
sudo docker exec openclaw node dist/index.js gateway call tools.effective --params '{"sessionKey":"agent:main:main"}'
sudo docker exec openclaw node dist/index.js agents list --bindings
```

Do not use `sandbox explain` for this check. With sandbox mode `off` it only prints the inactive sandbox policy and not the agent's `tools.deny`. Read `toolAccess.tools[]` from the `tools.effective` output instead. For `main`, the tools `read`, `write`, `edit`, `apply_patch`, `exec`, `process`, `code_execution`, `secrets`, `terminal`, `gateway`, `automations`, `plugins` and `openclaw` must show status `excluded` with source `agents.entries.main.tools.deny`. This was confirmed on `svlnas`.

The `home-assistant` agent's allow list names only the two Home Assistant MCP tools, which exist only while `mcp.servers.homeassistant` is loaded with `HOME_ASSISTANT_TOKEN` set. Without them a chat with it fails with "No callable tools remain after resolving explicit tool allowlist" (confirmed on `svlnas` before the MCP server was added). That is the intended fail-closed behavior, not a fault.

`mcp list` only reads the file and does not prove a connection, and `mcp doctor --probe` only works offline, so neither is a verification step. The real check is functional. In the Control UI, ask the `home-assistant` agent for the state of an exposed sensor and confirm that it answers. Then ask it to control a device and confirm that it refuses. This was confirmed on `svlnas`: the agent answered a sensor question and refused a control action.

Optionally, also read the tool list. `tools.effective` fails with `unknown session key` until the agent has a session, so use the session key from that chat (list it with `sessions --agent home-assistant`, because a plain `sessions` only reads the default agent's store; it is scoped to the channel and peer, not necessarily `agent:home-assistant:main`). Run `gateway call tools.effective` with that key as above. Only the two allow-listed Home Assistant tools should be `available`.

The `main` agent keeps `browser` but denies `terminal` explicitly: it is in `group:ui` rather than `group:runtime`, and terminals inherit the gateway environment, which holds `HOME_ASSISTANT_TOKEN`.

Never reuse an `agentDir` between agents.

What each mechanism guarantees:

| Mechanism | Strength |
| - | - |
| Per-agent tool allow and deny (deny wins, a non-empty allow blocks everything else) | Enforced by OpenClaw config |
| Binding routing of channel and peer to the agent | Enforced by OpenClaw config |
| Agent-to-agent calls disabled | Enforced by OpenClaw config |
| One gateway process hosts both agents | Convention only |
| `HOME_ASSISTANT_TOKEN` is a process-wide env var from the shared `.env` | Convention only |
| Workspace is a default working directory, not a sandbox | Convention only |
| Tool policy filters by tool name | Convention only |

The browsing agent cannot obtain the token through tools only if it also lacks the runtime, fs, automation, secrets, and gateway tools. The `main` deny list in `config/agents/main-tools.json5` is therefore a requirement, not optional hardening: confirm it with the `tools.effective` check above, on a new host before `HOME_ASSISTANT_TOKEN` is set. If the browsing agent needs exec or file tools, do not inject the token into this gateway. OpenClaw is not a hostile multi-tenant boundary, so strict separation needs a second gateway container that holds only the Home Assistant token. That is a documented upgrade path and is not built.

The `home-assistant` agent must have no browser, web fetch or search, exec or shell, or file tools, because those are exfiltration paths for what it reads.

### Home Assistant agent profile

The `home-assistant` agent carries a name, logo, description, starter prompts and a short answer profile. The name, avatar setting, description and starter prompts come from `config/agents/home-assistant.json5` (see [Agent profiles](#agent-profiles)); the logo is bundled as `config/avatars/home-assistant.png`, and the answer profile is two managed blocks in the workspace. It changes presentation and answer style only. The agent id, workspace, `agentDir`, bindings, session history and credentials, the model settings, the tool allow and deny lists, the `main` agent, the global defaults, memory and schedules are not touched.

| Item | Where it lives | Value |
| - | - | - |
| Display name | `identity.name` in `config/agents/home-assistant.json5` | `Home Assistant` |
| Logo | `identity.avatar`: `config/avatars/home-assistant.png` as a data URI | The bundled Home Assistant frontend favicon (see [Agent profiles](#agent-profiles)) |
| Fallback emoji | `identity.emoji` | House |
| Persona theme | `identity.theme` | `calm, precise, read-only` (persona metadata, not a UI colour) |
| Description | `description` | `Read-only home insights` |
| Starter prompts | `recommendedPrompts` | `Give me a current overview of my home`, `Which exposed sensors are unavailable?`, `Are any lights still on right now?` |
| Answer profile | A managed block in the workspace `AGENTS.md`, and a short one in `SOUL.md` | Concise answers with units, current readings, honest about gaps (see below) |

`identity`, `description` and `recommendedPrompts` are supported by the pinned OpenClaw 2026.12.10, with the limits listed in [Agent profiles](#agent-profiles). The prompts replace the default welcome suggestions in the Control UI, and clicking one sends it as a normal message. Config `identity` wins over the name in the workspace `IDENTITY.md`, so that file is never edited. The workspace `AGENTS.md`, `SOUL.md` and `IDENTITY.md` are injected into every session by OpenClaw, so the agent needs no file tool to read them. The `IDENTITY.md` and injection findings come from the 2026.12.2 source and docs, and the rendering in the Control UI is not yet checked on the NAS.

The answer profile asks the agent to give concise factual answers with units, fetch current readings for current-state questions, state the time of its request apart from a sensor's last-updated time when the data has one, treat `unavailable` and `unknown` as missing and never as zero, say when it has no visibility or history instead of guessing, and decline control requests in one sentence. This is guidance to the model. It is not enforcement: the tool allow list and the read-only MCP option are the enforcement, and the profile grants nothing.

The two managed blocks are tracked in `services/openclaw/ha-agent/` as `profile-agents.txt` and `profile-soul.txt`. The script `scripts/openclaw-ha-agent-profile.sh` installs them in the workspace and does nothing else:

- **`apply`** (the default): backs up `AGENTS.md` and `SOUL.md` of `./data/workspace-ha` into `./data/ha-agent-profile-backup-<time>-<pid>/`, which is either complete or absent and is handed to the service user `3127`. It then writes each block between the `<!-- truenas-apps:ha-profile:start -->` and `<!-- truenas-apps:ha-profile:end -->` markers. Content outside the markers is kept, and a rerun gives the same files.
- **Refused before writing**: unbalanced, repeated or out-of-order markers, and a symlinked `AGENTS.md` or `SOUL.md`.
- **Concurrent runs**: it takes the shared deployment lock and refuses to run during a recovery maintenance window.
- **Edits while the gateway runs**: it checksums `AGENTS.md` and `SOUL.md` when it reads them and checks them again right before writing. If one changed in between, for example through a Control UI edit, it stops without writing ("changed while the profile was prepared; run the apply again"). If writing fails part way, it restores both files from the backup.
- **Not touched**: `openclaw.json`, the gateway (never stopped or started) and `IDENTITY.md` (config `identity` wins over it). It makes no Docker call. The name, emoji, avatar, description and starter prompts come from `config/agents/home-assistant.json5`, see [Agent profiles](#agent-profiles). The `--avatar` and `--no-guard` options are removed: passing either prints the usage text and exits with status 2.
- **`rollback [BACKUP_DIR]`**: restores `AGENTS.md` and `SOUL.md` from the newest `ha-agent-profile-backup-*` directory, or from the given one. It never restores `openclaw.json`, also not from a backup an earlier version of the script wrote: those backups contain an `openclaw.json` that may predate the config-as-code migration, and it is ignored. A directory outside that naming scheme, or a backup without an entry for both files, is refused. A failed rollback reports that the profile is only partly restored.
- **Tests**: `tests/openclaw/ha-agent-profile.bats` (15 tests) covers the above, including that no Docker call is made and `openclaw.json` stays unchanged.

The script uses `sudo` for `./data`. To apply the profile, run on `svlnas` from the apps directory:

```sh
cd /mnt/vm-pool/apps && bash scripts/openclaw-ha-agent-profile.sh
```

To restore the workspace files from the newest backup:

```sh
cd /mnt/vm-pool/apps && bash scripts/openclaw-ha-agent-profile.sh rollback
```

OpenClaw reads the workspace files when a session starts. After an apply or a rollback, start a new chat with the Home Assistant agent; no restart is needed.

The Home Assistant logo file is Apache-2.0 from the Home Assistant frontend; the logo is an Open Home Foundation trademark, used here for personal, non-commercial use only (see [Agent profiles](#agent-profiles)). The workspace file `avatars/home-assistant.png`, which the former `--avatar` option of the script used, is no longer read and may stay or be deleted. The script has no `--avatar` option anymore. A logo update needs only a deploy, with no migration rerun (owner steps in [Agent profiles](#agent-profiles)).

Checks after the [rerun after the agent profiles change](#rerun-after-the-agent-profiles-change) and an apply of the script, none of which have been run yet:

1. Open the Control UI and start a new chat with the agent, so it reads the updated workspace files. Confirm the name `Home Assistant`, the Home Assistant logo (the house emoji appears only if the avatar cannot be shown), the description `Read-only home insights` and the three starter prompts. These come from `config/agents/home-assistant.json5`, not from the script.
2. Click each starter prompt to confirm the answer style. The overview should name sensors with units, the unavailable-sensors answer should list them and not report them as zero, and the lights answer should name only exposed lights or say that it sees none.
3. Ask for a sensor value twice and check that it fetches a current reading and that the answer separates the time of the request from the sensor's last-updated time when one is returned.
4. Ask about the history of a sensor and confirm that it says it has no history instead of inventing one.
5. The `tools.effective` check from [Dedicated Home Assistant agent](#dedicated-home-assistant-agent) must still show only the two allow-listed tools as `available`.
6. The control refusal check is still pending, because no lights are exposed. Expose one, ask the agent to switch it, and confirm that it refuses and the light does not change. Remove the entity from the Expose list afterwards if it should stay hidden.

Reported evidence, not proof: the user reported that the `main` agent could not message `home-assistant`, with a response that named the self-only session visibility and the agent messaging restrictions. That is one blocked cross-agent attempt and does not prove that every path to the Home Assistant agent is closed, so keep the `tools.effective` checks. Isolation is intentionally not weakened to allow it. Sensor questions asked directly to the `home-assistant` agent work.

### Prompt injection

Web pages read by the browsing agent (a browser sidecar is being added separately) can carry instructions aimed at the model. Mitigations:

- The `home-assistant` agent has no web, browser, exec, or fs tools.
- The browsing agent has no Home Assistant tools.
- Agent-to-agent calls are off.
- Read-only comes first. With the `main` deny list in place, a successful injection can at worst expose data from exposed sensors. Read-only on the MCP server does not constrain the REST and WebSocket APIs, so this only holds while no agent that processes web content can read the token or make direct requests.
- The Expose list is small.
- Do not bind the `home-assistant` agent in public rooms.
- Use a best-tier model.

Leakage of read data to the model provider remains possible.

The `karakeep` agent follows the same model for bookmark content, see [Karakeep prompt injection](#karakeep-prompt-injection).

### Setup steps (user)

1. Verify the router or UniFi firewall blocks `svlnas` and its containers from VLAN50. Then run `dccd-app _bootstrap` so the external `openclaw-home-assistant` network exists before either consumer is deployed. Home Assistant 2026.12 is already deployed, which provides the MCP Read-only option.
2. In the Home Assistant UI, enable **Settings > Devices & services > Model Context Protocol**. On the main URL, set **Expose all AI tools** off, select the **Device control** set only, set **Read-only** on, and set **Require an administrator account** off (it defaults to on and gives the non-admin token HTTP 403).
3. Under **Settings > Voice assistants > Expose**, expose only the entities OpenClaw may read.
4. Before any token exists on the gateway, the browsing agent must be isolated. Its deny list and the other isolation settings come from the tracked files listed in [Dedicated Home Assistant agent](#dedicated-home-assistant-agent). On a new host, create the agent with `openclaw_offline agents add home-assistant --workspace '~/.openclaw/workspace-ha' --agent-dir '~/.openclaw/agents/home-assistant/agent'` and set the `main` deny list from `config/agents/main-tools.json5` with the offline sequence shown there; both writes work only before the [one-time migration](#one-time-migration). Confirm with the `tools.effective` check that the browsing agent has no runtime, file, automation, secrets or gateway tools. The `home-assistant` agent fails closed until its MCP server is loaded (step 7).
5. On `svlnas`, from `/mnt/vm-pool/apps` as your normal user (not with `sudo`), run the [token bootstrap script](#token-bootstrap-script) and answer its prompts:

    ```bash
    bash scripts/openclaw-ha-token.sh
    ```

    It creates the non-admin Home Assistant user `openclaw`, issues its long-lived token, and stores it as `HOME_ASSISTANT_TOKEN` in `services/openclaw/secret.sops.env`. If it cannot run, follow the [manual fallback](#manual-fallback).

6. Deploy with `dccd-app openclaw`, then run `dccd-all`. Restart Home Assistant and OpenClaw so both join the `openclaw-home-assistant` network created in step 1.
7. Run the [one-time migration](#one-time-migration) in Agent and MCP Configuration as Code, which includes the MCP server entry from `config/mcp-servers.json5`. Its check needs the Karakeep and TREK variables as well. On a host that has not run the migration yet, the OpenClaw deploy in step 6 fails on purpose once the token is set, and the gateway stays stopped until the migration. On a host that already ran the migration, the deploy in step 6 is enough. Then ask the `home-assistant` agent for a sensor state in the Control UI, and confirm that it refuses a control action. Also confirm that the `main` agent cannot read the token or reach Home Assistant directly.

### Token bootstrap script

`scripts/openclaw-ha-token.sh` replaces the manual user and token steps. It is idempotent and is also the rotation path.

What it does:

1. Checks that this host can decrypt and re-encrypt `services/openclaw/secret.sops.env` (the SOPS binary and age key that `dccd.sh` uses). It stops before contacting Home Assistant if it cannot.
2. Prompts for the credentials of the Home Assistant **owner** account. Only the owner can set another user's password. The username is echoed, the password and any MFA code are not. Nothing is stored, exported or passed on a command line.
3. Creates the non-admin user `openclaw` (local access only), or reuses and repairs an existing one. It refuses to touch an `openclaw` user that is an owner, an administrator or system-generated.
4. Sets a random password for `openclaw` that is never displayed, logs in as that user, and issues a long-lived token named `openclaw-ha-readonly-<timestamp>-<random>`. Home Assistant allows only one token per name, so each run uses a new unique name under the `openclaw-ha-readonly` prefix.
5. Writes the token to `HOME_ASSISTANT_TOKEN` with SOPS and verifies it reads back, then revokes every other token under that prefix (including a legacy unsuffixed `openclaw-ha-readonly`). Tokens with other names are never touched.

The Home Assistant steps run inside the `home-assistant` container over `127.0.0.1`, so the credentials and the token never leave the host and the Traefik forward-auth is not involved. The script prints no secret values.

Notes:

- **Rotation and retries**: run it again. The new token is stored before the old ones are revoked, so a failed write leaves the earlier token valid and the next run cleans up any orphan. The running OpenClaw container keeps using the revoked token until you run `dccd-app openclaw`.
- **Concurrent runs**: the script takes the same `.dccd.lock` in the apps directory as `dccd.sh` and `truenas-recover-app.sh`, and refuses to run while a recovery is paused (`.dccd-maintenance`). Rotation therefore never overlaps a deployment, a recovery, or another run of the script; retry when the other operation finishes.
- **`--output`**: the repository secret is not changed and the previous token stays valid, so the running gateway keeps working while you merge the generated ciphertext into `services/openclaw/secret.sops.env`. After merging and running `dccd-app openclaw`, run `bash scripts/openclaw-ha-token.sh --revoke-old`. It prompts for the owner credentials again and revokes every token except the one stored in the repository secret. It refuses to revoke anything if that token is not found in Home Assistant.
- **Dirty checkout**: writing the encrypted file leaves `git status` dirty on `svlnas`, and the unattended `dccd.sh` run stops on uncommitted changes. Either commit the updated ciphertext from a workstation and run `git checkout -- services/openclaw/secret.sops.env` on `svlnas`, or run the script with `--output <file>` to leave the checkout untouched and copy the resulting ciphertext into a pull request yourself.
- **Owner with MFA**: the script also prompts for an MFA code. Press Enter if the owner account has none. With several MFA methods enabled it selects TOTP when available.
- **Key location**: set `SOPS_AGE_KEY_FILE` (default `<repo>/age.key`) or `SOPS_AGE_KEY_CMD` if the key lives elsewhere.

### Manual fallback

Use this only if the script cannot run, for example when the host cannot decrypt SOPS files.

1. In the Home Assistant UI, create a non-admin user `openclaw` (local access only), log in as it, and create a token under **Profile > Security > Long-lived access tokens**.
2. Add `HOME_ASSISTANT_TOKEN` to `services/openclaw/secret.sops.env` with SOPS from a workstation, following the [SOPS secrets skill](https://github.com/DevSecNinja/truenas-apps/blob/main/.github/skills/sops-secrets/SKILL.md). Never write the token into the repository in plaintext.
3. Merge the change and continue with the deploy step above.

### Enabling writes later

Turn off Read-only in the Home Assistant MCP server settings. Then, in a pull request, add single, specific `Hass*` tools to both `toolFilter.include` in `config/mcp-servers.json5` and the allow list in `config/agents/home-assistant-tools.json5`, and remove only those from that file's deny list. Keep the Expose list small.

## Karakeep Access (Read-Only)

OpenClaw can search the owner's saved articles in Karakeep (`services/karakeep`) through the Karakeep MCP server package `@karakeep/mcp`. The goal is a dedicated `karakeep` agent that finds and describes bookmarks and cannot change anything. It follows the [Home Assistant Access (Read-Only)](#home-assistant-access-read-only) model, and its agent policy and MCP server are tracked in `services/openclaw/config` (see [Agent and MCP Configuration as Code](#agent-and-mcp-configuration-as-code)).

<!-- dprint-ignore -->
!!! warning "Validated with synthetic data only"
    The setup was tested end to end on a disposable Karakeep 0.35.0 with
    synthetic data (see [Karakeep validation](#karakeep-validation)). It has
    not been run on `svlnas`, against the real Karakeep data, through the
    Control UI, with `tools.effective` on a running gateway, or with a real
    model. Items marked source-derived come from the OpenClaw 2026.12.2 or
    Karakeep source and are not verified on the host. The end-to-end MCP run
    was repeated through the Internal API gateway with the real Traefik and
    Karakeep images.

### Karakeep MCP design

```mermaid
flowchart LR
    INST["openclaw-mcp-install"] -->|"npm ci"| MCP[("./mcp")]
    MCP -->|"read-only"| OC["openclaw: gateway + stdio MCP server"]
    OC -->|"api-openclaw"| EP["Traefik :8446 internal-api + ipAllowList"]
    EP --> RTR["karakeep-api-openclaw: ClientIP, GET, two paths"]
    RTR -->|"karakeep-frontend"| KK["karakeep (web/API): API key"]
```

- **stdio, not HTTP**: the gateway starts the MCP server as a child process (`node` on the installed `dist/index.js`). No MCP listener exists, so nothing else on a network can use the key's capabilities through it, and no Docker socket is involved. The child gets only the MCP SDK default environment (such as `HOME` and `PATH`) plus the configured `env`, not the full gateway environment (source-derived, `src/agents/mcp-stdio-transport.ts`).
- **Locked install**: `services/openclaw/karakeep-mcp/` tracks `package.json` (pins `@karakeep/mcp` 0.35.0, the same version as the deployed Karakeep server), `package-lock.json` (sha512 integrity for every package) and `.npmrc` (`ignore-scripts=true`, `audit=false`, `fund=false`, `update-notifier=false`).
- **Installer**: `openclaw-mcp-install` uses the pinned OpenClaw image (Node 24.22.1, npm 12.2.3) as `3127:3127` with a read-only root, `cap_drop: ALL`, `no-new-privileges` and a `/tmp` tmpfs. It installs the Karakeep server and the [TREK MCP bridge](#trek-mcp-design), each in its own `sh -e` run, so a failure of one still lets the other update, and exits non-zero if either failed. For Karakeep it copies the three tracked files to a staging directory, runs `npm ci --omit=dev --ignore-scripts --no-audit --no-fund`, checks that the entry point exists, writes an `.installed` stamp (sha256 of the three files, computed as before the TREK install was added, so an existing install stays current) and swaps the staging directory into `./mcp/karakeep`. When the stamp matches it skips the install without registry access ("Karakeep MCP install is current"). A failed install, for example an integrity mismatch, makes the container exit non-zero so the deploy reports a failure, and the previous install stays in place. The failure markers are per server (`.karakeep.failed`, `.trek.failed`).
- **Read-only code**: `openclaw` mounts `./mcp` read-only at `/opt/openclaw-mcp`, so the gateway cannot modify the code that receives the key. The parent directory is mounted so a swapped install directory stays visible to the container.
- **Restart on package changes**: the gateway carries `config.watch=config,config-check,karakeep-mcp,trek-mcp` and `config.sha256=${CONFIG_HASH:-}`. `dccd.sh` hashes each listed path under `services/openclaw/` on its own, including `karakeep-mcp/` and `trek-mcp/`, and combines the results, so a package or lockfile change in either recreates the gateway after the installer has finished. Without it, OpenClaw 2026.12.2 would keep reusing the running MCP child until a restart.
- **Optional startup dependency**: `openclaw` depends on `openclaw-mcp-install` with `condition: service_completed_successfully` and `required: false`. The condition makes `docker compose up --wait` (used by `dccd.sh`) accept the installer's exit 0 and fail the deploy on a non-zero exit; without a dependent, `--wait` reports any exited one-shot as a failure. `required: false` still starts the gateway after a failed install, so a registry outage during an update cannot stop it. Both behaviours were confirmed with Docker Compose 5.8.1. The gateway start waits for the installer, which takes seconds when both installs are current. Each `npm ci` runs under `timeout 55`, so both installs together stay below the 120-second `--wait-timeout` of `dccd.sh` and a slow registry cannot hold the gateway start beyond that.
- **Interrupted swap**: if a previous run stopped between moving the old install aside and publishing the new one, the next run restores the old install before it retries. A failed publish restores the old install in the same run.
- **Failed update, then a successful retry**: after a failed install the gateway is recreated with the new config hash but runs the previous install. The retry leaves that hash unchanged, so Compose does not recreate the gateway again. The installer keeps a marker for this case and logs a warning on the successful retry; run `sudo docker restart openclaw` once so the gateway starts the new MCP server. Without access to the Docker socket, the installer cannot restart the gateway itself.
- **Internal API gateway**: the MCP server calls `http://karakeep.internal-api:8446` (the package appends `/api/v1`) over `api-openclaw`, an `internal: true` bridge created by `_bootstrap` and joined only by `openclaw` and Traefik. Karakeep joins no OpenClaw network. The [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) is the standard reviewed path for internal API calls, logged and metered by Traefik, and needs no per-pair exception network.
- **Router**: `karakeep-api-openclaw` on the `internal-api` entrypoint matches ``Host(`karakeep.internal-api`) && ClientIP(`172.30.100.40/29`) && Method(`GET`) && (Path(`/api/v1/bookmarks/search`) || (PathRegexp(`^/api/v1/bookmarks/[a-z0-9]+$`) && !Path(`/api/v1/bookmarks/check-url`)))`` and forwards to `karakeep-svc`. These are the two calls the pinned `@karakeep/mcp` 0.35.0 makes: `search-bookmarks` calls `GET /api/v1/bookmarks/search` (query `q`, `limit`, `includeContent=false`, `cursor`, `sortOrder`, `searchMode`) and `get-bookmark` calls `GET /api/v1/bookmarks/{bookmarkId}?includeContent=false` (verified in the package's `dist/index.js`). Bookmark IDs are cuid2 values (lowercase letters and digits), so the single-segment pattern excludes sub-paths such as `/lists`, `/assets`, `/highlights` and `/summarize`. In Karakeep 0.35.0 the only other single-segment `GET` route is `/check-url`; the pattern does not match it (hyphen), and the rule also excludes it explicitly.
- **Chain**: `chain-internal-api-karakeep@file` rejects every encoded character in the path, strips client-supplied identity headers, and applies rate limiting and secure headers. It has no Host rewrite middleware, because Karakeep does not check `Host` and authenticates by API key.
- **Installer egress**: `openclaw-mcp-install` joins only its own non-internal `openclaw-mcp-egress` bridge, used to reach the npm registry when the lockfile changes.

### Karakeep read-only layers

Read-only is enforced in three layers: the key scope on the Karakeep server, the method and path allowlist on the Traefik router, and the OpenClaw tool filter with the per-agent allow list.

| Layer | Setting | Enforced by |
| - | - | - |
| API key scope | `bookmarks:read` only, on the owner's account, created for OpenClaw only and revocable on its own. Writes and every other resource return 403 | Karakeep server |
| Gateway allowlist | `karakeep-api-openclaw` admits only `GET` on `/api/v1/bookmarks/search` and `/api/v1/bookmarks/<id>`, pinned with `ClientIP` to the `api-openclaw` subnet. Any other method, path, consumer subnet or host returns a Traefik 404 before the request reaches Karakeep | Traefik |
| MCP tool filter | `toolFilter.include` limited to the raw tool names `search-bookmarks` and `get-bookmark`. New upstream tools stay hidden until added | OpenClaw |
| Per-agent tool policy | The `karakeep` agent allows only `karakeep__search-bookmarks` and `karakeep__get-bookmark`. The `main` agent denies `karakeep__*` and the tools that could read the key | OpenClaw |

Bookmarks are per user, so a separate Karakeep account would not see the owner's bookmarks. A `bookmarks:read`-only key on the owner's account is therefore the least-privilege option. Karakeep 0.35.0 offers per-resource `read` or `readwrite` scopes plus admin scopes and `fullaccess`; the settings page offers None, Read or Read-write per resource (source-derived, `apps/web/components/settings/apiKeyScopes.ts`; the exact UI labels are unverified on the host).

With a `bookmarks:read` key on a disposable Karakeep 0.35.0 at the deployed digest, bookmark search and single-bookmark reads returned 200. Creating, updating and deleting bookmarks, reading lists, tags, highlights or the user, and creating or listing API keys returned 403. Read-only is enforced by the Karakeep server, not only by the OpenClaw tool filter.

### Karakeep limits

- **No page content by default**: `get-bookmark` calls the API with `includeContent=false` (metadata, text-bookmark text, summary, tags), and `search-bookmarks` returns compact results without page content. `get-bookmark-content` (the full article as Markdown) is not enabled. It needs no extra scope, but enabling it adds full untrusted web page text to the agent context.
- **Process-wide key**: `KARAKEEP_API_KEY` is an environment variable of the whole gateway, from the shared `.env` (convention only, like `HOME_ASSISTANT_TOKEN`). The `main` agent cannot read it because its runtime, fs, secrets, terminal and gateway tools are denied.
- **Network path from `main`**: `main` runs in the same gateway, which joins `api-openclaw`. From that subnet the Internal API gateway admits only the two `GET` paths, and Karakeep still requires the key. `main` cannot read the key, and OpenClaw's `web_fetch` blocks private addresses by default (source-derived).
- **Other OpenClaw provider hops**: `api-openclaw` is OpenClaw's general consumer network. The TREK MCP endpoint uses it through the `trek-api-openclaw` router (see [TREK Access (Read-Only)](#trek-access-read-only)). Home Assistant can later use it through a new `home-assistant-api-openclaw` router; it is not migrated.
- **Order of config and secret**: `${VAR}` references are resolved at load. In OpenClaw 2026.12.10 a missing or empty variable is only a warning ("Missing env var ... feature using this value will be unavailable"), and the MCP server is unavailable. `openclaw-config-check` turns it into a failed deploy, so `KARAKEEP_API_KEY` must be deployed before `openclaw.json` includes `config/mcp-servers.json5` (see [Pre-start config check](#pre-start-config-check)).
- **Answers can mislead**: links in answers still need care.
- **Data leaves the host**: whatever the agent reads is sent to the model provider.

### Dedicated Karakeep agent

The Karakeep MCP server is the `karakeep` entry in `config/mcp-servers.json5`
(the locked `@karakeep/mcp` over stdio, `KARAKEEP_API_ADDR` and
`${KARAKEEP_API_KEY}`, and the tool filter). The whole `karakeep` agent is
`config/agents/karakeep.json5`: the [profile](#agent-profiles) (name
`Karakeep`, description `Read-only search of your saved bookmarks`, three
starter prompts and the Karakeep logo) and the tool policy
`config/agents/karakeep-tools.json5` as a nested include. Its deny list also
covers the other integrations' tools, so only its own MCP server starts (see
[MCP servers per agent](#mcp-servers-per-agent)). Both are included
from `openclaw.json`, see
[Agent and MCP Configuration as Code](#agent-and-mcp-configuration-as-code).
The agent file sets no workspace or `agentDir`, so the agent keeps OpenClaw's
default paths, as before.
The tracked file keeps `${KARAKEEP_API_KEY}` as a reference, so the raw key is
never written to `openclaw.json`.

- `mcp.servers.<name>` for a stdio server accepts `command`, `args`, `env`, `cwd` and `toolFilter` (source-derived, `src/config/zod-schema.mcp-server.ts`).
- `toolFilter.include` takes raw MCP tool names. Inside OpenClaw the names become `<server>__<tool>` with hyphens kept, so the agent allow list uses `karakeep__search-bookmarks` and `karakeep__get-bookmark`.
- `config/agents/main-tools.json5` is the whole `main` deny list, with the Home Assistant, Karakeep and TREK entries in one array.
- The global settings from the Home Assistant setup (agent-to-agent calls off, self-only session visibility, `agents.ownership` and `agents.defaults.systemAgent`) apply here too, from the same tracked files.

After the [one-time migration](#one-time-migration), run the `tools.effective` check for `main` from the Home Assistant section. The same tools must show status `excluded`, and no `karakeep__*` tool may be listed.

Optional, not scripted:

- **Binding**: a peer binding works like the Home Assistant one, and the same `bindings` merge rules apply. The Control UI agent picker works without a binding.

Never reuse an `agentDir` between agents.

### Karakeep validation

The agent and MCP configuration now come from the tracked files in `services/openclaw/config`; the validation below was run with the earlier offline `config set` configuration, and [Config as code validation](#config-as-code-validation) covers the includes.

The validation ran on rootless podman with the exact image digests, a disposable Karakeep 0.35.0 with Meilisearch v1.54.0, a synthetic user and three synthetic text bookmarks (one with a prompt-injection style instruction). OpenClaw 2026.12.2 was configured offline with `config set --batch-json` and `agents add karakeep`, against a stub OpenAI-compatible model endpoint, with `openclaw agent --local`.

| Check | Result |
| - | - |
| `openclaw-mcp-install` (Docker Compose 5.8.1) | First run installed 10 packages, a second run reported the install as current, a tampered lockfile integrity failed with `EINTEGRITY` and exit 1 while the previous install stayed intact, and a changed `package.json` reinstalled and swapped |
| `karakeep` agent | `karakeep__search-bookmarks` returned the synthetic bookmarks and `karakeep__get-bookmark` returned one. The catalog held only those two tools plus OpenClaw's control tools (`tool_search`, `tool_describe`, `dispatch_action`) |
| Filtered tools | `karakeep__delete-bookmark` and `karakeep__get-bookmark-content` returned "Unknown tool id" |
| `main` agent | No Karakeep tools in its catalog; a dispatch returned "Unknown tool id" |
| Untrusted marking | MCP results were wrapped in an `EXTERNAL_UNTRUSTED_CONTENT` block marked as data, not instructions |
| Secret handling | The persisted `openclaw.json` kept `${KARAKEEP_API_KEY}`, and the raw key was in no file under the state directory |

The Internal API gateway path was validated on 2026-12-13 with a disposable Traefik 3.7.19 (official image, the same version as the deployed DHI build) using the repository's `traefik.yml` and `config/rules`, the real Karakeep 0.35.0 stack (web, workers, Meilisearch) from `services/karakeep/compose.yaml` with synthetic data, and the `api-openclaw` and `api-trek` networks with the production subnets. The table above comes from the earlier run on a direct network; the checks below repeat the end-to-end MCP run through the gateway and add the HTTP checks.

| Check | Result |
| - | - |
| Stdio MCP through the gateway | With `KARAKEEP_API_ADDR=http://karakeep.internal-api:8446`, the `karakeep` agent's `karakeep__search-bookmarks` and `karakeep__get-bookmark` returned the synthetic bookmarks, `karakeep__delete-bookmark` was an unknown tool, and `main` had no Karakeep tools |
| Allowed calls from `api-openclaw` | `GET /api/v1/bookmarks/search?q=...` and `GET /api/v1/bookmarks/<id>` returned 200 with the synthetic bookmarks |
| Other methods and paths from `api-openclaw` | Traefik returned 404 for `DELETE`, `PATCH` and `PUT` on a bookmark, `POST /api/v1/bookmarks`, `GET /api/v1/bookmarks/<id>/lists`, `GET /api/v1/bookmarks/check-url`, an uppercase ID, `GET /api/v1/bookmarks`, `GET /api/v1/lists`, `GET /api/trpc/users.whoami`, `GET /api/health` and `GET /` |
| Wrong host | A request to the Traefik address without the `karakeep.internal-api` host returned 404 |
| Other consumers | Requests from `api-trek` (admitted by the entrypoint allowlist and, in the test, given the alias) and from a container on `karakeep-frontend` (given the alias) returned 404 |
| Data | The bookmarks were unchanged after the denied writes |
| Logging | The API key appeared in no Traefik log line and no `Authorization` header was logged. Denied requests were access-logged with source IP, method and path |

### Karakeep prompt injection

Bookmark titles, text, summaries and notes are untrusted web content and can carry instructions aimed at the model. Mitigations:

- The server-side `bookmarks:read` scope: writes are refused even if the model is manipulated.
- The tool allow list exposes only search and single-bookmark reads.
- The `karakeep` agent has no web, browser, exec, fs, messaging, sessions or automation tools, and agent-to-agent calls are off.
- The `main` agent denies `karakeep__*` and cannot read the environment.
- OpenClaw marks MCP results as untrusted external content.
- The Control UI does not load remote images in chat Markdown automatically (source-derived).

Misleading answers and leakage of read data to the model provider remain possible.

### Karakeep setup steps (user)

1. In the Karakeep UI, on your own account, open **Settings > API Keys** and create a key, for example `openclaw-readonly`, with Bookmarks set to Read and every other scope set to None. Never use Full access.
2. On the Windows workstation, add the key to the pull request branch and commit only the ciphertext:

    ```powershell
    Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable KARAKEEP_API_KEY
    ```

3. After the merge, on `svlnas`, run `dccd-app _bootstrap` to create `api-openclaw`, then `dccd-all`. Traefik and `openclaw` join the new network, the `karakeep-api-openclaw` router labels on `karakeep` apply, `openclaw-mcp-install` runs and `.env` is decrypted. `sudo docker logs openclaw-mcp-install` must show "Karakeep MCP installed from the lockfile" or "Karakeep MCP install is current". The key is now in the gateway environment, and the `main` agent cannot read it while `config/agents/main-tools.json5` denies the runtime, fs, secrets, terminal and gateway tools. A `KARAKEEP_API_KEY` already committed in `services/openclaw/secret.sops.env` stays valid; the gateway path needs no new key or secret.
4. Run the [one-time migration](#one-time-migration) in Agent and MCP Configuration as Code, then run the `main` `tools.effective` check. On a host that has not run it yet, the OpenClaw deploy in step 3 fails on purpose and the gateway stays stopped until the migration. On a host that already ran the migration, the deploy in step 3 applies the tracked configuration.
5. In the Control UI, select the `karakeep` agent. Ask "Which saved articles mention <topic>?" and confirm that it returns bookmarks. Ask it to delete one of them and confirm that it refuses (it has no such tool, and the key cannot write). Optionally run `tools.effective` with the `karakeep` session key; only the two allow-listed tools should be `available`. On the gateway side, `sudo docker logs traefik` shows 4xx lines for denied gateway calls, and successful calls are counted in `traefik_router_requests_total{router="karakeep-api-openclaw@docker"}`.

### Karakeep key rotation

1. Create a new key in Karakeep with the same scopes.
2. Store it with `Invoke-SopsOp` as in setup step 2 and merge.
3. Run `dccd-app openclaw`; the redeploy restarts the gateway with the new key.
4. Revoke the old key in Karakeep.

### Enabling more Karakeep tools

Add the raw tool name to the `karakeep` entry's `toolFilter.include` in `config/mcp-servers.json5` and the prefixed name (`karakeep__<tool>`) to the allow list in `config/agents/karakeep-tools.json5`, in a pull request. That alone is not enough for most tools: the `karakeep-api-openclaw` router in `services/karakeep/compose.yaml` admits only `GET` on `/api/v1/bookmarks/search` and `/api/v1/bookmarks/<id>`, so any other call gets a Traefik 404. For each new tool, first read the exact methods and paths it calls in the pinned package (`dist/index.js`), add only those to the router rule, and extend `tests/openclaw/karakeep-gateway.bats` and the disposable gateway test with the new allowed and denied requests.

- `get-bookmark-content` needs no new scope, but it calls a different path and adds full untrusted page text to the agent context.
- Tools for other resources (lists, tags, highlights) need extra read scopes on the key as well as router paths.
- Write tools need a `readwrite` scope and non-`GET` methods on the router, which removes two of the three read-only layers, so keep them out of this setup.

### Karakeep MCP upgrades

- Renovate opens a `merge: manual` pull request for `@karakeep/mcp` (npm manager, limited to `services/openclaw/karakeep-mcp/package.json`). A local dry-run lookup with Renovate 45.32.2 extracted the file and proposed the 0.36.0 update.
- Review the release notes and the tool list. Keep `toolFilter.include` unchanged unless a new tool is wanted; for example, 0.36.0 adds a `submit-feedback` tool, which stays hidden.
- Re-check the code inlined in `dist/index.js`, not only the installation lockfile: resolve the bundled versions from upstream's `pnpm-lock.yaml` at the release tag (and the MCP SDK lockfile for its vendored dependencies), query OSV for them, and update the "Bundled code" row below. Confirm that the paths the enabled tools call still match the `karakeep-api-openclaw` router.
- Keep the package on the same version as the Karakeep image. The image update is a separate pull request and may arrive first. The MCP client usually works across one minor version of the v1 API, but align the two.
- On the next deploy `openclaw-mcp-install` reinstalls from the updated lockfile, and the `config.watch` hash change recreates the gateway, which then starts the new code.

### Karakeep MCP upstream dependency maintenance

Review of `@karakeep/mcp` per [Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance), dated 2026-12-13. Flag: **well maintained**, confidence medium. The bundled code carries known low and moderate findings in a vendored dependency (see below); re-check them on every package bump.

| Evidence | Finding |
| - | - |
| Releases | Monthly npm releases from 0.31.0 (2026-02-22) to 0.36.0 (2026-12-06), see the [npm package](https://www.npmjs.com/package/@karakeep/mcp) |
| Publishing | Published from GitHub Actions with OIDC trusted publishing (`.github/workflows/mcp.yml`, `id-token: write`); npm provenance attestation present for 0.35.0 |
| Dependency tracking | No Renovate or Dependabot version-update configuration in the upstream repository (gap), but Dependabot alerts are acted on, for example [2026-11-25](https://github.com/karakeep-app/karakeep/commit/7cdd22e133fa77394058b8299b4dc3dc43cf8e34) and [2026-12-05](https://github.com/karakeep-app/karakeep/commit/c61d1660307f941c7702230058cbb854ad848482) |
| Security policy | `SECURITY.md` present; GitHub security advisories published, the latest on 2026-12-06 |
| Installation lockfile | `npm audit --package-lock-only --omit=dev` on the tracked lockfile: 0 vulnerabilities (2026-12-13). This covers the installed packages only, not the code inlined in the bundle below |
| Bundled code | `dist/index.js` is a single bundle with only `node:` imports; the packages installed next to it are not loaded at runtime. From upstream's `pnpm-lock.yaml` at `v0.35.0` and the MCP TypeScript SDK lockfile at `@modelcontextprotocol/server@2.4.0`, it inlines `@modelcontextprotocol/server` and `core` 2.4.0, `zod` 4.6.7, `turndown` 7.2.0, `@mixmark-io/domino` 2.2.0, `openapi-fetch` 0.13.8, `typescript-parsec` 0.3.4, and the SDK-vendored `ajv` 8.18.0, `ajv-formats` 3.0.1, `fast-uri` 3.1.8, `fast-deep-equal` 3.1.3, `json-schema-traverse` 1.0.0 and `require-from-string` 2.0.2. OSV (2026-12-13) reports advisories only for `fast-uri` 3.1.8: GHSA-333x-w4r6-6crp and GHSA-xhq7-xmqj-769h (low), GHSA-w74x-v6f9-j3xg and GHSA-wjr9-j795-jxcr (moderate), all fixed in 3.1.9. None is high or critical, so none blocks adoption. They concern URI parsing and normalization in the SDK's JSON Schema validator; this server makes no access decision on such URIs, so reachability is judged low (not exercised in testing). 0.36.0 still bundles server 2.4.0; the fix is upstream (Karakeep moving to `@modelcontextprotocol/server` 2.5.0, which locks `fast-uri` 3.1.9) |
| License | AGPL-3.0; installed at deploy time, not redistributed by this repository |
| Runtime | Node 24.22.1 from the already pinned OpenClaw image; no new image adopted |

## TREK Access (Read-Only)

OpenClaw can read the owner's trips, reservations and flights in TREK (`services/trek`) through TREK's built-in MCP endpoint. The goal is a dedicated `trek` agent that answers questions such as "When do I need to leave for KL1267?" and cannot change anything. It follows the [Karakeep Access (Read-Only)](#karakeep-access-read-only) model and uses the same Internal API gateway network. Its agent and MCP server are tracked in `services/openclaw/config` (see [Agent and MCP Configuration as Code](#agent-and-mcp-configuration-as-code)).

<!-- dprint-ignore -->
!!! warning "Validated with synthetic data only"
    The setup was tested end to end on a disposable TREK 5.3.0 with synthetic
    data, through the real Traefik image and the repository's router rule
    (see [TREK validation](#trek-validation)). It has not been run on
    `svlnas`, against the real TREK data, through the Control UI, with
    `tools.effective` on a running gateway, or with a real model. The 1-hour
    token expiry was simulated, not waited out.

### TREK MCP design

```mermaid
flowchart LR
    INST["openclaw-mcp-install"] -->|"npm ci"| MCP[("./mcp")]
    MCP -->|"read-only"| OC["openclaw: gateway + stdio mcp-remote bridge"]
    OC -->|"api-openclaw"| EP["Traefik :8446 internal-api + ipAllowList"]
    EP --> RTR["trek-api-openclaw: ClientIP, POST token, POST/DELETE mcp"]
    RTR -->|"trek-frontend"| TK["trek: machine client, read scopes"]
```

- **Machine client**: TREK 5.3.0 offers OAuth 2.1 machine clients (`client_credentials`), bound to the user that created them. The `openclaw-readonly` client allows only `trips:read`, `reservations:read` and `geo:read`. Its access tokens start with `trekoa_`, last 1 hour and come without a refresh token.
- **stdio bridge**: TREK serves MCP over HTTP at `/mcp`. OpenClaw starts the pinned `mcp-remote` (`dist/proxy.js`) as a stdio child, like the Karakeep server, and the bridge forwards MCP messages to `http://trek.internal-api:8446/mcp`. No MCP listener exists on the OpenClaw side. The child gets the MCP SDK default environment plus the configured `env`, which holds only `TREK_CLIENT_ID` and `TREK_CLIENT_SECRET`.
- **Token helper**: `services/openclaw/trek-mcp/trek-token.mjs` is the bridge's header command. It sends `POST /oauth/token` (form-encoded `grant_type=client_credentials`, the client ID and secret, `scope=trips:read reservations:read geo:read`, no `resource`) to `http://trek.internal-api:8446/oauth/token`, refuses redirects and stops after 15 seconds. It accepts only a Bearer token that starts with `trekoa_` and whose granted scopes are all among the three read scopes, otherwise it exits 1. It prints `{"Authorization":"Bearer <token>"}` and never logs the token or the secret; errors name only the HTTP status or the reason.
- **Bridge flags**:
    - `--transport http-only`: Streamable HTTP without the SSE fallback. The bridge sends `POST` for calls and `DELETE` to close the session and works without `GET /mcp`, which the router does not admit (validated).
    - `--allow-http`: permits the plain-HTTP server URL. The hop stays on the internal `api-openclaw` bridge.
    - `--no-oauth`: turns off mcp-remote's own browser OAuth flow, so the only credential is the header from the helper.
    - `--header-command "node /opt/openclaw-mcp/trek/trek-token.mjs"`: runs the helper at startup and again when TREK answers 401.
- **Token refresh**: when the token expires, TREK answers 401, mcp-remote runs the helper again and retries the call once on the same MCP session (validated with a simulated expiry). Each helper run is one token request; TREK limits the token endpoint to 30 requests per minute per IP and client.
- **Audience**: without `resource`, TREK sets the audience to `APP_URL/mcp` (`https://trek.${DOMAINNAME}/mcp`) and checks that audience on `/mcp`, not the `Host` header. The router therefore needs no Host rewrite and uses TREK's existing `chain-internal-api-trek@file`.
- **MCP add-on**: `/mcp` answers 403 until the TREK administrator enables the MCP add-on.
- **Locked install**: `services/openclaw/trek-mcp/` tracks `package.json` (pins `mcp-remote` 0.20.0), `package-lock.json` (sha512 integrity for all 13 packages), `.npmrc` (the same settings as Karakeep's) and `trek-token.mjs`.
- **Installer**: `openclaw-mcp-install` installs Karakeep and TREK, each in its own `sh -e` run, so a failure of one still lets the other update; the container exits 1 if either failed. The TREK run copies the four tracked files to a staging directory, runs `npm ci` under `timeout 55`, checks `node_modules/mcp-remote/dist/proxy.js`, writes the `.installed` stamp (sha256 of the four files) and swaps the result into `./mcp/trek`, so the helper sits next to `node_modules`. Its log lines are "TREK MCP installed from the lockfile" and "TREK MCP install is current", and its failure markers are `.trek.failed` and `.trek.retry`, separate from Karakeep's. The swap, retry and restart behaviour is the same as in [Karakeep MCP design](#karakeep-mcp-design).
- **Restart on package changes**: the gateway label is `config.watch=config,config-check,karakeep-mcp,trek-mcp`. `dccd.sh` hashes each listed path on its own and combines the results, so a change to the TREK package, lockfile or helper recreates the gateway after the installer has finished.
- **Router**: `trek-api-openclaw` on the `internal-api` entrypoint matches ``Host(`trek.internal-api`) && ClientIP(`172.30.100.40/29`) && ((Method(`POST`) && Path(`/oauth/token`)) || ((Method(`POST`) || Method(`DELETE`)) && Path(`/mcp`)))``, uses `chain-internal-api-trek@file` and forwards to the `trek` service, with access logs and metrics on.
- **No new network**: Traefik's `api-openclaw` attachment carries the alias `trek.internal-api` next to `karakeep.internal-api`. TREK joins no OpenClaw network.

### Why this path

Chosen: a TREK OAuth 2.1 machine client (`client_credentials`) limited to read scopes, with the locked `mcp-remote` stdio bridge and a token header command, over the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway). No own-built image and no write-capable credential is involved.

| Rejected option | Reason |
| - | - |
| OpenClaw native MCP OAuth (`auth: "oauth"`) | Supports only `authorization_code` with refresh, not `client_credentials`. Its MCP SDK also requires the protected-resource metadata `resource` to match the server URL; TREK advertises `https://trek.${DOMAINNAME}/mcp` (derived from `APP_URL`), so `http://trek.internal-api:8446/mcp` fails. It would need the public hostname and bypass the Internal API gateway, plus a browser sign-in and a refresh token. A dynamically registered client that names no scopes is allowed every non-plugin scope, writes included, and TREK's consent screen pre-selects them, so read-only would rest on that registration and the consent choice |
| TREK static MCP token (`trek_...`) | Full access including writes, and deprecated by TREK |
| Read-only Public API v1 key | No existing MCP server or OpenClaw tool can call it (`web_fetch` blocks private addresses), so it needs own-built code, and the Public API lacks the reservation and flight detail |
| `mcp-remote` built-in `--client-credentials` | Refuses a non-HTTPS token endpoint other than loopback; `--allow-http` does not extend to the authorization server |
| `mcp-oauth2-proxy` npm package | Single maintainer, 2 stars, v0.2.1; not trusted with the client secret |

### TREK read-only layers

| Layer | Setting | Enforced by |
| - | - | - |
| Client Allowed Scopes | The `openclaw-readonly` machine client allows only `trips:read`, `reservations:read` and `geo:read`. A token request for any other scope returns 400 `invalid_scope` | TREK |
| Token request | The helper requests exactly the three read scopes and rejects a token that carries any other scope, is not a `trekoa_` token or is not a Bearer token | `trek-token.mjs` |
| Tool registration | TREK registers only the tools whose scope the token carries: 48 tools, all read-only. Write tools return "Tool ... not found" | TREK |
| Gateway allowlist | `trek-api-openclaw` admits only `POST /oauth/token` and `POST` or `DELETE` on `/mcp`, pinned with `ClientIP` to the `api-openclaw` subnet. Any other method, path, consumer subnet or host returns a Traefik 404. The router cannot see which tool a `POST /mcp` calls (the tool name is in the JSON-RPC body), so read-only on `/mcp` comes from the token scopes | Traefik |
| MCP tool filter | `toolFilter.include` limited to seven raw tool names. Other TREK tools and new upstream tools stay hidden until added | OpenClaw |
| Per-agent tool policy | The `trek` agent allows only the seven `trek__*` tools. The `main` agent denies `trek__*` and the tools that could read the client secret | OpenClaw |

The seven tools are `list_trips`, `get_trip_summary`, `list_reservations`, `list_upcoming_reservations`, `get_trip_flight_status`, `get_airport` and `search_airports`. `list_trips` and `get_trip_summary` need no scope. Plugin tools need the opt-in `plugins:use` scope, which the client does not have.

### TREK limits

- **Process-wide secret**: `TREK_CLIENT_ID` and `TREK_CLIENT_SECRET` are environment variables of the whole gateway, from the shared `.env` (convention only, like `KARAKEEP_API_KEY`). The `main` agent cannot read them because its runtime, fs, secrets, terminal and gateway tools are denied.
- **Any TREK bearer is accepted on `/mcp`**: TREK also accepts a full-access web-session JWT or a static `trek_` token on `/mcp`, and the router cannot tell them apart. Never put either on the gateway; only the read-scoped machine client belongs there.
- **The client acts as the owner**: the machine client is bound to the owner's account and sees all of the owner's trips within the three scopes.
- **Network path from `main`**: `main` runs in the same gateway, which joins `api-openclaw`. From there the router admits only the token and MCP calls, a token needs the client secret, and OpenClaw's `web_fetch` blocks private addresses by default (source-derived).
- **Flight status is an estimate**: `get_trip_flight_status` makes TREK fetch open ADS-B feeds (egress from TREK). The result is an estimate without gates or cancellations.
- **Upcoming reservations can miss a flight**: `list_upcoming_reservations` uses the reservation time. A flight entered with only endpoint times can be absent there, so the agent should also use `list_reservations`.
- **No "when to leave" tool**: TREK has none. The agent works it out from the departure time and any "At the airport" buffer booking, so check its answer against the booking.
- **Order of config and secret**: `${VAR}` references are resolved at load. In OpenClaw 2026.12.10 a missing or empty variable is only a warning ("Missing env var ... feature using this value will be unavailable"), and the MCP server is unavailable. `openclaw-config-check` turns it into a failed deploy (validated with an empty `TREK_CLIENT_SECRET`), so `TREK_CLIENT_ID` and `TREK_CLIENT_SECRET` must be deployed before `openclaw.json` includes `config/mcp-servers.json5`.
- **Data leaves the host**: whatever the agent reads is sent to the model provider.

### Dedicated TREK agent

The TREK MCP server is the `trek` entry in `config/mcp-servers.json5` (the
locked `mcp-remote` bridge with its flags and the header command,
`${TREK_CLIENT_ID}` and `${TREK_CLIENT_SECRET}`, and the tool filter). The
whole `trek` agent is `config/agents/trek.json5`: workspace
`~/.openclaw/workspace-trek`, `agentDir` `~/.openclaw/agents/trek/agent`,
the [profile](#agent-profiles) (name `TREK`, description
`Read-only trips and flights`, three starter prompts and the TREK logo), the
allow list
of the seven `trek__*` tools and the group deny list, which also denies the
other integrations' tools, so only its own MCP server starts (see
[MCP servers per agent](#mcp-servers-per-agent)). Both are included from
`openclaw.json`, see
[Agent and MCP Configuration as Code](#agent-and-mcp-configuration-as-code).
The agent needs no `agents add`; OpenClaw creates its workspace on first use.
The tracked file keeps both variables as references, so the raw values are
never written to `openclaw.json`.

- `toolFilter.include` takes the raw MCP tool names; inside OpenClaw they become `trek__<tool>`, which the agent allow list uses.
- The `env` entry passes the client ID and secret to the bridge, and mcp-remote hands them on to the header command.
- `config/agents/main-tools.json5` is the whole `main` deny list and includes `trek__*` next to the Home Assistant and Karakeep entries.
- The global settings from the Home Assistant setup (agent-to-agent calls off, self-only session visibility, `agents.ownership` and `agents.defaults.systemAgent`) apply here too, from the same tracked files.

After the [one-time migration](#one-time-migration), run the `tools.effective` check for `main` from [Dedicated Home Assistant agent](#dedicated-home-assistant-agent). The same tools must show status `excluded`, and no `trek__*` tool may be listed. Optionally run `tools.effective` with the `trek` session key as well; only the seven allow-listed tools should be `available`.

Optional, not scripted:

- **Binding**: a peer binding works like the Home Assistant one, and the same `bindings` merge rules apply. The Control UI agent picker works without a binding.

Never reuse an `agentDir` between agents.

### TREK validation

The agent and MCP configuration now come from the tracked files in `services/openclaw/config`; the runs below used the earlier offline `config set` configuration, and [Config as code validation](#config-as-code-validation) repeats the end-to-end agent checks with the includes.

The validation ran on 2026-12-27 on rootless podman with the deployed image digests: TREK 5.3.0; the dhi.io Traefik 3.7.19 build with the repository's `traefik.yml` (Docker provider and ACME removed), `middlewares.yml` and `middlewares-chains.yml`, plus the router rule copied verbatim from the `trek` compose label into the file provider; and OpenClaw 2026.12.7 for the installer, the bridge and the agent. The networks used the production subnets: `api-openclaw` (`172.30.100.40/29`, Traefik with the `trek.internal-api` alias) and `api-trek` (`172.30.100.32/29`). TREK held a synthetic admin, one trip "Synthetic Oslo" with a synthetic flight "KL1267 AMS-OSL" (made-up times), a read-only machine client and a second client that also allowed write scopes.

| Check | Result |
| - | - |
| `openclaw-mcp-install` | Both servers installed (Karakeep 10 packages, TREK 13). A second run without registry access reported both as current, and the Karakeep stamp matched the one the previous installer wrote |
| Failed TREK install | A tampered TREK lockfile failed with `EINTEGRITY` and exit 1, while Karakeep stayed current and the previous TREK install stayed in place. The next good run printed the restart warning |
| Bridge | `mcp-remote` over stdio as `3127`, on `api-openclaw` only: `initialize` succeeded (server "TREK MCP") with 48 tools, none write-like. `list_trips` and `list_reservations` returned the synthetic trip and KL1267. `create_trip`, `delete_trip` and `create_transport` returned "Tool ... not found" |
| Token expiry | With the token marked expired in TREK's database mid-session, the next call got 401, mcp-remote ran the helper again and retried once, and the call succeeded on the same MCP session |

| HTTP check from `api-openclaw` | Result |
| - | - |
| Allowed paths | `POST /mcp` without a token returned 401 from TREK. `POST /oauth/token` with the read scopes returned 200, with `trips:write` 400, and with a wrong secret 401 |
| Other methods and paths | Traefik returned 404 for `GET`, `PUT` and `PATCH` on `/mcp`, for `/mcp/`, `/MCP` and `/mcp%2Fx`, `GET /oauth/token`, `POST /oauth/register`, `POST /oauth/revoke`, `GET /oauth/userinfo`, both `/.well-known` OAuth metadata paths, `GET` and `POST /api/v1/trips`, `GET /api/trips`, `POST /api/oauth/clients`, `POST /api/auth/login` and `GET /` |
| Wrong host | `trek.example.test`, `karakeep.internal-api` and the raw Traefik address returned 404 |
| Other consumer | From `api-trek` (another consumer, given the alias) `POST /mcp` and `POST /oauth/token` returned 404 |
| Logging | Traefik logs held no `trekoa_` token and no client secret. Denied calls were access-logged with source IP, method and path |
| Data | 1 trip and 1 reservation afterwards. All 9 issued tokens carried only the three read scopes |

| OpenClaw check | Result |
| - | - |
| Offline config | `agents add trek` and the phase 1 and phase 2 batches applied. `openclaw.json` kept `${TREK_CLIENT_ID}` and `${TREK_CLIENT_SECRET}` literal, and no secret or token was anywhere in the state directory |
| MCP probe | `openclaw mcp probe trek` listed 7 tools |
| `trek` agent | With `openclaw agent --local` and a stub OpenAI-compatible model, the `tool_search` catalog held exactly the 7 allowed tools. `trek__list_reservations` returned KL1267 wrapped in an `EXTERNAL_UNTRUSTED_CONTENT` block |
| Filtered tools | Dispatching `trek__create_trip` and `trek__delete_trip` returned "Unknown tool id" |
| `main` agent | No TREK tools in its catalog; dispatching `trek__list_trips` returned "Unknown tool id" |

After main moved to OpenClaw 2026.12.10, the installer (both servers installed from the lockfiles) and the offline configuration (`agents add trek`, both phases, `openclaw mcp doctor`: `trek: ok`) were run again on that image.

Not tested: `svlnas`, real TREK data, the Control UI, `tools.effective` on a running gateway, a real model, and a real 1-hour expiry.

### TREK prompt injection

Trip titles, notes, places, reservation details and TREK's own MCP server instructions are untrusted content and can carry instructions aimed at the model. Mitigations:

- The read scopes are enforced by TREK: write tools are not registered for the token, so writes are refused even if the model is manipulated.
- The tool allow list exposes only seven read tools.
- The `trek` agent has no web, browser, exec, fs, messaging, sessions or automation tools, and agent-to-agent calls are off.
- The `main` agent denies `trek__*` and cannot read the environment.
- OpenClaw marks MCP results as untrusted external content.

Misleading answers and leakage of read data to the model provider remain possible.

### TREK setup steps (user)

1. In TREK as administrator, make sure the MCP add-on is enabled in the admin add-ons settings.
2. In TREK, open **Settings > Integrations > OAuth 2.1 Clients > New Client**. Set **Application Name** to `openclaw-readonly`, turn on **Machine client (no browser login)**, and under **Allowed Scopes** select only **View trips & itineraries**, **View reservations** and **Maps, geocoding & transit**. Select **Register Client** and copy the Client ID and the Client Secret; the secret is shown only once.
3. On the Windows workstation, in the checkout of the pull request branch, run the following. `Invoke-SopsOp` prompts for each value; commit only the ciphertext:

    ```powershell
    mise install
    Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable TREK_CLIENT_ID, TREK_CLIENT_SECRET
    ```

4. After the merge, on `svlnas` with the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh` sourced, run `dccd-all`. It deploys the `trek-api-openclaw` router, the Traefik alias and the OpenClaw installer, and decrypts the secret. `sudo docker logs openclaw-mcp-install` must show "TREK MCP installed from the lockfile" or "TREK MCP install is current". The secret is now in the gateway environment, and the `main` agent cannot read it while `config/agents/main-tools.json5` denies the runtime, fs, secrets, terminal and gateway tools.
5. Run the [one-time migration](#one-time-migration) in Agent and MCP Configuration as Code. It adds the `trek` agent and server and ends with the `tools.effective` check for `main` (no `trek__*` tool). Until the migration, the OpenClaw deploy in step 4 fails on purpose and the gateway stays stopped.
6. In the Control UI, select the `trek` agent and ask "When do I need to leave for KL1267?". It should list the flight. Then ask it to delete a trip and confirm that it cannot (it has no tool for that). If it fails, check `sudo docker logs --tail 50 openclaw` for the MCP start and `sudo docker logs traefik` for `trek-api-openclaw` 4xx lines. Successful calls are counted in `traefik_router_requests_total{router="trek-api-openclaw@docker"}`.

### TREK client rotation

1. In TREK, open **Settings > Integrations > OAuth 2.1 Clients** and select **Rotate Secret** on `openclaw-readonly`. Copy the new secret; it is shown only once. Rotation invalidates all sessions of the client, so the `trek` agent's calls fail until step 3.
2. Store the new secret with `Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable TREK_CLIENT_SECRET` and merge.
3. Run `dccd-app openclaw`; the redeploy restarts the gateway with the new secret.

### Enabling more TREK tools

A tool within the three read scopes needs only its raw name in the `trek` entry's `toolFilter.include` in `config/mcp-servers.json5` and its `trek__<tool>` name in the allow list in `config/agents/trek.json5`, changed in a pull request. The router needs no change, because every MCP call is a `POST /mcp`.

A tool that needs another scope needs a new TREK client with that scope in **Allowed Scopes**, a reviewed change to `SCOPES` in `services/openclaw/trek-mcp/trek-token.mjs` (the helper also checks the granted scopes against that list), and matching updates to `tests/openclaw/trek-gateway.bats`. Never add write scopes: TREK writes belong to the deterministic airport buffers job, not to an agent. Plugin tools need `plugins:use` and stay out of this setup.

### TREK MCP bridge upgrades

- Renovate opens a pull request labelled `merge: manual` for `mcp-remote` (npm manager, limited to `services/openclaw/trek-mcp/package.json`).
- Review the release notes for changes to `--header-command`, `--no-oauth`, `--allow-http` and `--transport http-only`, and for the bundled MCP SDK version. Re-run `npm audit` on the updated lockfile, check the advisories for the bundled versions, and update the evidence table below.
- On the next deploy `openclaw-mcp-install` reinstalls from the updated lockfile, and the `config.watch` hash change recreates the gateway, which then starts the new bridge.

### TREK MCP bridge upstream dependency maintenance

Review of `mcp-remote` per [Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance), dated 2026-12-27. Flag: **partial**, confidence medium. Releases and merges are active, but the upstream repository has no automated dependency updates and no security policy, and its bundle trails the latest MCP SDK.

| Evidence | Finding |
| - | - |
| Repository | [punkpeye/mcp-remote](https://github.com/punkpeye/mcp-remote), MIT, not a fork, about 1.7k stars. See the [npm package](https://www.npmjs.com/package/mcp-remote) |
| Releases | v0.18.2 to v0.20.0 between 2026-12-11 and 2026-12-26 |
| Contributions | 8 pull requests merged from 2026-12-17 to 2026-12-26, from several contributors |
| Publishing | npm provenance attestation present for 0.20.0 |
| Dependency tracking | No Renovate or Dependabot configuration and no dependency-update commits since 2026-09-01 (gap) |
| Security policy | No `SECURITY.md` (gap) |
| Bundled code | `dist` bundles `@modelcontextprotocol/client` 2.4.0 (latest 2.6.0), `zod` 4.6.7, `eventsource` 3.0.7 and `pkce-challenge` 5.0.1 |
| Runtime dependencies | `undici` 7.30.5, `open` 10.2.0 (browser launch, unused with `--no-oauth`) and `strict-url-sanitise` 0.0.1 |
| Installation lockfile | `npm audit` on the tracked lockfile: 0 vulnerabilities (2026-12-27) |
| Advisories | GitHub advisories checked for these exact versions: none apply (MCP SDK advisories cover versions below 1.32.0, `zod` below 4.6.6, `undici` 7 below 7.30.1, `mcp-remote` up to 0.1.38) |
| Image scans | The `./mcp` installs are not covered by the Trivy image scans |
| Header command | `--header-command` runs through a shell, but the command string is fixed in `config/mcp-servers.json5` and not influenced by the server |
| Runtime | Node from the already pinned OpenClaw image; no new image adopted |

## ops-watch Collector (Shadow Mode)

ops-watch is a read-only OpenClaw agent that summarises log and metric
anomalies, designed in
[#1856](https://github.com/DevSecNinja/truenas-apps/issues/1856). This section
covers piece P1b: a deterministic collector that writes one redacted report a
day. Nothing reads the report yet (shadow mode). P1b adds no model, no
Telegram channel and no gateway change; the gateway starts reading the reports
in P1c.

<!-- dprint-ignore -->
!!! warning "Validated with synthetic data only"
    The queries ran on 2026-12-30 against disposable VictoriaLogs v1.56.0 and
    VictoriaMetrics v1.159.0 containers (the production digests) with
    synthetic data. Every step returned data, and the report held the
    expected `endpoint_failures`, `errors_spike` and a merged, redacted
    `new_error_patterns` sample. `tests/openclaw/ops-watch.bats` covers the
    isolation, the routers, redaction, thresholds, the disabled report and
    the size cap. Nothing has run on `svlnas`.

### ops-watch design

```mermaid
flowchart LR
    COL["ops-watch-collector (3153)"] -->|"api-ops-watch"| EP["Traefik :8446 internal-api: ClientIP, GET, exact paths, token"]
    EP -->|"token stripped"| VL[("victoria-logs")]
    EP -->|"token stripped"| VM[("victoria-metrics")]
    COL -->|"report.json"| REP[("./ops-watch/data/report")]
    REP -.->|"P1c: group read, read-only"| GW["openclaw gateway (later)"]
```

- **Scheduler**: `collector.py` runs a loop that writes `state/heartbeat` every minute and starts `collector.py --once` as a subprocess once a day at `RUN_AT` (`07:00`, container local time from `tz.env`). Right after a start it also runs when today's run time has passed and `state/last_run` does not hold today's date. A run that only wrote a `disabled` report does not count once the token is present, and a `partial` or failed run is retried hourly until one completes. A run times out after 15 minutes.
- **Code changes**: each run starts a new Python process from the read-only `./ops-watch/collector` mount, so a merged change applies on the next run without recreating the container. The path is deliberately not in the gateway's `config.watch`, so a collector change never recreates the gateway.
- **Fixed queries**: the queries are constants in `collector.py`. No model ever writes or sees a query.
- **Router path**: the collector calls `http://victoria-logs.internal-api:8446` and `http://victoria-metrics.internal-api:8446` through the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway), with the `X-Ops-Watch-Token` header. Victoria has no authentication of its own, so the routers run under an approved [exception](../ARCHITECTURE.md#exception-victoria-internal-api-routers-without-app-auth); the router rules are in [Victoria: ops-watch Internal API Routers](victoria.md#ops-watch-internal-api-routers).
- **Health check**: healthy while `state/heartbeat` is younger than 300 s. A failed query shows as `status: partial` in the report, not in Docker health, so a Victoria outage does not turn OpenClaw deploys red.

### ops-watch isolation

| Control | Setting |
| - | - |
| Identity | `svc-app-ops-watch` (`3153:3153`), an extra account of the `openclaw` entry in `truenas-apps.json`, provisioned by `sudo bash scripts/truenas-prep-app.sh openclaw` since #1858. Not the gateway's `3127` |
| Network | `api-ops-watch` only: internal, IPv4-only, `172.30.100.192/29`, created by `_bootstrap`. Traefik joins it at `172.30.100.198`; `arr-egress-init` is attached only so that `_bootstrap` creates it |
| Gateway | Does not join `api-ops-watch` and mounts nothing from `./ops-watch` |
| Mounts | `./ops-watch/collector` (read-only), `./ops-watch/data/report` and `./ops-watch/data/state`. No `./data`, `./config`, `./backups`, `.env` file or Docker socket |
| Environment | No `env_file: .env`. Compose interpolates only `OPS_WATCH_VICTORIA_TOKEN` from `.env`; the other variables are fixed in `compose.yaml`, plus `tz.env` |
| Runtime | `dhi.io/python:3.14-debian13`, standard library only; read-only root, `cap_drop: ALL`, `no-new-privileges`, `/tmp` tmpfs (`noexec,nosuid`, 16 MB), `mem_limit: 128m`, `pids_limit: 100` |
| Init | `ops-watch-init` (busybox, `network_mode: none`) touches only `./ops-watch/data`. `state/` is private to `3153`; `report/` is `3153:3127` with setgid, so the gateway can read the reports through its group in P1c |

### What the collector reads

Every query reads the Docker container log stream (`{job="docker"}`) or two
counters. The host journal and the TrueNAS syslog are not read. Windows are
rolling: the newest 24 h window ends at the run time.

| Step | Endpoint | Query |
| - | - | - |
| `logs` | VictoriaLogs `/select/logsql/stats_query` | Per `compose_project` and `container`, per 24 h window for the last 8 windows: all lines, error lines and warn lines. Error and warn lines match case-variant word filters (for example `error`, `ERROR`, `ERR`, `fatal`, `panic`, `Traceback`; `warn`, `WARNING`, `WRN`) |
| `silence` | VictoriaLogs `/select/logsql/stats_query` | Lines per container in the last 6 h, for log freshness |
| `patterns` | VictoriaLogs `/select/logsql/query` | Error lines normalised with `collapse_nums prettify`, per container: the last 24 h against the 7 days before |
| `gatus` | VictoriaMetrics `/api/v1/query` | `increase(gatus_results_total{success="false"}[1d])` per Gatus group and endpoint, for 8 days through `offset` |
| `http_5xx` | VictoriaMetrics `/api/v1/query` | `increase(traefik_router_requests_total{code=~"5.."}[1d])` per Traefik router, for 8 days through `offset` |

### ops-watch findings

The report lists the findings in this order of severity. "Median" is the
median of the 7 baseline days.

| Kind | Raised when |
| - | - |
| `ingest_drop` | All log lines in 24 h are below 10 % of the baseline median. Vector or the pipeline into VictoriaLogs is down; without this finding a dead pipeline would look like a quiet day, a blind spot that Dozzle, which reads Docker directly, would otherwise cover |
| `log_silence` | A container logged no line in 6 h where the baseline expects at least 20 lines in 6 h |
| `endpoint_failures` | A Gatus endpoint had any failed result in 24 h |
| `errors_spike` | A container's error lines in 24 h are at least `max(20, 3 x median)` and above the median |
| `http_5xx` | A router's 5xx responses in 24 h are at least `max(10, 3 x median)` and above the median |
| `errors_after_quiet_week` | A container logged error lines in 24 h after 7 days without any, and no `errors_spike` was raised |
| `new_error_patterns` | Error patterns in 24 h that the container did not log in the 7 days before. Carries up to 3 redacted samples, marked `untrusted_samples` |

Container restarts are not collected yet: there are no per-container metrics
until [#1665](https://github.com/DevSecNinja/truenas-apps/issues/1665).

The thresholds can be overridden with environment variables on
`ops-watch-collector`. `compose.yaml` sets none of them today.

| Variable | Default | Effect |
| - | - | - |
| `HISTORY_DAYS` | `8` | Windows per run: the last 24 h plus the baseline days; also the number of dated reports kept |
| `ERROR_MIN` | `20` | Minimum error lines for `errors_spike` |
| `ERROR_FACTOR` | `3` | Median multiplier for `errors_spike` and `http_5xx` |
| `FIVEXX_MIN` | `10` | Minimum 5xx responses for `http_5xx` |
| `SILENCE_HOURS` | `6` | Freshness window for `log_silence` |
| `SILENCE_MIN_EXPECTED` | `20` | Lines the baseline must expect in that window before `log_silence` applies |
| `INGEST_DROP_PERCENT` | `10` | `ingest_drop` threshold, in percent of the baseline median |
| `MAX_PATTERNS` | `3` | Samples per `new_error_patterns` finding |
| `PATTERN_CHARS` | `160` | Maximum length of a sample |
| `REPORT_MAX_BYTES` | `65536` | Report size cap |
| `REQUEST_INTERVAL_SECONDS` | `0.5` | Pause before each query |
| `COUNTS_ONLY_PROJECTS` | `trek,pocket-id,traefik` | Projects that never get samples, see [Redaction](#ops-watch-redaction) |

### ops-watch redaction

The report holds counts, names (projects, containers, Gatus endpoints and
Traefik routers) and the `new_error_patterns` samples. Before a sample is
written, the collector replaces:

- control and bidi characters (with a space)
- JWTs (`<jwt>`) and `Bearer` or `Basic` values (`<secret>`)
- the value of a `key=value` or `key: value` pair whose key looks like a token, secret, password, API key, auth, session, cookie, code, signature, credential or private key (`<redacted>`)
- user agents (`<user-agent>`) and URL query strings (`?<query>`)
- email addresses (`<email>`) and IPv4 and IPv6 addresses (`<ip>`)
- long hex runs (`<hex>`) and long base64 runs (`<b64>`)

A sample is cut to 160 characters. Patterns that become identical after
redaction are merged, and their hits are added up.

The TREK, Pocket ID and Traefik projects (with or without the `ix-` prefix)
are counts only (`COUNTS_ONLY_PROJECTS`): their logs can carry secrets or
personal data, so they never get samples.

Samples stay untrusted: anyone who can make a service log a line controls
part of its text. P1c must treat `untrusted_samples` as data, not as
instructions.

### ops-watch report

The collector writes `report.json` and a dated copy `report-YYYY-MM-DD.json`
(UTC date) to `./ops-watch/data/report`, on the host
`/mnt/vm-pool/apps/services/openclaw/ops-watch/data/report`. The 8 newest
dated copies are kept. Each file is written to a temporary name and then
renamed.

| Field | Content |
| - | - |
| `schema` | `1` |
| `generated_at` | Run time in UTC |
| `status` | `ok`, `partial` (at least one step failed) or `disabled` (no valid token, no query made) |
| `findings[]` | The findings above, in severity order |
| `errors[]` | One entry per failed step: the step name and the error class only, never a message. In a `disabled` report, the reason |
| `window_hours` | `24` |
| `baseline_days` | `7` |
| `lines_24h` | All log lines in the last 24 h; only when the `logs` step succeeded |
| `containers_seen` | Containers with log lines in the 8 windows; only when the `logs` step succeeded |
| `digest_id` | The first 16 hex characters of the sha256 of the findings |
| `truncated` | `true` only when findings were dropped for the size cap |

The report is capped at 64 KiB. Samples are dropped first, starting with the
lowest-severity finding, then the lowest-severity findings themselves.

The collector logs one JSON line per event to stdout (`started`, `disabled`,
`step_failed`, `report_written`, `run_finished`). The lines never contain a
sample or the token.

### ops-watch secret

`OPS_WATCH_VICTORIA_TOKEN` must hold the same value in both files:

| File | Used by |
| - | - |
| `services/openclaw/secret.sops.env` | `ops-watch-collector`, which sends it as `X-Ops-Watch-Token` |
| `services/victoria/secret.sops.env` | The Victoria router labels, which compare the header with it |

Neither file has it yet. The owner adds it after the merge, from the
repository checkout on the Windows workstation. Paste the same value at both
`Invoke-SopsOp` prompts, then clear the variable and the clipboard. Commit only
the ciphertext:

```powershell
$token = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLower()
Set-Clipboard -Value $token
mise install sops
Invoke-SopsOp -File services/victoria/secret.sops.env -Variable OPS_WATCH_VICTORIA_TOKEN
Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable OPS_WATCH_VICTORIA_TOKEN
Remove-Variable token
```

While the token is missing or is not 64 lowercase hex characters, each run
writes a `disabled` report and makes no query, and the `HeaderRegexp` guard
keeps both routers unmatchable. Different values in the two files make every
query fail with `HTTPError`, and the report shows `status: partial`.

### ops-watch rollout

Prerequisite: #1858 is merged and `sudo bash scripts/truenas-prep-app.sh openclaw`
has run, so `svc-app-ops-watch` exists. Run on `svlnas` with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced.

1. The owner adds `OPS_WATCH_VICTORIA_TOKEN` to both files ([ops-watch secret](#ops-watch-secret)) and merges.
2. Create `api-ops-watch` before Traefik needs it. Traefik fails to start while an external network is missing:

    ```sh
    dccd-app _bootstrap
    ```

3. Deploy the rest. Traefik joins `api-ops-watch`, the Victoria routers get the token, and OpenClaw starts `ops-watch-init` and `ops-watch-collector`:

    ```sh
    dccd-all
    ```

If a scheduled deploy started the collector before the token existed, it
wrote a `disabled` report. Once the token is deployed, the recreated
collector runs again within a minute; no manual step is needed.

### ops-watch verification

None of these checks has been run on `svlnas` yet.

1. The collector logs a `report_written` line with `"status": "ok"`, and the report is readable:

    ```sh
    sudo docker logs ops-watch-collector
    sudo cat /mnt/vm-pool/apps/services/openclaw/ops-watch/data/report/report.json
    ```

    A `disabled` event means the token is missing or malformed. `step_failed` lines with `HTTPError` usually mean the two files hold different values, or Victoria was not redeployed.

2. A request from another container returns `404`. The gateway reaches Traefik's `internal-api` entrypoint over `api-openclaw` (`172.30.100.46`), but both routers pin `ClientIP` to `api-ops-watch`:

    ```sh
    sudo docker exec openclaw node -e 'require("http").get({host: "172.30.100.46", port: 8446, path: "/select/logsql/query", headers: {Host: "victoria-logs.internal-api"}}, (r) => { console.log(r.statusCode); process.exit(0); }).on("error", (e) => { console.log(e.code); process.exit(1); })'
    ```

3. `sudo docker inspect --format '{{.State.Health.Status}}' ops-watch-collector` prints `healthy`.

### ops-watch shadow week

Before P1c gives the gateway read access, review 7 daily reports
(`report-YYYY-MM-DD.json`) for:

- **Leaks**: any secret, token, email address, IP address, host name or personal data in `untrusted_samples` that the redaction missed. Fix the redaction or add the project to `COUNTS_ONLY_PROJECTS` before P1c.
- **Noise**: findings that need no action. Tune the thresholds before P1c.
- **Status**: `ok` on every day; a `partial` report names the failed step in `errors[]`.

### ops-watch limits

- **No restarts**: container restarts are not collected until per-container metrics exist ([#1665](https://github.com/DevSecNinja/truenas-apps/issues/1665)).
- **Time zone**: `RUN_AT` uses the container's local time from `TZ` in `tz.env`. A missing or unresolvable zone moves the run to `07:00` UTC. The windows, `generated_at` and the dated file names always use UTC.
- **No heartbeat monitor yet**: the Gatus heartbeat arrives in P1c, because Gatus refuses an external endpoint with an empty token. Until then, a stopped collector shows only in Docker health and in an old `generated_at`.
- **Redaction is pattern-based**: host names are not redacted, and a secret in an unknown format can pass. The shadow week checks for this.
- **Token in the gateway environment**: the gateway loads the whole `.env`, so it also holds `OPS_WATCH_VICTORIA_TOKEN`. It cannot use it: the gateway is not on `api-ops-watch`, both routers pin `ClientIP` to that subnet, and the `main` agent's deny list keeps the environment out of reach.
- **Label secret**: the Victoria router rules carry the token, so it is readable through `docker inspect` and Dozzle, like the Dozzle MCP header token.
- **Full read scope**: the router path list cannot restrict the query. A holder of the token on `api-ops-watch` can read every stored log and metric, see the [exception](../ARCHITECTURE.md#exception-victoria-internal-api-routers-without-app-auth).

### ops-watch upstream dependency maintenance

`ops-watch-collector` reuses `dhi.io/python:3.14-debian13` with the same digest
as the TREK exporter, so no new image is adopted. The review evidence is in
[TREK exporter: Upstream Dependency Maintenance](trek-export.md#upstream-dependency-maintenance).
The collector uses the Python standard library only, so there are no
third-party packages to track. `ops-watch-init` uses the same busybox digest as
`openclaw-init`.

## Troubleshooting

### Expected startup messages

On every start in Docker the gateway logs `Agent exec isolation unavailable: ... requires Delegate=yes and DelegateSubgroup=gateway (systemd 254+). Continuing with shared sampled memory protection`. It is an info-level message upstream ([openclaw/openclaw#215292](https://github.com/openclaw/openclaw/issues/215292)); Dozzle shows it as an error only because the text contains `Error:`. The container has no systemd delegation and a read-only cgroupfs, and it has no impact here because every agent denies `group:runtime`, so no agent can run exec.

### A chat waits about 30 s before the first answer

The first answer of a new chat takes about 30 s or more, and the gateway log
has lines such as:

```text
[bundle-mcp] failed to start server "trek" ... did not complete initialize within 30s
slow chat send 34520ms ... detail.attempt.bundle-tools.mcp-materialize=31103ms
```

`mcp-materialize` is the time spent starting MCP servers before the turn, and
the session key in the line (`agent:<agent>:...`) names the agent. OpenClaw
starts every MCP server that the agent does not deny as `<server>__*` and
waits up to 30 s for each. The deny globs in
[MCP servers per agent](#mcp-servers-per-agent) prevent this for `main` and
for every integration agent other than the server's own, so a slow `trek`
start delays only `trek` agent chats. If another agent's session shows a
server start, its deny list lacks that server's glob.

TREK facts that affect the `trek` start:

- **Session cap**: the TREK MCP server caps MCP sessions per user (`MCP_MAX_SESSION_PER_USER`). At the cap it evicts that user's coldest session.
- **Token limit**: `/oauth/token` allows 30 requests per minute per IP and client, and answers 429 quickly above that.
- **One session per chat**: every OpenClaw chat that starts the `trek` server opens its own TREK MCP session through `mcp-remote` and fetches a new token. With the deny globs only `trek` agent chats do that.

If the `trek` agent itself still times out, run these read-only checks on
`svlnas`. They print no token or secret:

```sh
sudo docker exec openclaw node -e 'const t=Date.now();try{require("child_process").execFileSync("node",["/opt/openclaw-mcp/trek/trek-token.mjs"],{stdio:["ignore","ignore","inherit"]});console.log("token ok ms",Date.now()-t)}catch(e){console.log("token failed ms",Date.now()-t)}'
sudo docker exec -w /app openclaw sh -c 'a=$(date +%s%3N); node dist/index.js mcp probe trek >/dev/null 2>&1; echo "probe rc=$? ms=$(( $(date +%s%3N) - a ))"'
sudo docker logs --since 30m openclaw 2>&1 | grep -E 'bundle-mcp|slow chat send' | tail -20
```

| Check | Expected |
| - | - |
| Token helper | `token ok ms` with a few hundred ms. `token failed ms` means the helper could not get a token; its error is on stderr |
| MCP probe | `probe rc=0` within a few seconds |
| Gateway log | The recent `bundle-mcp` and `slow chat send` lines; a `trek` start should appear only for `agent:trek:...` sessions |

### `openclaw qr` fails with `Gateway is only bound to loopback`

The gateway config bind is loopback, so `qr` has no public URL to embed. Set
`gateway.publicOrigin` and `plugins.entries.device-pair.config.publicUrl` as
described in [step 5](#5-optional-ios-app), restart the container, and run `qr`
again.

### The iOS app cannot connect to the gateway

Check these causes in order:

- The phone is not connected to WireGuard or on the corporate network. `svlnas`
    is not reachable from the internet, and there is no public DNS record for the mobile hostname.
- The phone does not use AdGuard as DNS, so `openclaw-mobile.${DOMAINNAME}`
    does not resolve. Test it from the phone's network.
- The app is configured with the Entra-protected `openclaw.${DOMAINNAME}`
    hostname instead of `openclaw-mobile.${DOMAINNAME}`. Generate a fresh setup
    code after fixing the config in [step 5](#5-optional-ios-app).
- The client source IP is outside `mobile-ipallowlist` (403 from Traefik).
    The client must be in `192.168.2.0/24` (WireGuard) or `192.168.10.0/24`
    (corporate network). It is not if, for example, it is on mobile data or a
    different LAN. Check the client IP
    in the Traefik access log and add subnets in
    `services/traefik/config/rules/middlewares.yml` if needed.
- The setup code expired or was already used. Run `qr` again.
- The device is still pending approval. Run `devices list` and
    `devices approve <requestId>`.

### `EACCES` on `openclaw.json` or `chown: /data: Permission denied`

Symptoms:

- The gateway crash-loops with `EACCES: permission denied, open '/home/node/.openclaw/openclaw.json'`
- The `openclaw-init` log shows `chown: /data: Permission denied` or `find: /data: Permission denied`

This error has two separate causes. Check both.

#### Cause 1: wrong ownership in `./data`

The `chown: /data: Permission denied` symptom comes from this cause. OpenClaw creates `./data` as `3127:3127` with mode `0700` and its files
with mode `0600`. A file in `./data` owned by another UID (for example `root`,
created by a command run as root) is unreadable for the gateway. The init
container needs `DAC_OVERRIDE` in addition to `CHOWN` to open `./data` on repeat
deployments, and it now fails the deploy instead of tolerating chown errors.

<!-- dprint-ignore -->
!!! warning "Never run OpenClaw CLI commands as root"
    Use `sudo docker exec openclaw ...` without `-u root`. Files created as
    root in `./data` break the gateway until the ownership is repaired.

One-off recovery on `svlnas`:

```sh
cd /mnt/vm-pool/apps/services/openclaw
sudo ls -lan data
sudo chown -R 3127:3127 data
dccd-app openclaw
```

The `ls` shows which entries have a different owner. After the `chown`,
`dccd-app` redeploys the stack and `openclaw-init` completes cleanly.

#### Cause 2: unreachable parent directory `/home/node`

Symptoms: the same `EACCES` on `openclaw.json` (the error hint suggests
`chown 3127 ...`), even though all of these are true:

- `./data` and `openclaw.json` are owned by `3127:3127` with modes `0700` and `0600`
- No ACLs are set on `./data`
- `openclaw-init` completes successfully
- Even `ls /home/node/.openclaw` fails inside the container as UID `3127`

Cause: in the image, `/home/node` is owned by the image's `node` user (UID/GID
`1000`) with mode `0700`, the Debian `useradd` default. The container runs as
`3127:3127`, so it cannot traverse `/home/node` to reach the `./data` bind mount
at `/home/node/.openclaw`. The ownership of `./data` is irrelevant while the
parent is unreachable. This was seen with `ghcr.io/openclaw/openclaw:2026.11.6`.
Upstream only adds `chmod 0755 /home/node` in later Dockerfiles.

Fix: `compose.yaml` mounts a tmpfs on `/home/node` with `uid=3127,gid=3127,mode=0700`.
This ships with the stack, so redeploy with `dccd-app openclaw` if you still see
the error. The `./data` bind mount overlays the tmpfs at `/home/node/.openclaw`.

To confirm the image still has the restrictive parent directory:

```sh
sudo docker run --rm --user 3127:3127 --entrypoint sh ghcr.io/openclaw/openclaw:<tag> -c 'ls -ldn /home/node'
```

Output such as `drwx------ ... 1000 1000 ... /home/node` confirms the cause.

<!-- dprint-ignore -->
!!! note "The earlier chown symptom was real but separate"
    The `chown: /data: Permission denied` failure and the `DAC_OVERRIDE`
    requirement from cause 1 were genuine problems. They are unrelated to the
    `/home/node` permissions, so fixing one does not fix the other.

### Memory search reports an embedding provider error

Typical causes are no embedding models for the GitHub plan, an expired Copilot
login, or a discovery timeout on the Copilot `/models` endpoint. Check in order:

- Run `sudo docker exec openclaw node dist/index.js models status` to confirm
    that the Copilot profile is present.
- Re-run the [device login](#2-github-copilot-login-default-provider) from
    step 2.
- As a temporary keyword-only fallback, set `memory.search.provider` to `none`
    and restart, as described in
    [step 7](#7-optional-github-copilot-memory-search-embeddings).
- `"stale": true` with "index was built for model fts-only" means the index
    must be rebuilt. Follow the rebuild in
    [step 7](#7-optional-github-copilot-memory-search-embeddings).
- `StateDatabaseAccessError ... offline maintenance` right after a restart is
    transient. Wait with the readiness one-liner from step 7.2.

## Database Backup

**Classification**: the SQLite stores under `./data` (global and per-agent
state, including the protected secret store) are a database.

**Status**: native encrypted archive, Gateway-scheduled. This is a reviewed
exception to the `*-db-backup` sidecar convention. It is implemented but pending
operator rollout: nothing has run on `svlnas` yet, and the backup stays off
until you run the [one-time setup](#one-time-setup).

<!-- dprint-ignore -->
!!! note "Sizing and flags (svlnas dry-run, still being confirmed)"
    The state directory is about 1.6 GiB and the dry-run plans one `state`
    asset covering the whole directory, workspace included. Decisions:

    - **Memory**: archive staging lands on the `/tmp` tmpfs, which counts
      against the container limit, so the default `MEM_LIMIT` is raised from
      2048m to 4096m. Measure the peak during the first manual archive and trim
      it if it is far lower.
    - **Flags**: `--exclude-migration-backups` omits Doctor's
      `*.pre-startup-migration-*.bak` originals, but in the pinned v2026.12.2
      CLI only `backup create` registers it. `backup enable` rejects it, so
      scheduled archives include those originals. Use the flag on the manual
      archive only. The workspace stays included, and
      `--exclude-worktree-templates` stays off unless `sudo du -sh` of the
      template directories shows it matters.
    - **Not excludable**: `state/openclaw-quarantine.sqlite` is a managed
      store and no flag omits it.

All commands below are upstream-derived and untested on this host. Always pass
`--to local-backups`: the default archive path of a bare `backup create` is under
`/app`, which is read-only in this container, so it fails.

### Overview

OpenClaw backs itself up. A Gateway-owned scheduled job creates a verified,
encrypted full archive (`backup create --to`) of the config, credentials, agent
SQLite databases, and workspaces. Upstream documents the databases as managed
snapshots (SQLite online-backup API), not raw file copies. That is verified at
first run: `backup verify` checks the manifest `sqliteSnapshots` inventory, and
the dry-run output does not list it.

| Aspect | Value |
| - | - |
| Location | Filesystem storage location `local-backups` at `/backups` (host `/mnt/vm-pool/apps/services/openclaw/backups`, gitignored) |
| Coverage | Same ZFS dataset as `./data`, so snapshots, archive-pool replication, and Azure off-site pick it up |
| Encryption | OpenClaw OCSTOR1 (scrypt + AES-256-GCM per object), passphrase from `OPENCLAW_STORAGE_PASSPHRASE` |
| Namespace | Always pass `--namespace openclaw`. The default is the container hostname, which changes whenever the container is recreated |
| Schedule | Every 24h, set with `--every 24h` |
| Retention | `--keep-daily 3` keeps the newest archive of each of the newest 3 UTC days (about 3 days). This deviates from the 48h convention of the db-backup sidecars |
| Not used | Git mode (history keeps credentials unless `--exclude-secrets`) and offsite (R2) mode (upload is off-box) |

Why there is no `openclaw-db-backup` sidecar: `backup sqlite create` only
covers the global and per-agent databases, has no scheduling, retention, or
encryption. `dccd.sh -B` checks this backup through the app's own
`backup-check.sh` hook instead, see
[Retention and freshness checks](#retention-and-freshness-checks).

<!-- dprint-ignore -->
!!! note "The dccd check is not yet confirmed on svlnas"
    `backup-check.sh` parses `backup list --json`, whose exact fields are
    inferred from the docs. After the first archive exists, run
    `sudo docker exec openclaw node dist/index.js backup list --from local-backups --namespace openclaw --json`
    and then run
    `bash "${APPS_DIR}/scripts/dccd.sh" -d "${APPS_DIR}" -k "${APPS_DIR}/age.key" -x shared "${DCCD_MODE[@]}" -B -a openclaw`
    and confirm the check passes (`dccd-app` does not forward `-B`).

<!-- dprint-ignore -->
!!! warning "Keep the passphrase and the marker file"
    Losing `OPENCLAW_STORAGE_PASSPHRASE` or the location marker file
    `openclaw-storage.json` makes every archive unreadable. Keep a recoverable
    copy of both outside the NAS. Deploy order: the passphrase must already be
    in `secret.sops.env`, then merge, then `dccd-app openclaw` creates
    `./backups` and chowns it.

### Pre-flight sizing

Measured on `svlnas`: `data` is 1.6G, and the dry-run plans one `state` asset
(`/home/node/.openclaw`) and skips regenerable paths (`codex-home/.tmp`,
`plugin-runtime-deps`, `plugin-skills`, `tmp`). To repeat the check:

```sh
sudo du -sh /mnt/vm-pool/apps/services/openclaw/data
```

```sh
sudo docker exec openclaw node dist/index.js backup create --dry-run --json
```

### One-time setup

1. Define the storage location:

    ```sh
    sudo docker exec openclaw node dist/index.js config set storage.locations.local-backups '{"provider":"filesystem","settings":{"path":"/backups"},"encryption":{"passphrase":{"source":"env","provider":"default","id":"OPENCLAW_STORAGE_PASSPHRASE"}}}' --strict-json
    ```

2. Initialise the location:

    ```sh
    sudo docker exec openclaw node dist/index.js storage init local-backups
    ```

3. Test it:

    ```sh
    sudo docker exec openclaw node dist/index.js storage test local-backups
    ```

4. Create the first archive (verified automatically):

    ```sh
    sudo docker exec openclaw node dist/index.js backup create --to local-backups --namespace openclaw --exclude-migration-backups
    ```

5. Enable the schedule:

    ```sh
    sudo docker exec openclaw node dist/index.js backup enable --to local-backups --namespace openclaw --every 24h --keep-daily 3
    ```

    `backup enable` has no `--exclude-migration-backups` option in v2026.12.2,
    so scheduled archives include the migration originals. Only the manual
    archive in step 4 omits them.

To turn the schedule off:

```sh
sudo docker exec openclaw node dist/index.js backup disable --offsite
```

### Verify

```sh
sudo docker exec openclaw node dist/index.js backup list --from local-backups --namespace openclaw
```

```sh
sudo docker exec openclaw node dist/index.js backup verify --from local-backups --namespace openclaw latest
```

```sh
sudo docker exec openclaw node dist/index.js status
```

### Restore a verified archive to staging

Restore never happens in place. The target must not exist or be empty, and it
cannot be inside the live state dir. Restore into the bind-mounted staging
path first:

```sh
sudo docker exec openclaw node dist/index.js backup restore --from local-backups --namespace openclaw latest --target /backups/restore-test
```

Inspect the result, then clean up:

```sh
sudo ls /mnt/vm-pool/apps/services/openclaw/backups/restore-test
```

```sh
sudo rm -rf /mnt/vm-pool/apps/services/openclaw/backups/restore-test
```

To recover for real, restore into a fresh empty target, then do an offline
operator step: stop the gateway, move the restored state into place (or point
`OPENCLAW_STATE_DIR` at it), run `openclaw doctor`, and start the gateway.

<!-- dprint-ignore -->
!!! warning "A restore is time travel"
    Messaging channel ratchet state may desync, and pending approvals and
    delivery state roll back. Plugin `node_modules` are not archived, so run
    `openclaw plugins update` or reinstall the plugins. `openclaw skills list`
    rebuilds the plugin-skills index.

<!-- dprint-ignore -->
!!! note
    `backup sqlite verify` and `backup sqlite restore` apply to standalone
    SQLite snapshots only. They are not used here.

### Retention and freshness checks

| Check | Where |
| - | - |
| dccd check | `dccd.sh -B` (`dccd-all`) runs `backup-check.sh`: newest archive under 48h, non-empty |
| Newest archive | `backup list --from local-backups --namespace openclaw` |
| Status | `openclaw status` and the Control UI Backups section |
| Staleness warning | `openclaw doctor` warns when the newest success is older than three times the interval |

The dccd hook runs `backup list --json` inside the container, so the host needs
no extra tools. It warns when fewer than 3 archives exist, which is expected
for the first two days. To also decrypt and verify the latest archive (heavy,
not part of `dccd-all`), run on svlnas:

```sh
BACKUP_CHECK_VERIFY=1 bash /mnt/vm-pool/apps/services/openclaw/backup-check.sh
```

`--keep-daily 3` keeps about 3 days of archives. Longer recovery points come
from the ZFS snapshot, replication, and off-site layers described in
[Backup](../BACKUP.md).

### Sensitivity

<!-- dprint-ignore -->
!!! warning "Archives and snapshots contain credentials"
    The archives are not plaintext SQLite, but they contain credentials,
    including the Copilot token. The storage passphrase encrypts the archives.
    The protected secret store inside `./data` is unencrypted at rest, so
    `./data` and its ZFS snapshots, replicas, and off-site copies stay
    sensitive. See [Backup](../BACKUP.md).

### Restore from a ZFS snapshot

ZFS snapshots of `vm-pool/apps/services/openclaw` remain crash-consistent only,
not application-consistent. SQLite recovers from its WAL after a crash.

1. Stop the app.
2. Roll back or clone the `vm-pool/apps/services/openclaw` snapshot.
3. Restart the app.
4. If a Copilot request fails afterwards, run the
    [device login](#2-github-copilot-login-default-provider) again.

## Upgrade Notes

- Image updates are managed by Renovate. Review the upstream release notes before deploying major changes.
- Upstream expects one gateway per state volume. Stop the old container before starting the new one, so two gateways never share `./data`.
- The official image does not update itself. `openclaw update` tells you to pull a new image instead.
- Take a dataset snapshot of `./data` before every upgrade.
- The `@karakeep/mcp` package has its own manual-merge Renovate pull requests; see [Karakeep MCP upgrades](#karakeep-mcp-upgrades).
- The `mcp-remote` package for TREK also has its own manual-merge Renovate pull requests; see [TREK MCP bridge upgrades](#trek-mcp-bridge-upgrades).
- `openclaw-config-check` validates `openclaw.json` with the new image before the gateway starts. OpenClaw skips its startup migration for a config that uses `$include`, so a bump that needs a config migration fails the check, and the new gateway stays stopped until it is fixed. Read `sudo docker logs openclaw-config-check`, then run Doctor offline or revert the bump, see [OpenClaw upgrades with managed includes](#openclaw-upgrades-with-managed-includes).
