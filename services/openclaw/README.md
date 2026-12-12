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
- **Networks**: `openclaw-frontend` (Traefik-facing), `openclaw-browser` (internal and IPv4-only; shared by the gateway, `openclaw-chrome`, and `openclaw-browser-proxy`, with no internet route), `openclaw-browser-egress` (browser proxy only; outbound connections to allowlisted public websites), and `openclaw-home-assistant` (internal, shared only with Home Assistant, see [Home Assistant Access (Read-Only)](#home-assistant-access-read-only))
- **Reverse proxy**: Traefik with `chain-auth@file` middleware on the main router (forward-auth provider chooser: Entra ID or Pocket ID), and `chain-no-auth-mobile@file` (`mobile-ipallowlist` for the WireGuard and corporate subnets, rate limit, secure headers) on the `openclaw-mobile-rtr` router for the iOS app
- **State**: `./data` is mounted at `/home/node/.openclaw`
- **Root filesystem**: read-only. Writable scratch space is provided by two tmpfs mounts:
    - `/tmp`, also used for SQLite snapshot staging via `XDG_CACHE_HOME=/tmp/.cache`
    - `/home/node` (owner `3127:3127`, mode `0700`). It is the traversable parent for the `./data` bind mount at `/home/node/.openclaw`, because the image's own `/home/node` is not reachable for UID `3127`. It also holds the ephemeral `~/.config` (legacy auth-profile secret key directory), which is intentionally not persisted because the Copilot token lives in the `./data` store.
- **Init image**: `docker.io/library/busybox:1.38.0`
- **Browser sidecar**: `openclaw-chrome` and `openclaw-browser-proxy` back OpenClaw's optional browser tool. Both are stateless (tmpfs only, no profile or cookies persisted), so they need no backup. The proxy is a deny-by-default allowlist proxy: it only reaches the domains in the SOPS-managed `OPENCLAW_BROWSER_ALLOWED_DOMAINS` and refuses to start without them (fail closed, so the browser does not start either). Unlike Karakeep and changedetection.io, whose shared proxy is public-only, OpenClaw uses its own proxy policy under `./config/browser-proxy`. Also unlike them, `openclaw` has no `depends_on` on `openclaw-chrome`: a browser fault, such as the fail-closed Chromium version guard or a missing allowlist, cannot take the gateway down, and the tool only reports the browser as unreachable. The allowlist limits only the browser, not gateway tools such as `web_fetch`. See [Browser (optional)](#8-optional-browser), [Browser Security and Residual Risk](#browser-security-and-residual-risk), and the [shared browser egress policy](../ARCHITECTURE.md#browser-egress-policy-public-websites-only)

### Services

| Container                | Role                                                                                                                                      |
| ------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `openclaw-init`          | One-shot init: chowns `./data` to `3127:3127` before startup. Keeps `CHOWN` and `DAC_OVERRIDE`, and fails the deploy if the chown fails   |
| `openclaw`               | OpenClaw gateway process with persistent state under `/home/node/.openclaw`                                                               |
| `openclaw-browser-proxy` | Stateless Squid allowlist proxy for the browser; only domains from `OPENCLAW_BROWSER_ALLOWED_DOMAINS` (ports 80/443, CONNECT only to 443) |
| `openclaw-chrome`        | Headless Chromium (DHI Playwright) for the browser tool, reached over CDP at `172.30.100.38:9222`; tmpfs only, no persisted state         |

### Volumes

| Host path | Container path         | Purpose                                                           |
| --------- | ---------------------- | ----------------------------------------------------------------- |
| `./data`  | `/home/node/.openclaw` | OpenClaw gateway config, conversation history, and workspace data |

`openclaw-chrome` and `openclaw-browser-proxy` mount no `./data` or `./config`,
and `openclaw-chrome` receives no secrets. Chrome mounts only the read-only
shared launcher under `../shared/config/browser`. The proxy mounts only its
read-only `squid.conf` and `entrypoint.pl` from `./config/browser-proxy`, and
receives a single secret, `OPENCLAW_BROWSER_ALLOWED_DOMAINS`, through an explicit
`environment:` entry (not `env_file`), so no other value from `.env` reaches it.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

| Variable                           | Purpose                                                                                                                                                                                                                                                                                                      |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `DOMAINNAME`                       | Base domain for Traefik routing                                                                                                                                                                                                                                                                              |
| `AZURE_OPENAI_API_KEY`             | Optional. Azure OpenAI / Foundry API key, referenced from `openclaw.json`                                                                                                                                                                                                                                    |
| `AZURE_OPENAI_ENDPOINT`            | Optional. Azure OpenAI / Foundry endpoint URL, referenced from `openclaw.json`                                                                                                                                                                                                                               |
| `COPILOT_GITHUB_TOKEN`             | Optional headless Copilot fallback; not set by default                                                                                                                                                                                                                                                       |
| `HOME_ASSISTANT_TOKEN`             | Optional. Long-lived token of the dedicated non-admin Home Assistant user `openclaw`, referenced from `openclaw.json`. Created and stored by `scripts/openclaw-ha-token.sh`, never committed in plaintext. See [Home Assistant Access (Read-Only)](#home-assistant-access-read-only)                         |
| `OPENCLAW_BROWSER_ALLOWED_DOMAINS` | Required for the browser sidecar. Comma-separated domain allowlist for `openclaw-browser-proxy`. Kept in the encrypted file so the repository, PRs, CI, and logs never reveal which sites the agent may visit. The proxy refuses to start without it. See [Browser allowlist](#browser-allowlist-owner-step) |
| `OPENCLAW_STORAGE_PASSPHRASE`      | Encrypts the local backup archives in `./backups`. Generated once with `scripts/generate-sops-secrets.sh` (32 bytes). Losing it makes the archives unreadable, so store a recoverable copy in the password manager. See [Database Backup](#database-backup)                                                  |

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
- **Spoofing**: `chain-auth` copies `X-Forwarded-User` only from the
    forward-auth response, replacing any client value. The mobile router
    (`chain-no-auth-mobile`) and the `openclaw-monitor` router strip the
    identity headers (`middlewares-strip-identity-headers`), so a client on
    those routes cannot become a proxy user. OpenClaw only accepts the header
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

### 8. Optional: Browser

<!-- dprint-ignore -->
!!! warning "Not yet deployed: owner-approved image exceptions"
    This sidecar is implemented in Compose but has not been deployed or tested
    on the host. The adoption gate is cleared only by time-limited,
    owner-approved exceptions, see
    [Image Adoption Review 2026-12-06](#image-adoption-review-2026-12-06).

The default OpenClaw image ships no Chromium, so the browser tool cannot work
without the sidecar. `openclaw-chrome` and `openclaw-browser-proxy` are defined
in `compose.yaml`. This step attaches the gateway to the browser over CDP.
`web_fetch` and `web_search` are separate tools. They do not use the sidecar and
are not routed through its proxy, so the browser allowlist does not limit them.

OpenClaw has no environment-only way to declare this. The settings live in the
mutable, gitignored `./data/openclaw.json`, so this is a one-time manual step.
Read [Browser Security and Residual Risk](#browser-security-and-residual-risk)
and the [Image Adoption Review 2026-12-06](#image-adoption-review-2026-12-06)
before enabling it.

<!-- dprint-ignore -->
!!! warning "Unverified against a live instance"
    The `browser.*` and `tools.alsoAllow` keys come from the OpenClaw
    documentation (v2026.12.2) and have not been verified against a running
    gateway. Confirm each key with `config get` after setting it. The exact
    placement of `tools.alsoAllow` may differ for a per-agent setup
    (`agents.entries.<id>.tools.alsoAllow`).

#### Browser allowlist (owner step)

`openclaw-browser-proxy` is deny-by-default. It only reaches the domains in
`OPENCLAW_BROWSER_ALLOWED_DOMAINS`, a comma-separated value in
`secret.sops.env`. The value is deliberately not in the repository, in PR text,
or in CI, so only the owner can add it. Do this before the first deployment
that includes the sidecar, and before the CDP configuration below.

<!-- dprint-ignore -->
!!! danger "The proxy fails closed until the key exists"
    A missing, empty, or malformed value makes `openclaw-browser-proxy` exit
    with "refusing to start". `openclaw-chrome` depends on the healthy proxy, so
    the browser does not start either. OpenClaw itself keeps running.

Order of operations:

1. Add the key and push the encrypted file (the block below).
2. Deploy on `svlnas` with `dccd-app openclaw`, then `dccd-all`.
3. Configure OpenClaw's browser profile (steps 8.1 to 8.3 below, `cdpUrl`
    `http://172.30.100.38:9222`) and verify (steps 8.4 to 8.6).

Editing a SOPS file needs the age key, and `svlnas` deploys from Git, so edit
and commit on a workstation with a checkout of this repository. Set up the age
key as described in the
[contributing guide](../CONTRIBUTING.md#recommended-age-key-setup-1password-cli).
Run this block from the repository root, on the PR branch or on `main` after
the merge. Replace the placeholder reference and the example domains:

```bash
# SOPS-native key command; replace every angle-bracket component.
export SOPS_AGE_KEY_CMD='op read "op://<vault>/<item>/<field>"'
# Opens the SOPS editor. Add ONE line, then save and close:
# OPENCLAW_BROWSER_ALLOWED_DOMAINS=<comma-separated domains, e.g. host.example,*.wild.example>
SOPS_EDITOR='code --wait' mise exec -- sops edit services/openclaw/secret.sops.env
# Prints variable names only, never values.
bash scripts/validate-sops-secrets.sh services/openclaw/secret.sops.env OPENCLAW_BROWSER_ALLOWED_DOMAINS
git add services/openclaw/secret.sops.env
git commit -m "chore(openclaw): add browser allowlist secret"
git push
```

The validator only checks that the key exists and is not a `GENERATE` or
`CHANGE_ME` placeholder. It does not check the domain syntax; the proxy does
that at startup. Do not paste real domains into commit messages, PR text, or
issues.

Entry rules:

| Form             | Matches                                                         |
| ---------------- | --------------------------------------------------------------- |
| `host.example`   | That exact host only                                            |
| `*.host.example` | `host.example` and every subdomain (`.host.example` also works) |

- Case-insensitive. Whitespace around commas is tolerated. ASCII or punycode only.
- Each entry needs at least two labels and a letter-initial TLD. IP literals,
    bare TLDs (single-label wildcards such as `*.test`), and URLs, paths, or
    ports are rejected, and a rejected entry stops the proxy.
- A wildcard over a multi-label public suffix (for example a country-code
    second-level domain) is **not** rejected and would allow every site beneath
    it. Wildcard only a registrable domain you intend to trust.
- Only listed hosts load. A site's CDN, asset, authentication, and third-party
    hosts must be listed too, or pages render broken.

#### Attach OpenClaw to the browser

1. Confirm that the sidecar containers are healthy:

    ```sh
    sudo docker ps --filter name=openclaw-chrome --filter name=openclaw-browser-proxy
    ```

    Both should report `healthy`. If the proxy has exited, see
    [The proxy refuses to start](#the-proxy-refuses-to-start). If
    `openclaw-chrome` does not report `healthy`, see
    [`openclaw-chrome` is unhealthy](#openclaw-chrome-is-unhealthy).
2. Read the current tool allow list. `config set` replaces an array value, so
    the batch command in the next step would drop any existing entries such as
    `web_fetch`:

    ```sh
    sudo docker exec openclaw node dist/index.js config get tools.alsoAllow
    ```

    Put the existing entries plus `"browser"` into the `tools.alsoAllow` value
    of the next step. Use `["browser"]` only if the list is empty or unset.
3. Attach OpenClaw to the sidecar with a remote CDP profile named `sidecar` and
    allow the browser tool. The `tools.alsoAllow` value replaces the whole list,
    so edit it to match step 8.2 before running the command:

    ```sh
    sudo docker exec openclaw node dist/index.js config set --batch-json '[{"path":"browser.enabled","value":true},{"path":"browser.defaultProfile","value":"sidecar"},{"path":"browser.profiles.sidecar","value":{"cdpUrl":"http://172.30.100.38:9222"}},{"path":"browser.ssrfPolicy","value":{"allowedHostnames":["172.30.100.38"]}},{"path":"tools.alsoAllow","value":["browser"]}]'
    ```

    - `browser.enabled` turns the browser tool on.
    - `browser.defaultProfile` selects the `sidecar` profile.
    - `browser.profiles.sidecar.cdpUrl` is the static CDP address of
        `openclaw-chrome`. A remote `cdpUrl` means OpenClaw never launches a
        local browser.
    - `browser.ssrfPolicy.allowedHostnames` is the narrowest exception that
        lets OpenClaw reach the private-IP CDP endpoint, which the default SSRF
        policy rejects.
    - `tools.alsoAllow` adds `browser` to the existing list in the agent tool
        policy. The `coding` tool profile does not include it. The value
        replaces the whole list, so keep the entries from step 8.2.

    The `cdpUrl` must use the IP address, not a hostname. Chromium rejects
    non-IP `Host` headers on CDP, which is why `openclaw-chrome` has a static
    address on `openclaw-browser`.

<!-- dprint-ignore -->
!!! danger "Keep the SSRF exception narrow"
    Never set `dangerouslyAllowPrivateNetwork`, and do not set it to `false`
    either: strict mode breaks the proxy routing. Only the CDP address belongs
    in `allowedHostnames`. OpenClaw still blocks navigation to private
    destinations by default, in addition to the Squid boundary.

4. Confirm that the keys were stored and that `tools.alsoAllow` still contains
    the entries from step 8.2 plus `browser`:

    ```sh
    sudo docker exec openclaw node dist/index.js config get browser
    sudo docker exec openclaw node dist/index.js config get tools.alsoAllow
    ```

5. Verify the browser end to end. Use a host from your allowlist
    (`<allowed-host>` below is a placeholder for one of your own entries):

    ```sh
    sudo docker exec openclaw node dist/index.js browser --browser-profile sidecar doctor
    sudo docker exec openclaw node dist/index.js browser --browser-profile sidecar start
    sudo docker exec openclaw node dist/index.js browser --browser-profile sidecar open https://<allowed-host>
    sudo docker exec openclaw node dist/index.js browser --browser-profile sidecar tabs
    ```

    `doctor` should not report the CDP endpoint as blocked, and `tabs` should
    list the `<allowed-host>` tab. If `doctor` still reports the SSRF policy as
    blocking after step 8.3, restart the gateway with `sudo docker restart openclaw`
    and run it again. The OpenClaw documentation is inconsistent on whether
    browser SSRF policy changes need a gateway restart or hot-reload.
6. Run the negative tests. A host that is not on the allowlist, and any private
    or LAN address, must be refused:

    ```sh
    sudo docker exec openclaw node dist/index.js browser --browser-profile sidecar open https://unlisted.example/
    sudo docker exec openclaw node dist/index.js browser --browser-profile sidecar open http://192.168.1.1/
    sudo docker exec openclaw node dist/index.js browser --browser-profile sidecar open http://openclaw/
    ```

    A refusal from OpenClaw's SSRF guard or a Squid `403` both count as a pass.
    The first command only proves the deny-by-default behavior if
    `unlisted.example` is not on your allowlist. If any page loads, stop and
    check the allowlist, the network membership of `openclaw-chrome`, and the
    proxy configuration before using the browser tool.

The sidecar is stateless and needs no backup. The settings from step 8.3 live in
`./data/openclaw.json` and are covered by the dataset snapshots. The exact
output of the commands in this step is not verified.

### 9. Verify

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
- If the browser is enabled, `browser --browser-profile sidecar doctor` passes,
    `open https://<allowed-host>` works, and the unlisted-host and private-address
    negative tests are refused (step 8)
- Take a dataset snapshot of `vm-pool/apps/services/openclaw` once the setup is
    complete

## Image Adoption Review 2026-12-06

This is the adoption record for the browser sidecar images under the
[image-adoption policy](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).
Evidence was gathered on 2026-12-06 and is not a live scan result. The browser
sidecar is cleared for the exact digests below only by the owner-approved,
time-limited exceptions recorded in this section (review by 2027-01-05). The
[step 8](#8-optional-browser) commands apply only while those exceptions hold.
The proxy policy is now an allowlist (see
[Browser Security and Residual Risk](#browser-security-and-residual-risk)); the
reviewed images, digests, findings, and exit criteria below are unchanged.

Scope is both images with the exact digests from `compose.yaml`, reviewed for
`linux/amd64` (`svlnas`). `arm64` was not reviewed. The same digests are
already used by `changedetection-chrome`, `karakeep-chrome` and the two Squid
proxies of those stacks. This change introduces no new artifacts, but those
stacks
carry no dated per-image review either, so the gate is recorded here.

| Field      | Playwright (`openclaw-chrome`)                                                                                                                                                             | Squid (`openclaw-browser-proxy`)                                                                                                                                                                                                                                                                  |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Image      | `dhi.io/playwright:1.63.0-debian13`                                                                                                                                                        | `docker.io/ubuntu/squid:7.2-26.04_edge`                                                                                                                                                                                                                                                           |
| Digest     | `sha256:67839cf946e4a8eacbb8cb059f8b3c284b4824752bac460110bca76b7f790681`                                                                                                                  | `sha256:77585a8f42b57872b96c6c10de8d0199642256b9390beeb6e99afa5de8a71e1c`                                                                                                                                                                                                                         |
| Platform   | `linux/amd64`                                                                                                                                                                              | `linux/amd64`                                                                                                                                                                                                                                                                                     |
| Reviewed   | 2026-12-06                                                                                                                                                                                 | 2026-12-06                                                                                                                                                                                                                                                                                        |
| Flag       | **unknown**                                                                                                                                                                                | **partial**                                                                                                                                                                                                                                                                                       |
| Confidence | Low                                                                                                                                                                                        | Medium                                                                                                                                                                                                                                                                                            |
| Evidence   | None inspected. Trivy could not pull the image anonymously (HTTP 401 from `dhi.io`), so no scan, SBOM or package inventory was reviewed.                                                   | Docker Hub shows the `7.2-26.04_edge` tag rebuilt 2026-12-05 (Ubuntu 26.04 base). Trivy v0.76.0 (`--ignore-unfixed`, HIGH/CRITICAL) on the pinned digest, image created 2026-09-19: 4 raw findings, 4 unique CVEs, all HIGH, all in `usr/bin/pebble` (Go stdlib v1.26.7). No OS package findings. |
| Gaps       | Authenticated scan missing. Signed SBOM and SLSA provenance were not checked for this digest. The Chromium minimum-version guard is a runtime check, not a dependency-security assessment. | Published maintenance and security policy not checked. SBOM not checked beyond the Trivy inventory.                                                                                                                                                                                               |
| Decision   | **Exception approved until 2027-01-05 (see below)**                                                                                                                                        | **Exception approved until 2027-01-05 (see below)**                                                                                                                                                                                                                                               |

**Playwright:** DHI publishes signed SBOMs and SLSA provenance, as described in
the [architecture doc](../ARCHITECTURE.md#image-selection-docker-hardened-images),
but that was not checked for this digest. An authenticated scan is the exit
condition for the exception. Run it through the weekly `trivy-images-dhi`
workflow category or locally after `docker login dhi.io`. The Chromium minimum
version guard (>= 153.0.8010.52) in the shared launcher does not replace it.

**Squid findings** in `usr/bin/pebble` (Go stdlib v1.26.7), all HIGH:

| CVE               | Fixed in        |
| ----------------- | --------------- |
| `CVE-2026-111943` | 1.26.10, 1.27.3 |
| `CVE-2026-78667`  | Not recorded    |
| `CVE-2026-78669`  | Not recorded    |
| `CVE-2026-97031`  | 1.26.9, 1.27.2  |

The newest `7.2-26.04_edge` image at review time (index digest
`sha256:73e666d4585680e157a05e2c44165fa1b19031b2d8d854b22ae81eaa77fc5598`)
still has 3 fixable HIGH findings in the same `usr/bin/pebble`, this time in
golang.org/x/net v0.56.0: `CVE-2026-39821` (fixed in 0.57.0), `CVE-2026-78661`
(fixed in 0.62.0) and `CVE-2026-78669` (fixed in 0.60.0). The fix has not
reached the published upstream artifact.

**Applicability (unverified by runtime test):** `pebble` is the Canonical
Pebble service manager shipped in the image. This stack overrides the
entrypoint with a small Perl script (`entrypoint.pl`) that execs
`/usr/sbin/squid-gnutls`, so `pebble` is not executed by this
deployment and the findings are believed not reachable here. This is reasoning
from the compose entrypoint, not proof: the binary stays in the filesystem, and
unknown reachability is not evidence of safety.

**Decision:** the adoption gate is cleared for these two digests only, by the
explicit, time-limited exceptions below. Remediation belongs upstream: a rebuilt
`ubuntu/squid` with an updated `pebble`, and a rescan of the DHI image with
credentials. Do not patch or fork either image.

#### Reviewed exception: Squid proxy

| Reviewed exception for the current digest |                                                                                                                                                                                                                                                                                                         |
| ----------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Approved by                               | Repository owner (@DevSecNinja), 2026-12-06                                                                                                                                                                                                                                                             |
| Image and platform                        | `docker.io/ubuntu/squid:7.2-26.04_edge@sha256:77585a8f42b57872b96c6c10de8d0199642256b9390beeb6e99afa5de8a71e1c`, scanned on `linux/amd64` (`svlnas`). `arm64` was not scanned and is not covered.                                                                                                       |
| Findings covered                          | The 4 fixable HIGH Go stdlib findings in `usr/bin/pebble` listed above, from the 2026-12-06 scan of that exact digest. Nothing else: a new digest, a new finding or a CRITICAL finding is not covered.                                                                                                  |
| Applicability                             | `pebble` is the Canonical process supervisor bundled in the image. The entrypoint is overridden to a Perl script that execs `/usr/sbin/squid-gnutls`, so it is not executed. This is an analysis of the Compose entrypoint, not a runtime test. The binary remains in the filesystem.                   |
| Scope                                     | `openclaw-browser-proxy` in this stack only. The `changedetection` and `karakeep` proxies use the same digest but are not covered by this record and need their own.                                                                                                                                    |
| Mitigations                               | No published ports, no Traefik exposure, internal-only `openclaw-browser` network with a separate egress bridge, allowlist-only Squid policy (public destinations in `OPENCLAW_BROWSER_ALLOWED_DOMAINS` only), runs as UID `65534`, read-only root, all capabilities dropped, 256m memory and 100 PIDs. |
| Residual risk                             | If the supervisor binary were ever executed or reached through another path, the stdlib flaws could apply. Impact is limited to the proxy container, which handles only browser traffic.                                                                                                                |
| Upstream tracking                         | Remediation belongs upstream (a rebuilt `ubuntu/squid`). Each new digest is reviewed again through Renovate and the weekly Trivy image scan.                                                                                                                                                            |
| Expiry and exit                           | Review by 2027-01-05. Exit: a digest without the fixable HIGH findings, after which this exception is removed. Otherwise the owner renews it explicitly or the sidecar is disabled.                                                                                                                     |
| Suppression mechanism                     | None. `.trivyignore.yaml` is not used. The findings stay visible in scan output and this record is the exception.                                                                                                                                                                                       |

#### Reviewed exception: Playwright browser

| Reviewed exception for the current digest |                                                                                                                                                                                                                                                                                                                                                                                  |
| ----------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Approved by                               | Repository owner (@DevSecNinja), 2026-12-06                                                                                                                                                                                                                                                                                                                                      |
| Image and platform                        | `dhi.io/playwright:1.63.0-debian13@sha256:67839cf946e4a8eacbb8cb059f8b3c284b4824752bac460110bca76b7f790681`, `linux/amd64`. `arm64` was not reviewed and is not covered.                                                                                                                                                                                                         |
| Findings covered                          | The absence of a scan result. The image could not be scanned on 2026-12-06 because `dhi.io` requires credentials (HTTP 401 on anonymous pull), so no findings are known and none are waived. Any finding that a later authenticated scan reports is not covered.                                                                                                                 |
| Applicability                             | Unknown. The image is the same digest already run by `changedetection-chrome` and `karakeep-chrome`. The shared launcher enforces a minimum Chromium version (>= 153.0.8010.52) and fails closed. This is a runtime check, not a vulnerability assessment.                                                                                                                       |
| Scope                                     | `openclaw-chrome` in this stack only.                                                                                                                                                                                                                                                                                                                                            |
| Mitigations                               | No published ports, internal-only `openclaw-browser` network, egress only through the allowlist Squid proxy, no OpenClaw state mounted and no secrets passed, tmpfs only with no persistent profile or cookies, UID `65532`, read-only root, all capabilities dropped, 2048m memory and 512 PIDs. See [Browser Security and Residual Risk](#browser-security-and-residual-risk). |
| Residual risk                             | An unscanned image may contain fixable findings in Chromium or its libraries. Network isolation limits a browser compromise, but the gateway shares the internal network (see [Browser Security and Residual Risk](#browser-security-and-residual-risk)).                                                                                                                        |
| Upstream tracking                         | The weekly `trivy-images-dhi` scan category, which logs in to `dhi.io` with repository credentials, covers this image. Renovate proposes updates under the existing `dhi.io/**` rule.                                                                                                                                                                                            |
| Expiry and exit                           | Review by 2027-01-05. Exit: an authenticated scan of the digest (the weekly `trivy-images-dhi` results, or locally after `docker login dhi.io`) with no relevant fixable HIGH or CRITICAL findings, after which this exception is removed. If findings appear, the owner decides whether to renew, replace the digest or disable the sidecar.                                    |
| Suppression mechanism                     | None.                                                                                                                                                                                                                                                                                                                                                                            |

The same Squid finding applies to the `changedetection` and `karakeep`
proxies. Each exception names its own scope, so neither record above covers
those stacks.

## Browser Security and Residual Risk

An AI agent that drives a browser is exposed to prompt injection. Instructions
hidden in a web page can steer the agent, and browser tool results are
untrusted content. The network controls below limit where a compromised or
misled browser can connect. They do not stop the agent from being misled.
Image maintenance and vulnerability status is tracked separately in the
[Image Adoption Review 2026-12-06](#image-adoption-review-2026-12-06).

Mitigations:

- **Deny-by-default allowlist**: Squid only allows the domains in
    `OPENCLAW_BROWSER_ALLOWED_DOMAINS` (SOPS-managed, see
    [Browser allowlist](#browser-allowlist-owner-step)). Everything else gets a
    `403`, which limits the blast radius of prompt injection or a misled agent
    to the listed hosts.
- **Fail closed**: the proxy refuses to start when the value is missing, empty,
    or malformed, and `openclaw-chrome` depends on the healthy proxy, so the
    browser never runs without an allowlist. The entrypoint output never echoes
    a value, only the position of a malformed entry.
- **No private network reach**: on top of the allowlist, Squid keeps the
    public-destination check, so a listed name that resolves to a LAN or private
    address is still denied. Only ports 80 and 443 are allowed, `CONNECT` only
    to 443, and IP-literal and `user@host` URLs are denied. `openclaw-chrome`
    sits on an internal network with no internet route. OpenClaw's own SSRF
    guard also blocks private navigation by default. The OpenClaw documentation
    states that its Playwright routing is not a network firewall, so Squid and
    the network isolation are the real boundary.
- **No destination hosts in logs**: Squid `access_log` is off, `cache_log` is
    `/dev/null`, and the entrypoint discards Squid's stderr, so no visited host
    reaches container logs. Alloy forwards container logs to Grafana Cloud.
- **No OpenClaw secrets or state in the browser container**: it mounts no
    `./data`, `./config`, or secrets. The proxy receives only the allowlist.
- **No persistent profile or cookies**: `/tmp` and `/var/cache/fontconfig` are
    tmpfs, wiped when the container is recreated.
- **No published ports and no Traefik labels** on the browser or proxy.
- **Runtime limits**: UID `65532`, read-only root, `cap_drop: ALL`,
    `no-new-privileges`, `${CHROME_MEM_LIMIT:-2048m}`, and 512 PIDs.
- **Fail-closed version guard**: the shared launcher refuses to start Chromium
    below the mandatory minimum version.

Residual risk:

- **Prompt injection** from web pages on listed hosts remains possible. The
    agent acts with the tools and credentials it already has. The allowlist
    limits where the browser can go, not what a listed page can tell the agent.
- **Gateway tools are not covered**: the allowlist constrains **only the
    headless browser**. `web_fetch` and any other tool that makes HTTP requests
    from the gateway container do not go through this proxy and are not limited
    by it. Restricting them needs separate OpenClaw tool allow and deny
    configuration or network controls. Do not treat the allowlist as an
    agent-wide egress policy.
- **Allowlist visibility**: the gateway uses `env_file: .env`, the same
    decrypted file, so the allowlist is also present in the gateway container's
    environment. It is visible to the agent host and to anyone with host or
    Docker access, but not to repository readers, CI, PR text, or logs.
- **Probing**: the agent can learn which hosts are allowed by observing which
    are denied. The Squid error page goes to the agent, not to logs.
- **CDN and third-party hosts**: only listed hosts load, so a site's asset,
    authentication, and third-party hosts must be listed too. Each addition
    widens the list.
- **Broad wildcards**: a wildcard over a multi-label public suffix (for example
    a country-code second-level domain) is not rejected by the entrypoint and
    would allow every site beneath it.
- **`--no-sandbox`**: the shared launcher runs Chromium without its sandbox. A
    compromised native browser can reach its peers on `openclaw-browser`, which
    are the OpenClaw gateway and the proxy, because the gateway shares that
    internal network.
- **Logged-in sites**: the agent can act on any listed site the browser is
    logged into. No accounts are logged in by default, so do not log the browser
    into accounts.
- **Exfiltration**: egress to listed hosts still allows sending web content to
    any of them, including a listed host that is attacker-influenced.
- **DNS rebinding**: complete protection has not been established, as for the
    other browser sidecars.
- **Chromium CVEs** need an updated image. Renovate proposes the update, and
    the version guard blocks images below the minimum.

#### Optional defense in depth: `browser.ssrfPolicy`

OpenClaw can also restrict browser navigation itself. According to the OpenClaw
documentation (docs.openclaw.ai, browser configuration; not verified against a
live instance), `browser.ssrfPolicy` with `dangerouslyAllowPrivateNetwork: false`
(strict mode) requires browser navigation to use either an IP-literal URL or a
hostname listed in `browser.ssrfPolicy.allowedHostnames` (exact hostnames only,
no wildcards), and it also checks redirects and frames.

This is possible but **not shipped and not recommended as the default**:

- It would duplicate the secret list in plaintext in `./data/openclaw.json` on
    the host, readable by the agent and outside SOPS.
- It takes exact hostnames only, so it cannot express wildcard entries.
- Strict mode permits IP-literal navigation, which the proxy denies.
- The OpenClaw documentation says Playwright routing is not a network firewall.
    It does not cover subresource, fetch, or XHR requests, popup first requests,
    or service workers, and it recommends a policy-enforcing proxy for egress
    isolation, which is what Squid is here.
- In strict mode the private CDP endpoint (`http://172.30.100.38:9222`) is
    probably checked too and would need to stay in `allowedHostnames`. This is
    unverified. The danger note in [step 8](#8-optional-browser) also says that
    setting `dangerouslyAllowPrivateNetwork` to `false` breaks the proxy
    routing, which is another reason to leave this off.

Treat it as optional hardening for owners who accept the duplication. The proxy
remains the enforcing boundary.

See the [shared browser egress policy](../ARCHITECTURE.md#browser-egress-policy-public-websites-only)
and the [OpenClaw browser network model](../ARCHITECTURE.md#openclaw-browser-network-and-access-model).
This sidecar has not been deployed or tested on the host yet.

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

### The browser is disabled or the browser tool is missing

The browser tool needs three things: the browser plugin loaded, the browser
enabled, and the tool allowed by the agent tool policy. Check in order:

- `plugins.allow` is an allowlist that does not include `browser`, so the
    plugin is not loaded. Read it with
    `sudo docker exec openclaw node dist/index.js config get plugins.allow` and
    add `browser` to the existing entries without dropping the others.
- `browser.enabled` is not `true`. Check it with
    `sudo docker exec openclaw node dist/index.js config get browser`.
- The agent tool profile excludes the browser tool. The `coding` profile does
    not include it, so add `browser` to the existing `tools.alsoAllow` list as
    in [step 8](#8-optional-browser). Read the list first with
    `sudo docker exec openclaw node dist/index.js config get tools.alsoAllow`,
    because `config set` replaces the whole array and drops entries you omit.
    For a per-agent setup the key is `agents.entries.<id>.tools.alsoAllow`.

### The CDP endpoint is blocked by the SSRF policy

The default browser SSRF policy rejects a private-IP CDP endpoint, and
`openclaw-chrome` has a private address. Confirm that
`browser.ssrfPolicy.allowedHostnames` contains the CDP address from `cdpUrl`,
then run `doctor` again. If it still reports the policy as blocking, restart the
gateway with `sudo docker restart openclaw`. Do not set
`dangerouslyAllowPrivateNetwork` to work around this, and do not set it to
`false`.

### `cdpUrl` with a hostname fails

Chromium rejects non-IP `Host` headers on CDP, so
`http://openclaw-chrome:9222` does not work. Use the static address from
`compose.yaml` in `cdpUrl`, and keep it in sync with
`browser.ssrfPolicy.allowedHostnames`.

### `openclaw-chrome` is unhealthy

Read the container logs:

```sh
sudo docker logs --tail 50 openclaw-chrome
```

The shared launcher fails closed when the Chromium version is below the
mandatory minimum, so an older cached image never starts. Pull the current
image through a normal deployment (`dccd-app openclaw`) instead of adding an
exception. This applies only after the owner-approved image exceptions in the
[Image Adoption Review](#image-adoption-review-2026-12-06) are in force for the
exact digests deployed; a digest change from Renovate needs its own review
first. `openclaw-chrome` also waits for a healthy `openclaw-browser-proxy`,
so check `sudo docker logs openclaw-browser-proxy` as well. The gateway stays up
while the browser is unhealthy, and the browser tool reports the browser as
unreachable.

### The proxy refuses to start

`sudo docker logs openclaw-browser-proxy` ends with
`openclaw-browser-proxy: ... refusing to start`, the proxy container has exited,
and `openclaw-chrome` never starts because it waits for a healthy proxy. The
gateway stays up. The cause is the allowlist value:

- `OPENCLAW_BROWSER_ALLOWED_DOMAINS` is missing from `secret.sops.env`, empty,
    or only separators. Add it as described in
    [Browser allowlist](#browser-allowlist-owner-step), push the encrypted file,
    then run `dccd-app openclaw`.
- An entry is malformed. The message names only the entry position (for
    example "entry 3"), never the value. Check that entry for a scheme, path,
    port, IP literal, bare TLD, non-ASCII character, or a single label.
    Edit the secret with `sops edit` on a workstation.
- The decrypted `.env` on `svlnas` is stale. Run `dccd-app openclaw` so the
    current encrypted file is decrypted and the proxy is recreated.

Do not paste domains or the decrypted value into issues, PRs, or logs.

### A page loads broken or a site is blocked in the browser

Only listed hosts are reachable, so a page that renders without images,
styles, scripts, or login can be missing its CDN, asset, authentication, or
third-party hosts. A Squid `403` for a host not on the list is the expected
deny-by-default behavior, and the error page goes to the agent, not to logs.
Add the missing host (or a wildcard for a registrable domain you trust) to
`OPENCLAW_BROWSER_ALLOWED_DOMAINS` with `sops edit`, push, and run
`dccd-app openclaw`. Keep the list as small as possible and do not paste
domains into issues, PRs, or logs.

### The proxy returns `403` for a private destination

This is expected. `openclaw-browser-proxy` only serves allowlisted public
websites, and it denies private and special ranges even for a listed name. Do not
add `DIRECT` fallbacks, bypass rules, or extra Chrome networks to work around
it. Internal sites are intentionally unsupported, see the
[shared browser egress policy](../ARCHITECTURE.md#browser-egress-policy-public-websites-only).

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
- The browser image and the shared launcher under `services/shared/config/browser/` are updated separately. The app-level `config.watch` label is a comma-separated list covering both the shared launcher and the OpenClaw proxy policy under `./config/browser-proxy`, so a change to either is detected on the next deployment and recreates the two browser sidecars (`openclaw-chrome` and `openclaw-browser-proxy`) without touching the gateway. A change to `OPENCLAW_BROWSER_ALLOWED_DOMAINS` followed by `dccd-app openclaw` makes Compose recreate the proxy because its environment changed. The shared `squid.conf` used by Karakeep and changedetection.io no longer applies to it.
