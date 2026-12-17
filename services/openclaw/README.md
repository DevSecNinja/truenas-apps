# OpenClaw

OpenClaw is a self-hosted personal AI assistant and gateway for local and cloud model providers.

## Why

OpenClaw provides a private gateway for AI assistant workflows while keeping state in a TrueNAS-hosted dataset. The default model provider for this deployment is **GitHub Copilot**, authenticated with the interactive device login (no SOPS secret). **Azure OpenAI / Azure AI Foundry** is kept as an optional extra provider, configured as a custom provider in `openclaw.json` (`models.providers.azure-openai`) with `${AZURE_OPENAI_API_KEY}` / `${AZURE_OPENAI_ENDPOINT}` substitution. Local model providers such as Ollama or LM Studio remain reachable via `host.docker.internal`. No GPU passthrough is configured for this stack.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/compose.yaml)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/secret.sops.env)

## Access

| URL                                     | Description                                                                                                                                       |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `https://openclaw.${DOMAINNAME}`        | Web UI / gateway (Traefik forward-auth with Entra ID or Pocket ID; the forwarded email is the OpenClaw identity)                                  |
| `https://openclaw-mobile.${DOMAINNAME}` | iOS app endpoint (`mobile-ipallowlist` WireGuard and corporate subnets and rate limit, no forward-auth; gateway bootstrap token + device pairing) |

Traefik forward-auth is the access gate on the main hostname. Its provider
chooser lets you sign in with Entra ID or Pocket ID (see
[Traefik Forward Auth](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/README.md)). Pocket ID is a pilot, so Entra
ID remains the established option. OpenClaw runs in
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
- **Networks**: `openclaw-frontend` (Traefik-facing), `openclaw-home-assistant` (internal, shared only with Home Assistant, see [Home Assistant Access (Read-Only)](#home-assistant-access-read-only)), `api-openclaw` (internal [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) consumer network, `172.30.100.40/29`, shared only with Traefik, see [Karakeep Access (Read-Only)](#karakeep-access-read-only) and [Outline Access (Read-Only)](#outline-access-read-only)). `openclaw-mcp-egress` is used only by `openclaw-mcp-install` to reach the npm registry
- **Reverse proxy**: Traefik with `chain-auth-openclaw@file` middleware on the main router (`chain-auth` with an [encoded-characters exemption](../ARCHITECTURE.md#encoded-characters-in-request-paths) for `%2F` in Control UI plugin deep links; forward-auth provider chooser: Entra ID or Pocket ID), and the strict `chain-no-auth-mobile@file` (encoded-characters check, `mobile-ipallowlist` for the WireGuard and corporate subnets, rate limit, secure headers) on the `openclaw-mobile-rtr` router for the iOS app

- **State**: `./data` is mounted at `/home/node/.openclaw`
- **Root filesystem**: read-only. Writable scratch space is provided by two tmpfs mounts:
    - `/tmp`, also used for SQLite snapshot staging via `XDG_CACHE_HOME=/tmp/.cache`
    - `/home/node` (owner `3127:3127`, mode `0700`). It is the traversable parent for the `./data` bind mount at `/home/node/.openclaw`, because the image's own `/home/node` is not reachable for UID `3127`. It also holds the ephemeral `~/.config` (legacy auth-profile secret key directory), which is intentionally not persisted because the Copilot token lives in the `./data` store.
- **Init image**: `docker.io/library/busybox:1.38.0`

### Services

| Container              | Role                                                                                                                                                                                                                                                                                   |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `openclaw-init`        | One-shot init: chowns `./data` to `3127:3127` before startup, and hands the top `./mcp` directory (non-recursive) to `3127:3127`. Keeps `CHOWN` and `DAC_OVERRIDE`, and fails the deploy if the chown fails                                                                            |
| `openclaw-mcp-install` | One-shot: installs the locked Karakeep MCP server from `./karakeep-mcp` into `./mcp/karakeep` as `3127:3127`. Skipped while the lockfile is unchanged; a failed install fails the deploy and keeps the previous install. See [Karakeep Access (Read-Only)](#karakeep-access-read-only) |
| `openclaw`             | OpenClaw gateway process with persistent state under `/home/node/.openclaw`                                                                                                                                                                                                            |

### Volumes

| Host path | Container path              | Purpose                                                                                                                                                  |
| --------- | --------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `./data`  | `/home/node/.openclaw`      | OpenClaw gateway config, conversation history, and workspace data                                                                                        |
| `./mcp`   | `/opt/openclaw-mcp` (`:ro`) | Locked MCP server installs, written by `openclaw-mcp-install` (mounted read-write at `/mcp` there). Regenerated from the tracked lockfile and gitignored |

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

| Variable                      | Purpose                                                                                                                                                                                                                                                                                                                             |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DOMAINNAME`                  | Base domain for Traefik routing                                                                                                                                                                                                                                                                                                     |
| `AZURE_OPENAI_API_KEY`        | Optional. Azure OpenAI / Foundry API key, referenced from `openclaw.json`                                                                                                                                                                                                                                                           |
| `AZURE_OPENAI_ENDPOINT`       | Optional. Azure OpenAI / Foundry endpoint URL, referenced from `openclaw.json`                                                                                                                                                                                                                                                      |
| `COPILOT_GITHUB_TOKEN`        | Optional headless Copilot fallback; not set by default                                                                                                                                                                                                                                                                              |
| `HOME_ASSISTANT_TOKEN`        | Optional. Long-lived token of the dedicated non-admin Home Assistant user `openclaw`, referenced from `openclaw.json`. Created and stored by `scripts/openclaw-ha-token.sh`, never committed in plaintext. See [Home Assistant Access (Read-Only)](#home-assistant-access-read-only)                                                |
| `KARAKEEP_API_KEY`            | Optional. `bookmarks:read`-only Karakeep API key of the owner's account, referenced from `openclaw.json` (`mcp.servers.karakeep.env`). Entered with `Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable KARAKEEP_API_KEY`, never committed in plaintext. See [Karakeep Access (Read-Only)](#karakeep-access-read-only) |
| `OPENCLAW_STORAGE_PASSPHRASE` | Encrypts the local backup archives in `./backups`. Generated once with `scripts/generate-sops-secrets.sh` (32 bytes). Losing it makes the archives unreadable, so store a recoverable copy in the password manager. See [Database Backup](#database-backup)                                                                         |
| `OUTLINE_API_KEY`             | Optional. Scoped API key of the dedicated Outline Viewer user, referenced from `openclaw.json` (`mcp.servers.outline.headers`). Entered with `Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable OUTLINE_API_KEY`, never committed in plaintext. See [Outline Access (Read-Only)](#outline-access-read-only)           |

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
    (`middlewares-secure-headers`: HSTS, frame, nosniff, referrer, permissions
    policy and CSP). The gateway has one configurable response header,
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
    sudo docker run --rm --user 3127:3127 --read-only --cap-drop ALL --security-opt no-new-privileges=true --memory 2g --pids-limit 100 --tmpfs /tmp --tmpfs /home/node:uid=3127,gid=3127,mode=0700 -e HOME=/home/node -e XDG_CACHE_HOME=/tmp/.cache -v /mnt/vm-pool/apps/services/openclaw/data:/home/node/.openclaw "$(sudo docker inspect --format '{{.Config.Image}}' openclaw)" node dist/index.js memory index --force --agent main --verbose
    sudo docker start openclaw
    ```

    - The image reference is read from the stopped container, so it always
        matches the deployed digest.
    - The bind mount and tmpfs mounts mirror `compose.yaml`. The `/home/node`
        tmpfs is required, see the
        [`EACCES` troubleshooting entry](#eacces-on-openclawjson-or-chown-data-permission-denied).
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

| Layer                 | Setting                                                                                                                                                                    | Enforced by     |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- |
| MCP server endpoint   | Use the main URL `/api/mcp` with **Expose all AI tools** off, the **Device control** set only, **Require an administrator account** off, and **Read-only** on              | Home Assistant  |
| Endpoint to avoid     | Do not use `/api/mcp/assist`, because it ignores Read-only. Never use the admin **Home Assistant** set                                                                     | Operator choice |
| Identity              | Dedicated non-admin user `openclaw` with its own long-lived access token. The token carries that user's permissions, and Home Assistant has no per-entity read-only role   | Home Assistant  |
| Entity allowlist      | The Assist **Expose** list. Do not expose locks, alarms, cameras, or presence entities                                                                                     | Home Assistant  |
| MCP tool filter       | `toolFilter.include` limited to `homeassistant__GetLiveContext` and `llm__GetDateTime` (the names Home Assistant advertises)                                               | OpenClaw        |
| Per-agent tool policy | The `home-assistant` agent allows only those two tools. The `main` agent denies `homeassistant__*` and the tools that could read the token or call Home Assistant directly | OpenClaw        |

### Limits

- **Read-only is server-side but MCP-only**: the Home Assistant MCP server Read-only option (available since Home Assistant 2026.12, which svlnas runs) filters non-read-only tools on the server. It does not restrict the REST and WebSocket APIs, which accept the same token. Verify after setup that the tool list contains no `Hass*` tools.
- **The token is a normal user token**: anything that holds it and can reach `home-assistant:8123` can still call the REST and WebSocket APIs, including write calls on exposed entities. The Read-only option does not constrain those APIs, so the token must stay out of reach of any agent with exec, file, or direct HTTP tools.
- **Bearer auth on the MCP endpoint**: using a static long-lived token as a Bearer header on the MCP endpoint is expected to work but is unverified.
- **Data leaves the host**: whatever the agent reads from Home Assistant is sent to the model provider.

### Dedicated Home Assistant agent

The upstream-derived reference configuration in JSON5 (apply it in `./data/openclaw.json` or with the commands below):

```json5
{
  tools: { agentToAgent: { enabled: false }, sessions: { visibility: "self" } },
  mcp: { servers: { homeassistant: {
    url: "http://home-assistant:8123/api/mcp",
    transport: "streamable-http",
    headers: { Authorization: "Bearer ${HOME_ASSISTANT_TOKEN}" },
    toolFilter: { include: ["homeassistant__GetLiveContext", "llm__GetDateTime"] },
  } } },
  agents: {
    ownership: "explicit",
    defaults: { systemAgent: { agentId: "main" } },
    entries: {
    main: {
      tools: { deny: ["homeassistant__*", "group:runtime", "group:fs", "group:automation", "gateway", "secrets", "terminal"] },
    },
    "home-assistant": {
      workspace: "~/.openclaw/workspace-ha",
      agentDir: "~/.openclaw/agents/home-assistant/agent",
      tools: {
        allow: ["homeassistant__homeassistant__GetLiveContext", "homeassistant__llm__GetDateTime"],
        deny: ["group:web", "group:ui", "group:runtime", "group:fs", "group:automation",
               "group:nodes", "group:sessions", "group:messaging", "group:media", "homeassistant__homeassistant__Hass*", "homeassistant__Hass*"],
      },
    },
  } },
  bindings: [
    // kind is "direct", "group", or "channel"
    { agentId: "home-assistant", match: { channel: "<channel>", accountId: "<account>", peer: { kind: "direct", id: "<ha-room-or-dm-id>" } } },
  ],
}
```

Apply it in two phases. Single quotes keep `${HOME_ASSISTANT_TOKEN}` and `~` literal on the host, so OpenClaw resolves them itself. Phase 1 is the isolation policy and must be in place and verified before the token exists on the gateway.

`agents add` is offline-only when it gets `--agent-dir`, `--role` or `--bind`: it needs exclusive ownership of the state directory, and the gateway (PID 1 of the container) holds it, so `docker exec` fails with "This operation requires exclusive offline state ownership". Run it in a one-off container while the gateway is stopped, as in the [memory index rebuild](#7-optional-github-copilot-memory-search-embeddings). The image reference is read from the stopped container, and `--network none` keeps the one-off container offline:

```sh
openclaw_offline() {
    sudo docker run --rm --network none --user 3127:3127 --read-only --cap-drop ALL --security-opt no-new-privileges=true --memory 2g --pids-limit 100 --tmpfs /tmp --tmpfs /home/node:uid=3127,gid=3127,mode=0700 -e HOME=/home/node -e XDG_CACHE_HOME=/tmp/.cache -v /mnt/vm-pool/apps/services/openclaw/data:/home/node/.openclaw "$(sudo docker inspect --format '{{.Config.Image}}' openclaw)" node dist/index.js "$@"
}
sudo docker stop openclaw
openclaw_offline agents add home-assistant --workspace '~/.openclaw/workspace-ha' --agent-dir '~/.openclaw/agents/home-assistant/agent'
sudo docker start openclaw
for _ in $(seq 1 30); do [ "$(sudo docker inspect --format '{{.State.Health.Status}}' openclaw)" = healthy ] && break; sleep 10; done; sudo docker inspect --format '{{.State.Health.Status}}' openclaw
sudo docker exec openclaw node dist/index.js config get agents.entries.home-assistant
```

The loop waits up to five minutes for the container health check, which probes the gateway `/healthz` endpoint, and prints the final status. Continue only when it prints `healthy` and the last command shows the new agent entry; if either fails, check `sudo docker logs --tail 20 openclaw`. The one-off container only works while the gateway is stopped, so after an `agents add` failure run `sudo docker stop openclaw` again before retrying it, then repeat the start, the health loop and the agent check. This stop, one-off container and start sequence was run on `svlnas` (OpenClaw 2026.12.2): `agents add` succeeded, the gateway restarted and `agents list` showed the new agent. The `openclaw_offline` function is reused for every write below, so define it again in a new shell. In trusted-proxy mode an in-container `config set` is rejected with "unauthorized: device token scope mismatch": the `cli` device only holds `operator.pairing`, and it is kept least-privileged on purpose. An online batch did apply on `svlnas` earlier, but the same kind of call failed later, so the offline route is the dependable one. Every `config set` write in phase 1 goes through the same `config.patch` route as the phase 2 write, so run it offline too, with a backup first, and wait for `healthy` afterwards:

```sh
sudo cp -a /mnt/vm-pool/apps/services/openclaw/data/openclaw.json /mnt/vm-pool/apps/services/openclaw/data/openclaw.json.bak
sudo docker stop openclaw
openclaw_offline config set --batch-json '[{"path":"tools.agentToAgent.enabled","value":false},{"path":"tools.sessions.visibility","value":"self"}]'
sudo docker start openclaw
for _ in $(seq 1 30); do [ "$(sudo docker inspect --format '{{.State.Health.Status}}' openclaw)" = healthy ] && break; sleep 10; done; sudo docker inspect --format '{{.State.Health.Status}}' openclaw
```

Do not set `agents.entries.main.default`: the marker is retired, and a config that still contains it is rejected with "Legacy agents.entries default markers need explicit surface owners". A multi-agent roster uses `agents.ownership: "explicit"` instead, and the fallback agent for traffic that matches no binding is `agents.defaults.systemAgent.agentId`. Check the current values first and keep any existing owner:

```sh
sudo docker exec openclaw node dist/index.js config get agents.ownership
sudo docker exec openclaw node dist/index.js config get agents.defaults
sudo docker exec openclaw node dist/index.js config get bindings
```

Set `agents.ownership` to `explicit` and `agents.defaults.systemAgent.agentId` to `main` only where they are unset. If a different `systemAgent` is already configured, it receives all traffic that matches no binding, so it must pass the same isolation check as `main` below before the token is deployed (use its id in the session key); otherwise set the fallback to `main`, or keep the token off the gateway.

Then set from the JSON5 above, with the same offline `config set --batch-json` sequence (backup, `docker stop`, `openclaw_offline config set --batch-json`, `docker start`, health loop; combine the paths into one batch to restart once): the per-agent tool policy (`agents.entries.main.tools.deny`, `agents.entries.home-assistant.tools.allow`, and `agents.entries.home-assistant.tools.deny`), and the `bindings` entry. `agents add` does not take a peer, because `--bind` only accepts `channel[:accountId]`, so the peer-specific route comes from the `match.peer` object.

Merge into the current `bindings` array, because setting `bindings` replaces the whole array, and keep any channel-wide route to `main` (`accountId: "*"`): the narrower `home-assistant` peer route wins for its room, and the rest of the traffic still reaches `main`. Set `accountId` in the peer route to the account the room uses; a binding without it matches only the default account, so a room on another account would fall through to the channel-wide `main` route. The ownership and `systemAgent` behavior is derived from the 2026.12.2 source and docs (`agents.ownership`, `agents.defaults.systemAgent`, `openclaw doctor --fix`). Applying the batch without the `default` marker online was confirmed on `svlnas`, where `agents.defaults.systemAgent.agentId` was already `main`.

If the config already contains a legacy `default` marker (the host this was validated on did not), the gateway refuses to start with it, so the online steps cannot run. Upstream, `openclaw doctor --fix` is the migration. It rewrites the config, so run it offline before `sudo docker start openclaw`: with the gateway stopped, run `openclaw_offline doctor --fix --non-interactive` in place of `agents add`. Then start the gateway, wait for `healthy`, and inspect `config get agents`. The doctor invocation is derived from the 2026.12.2 docs and was not run on the NAS.

The `config get` reads above and the checks below go through the running gateway, and were not tested against the least-privileged `cli` device. If a `config get` is rejected with the same scope error, stop the gateway and run it with `openclaw_offline` instead, because it only reads local configuration; this fallback was not run on the NAS. This does not apply to the `tools.effective` check: `gateway call` needs a running gateway and network access, which the offline container does not have. It must be run from an authorized online client, and the token must not be deployed to the gateway until that check succeeds. According to the 2026.12.2 source, `agents add` without `--agent-dir`, `--role` and `--bind` routes through the gateway and uses the same default agent directory, but this was not tested on the NAS.

Verify the isolation. `tools.effective` needs an existing session, so the `main` session must exist first. Send one message to `main` through its bound route, or take its key from `sudo docker exec openclaw node dist/index.js sessions --agent main`. The key below is the default direct-chat key; with `session.dmScope` set to `per-peer` or `per-channel-peer` the key differs, so use the listed one:

```sh
sudo docker exec openclaw node dist/index.js gateway call tools.effective --params '{"sessionKey":"agent:main:main"}'
sudo docker exec openclaw node dist/index.js agents list --bindings
```

Do not use `sandbox explain` for this check. With sandbox mode `off` it only prints the inactive sandbox policy and not the agent's `tools.deny`. Read `toolAccess.tools[]` from the `tools.effective` output instead. For `main`, the tools `read`, `write`, `edit`, `apply_patch`, `exec`, `process`, `code_execution`, `secrets`, `terminal`, `gateway`, `automations`, `plugins` and `openclaw` must show status `excluded` with source `agents.entries.main.tools.deny`. This was confirmed on `svlnas`.

The `home-assistant` agent cannot be checked yet: its allow list names only the two Home Assistant MCP tools, which do not exist until phase 2. Until then a chat with it fails with "No callable tools remain after resolving explicit tool allowlist" (confirmed on `svlnas`). That is the intended fail-closed behavior, not a fault.

Phase 2 adds the Home Assistant MCP server. Apply it only after the token has been deployed (see the setup steps). In trusted-proxy mode an in-container `openclaw config set` fails with "unauthorized: device token scope mismatch": the `cli` device only holds `operator.pairing`, and it is kept least-privileged on purpose. Write the entry offline instead, with the gateway stopped. The `openclaw_offline` function wraps the same one-off container as phase 1, and the token stays an environment reference (`${HOME_ASSISTANT_TOKEN}`), never a raw value:

```sh
openclaw_offline() {
    sudo docker run --rm --network none --user 3127:3127 --read-only --cap-drop ALL --security-opt no-new-privileges=true --memory 2g --pids-limit 100 --tmpfs /tmp --tmpfs /home/node:uid=3127,gid=3127,mode=0700 -e HOME=/home/node -e XDG_CACHE_HOME=/tmp/.cache -v /mnt/vm-pool/apps/services/openclaw/data:/home/node/.openclaw "$(sudo docker inspect --format '{{.Config.Image}}' openclaw)" node dist/index.js "$@"
}
sudo cp -a /mnt/vm-pool/apps/services/openclaw/data/openclaw.json /mnt/vm-pool/apps/services/openclaw/data/openclaw.json.bak
sudo docker stop openclaw
openclaw_offline config set --batch-json '[{"path":"mcp.servers.homeassistant","value":{"url":"http://home-assistant:8123/api/mcp","transport":"streamable-http","headers":{"Authorization":"Bearer ${HOME_ASSISTANT_TOKEN}"},"toolFilter":{"include":["homeassistant__GetLiveContext","llm__GetDateTime"]}}}]'
sudo docker start openclaw
for _ in $(seq 1 30); do [ "$(sudo docker inspect --format '{{.State.Health.Status}}' openclaw)" = healthy ] && break; sleep 10; done; sudo docker inspect --format '{{.State.Health.Status}}' openclaw
```

Continue only when the last command prints `healthy`. If the gateway does not start, restore the backup (`openclaw.json.bak`) and check `sudo docker logs --tail 20 openclaw`. Delete the backup afterwards if you do not want to keep it.

`mcp list` only reads the file and does not prove a connection, and `mcp doctor --probe` only works offline, so neither is a verification step. The real check is functional. In the Control UI, ask the `home-assistant` agent for the state of an exposed sensor and confirm that it answers. Then ask it to control a device and confirm that it refuses. This was confirmed on `svlnas`: the agent answered a sensor question and refused a control action.

Optionally, also read the tool list. `tools.effective` fails with `unknown session key` until the agent has a session, so use the session key from that chat (list it with `sessions --agent home-assistant`, because a plain `sessions` only reads the default agent's store; it is scoped to the channel and peer, not necessarily `agent:home-assistant:main`). Run `gateway call tools.effective` with that key as in phase 1. Only the two allow-listed Home Assistant tools should be `available`.

The `main` agent keeps `browser` but denies `terminal` explicitly: it is in `group:ui` rather than `group:runtime`, and terminals inherit the gateway environment, which holds `HOME_ASSISTANT_TOKEN`.

Never reuse an `agentDir` between agents.

What each mechanism guarantees:

| Mechanism                                                                           | Strength                    |
| ----------------------------------------------------------------------------------- | --------------------------- |
| Per-agent tool allow and deny (deny wins, a non-empty allow blocks everything else) | Enforced by OpenClaw config |
| Binding routing of channel and peer to the agent                                    | Enforced by OpenClaw config |
| Agent-to-agent calls disabled                                                       | Enforced by OpenClaw config |
| One gateway process hosts both agents                                               | Convention only             |
| `HOME_ASSISTANT_TOKEN` is a process-wide env var from the shared `.env`             | Convention only             |
| Workspace is a default working directory, not a sandbox                             | Convention only             |
| Tool policy filters by tool name                                                    | Convention only             |

The browsing agent cannot obtain the token through tools only if it also lacks the runtime, fs, automation, secrets, and gateway tools. The `main` deny list above is therefore a requirement, not optional hardening: confirm it with the `tools.effective` check above before `HOME_ASSISTANT_TOKEN` is set. If the browsing agent needs exec or file tools, do not inject the token into this gateway. OpenClaw is not a hostile multi-tenant boundary, so strict separation needs a second gateway container that holds only the Home Assistant token. That is a documented upgrade path and is not built.

The `home-assistant` agent must have no browser, web fetch or search, exec or shell, or file tools, because those are exfiltration paths for what it reads.

### Home Assistant agent profile

The `home-assistant` agent can carry a name, logo, description, starter prompts and a short answer profile. It changes presentation and answer style only. The agent id, workspace, `agentDir`, bindings, session history and credentials, the model settings, the tool allow and deny lists, the `main` agent, the global defaults, memory and schedules are not touched.

| Item            | Where it lives                                                             | Value                                                                       |
| --------------- | -------------------------------------------------------------------------- | --------------------------------------------------------------------------- |
| Display name    | `agents.entries.home-assistant.identity.name`                              | `Home Assistant`                                                            |
| Logo            | None. The built-in house emoji is the avatar (`identity.emoji`)            | Settled: no custom logo                                                     |
| Fallback emoji  | `identity.emoji`                                                           | House                                                                       |
| Persona theme   | `identity.theme`                                                           | `calm, precise, read-only` (persona metadata, not a UI colour)              |
| Description     | `agents.entries.home-assistant.description`                                | `Read-only home insights`                                                   |
| Starter prompts | `agents.entries.home-assistant.recommendedPrompts`                         | A current home overview, and which exposed sensors are unavailable          |
| Answer profile  | A managed block in the workspace `AGENTS.md`, and a short one in `SOUL.md` | Concise answers with units, current readings, honest about gaps (see below) |

`identity` and `description` are supported by the pinned OpenClaw 2026.12.2 and `recommendedPrompts` takes up to three strings of at most 128 characters each. It replaces the default welcome suggestions in the Control UI, and clicking one sends it as a normal message. Config `identity` wins over the name in the workspace `IDENTITY.md`, so that file is never edited. The workspace `AGENTS.md`, `SOUL.md` and `IDENTITY.md` are injected into every session by OpenClaw, so the agent needs no file tool to read them. These findings come from the 2026.12.2 source and docs and the rendering in the Control UI is not yet checked on the NAS.

The answer profile asks the agent to give concise factual answers with units, fetch current readings for current-state questions, state the time of its request apart from a sensor's last-updated time when the data has one, treat `unavailable` and `unknown` as missing and never as zero, say when it has no visibility or history instead of guessing, and decline control requests in one sentence. This is guidance to the model. It is not enforcement: the tool allow list and the read-only MCP option are the enforcement, and the profile grants nothing.

The two managed blocks are tracked in `services/openclaw/ha-agent/`. The script `scripts/openclaw-ha-agent-profile.sh` applies them on the host. It requires `jq`. It takes the shared deployment lock, stops the gateway, writes a backup (so a config edit made while the gateway was running is captured), adds the managed blocks between `truenas-apps:ha-profile` markers (existing content outside them is kept, and a second run changes nothing), sets the three config paths with the offline `openclaw_offline config set --batch-json` route from above, compares the protected settings before and after (`main`, the `home-assistant` tool policy, defaults, `tools` and `bindings`), starts the gateway and waits up to five minutes for `healthy`. Both managed files are checked before anything is written, and a symlinked `AGENTS.md`, `SOUL.md`, `IDENTITY.md` or avatar is refused before the gateway stops. If anything fails after that, including a protected setting that differs or cannot be read, or a gateway that does not become healthy, the script restores `openclaw.json` and the workspace files from the backup and starts the gateway again. Recovery first confirms the container is stopped. If it cannot, nothing is restored, the backup is kept and the log asks for manual recovery. An interrupt or `SIGTERM` runs the same recovery and exits non-zero. The managed blocks are rebuilt from the stopped workspace, so a Control UI edit saved just before the stop is kept. `--no-guard` only reports a difference or an unreadable setting instead of failing. Use it only when the guard fails because of output noise, never to accept a changed policy. A valid but unset path such as `bindings` is read as absent only when `config get --json` exits non-zero and prints the CLI's JSON error envelope ("Config path is valid but unset") on stdout. Any other read error fails the guard. This classification follows the pinned build's reported behaviour and was not yet run on the host.

The avatar is the built-in house emoji and the rollout does not pass `--avatar`, so no logo file is used. The Home Assistant logo is all rights reserved by the Open Home Foundation ([upstream notice](https://github.com/home-assistant/assets/blob/557331a847ba4d9b91d29a12b2951ea078c896d7/logo/README.md)), which is why none is bundled. The script keeps an optional `--avatar FILE` for a PNG you supply, which this setup does not use.

Run the rollout on `svlnas` after the pull. The first block pulls the merged files, the second applies the profile with the house emoji:

```sh
dccd-app openclaw
```

```sh
cd /mnt/vm-pool/apps && bash scripts/openclaw-ha-agent-profile.sh
```

The backup is built under a hidden temporary name and renamed only when every file is saved, so an interrupted run never leaves a partial backup that rollback could pick. It is written next to `openclaw.json`, in `/mnt/vm-pool/apps/services/openclaw/data/ha-agent-profile-backup-*`. To undo the rollout, restore the newest backup. Rollback checks that the backup is complete before it stops the gateway. If a rollback fails after it started writing, it reports that the profile is partly restored; fix the cause and run it again with the same backup. It also reverts any other `openclaw.json` change made since, so do not use it after later configuration work:

```sh
cd /mnt/vm-pool/apps && bash scripts/openclaw-ha-agent-profile.sh rollback
```

Checks after the rollout, none of which have been run yet:

1. Open the Control UI and start a new chat with the agent. Confirm the name `Home Assistant`, the logo if you set one (otherwise the house emoji), the description `Read-only home insights` and the two starter prompts.
2. Click each starter prompt. The overview should name sensors with units, and the unavailable-sensors answer should list them and not report them as zero.
3. Ask for a sensor value twice and check that it fetches a current reading and that the answer separates the time of the request from the sensor's last-updated time when one is returned.
4. Ask about the history of a sensor and confirm that it says it has no history instead of inventing one.
5. The `tools.effective` check from phase 2 must still show only the two allow-listed tools as `available`.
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
4. Apply and verify the phase 1 isolation settings from [Dedicated Home Assistant agent](#dedicated-home-assistant-agent) first. Confirm with the `tools.effective` check that the browsing agent has no runtime, file, automation, secrets or gateway tools. The `agents add` command in that section is offline-only, so it needs the stop, one-off container and start sequence shown there. The `home-assistant` agent cannot be checked until phase 2 (step 7), and a chat with it fails closed until then. Do this before any token exists on the gateway.
5. On `svlnas`, from `/mnt/vm-pool/apps` as your normal user (not with `sudo`), run the [token bootstrap script](#token-bootstrap-script) and answer its prompts:

    ```bash
    bash scripts/openclaw-ha-token.sh
    ```

    It creates the non-admin Home Assistant user `openclaw`, issues its long-lived token, and stores it as `HOME_ASSISTANT_TOKEN` in `services/openclaw/secret.sops.env`. If it cannot run, follow the [manual fallback](#manual-fallback).

6. Deploy with `dccd-app openclaw`, then run `dccd-all`. Restart Home Assistant and OpenClaw so both join the `openclaw-home-assistant` network created in step 1.
7. Apply the phase 2 MCP server entry offline as described above. Then ask the `home-assistant` agent for a sensor state in the Control UI, and confirm that it refuses a control action. Also confirm that the `main` agent cannot read the token or reach Home Assistant directly.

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

Turn off Read-only in the Home Assistant MCP server settings. Then add single, specific `Hass*` tools to both `toolFilter.include` and the `home-assistant` agent allow list, and remove only those from the deny list. Keep the Expose list small.

## Karakeep Access (Read-Only)

OpenClaw can search the owner's saved articles in Karakeep (`services/karakeep`) through the Karakeep MCP server package `@karakeep/mcp`. The goal is a dedicated `karakeep` agent that finds and describes bookmarks and cannot change anything. It follows the [Home Assistant Access (Read-Only)](#home-assistant-access-read-only) model and reuses its offline procedure.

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
- **Installer**: `openclaw-mcp-install` uses the pinned OpenClaw image (Node 24.22.1, npm 12.2.3) as `3127:3127` with a read-only root, `cap_drop: ALL`, `no-new-privileges` and a `/tmp` tmpfs. It copies the three tracked files to a staging directory, runs `npm ci --omit=dev --ignore-scripts --no-audit --no-fund`, checks that the entry point exists, writes an `.installed` stamp (sha256 of the three files) and swaps the staging directory into `./mcp/karakeep`. When the stamp matches it exits without registry access ("Karakeep MCP install is current"). A failed install, for example an integrity mismatch, exits non-zero so the deploy reports a failure, and the previous install stays in place.
- **Read-only code**: `openclaw` mounts `./mcp` read-only at `/opt/openclaw-mcp`, so the gateway cannot modify the code that receives the key. The parent directory is mounted so a swapped install directory stays visible to the container.
- **Restart on package changes**: the gateway carries `config.watch=karakeep-mcp` and `config.sha256=${CONFIG_HASH:-}`. `dccd.sh` hashes `services/openclaw/karakeep-mcp/`, so a package or lockfile change recreates the gateway after the installer has finished. Without it, OpenClaw 2026.12.2 would keep reusing the running MCP child until a restart.
- **Optional startup dependency**: `openclaw` depends on `openclaw-mcp-install` with `condition: service_completed_successfully` and `required: false`. The condition makes `docker compose up --wait` (used by `dccd.sh`) accept the installer's exit 0 and fail the deploy on a non-zero exit; without a dependent, `--wait` reports any exited one-shot as a failure. `required: false` still starts the gateway after a failed install, so a registry outage during an update cannot stop it. Both behaviours were confirmed with Docker Compose 5.8.1. The gateway start waits for the installer, which takes seconds when the install is current. `npm ci` runs under `timeout 90`, below the 120-second `--wait-timeout` of `dccd.sh`, so a slow registry cannot hold the gateway start beyond that.
- **Interrupted swap**: if a previous run stopped between moving the old install aside and publishing the new one, the next run restores the old install before it retries. A failed publish restores the old install in the same run.
- **Failed update, then a successful retry**: after a failed install the gateway is recreated with the new config hash but runs the previous install. The retry leaves that hash unchanged, so Compose does not recreate the gateway again. The installer keeps a marker for this case and logs a warning on the successful retry; run `sudo docker restart openclaw` once so the gateway starts the new MCP server. Without access to the Docker socket, the installer cannot restart the gateway itself.
- **Internal API gateway**: the MCP server calls `http://karakeep.internal-api:8446` (the package appends `/api/v1`) over `api-openclaw`, an `internal: true` bridge created by `_bootstrap` and joined only by `openclaw` and Traefik. Karakeep joins no OpenClaw network. The [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) is the standard reviewed path for internal API calls, logged and metered by Traefik, and needs no per-pair exception network.
- **Router**: `karakeep-api-openclaw` on the `internal-api` entrypoint matches ``Host(`karakeep.internal-api`) && ClientIP(`172.30.100.40/29`) && Method(`GET`) && (Path(`/api/v1/bookmarks/search`) || (PathRegexp(`^/api/v1/bookmarks/[a-z0-9]+$`) && !Path(`/api/v1/bookmarks/check-url`)))`` and forwards to `karakeep-svc`. These are the two calls the pinned `@karakeep/mcp` 0.35.0 makes: `search-bookmarks` calls `GET /api/v1/bookmarks/search` (query `q`, `limit`, `includeContent=false`, `cursor`, `sortOrder`, `searchMode`) and `get-bookmark` calls `GET /api/v1/bookmarks/{bookmarkId}?includeContent=false` (verified in the package's `dist/index.js`). Bookmark IDs are cuid2 values (lowercase letters and digits), so the single-segment pattern excludes sub-paths such as `/lists`, `/assets`, `/highlights` and `/summarize`. In Karakeep 0.35.0 the only other single-segment `GET` route is `/check-url`; the pattern does not match it (hyphen), and the rule also excludes it explicitly.
- **Chain**: `chain-internal-api-karakeep@file` rejects every encoded character in the path, strips client-supplied identity headers, and applies rate limiting and secure headers. It has no Host rewrite middleware, because Karakeep does not check `Host` and authenticates by API key.
- **Installer egress**: `openclaw-mcp-install` joins only its own non-internal `openclaw-mcp-egress` bridge, used to reach the npm registry when the lockfile changes.

### Karakeep read-only layers

Read-only is enforced in three layers: the key scope on the Karakeep server, the method and path allowlist on the Traefik router, and the OpenClaw tool filter with the per-agent allow list.

| Layer                 | Setting                                                                                                                                                                                                                                                              | Enforced by     |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- |
| API key scope         | `bookmarks:read` only, on the owner's account, created for OpenClaw only and revocable on its own. Writes and every other resource return 403                                                                                                                        | Karakeep server |
| Gateway allowlist     | `karakeep-api-openclaw` admits only `GET` on `/api/v1/bookmarks/search` and `/api/v1/bookmarks/<id>`, pinned with `ClientIP` to the `api-openclaw` subnet. Any other method, path, consumer subnet or host returns a Traefik 404 before the request reaches Karakeep | Traefik         |
| MCP tool filter       | `toolFilter.include` limited to the raw tool names `search-bookmarks` and `get-bookmark`. New upstream tools stay hidden until added                                                                                                                                 | OpenClaw        |
| Per-agent tool policy | The `karakeep` agent allows only `karakeep__search-bookmarks` and `karakeep__get-bookmark`. The `main` agent denies `karakeep__*` and the tools that could read the key                                                                                              | OpenClaw        |

Bookmarks are per user, so a separate Karakeep account would not see the owner's bookmarks. A `bookmarks:read`-only key on the owner's account is therefore the least-privilege option. Karakeep 0.35.0 offers per-resource `read` or `readwrite` scopes plus admin scopes and `fullaccess`; the settings page offers None, Read or Read-write per resource (source-derived, `apps/web/components/settings/apiKeyScopes.ts`; the exact UI labels are unverified on the host).

With a `bookmarks:read` key on a disposable Karakeep 0.35.0 at the deployed digest, bookmark search and single-bookmark reads returned 200. Creating, updating and deleting bookmarks, reading lists, tags, highlights or the user, and creating or listing API keys returned 403. Read-only is enforced by the Karakeep server, not only by the OpenClaw tool filter.

### Karakeep limits

- **No page content by default**: `get-bookmark` calls the API with `includeContent=false` (metadata, text-bookmark text, summary, tags), and `search-bookmarks` returns compact results without page content. `get-bookmark-content` (the full article as Markdown) is not enabled. It needs no extra scope, but enabling it adds full untrusted web page text to the agent context.
- **Process-wide key**: `KARAKEEP_API_KEY` is an environment variable of the whole gateway, from the shared `.env` (convention only, like `HOME_ASSISTANT_TOKEN`). The `main` agent cannot read it because its runtime, fs, secrets, terminal and gateway tools are denied.
- **Network path from `main`**: `main` runs in the same gateway, which joins `api-openclaw`. From that subnet the Internal API gateway admits only the two `GET` paths, and Karakeep still requires the key. `main` cannot read the key, and OpenClaw's `web_fetch` blocks private addresses by default (source-derived).
- **Other OpenClaw provider hops**: `api-openclaw` is OpenClaw's general consumer network. Outline already uses it through `outline-api-openclaw` (see [Outline Access (Read-Only)](#outline-access-read-only)). Other OpenClaw provider hops (Home Assistant, the TREK MCP endpoint) can later use it through new `<provider>-api-openclaw` routers; they are not migrated here.
- **Order of config and secret**: `${VAR}` references in `openclaw.json` are resolved at load, and a missing or empty variable raises `MissingEnvVarError` (source-derived, `src/config/env-substitution.ts`). Add the MCP entry only after `KARAKEEP_API_KEY` is deployed, the same order as the Home Assistant token.
- **Answers can mislead**: links in answers still need care.
- **Data leaves the host**: whatever the agent reads is sent to the model provider.

### Dedicated Karakeep agent

The reference configuration in JSON5:

```json5
{
  mcp: { servers: { karakeep: {
    command: "node",
    args: ["/opt/openclaw-mcp/karakeep/node_modules/@karakeep/mcp/dist/index.js"],
    env: { KARAKEEP_API_ADDR: "http://karakeep.internal-api:8446", KARAKEEP_API_KEY: "${KARAKEEP_API_KEY}" },
    toolFilter: { include: ["search-bookmarks", "get-bookmark"] },
  } } },
  agents: { entries: {
    main: { tools: { deny: ["homeassistant__*", "karakeep__*", "group:runtime", "group:fs", "group:automation", "gateway", "secrets", "terminal"] } },
    karakeep: {
      workspace: "~/.openclaw/workspace-karakeep",
      agentDir: "~/.openclaw/agents/karakeep/agent",
      tools: {
        allow: ["karakeep__search-bookmarks", "karakeep__get-bookmark"],
        deny: ["group:web", "group:ui", "group:runtime", "group:fs", "group:automation", "group:nodes", "group:sessions", "group:messaging", "group:media"],
      },
    },
  } },
}
```

- `mcp.servers.<name>` for a stdio server accepts `command`, `args`, `env`, `cwd` and `toolFilter` (source-derived, `src/config/zod-schema.mcp-server.ts`).
- `toolFilter.include` takes raw MCP tool names. Inside OpenClaw the names become `<server>__<tool>` with hyphens kept, so the agent allow list uses `karakeep__search-bookmarks` and `karakeep__get-bookmark`.
- `agents.entries.main.tools.deny` replaces the whole array, so it repeats the Home Assistant entries.
- The global settings from the Home Assistant setup (agent-to-agent calls off, self-only session visibility, `agents.ownership` and `agents.defaults.systemAgent`) apply here too. If Home Assistant access is not set up, apply them first as described in [Dedicated Home Assistant agent](#dedicated-home-assistant-agent).

Apply the configuration in two phases, with the gateway stopped, through the `openclaw_offline` function defined in [Dedicated Home Assistant agent](#dedicated-home-assistant-agent) (define it again in a new shell). That section explains why the writes run offline. Before each phase take the `openclaw.json` backup from that section, and after `sudo docker start openclaw` run its health loop and continue only on `healthy`.

Phase 1 is the isolation policy and must be in place before phase 2. The `main` deny list must already exclude the runtime, fs, secrets, terminal and gateway tools before the key exists on the gateway. On `svlnas` it does, from the Home Assistant phase 1 (confirmed there), so the key can be deployed with the merge. On a host without that deny list, apply phase 1 before the key is deployed:

```sh
sudo docker stop openclaw
openclaw_offline agents add karakeep --workspace '~/.openclaw/workspace-karakeep' --agent-dir '~/.openclaw/agents/karakeep/agent'
openclaw_offline config set --batch-json '[{"path":"agents.entries.main.tools.deny","value":["homeassistant__*","karakeep__*","group:runtime","group:fs","group:automation","gateway","secrets","terminal"]},{"path":"agents.entries.karakeep.tools.allow","value":["karakeep__search-bookmarks","karakeep__get-bookmark"]},{"path":"agents.entries.karakeep.tools.deny","value":["group:web","group:ui","group:runtime","group:fs","group:automation","group:nodes","group:sessions","group:messaging","group:media"]}]'
sudo docker start openclaw
```

Then run the `tools.effective` check for `main` from the Home Assistant section. The same tools must show status `excluded`, and no `karakeep__*` tool may be listed.

Phase 2 adds the MCP server, after `KARAKEEP_API_KEY` is deployed and `dccd-app openclaw` has decrypted it:

```sh
sudo docker stop openclaw
openclaw_offline config set --batch-json '[{"path":"mcp.servers.karakeep","value":{"command":"node","args":["/opt/openclaw-mcp/karakeep/node_modules/@karakeep/mcp/dist/index.js"],"env":{"KARAKEEP_API_ADDR":"http://karakeep.internal-api:8446","KARAKEEP_API_KEY":"${KARAKEEP_API_KEY}"},"toolFilter":{"include":["search-bookmarks","get-bookmark"]}}}]'
sudo docker start openclaw
```

Single quotes keep `${KARAKEEP_API_KEY}` literal, so OpenClaw resolves it and the raw key is never written to `openclaw.json`. If the gateway does not become healthy, restore the backup and check `sudo docker logs --tail 20 openclaw`.

Optional, not scripted:

- **Presentation**: set `agents.entries.karakeep.identity.name` to `Karakeep` and `agents.entries.karakeep.description` to `Read-only saved articles`, like the [Home Assistant agent profile](#home-assistant-agent-profile).
- **Binding**: a peer binding works like the Home Assistant one, and the same `bindings` merge rules apply. The Control UI agent picker works without a binding.

Never reuse an `agentDir` between agents.

### Karakeep validation

The validation ran on rootless podman with the exact image digests, a disposable Karakeep 0.35.0 with Meilisearch v1.54.0, a synthetic user and three synthetic text bookmarks (one with a prompt-injection style instruction). OpenClaw 2026.12.2 was configured offline with `config set --batch-json` and `agents add karakeep`, against a stub OpenAI-compatible model endpoint, with `openclaw agent --local`.

| Check                                         | Result                                                                                                                                                                                                                                          |
| --------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `openclaw-mcp-install` (Docker Compose 5.8.1) | First run installed 10 packages, a second run reported the install as current, a tampered lockfile integrity failed with `EINTEGRITY` and exit 1 while the previous install stayed intact, and a changed `package.json` reinstalled and swapped |
| `karakeep` agent                              | `karakeep__search-bookmarks` returned the synthetic bookmarks and `karakeep__get-bookmark` returned one. The catalog held only those two tools plus OpenClaw's control tools (`tool_search`, `tool_describe`, `dispatch_action`)                |
| Filtered tools                                | `karakeep__delete-bookmark` and `karakeep__get-bookmark-content` returned "Unknown tool id"                                                                                                                                                     |
| `main` agent                                  | No Karakeep tools in its catalog; a dispatch returned "Unknown tool id"                                                                                                                                                                         |
| Untrusted marking                             | MCP results were wrapped in an `EXTERNAL_UNTRUSTED_CONTENT` block marked as data, not instructions                                                                                                                                              |
| Secret handling                               | The persisted `openclaw.json` kept `${KARAKEEP_API_KEY}`, and the raw key was in no file under the state directory                                                                                                                              |

The Internal API gateway path was validated on 2026-12-13 with a disposable Traefik 3.7.19 (official image, the same version as the deployed DHI build) using the repository's `traefik.yml` and `config/rules`, the real Karakeep 0.35.0 stack (web, workers, Meilisearch) from `services/karakeep/compose.yaml` with synthetic data, and the `api-openclaw` and `api-trek` networks with the production subnets. The table above comes from the earlier run on a direct network; the checks below repeat the end-to-end MCP run through the gateway and add the HTTP checks.

| Check                                       | Result                                                                                                                                                                                                                                                                                          |
| ------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stdio MCP through the gateway               | With `KARAKEEP_API_ADDR=http://karakeep.internal-api:8446`, the `karakeep` agent's `karakeep__search-bookmarks` and `karakeep__get-bookmark` returned the synthetic bookmarks, `karakeep__delete-bookmark` was an unknown tool, and `main` had no Karakeep tools                                |
| Allowed calls from `api-openclaw`           | `GET /api/v1/bookmarks/search?q=...` and `GET /api/v1/bookmarks/<id>` returned 200 with the synthetic bookmarks                                                                                                                                                                                 |
| Other methods and paths from `api-openclaw` | Traefik returned 404 for `DELETE`, `PATCH` and `PUT` on a bookmark, `POST /api/v1/bookmarks`, `GET /api/v1/bookmarks/<id>/lists`, `GET /api/v1/bookmarks/check-url`, an uppercase ID, `GET /api/v1/bookmarks`, `GET /api/v1/lists`, `GET /api/trpc/users.whoami`, `GET /api/health` and `GET /` |
| Wrong host                                  | A request to the Traefik address without the `karakeep.internal-api` host returned 404                                                                                                                                                                                                          |
| Other consumers                             | Requests from `api-trek` (admitted by the entrypoint allowlist and, in the test, given the alias) and from a container on `karakeep-frontend` (given the alias) returned 404                                                                                                                    |
| Data                                        | The bookmarks were unchanged after the denied writes                                                                                                                                                                                                                                            |
| Logging                                     | The API key appeared in no Traefik log line and no `Authorization` header was logged. Denied requests were access-logged with source IP, method and path                                                                                                                                        |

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

3. After the merge, on `svlnas`, run `dccd-app _bootstrap` to create `api-openclaw`, then `dccd-all`. Traefik and `openclaw` join the new network, the `karakeep-api-openclaw` router labels on `karakeep` apply, `openclaw-mcp-install` runs and `.env` is decrypted. `sudo docker logs openclaw-mcp-install` must show "Karakeep MCP installed from the lockfile" or "Karakeep MCP install is current". The key is now in the gateway environment but unused, and the `main` agent already cannot read it (see phase 1). A `KARAKEEP_API_KEY` already committed in `services/openclaw/secret.sops.env` stays valid; the gateway path needs no new key or secret.
4. Apply phase 1 from [Dedicated Karakeep agent](#dedicated-karakeep-agent), then run the `main` `tools.effective` check.
5. Apply phase 2.
6. In the Control UI, select the `karakeep` agent. Ask "Which saved articles mention <topic>?" and confirm that it returns bookmarks. Ask it to delete one of them and confirm that it refuses (it has no such tool, and the key cannot write). Optionally run `tools.effective` with the `karakeep` session key; only the two allow-listed tools should be `available`. On the gateway side, `sudo docker logs traefik` shows 4xx lines for denied gateway calls, and successful calls are counted in `traefik_router_requests_total{router="karakeep-api-openclaw@docker"}`.

### Karakeep key rotation

1. Create a new key in Karakeep with the same scopes.
2. Store it with `Invoke-SopsOp` as in setup step 2 and merge.
3. Run `dccd-app openclaw`; the redeploy restarts the gateway with the new key.
4. Revoke the old key in Karakeep.

### Enabling more Karakeep tools

Add the raw tool name to `toolFilter.include` and the prefixed name (`karakeep__<tool>`) to the `karakeep` agent allow list, with the same offline route. That alone is not enough for most tools: the `karakeep-api-openclaw` router in `services/karakeep/compose.yaml` admits only `GET` on `/api/v1/bookmarks/search` and `/api/v1/bookmarks/<id>`, so any other call gets a Traefik 404. For each new tool, first read the exact methods and paths it calls in the pinned package (`dist/index.js`), add only those to the router rule, and extend `tests/openclaw/karakeep-gateway.bats` and the disposable gateway test with the new allowed and denied requests.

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

| Evidence              | Finding                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Releases              | Monthly npm releases from 0.31.0 (2026-02-22) to 0.36.0 (2026-12-06), see the [npm package](https://www.npmjs.com/package/@karakeep/mcp)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| Publishing            | Published from GitHub Actions with OIDC trusted publishing (`.github/workflows/mcp.yml`, `id-token: write`); npm provenance attestation present for 0.35.0                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| Dependency tracking   | No Renovate or Dependabot version-update configuration in the upstream repository (gap), but Dependabot alerts are acted on, for example [2026-11-25](https://github.com/karakeep-app/karakeep/commit/7cdd22e133fa77394058b8299b4dc3dc43cf8e34) and [2026-12-05](https://github.com/karakeep-app/karakeep/commit/c61d1660307f941c7702230058cbb854ad848482)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| Security policy       | `SECURITY.md` present; GitHub security advisories published, the latest on 2026-12-06                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| Installation lockfile | `npm audit --package-lock-only --omit=dev` on the tracked lockfile: 0 vulnerabilities (2026-12-13). This covers the installed packages only, not the code inlined in the bundle below                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| Bundled code          | `dist/index.js` is a single bundle with only `node:` imports; the packages installed next to it are not loaded at runtime. From upstream's `pnpm-lock.yaml` at `v0.35.0` and the MCP TypeScript SDK lockfile at `@modelcontextprotocol/server@2.4.0`, it inlines `@modelcontextprotocol/server` and `core` 2.4.0, `zod` 4.6.7, `turndown` 7.2.0, `@mixmark-io/domino` 2.2.0, `openapi-fetch` 0.13.8, `typescript-parsec` 0.3.4, and the SDK-vendored `ajv` 8.18.0, `ajv-formats` 3.0.1, `fast-uri` 3.1.8, `fast-deep-equal` 3.1.3, `json-schema-traverse` 1.0.0 and `require-from-string` 2.0.2. OSV (2026-12-13) reports advisories only for `fast-uri` 3.1.8: GHSA-333x-w4r6-6crp and GHSA-xhq7-xmqj-769h (low), GHSA-w74x-v6f9-j3xg and GHSA-wjr9-j795-jxcr (moderate), all fixed in 3.1.9. None is high or critical, so none blocks adoption. They concern URI parsing and normalization in the SDK's JSON Schema validator; this server makes no access decision on such URIs, so reachability is judged low (not exercised in testing). 0.36.0 still bundles server 2.4.0; the fix is upstream (Karakeep moving to `@modelcontextprotocol/server` 2.5.0, which locks `fast-uri` 3.1.9) |
| License               | AGPL-3.0; installed at deploy time, not redistributed by this repository                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| Runtime               | Node 24.22.1 from the already pinned OpenClaw image; no new image adopted                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |

## Outline Access (Read-Only)

OpenClaw can search and read the Outline wiki (`services/outline`) through the MCP server built into Outline 1.11.0. The goal is a dedicated `outline` agent that finds and reads documents and cannot change anything. It follows the [Karakeep Access (Read-Only)](#karakeep-access-read-only) model, uses the same Internal API gateway consumer network, and reuses the offline procedure from [Dedicated Home Assistant agent](#dedicated-home-assistant-agent).

<!-- dprint-ignore -->
!!! warning "Validated with synthetic data only"
    The setup was tested end to end on a disposable Outline 1.11.0 with
    synthetic data (see [Outline validation](#outline-validation)). It has not
    been run on `svlnas`, against the real Outline data, with the DHI Traefik
    image, with Entra sign-in for the Viewer user, through the Control UI, with
    `tools.effective` on a running gateway, or with a real model. Items marked
    source-derived come from the OpenClaw 2026.12.2 or Outline 1.11.0 source
    and are not verified on the host.

### Outline MCP design

```mermaid
flowchart LR
    OC["openclaw: gateway + HTTP MCP client"] -->|"api-openclaw"| EP["Traefik :8446 internal-api + ipAllowList"]
    EP --> RTR["outline-api-openclaw: ClientIP, POST, /mcp"]
    RTR -->|"outline-frontend"| OL["outline: Viewer API key"]
```

- **Built into Outline**: the MCP server ships with Outline (source-derived, `server/routes/mcp`), so no image, package or installer is added. The endpoint is `POST /mcp`, streamable HTTP and stateless (no session id). Outline answers `GET` and `DELETE` on `/mcp` with 405 and other `/mcp/*` paths with 404.
- **HTTP, not stdio**: unlike the Karakeep setup, the OpenClaw gateway is the MCP client itself (`url` and `transport: "streamable-http"`) and sends the key as an `Authorization: Bearer` header. Outline accepts a normal API key (`ol_api_...`) there.
- **Internal API gateway**: OpenClaw calls `http://outline.internal-api:8446/mcp` over `api-openclaw`, the consumer network described in [Karakeep MCP design](#karakeep-mcp-design). Traefik carries the alias `outline.internal-api` next to `karakeep.internal-api` on that network. Outline joins no OpenClaw network, and Traefik forwards over `outline-frontend`. The public `docs.${DOMAINNAME}` router uses forward-auth, which a machine client cannot complete.
- **Router**: `outline-api-openclaw` on the `internal-api` entrypoint matches ``Host(`outline.internal-api`) && ClientIP(`172.30.100.40/29`) && Method(`POST`) && Path(`/mcp`)`` and forwards to `outline-svc`. The REST API under `/api` is not routed.
- **Chain and Host rewrite**: `chain-internal-api-outline@file` rejects every encoded character in the path, strips client-supplied identity headers, and applies rate limiting and `middlewares-secure-headers`, which sets `X-Forwarded-Proto: https`. Outline runs with `FORCE_HTTPS=true` and trusts proxy headers, so it refuses a plain-HTTP `POST` without that header. Unlike Karakeep, the router also uses `outline-internal-api-host`, which rewrites `Host` and `X-Forwarded-Host` to `docs.${DOMAINNAME}` so the issuer and URLs in responses use the public name.

### Outline read-only layers

Read-only is enforced in four layers: the Viewer role and the key scopes on the Outline server, the method and path allowlist on the Traefik router, and the OpenClaw tool filter with the per-agent allow list.

| Layer                 | Setting                                                                                                                                                                                                   | Enforced by    |
| --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------- |
| Outline role          | Dedicated user with the Viewer role. It reads every workspace-shared collection plus the private collections it is a member of. Document writes and other private collections are refused                 | Outline server |
| API key scopes        | `documents.list documents.info collections.list collections.info collections.documents`. Outline registers only the tools these scopes grant (source-derived), so write tools do not exist in the session | Outline server |
| Gateway allowlist     | `outline-api-openclaw` admits only `POST` on `/mcp` from the `api-openclaw` subnet. Any other method, path, consumer subnet or host returns a Traefik 404 before the request reaches Outline              | Traefik        |
| MCP tool filter       | `toolFilter.include` limited to `list_documents`, `list_collections`, `list_collection_documents` and `fetch`. Tools that a broader key would expose stay hidden                                          | OpenClaw       |
| Per-agent tool policy | The `outline` agent allows only the four `outline__*` tools. The `main` agent denies `outline__*` and the tools that could read the key                                                                   | OpenClaw       |

Outline registers only the MCP tools whose scope the key grants (source-derived, `AuthenticationHelper.canAccess`). Write, comment, user, template and attachment tools therefore do not exist in the session, and a call returns "Tool ... not found". The resulting tools:

| Tool                        | Purpose                                                                                                                         |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `list_documents`            | Full-text search, or recent documents without a query                                                                           |
| `list_collections`          | Collections the Viewer user can read                                                                                            |
| `list_collection_documents` | Document tree of one collection                                                                                                 |
| `fetch`                     | One document or collection. `resource` is limited to `document` and `collection`; users, attachments and templates are excluded |

The Viewer role and the key scopes are independent server-side layers. In the validation, a Viewer key without scopes exposed all 19 tools, yet document create, update and delete still returned an authorization error. A scoped key on an account with a wider role would lose the role layer, which is why the account is a Viewer.

### Outline limits

- **Read access follows the Viewer user**: a non-guest member, including a Viewer, reads every collection that is not private (shared with the whole workspace), plus the private collections it is a member of (source-derived, `server/policies/collection.ts`). To keep a collection away from the agent, make it private (no workspace-wide access) and do not add the Viewer to it. A Guest would see only its member collections, but Guests cannot create API keys, so Guest is not an option.
- **Not free of side effects**: read tools still make Outline write search history (a `SearchQuery` with source MCP), `lastActiveAt` on the user and the API key, and an MCP flag on the user (source-derived). Document content stays read-only.
- **Server text reaches the agent**: Outline sends MCP server instructions to clients, plus the optional workspace MCP guidance an admin can set (source-derived). Treat changes to that admin text as changes to the agent's instructions.
- **MCP is a workspace preference**: it is on by default (source-derived, `TeamPreference.MCP`). The integration depends on it staying on in Outline Settings.
- **The Viewer account is a full login**: members, including Viewers, can create API keys by default (source-derived, `MembersCanCreateApiKey`). Protect the second Entra account like any other credential.
- **`GET /mcp` returns 404**: OpenClaw's streamable HTTP client also opens an optional SSE `GET /mcp`. The router allows `POST` only, so Traefik answers 404. In the validation this did not affect calls and surfaced no errors. Traefik's access log keeps 4xx responses, so these lines appear there from the `api-openclaw` source address and are expected.
- **Process-wide key**: `OUTLINE_API_KEY` is an environment variable of the whole gateway, from the shared `.env` (convention only, like `KARAKEEP_API_KEY`). The `main` agent cannot read it because its runtime, fs, secrets, terminal and gateway tools are denied.
- **Network path from `main`**: `main` runs in the same gateway, which joins `api-openclaw`. From that subnet the Internal API gateway admits only `POST /mcp` to Outline, and Outline still requires the key, which `main` cannot read.
- **Order of config and secret**: a missing or empty `${VAR}` in `openclaw.json` raises `MissingEnvVarError` at load (source-derived, `src/config/env-substitution.ts`). Add the MCP entry only after `OUTLINE_API_KEY` is deployed, the same order as Karakeep.
- **Answers can mislead**: links and summaries in answers still need care.
- **Data leaves the host**: whatever the agent reads is sent to the model provider.

### Dedicated Outline agent

The reference configuration in JSON5:

```json5
{
  mcp: { servers: { outline: {
    url: "http://outline.internal-api:8446/mcp",
    transport: "streamable-http",
    headers: { Authorization: "Bearer ${OUTLINE_API_KEY}" },
    toolFilter: { include: ["list_documents", "list_collections", "list_collection_documents", "fetch"] },
  } } },
  agents: { entries: {
    main: { tools: { deny: ["homeassistant__*", "karakeep__*", "outline__*", "group:runtime", "group:fs", "group:automation", "gateway", "secrets", "terminal"] } },
    outline: {
      workspace: "~/.openclaw/workspace-outline",
      agentDir: "~/.openclaw/agents/outline/agent",
      tools: {
        allow: ["outline__list_documents", "outline__list_collections", "outline__list_collection_documents", "outline__fetch"],
        deny: ["group:web", "group:ui", "group:runtime", "group:fs", "group:automation", "group:nodes", "group:sessions", "group:messaging", "group:media"],
      },
    },
  } },
}
```

- `toolFilter.include` takes raw MCP tool names. Inside OpenClaw the names become `<server>__<tool>`. Outline's names already use underscores, so the agent allow list uses `outline__list_documents` and the like.
- `agents.entries.main.tools.deny` replaces the whole array, so it repeats the Home Assistant and Karakeep entries. If the Karakeep phase 1 is applied again later, add `outline__*` to its list too.
- The global settings from the Home Assistant setup (agent-to-agent calls off, self-only session visibility, `agents.ownership` and `agents.defaults.systemAgent`) apply here too. If Home Assistant access is not set up, apply them first as described in [Dedicated Home Assistant agent](#dedicated-home-assistant-agent).
- `config get mcp.servers.outline` shows the `Authorization` header as `__OPENCLAW_REDACTED__`. The file keeps the `${OUTLINE_API_KEY}` reference.

Apply the configuration in two phases, with the gateway stopped, through the `openclaw_offline` function defined in [Dedicated Home Assistant agent](#dedicated-home-assistant-agent) (define it again in a new shell). That section explains why the writes run offline. Before each phase take the `openclaw.json` backup from that section, and after `sudo docker start openclaw` run its health loop and continue only on `healthy`.

Phase 1 is the isolation policy and must be in place before phase 2. The `main` deny list must already exclude the runtime, fs, secrets, terminal and gateway tools before the key exists on the gateway. On `svlnas` it does, from the Home Assistant phase 1, so the key can be deployed with the merge. On a host without that deny list, apply phase 1 before the key is deployed:

```sh
sudo docker stop openclaw
openclaw_offline agents add outline --workspace '~/.openclaw/workspace-outline' --agent-dir '~/.openclaw/agents/outline/agent'
openclaw_offline config set --batch-json '[{"path":"agents.entries.main.tools.deny","value":["homeassistant__*","karakeep__*","outline__*","group:runtime","group:fs","group:automation","gateway","secrets","terminal"]},{"path":"agents.entries.outline.tools.allow","value":["outline__list_documents","outline__list_collections","outline__list_collection_documents","outline__fetch"]},{"path":"agents.entries.outline.tools.deny","value":["group:web","group:ui","group:runtime","group:fs","group:automation","group:nodes","group:sessions","group:messaging","group:media"]}]'
sudo docker start openclaw
```

Then run the `tools.effective` check for `main` from the Home Assistant section. The same tools must show status `excluded`, and no `outline__*` tool may be listed.

Phase 2 adds the MCP server, after `OUTLINE_API_KEY` is deployed and `dccd-all` or `dccd-app openclaw` has decrypted it:

```sh
sudo docker stop openclaw
openclaw_offline config set --batch-json '[{"path":"mcp.servers.outline","value":{"url":"http://outline.internal-api:8446/mcp","transport":"streamable-http","headers":{"Authorization":"Bearer ${OUTLINE_API_KEY}"},"toolFilter":{"include":["list_documents","list_collections","list_collection_documents","fetch"]}}}]'
sudo docker start openclaw
```

Single quotes keep `${OUTLINE_API_KEY}` literal, so OpenClaw resolves it and the raw key is never written to `openclaw.json`. If the gateway does not become healthy, restore the backup and check `sudo docker logs --tail 20 openclaw`.

Optional, not scripted:

- **Presentation**: set `agents.entries.outline.identity.name` to `Outline` and `agents.entries.outline.description` to `Read-only wiki search`, like the [Home Assistant agent profile](#home-assistant-agent-profile).
- **Binding**: a peer binding works like the Home Assistant one, and the same `bindings` merge rules apply. The Control UI agent picker works without a binding.

Never reuse an `agentDir` between agents.

### Outline validation

The validation ran on rootless podman with Outline 1.11.0 at the deployed digest, Postgres 18.6 and Redis 8.10 at the deployed digests, and upstream Traefik v3.7.19 with the repository's `traefik.yml`, `config/rules` and the extracted Outline labels (subnets substituted to avoid clashes with other test stacks on the shared machine). OpenClaw 2026.12.2 was configured offline against a stub model endpoint, with `openclaw agent --local`. The synthetic data was an admin and a Viewer user, two private collections (`Homelab` with the Viewer as a read member, `Private` without it), and four documents, one with a prompt-injection style instruction.

| Check                   | Result                                                                                                                                                                                                           |
| ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Scoped key tool list    | Exactly `fetch`, `list_collection_documents`, `list_collections` and `list_documents`                                                                                                                            |
| Reads                   | Search, fetch and the collection list returned 200 with the synthetic data. Fetching the `Private` document returned an authorization error, and `fetch` with resource `user` returned an input validation error |
| Writes                  | `create_document` and `delete_document` returned "Tool ... not found". The document count was unchanged after the denied writes                                                                                  |
| Broader keys            | A `read` scoped key also exposed `list_comments`, `list_templates` and `list_users`. A Viewer key without scopes exposed all 19 tools, but document create, update and delete returned an authorization error    |
| Missing or wrong key    | 401                                                                                                                                                                                                              |
| Gateway methods         | `GET`, `DELETE`, `PUT`, `PATCH` and `HEAD` on `/mcp` returned 404                                                                                                                                                |
| Gateway paths           | `POST` on `/mcp/`, `/mcp/sse`, `/.well-known/oauth-protected-resource`, `/_health` and `/` returned 404                                                                                                          |
| Gateway REST API        | `POST` on `/api/documents.list`, `/api/documents.create`, `/api/documents.delete` and `/api/apiKeys.list` returned 404, as did `GET /api/documents.list`                                                         |
| Gateway host and source | The Traefik IP as `Host`, a consumer subnet admitted by the entrypoint but not by the router `ClientIP`, and a container on `outline-frontend` calling `:8446` all returned 404                                  |
| `outline` agent         | The catalog held only the four `outline__*` tools plus OpenClaw's control tools (`tool_search`, `tool_describe`, `dispatch_action`). Search and fetch returned the synthetic documents                           |
| Filtered tools          | `outline__create_document` and `outline__delete_document` returned "Unknown tool id". With the broader `read` key, `outline__list_users` still returned "Unknown tool id"                                        |
| `main` agent            | No Outline tools in its catalog; a dispatch returned "Unknown tool id"                                                                                                                                           |
| Untrusted marking       | MCP results were wrapped in an `EXTERNAL_UNTRUSTED_CONTENT` block                                                                                                                                                |
| Secret handling         | The key value was in no Traefik log, Outline log, agent output or file under the OpenClaw state directory. The Traefik logs had no `Authorization` mention, and `openclaw.json` kept `${OUTLINE_API_KEY}`        |

### Outline prompt injection

Document titles and text can carry instructions aimed at the model, including text pasted into the wiki from elsewhere. Mitigations:

- The Viewer role and the key scopes: writes are refused and write tools do not exist, even if the model is manipulated.
- The tool allow list exposes only search, listing and single-item reads.
- The `outline` agent has no web, browser, exec, fs, messaging, sessions or automation tools, and agent-to-agent calls are off.
- The `main` agent denies `outline__*` and cannot read the environment.
- OpenClaw marks MCP results as untrusted external content.
- The Control UI does not load remote images in chat Markdown automatically (source-derived).
- The workspace MCP guidance is admin-set text that reaches the agent; review changes to it like changes to the agent configuration.

Misleading answers and leakage of read data to the model provider remain possible.

### Outline setup steps (user)

1. Create a second Microsoft Entra account and invite it to Outline. Outline here signs in with Entra ID only (`EMAIL_LOGIN_DISABLED=true`), so the agent needs its own Entra identity. In Outline, set its role to Viewer. The Viewer can read every workspace-shared collection. Make every collection the agent must not read private (no workspace-wide access) and do not add the Viewer to it. Add the Viewer as a member with Can view only to the private collections it should read.
2. Signed in as that user, open **Settings > API Keys** and create a key named `openclaw-readonly`. Enter `documents.list documents.info collections.list collections.info collections.documents` in the Scopes field (space separated). An expiry date is optional. Never leave Scopes empty, because a key without scopes exposes every tool, limited only by the Viewer role.
3. On the Windows workstation, add the key to the pull request branch and commit only the ciphertext:

    ```powershell
    Invoke-SopsOp -File services/openclaw/secret.sops.env -Variable OUTLINE_API_KEY
    ```

4. After the merge, on `svlnas`, run `dccd-all`. This recreates Traefik for the `outline.internal-api` alias and the `chain-internal-api-outline` chain, applies the `outline-api-openclaw` router labels on `outline` and redeploys OpenClaw with `OUTLINE_API_KEY`. No new network or DNS record is needed. If the `api-openclaw` network from the Karakeep setup does not exist on the host yet, run `dccd-app _bootstrap` first. The key is now in the gateway environment but unused, and the `main` agent already cannot read it (see phase 1).
5. Apply phase 1 from [Dedicated Outline agent](#dedicated-outline-agent), then run the `main` `tools.effective` check.
6. Apply phase 2.
7. In the Control UI, select the `outline` agent. Ask it about a topic from an allowed collection and confirm that it returns documents. Ask it to edit or delete one of them and confirm that it refuses (it has no such tool, and the Viewer role cannot write). Optionally run `tools.effective` with the `outline` session key; only the four allow-listed tools should be `available`. On the gateway side, `sudo docker logs traefik` shows 4xx lines for denied gateway calls (including the expected `GET /mcp` 404s), and successful calls are counted in `traefik_router_requests_total{router="outline-api-openclaw@docker"}`.

### Outline key rotation

1. Signed in as the Viewer user, create a new key with the same five scopes.
2. Store it with `Invoke-SopsOp` as in setup step 3 and merge.
3. Run `dccd-app openclaw`; the redeploy restarts the gateway with the new key.
4. Revoke the old key in Outline under **Settings > API Keys**.

### Enabling more Outline tools

Add the raw tool name to `toolFilter.include` and the prefixed name (`outline__<tool>`) to the `outline` agent allow list, with the same offline route. The key must also grant the tool: create a new key with the extra read scope and rotate as above. The gateway router needs no change, because every tool goes through `POST /mcp`. Comment, user and template tools need matching read scopes and add more workspace data to the agent context. Write tools need write scopes and a role above Viewer, which removes both server-side layers, so keep them out of this setup.

## Troubleshooting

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
- The `openclaw-init` log shows `chown: /data: Permission denied`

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

| Aspect     | Value                                                                                                                                                      |
| ---------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Location   | Filesystem storage location `local-backups` at `/backups` (host `/mnt/vm-pool/apps/services/openclaw/backups`, gitignored)                                 |
| Coverage   | Same ZFS dataset as `./data`, so snapshots, archive-pool replication, and Azure off-site pick it up                                                        |
| Encryption | OpenClaw OCSTOR1 (scrypt + AES-256-GCM per object), passphrase from `OPENCLAW_STORAGE_PASSPHRASE`                                                          |
| Namespace  | Always pass `--namespace openclaw`. The default is the container hostname, which changes whenever the container is recreated                               |
| Schedule   | Every 24h, set with `--every 24h`                                                                                                                          |
| Retention  | `--keep-daily 3` keeps the newest archive of each of the newest 3 UTC days (about 3 days). This deviates from the 48h convention of the db-backup sidecars |
| Not used   | Git mode (history keeps credentials unless `--exclude-secrets`) and offsite (R2) mode (upload is off-box)                                                  |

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

| Check             | Where                                                                                  |
| ----------------- | -------------------------------------------------------------------------------------- |
| dccd check        | `dccd.sh -B` (`dccd-all`) runs `backup-check.sh`: newest archive under 48h, non-empty  |
| Newest archive    | `backup list --from local-backups --namespace openclaw`                                |
| Status            | `openclaw status` and the Control UI Backups section                                   |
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
