# OpenClaw

OpenClaw is a self-hosted personal AI assistant and gateway for local and cloud model providers.

## Why

OpenClaw provides a private gateway for AI assistant workflows while keeping state in a TrueNAS-hosted dataset. The default model provider for this deployment is **GitHub Copilot**, authenticated with the interactive device login (no SOPS secret). **Azure OpenAI / Azure AI Foundry** is kept as an optional extra provider, configured as a custom provider in `openclaw.json` (`models.providers.azure-openai`) with `${AZURE_OPENAI_API_KEY}` / `${AZURE_OPENAI_ENDPOINT}` substitution. Local model providers such as Ollama or LM Studio remain reachable via `host.docker.internal`. No GPU passthrough is configured for this stack.

<!-- dprint-ignore -->
!!! warning "Not yet deployed"
    This stack has not been deployed or tested on the host yet. Commands marked
    as upstream-derived below come from the OpenClaw documentation and must be
    verified on first run.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/compose.yaml)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/secret.sops.env)

## Access

| URL                                     | Description                                                                                                                                       |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `https://openclaw.${DOMAINNAME}`        | Web UI / gateway (Traefik forward-auth with Entra ID or Pocket ID + gateway token)                                                                |
| `https://openclaw-mobile.${DOMAINNAME}` | iOS app endpoint (`mobile-ipallowlist` WireGuard and corporate subnets and rate limit, no forward-auth; gateway bootstrap token + device pairing) |

Traefik forward-auth is the access gate on the main hostname. Its provider
chooser lets you sign in with Entra ID or Pocket ID (see
[Traefik Forward Auth](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/README.md)). Pocket ID is a pilot, so Entra
ID remains the established option. Signing in there does not change OpenClaw
itself: the Control UI still uses the gateway token plus manual browser device
pairing (`openclaw devices approve`). Trusted-proxy auth is deliberately not
used, so OpenClaw does not trust the identity from forward-auth. The iOS app
uses a single-use setup-code bootstrap token (10 minute expiry) plus device
pairing approval instead of the shared gateway token.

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
- **Networks**: `openclaw-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware on the main router (forward-auth provider chooser: Entra ID or Pocket ID), and `chain-no-auth-mobile@file` (`mobile-ipallowlist` for the WireGuard and corporate subnets, rate limit, secure headers) on the `openclaw-mobile-rtr` router for the iOS app
- **State**: `./data` is mounted at `/home/node/.openclaw`
- **Root filesystem**: read-only. Writable scratch space is provided by two tmpfs mounts:
    - `/tmp`, also used for SQLite snapshot staging via `XDG_CACHE_HOME=/tmp/.cache`
    - `/home/node` (owner `3127:3127`, mode `0700`). It is the traversable parent for the `./data` bind mount at `/home/node/.openclaw`, because the image's own `/home/node` is not reachable for UID `3127`. It also holds the ephemeral `~/.config` (legacy auth-profile secret key directory), which is intentionally not persisted because the Copilot token lives in the `./data` store.
- **Init image**: `docker.io/library/busybox:1.38.0`

### Services

| Container       | Role                                                                                                                                    |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `openclaw-init` | One-shot init: chowns `./data` to `3127:3127` before startup. Keeps `CHOWN` and `DAC_OVERRIDE`, and fails the deploy if the chown fails |
| `openclaw`      | OpenClaw gateway process with persistent state under `/home/node/.openclaw`                                                             |

### Volumes

| Host path | Container path         | Purpose                                                           |
| --------- | ---------------------- | ----------------------------------------------------------------- |
| `./data`  | `/home/node/.openclaw` | OpenClaw gateway config, conversation history, and workspace data |

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

| Variable                 | Purpose                                                                        |
| ------------------------ | ------------------------------------------------------------------------------ |
| `DOMAINNAME`             | Base domain for Traefik routing                                                |
| `OPENCLAW_GATEWAY_TOKEN` | OpenClaw gateway shared secret (`openssl rand -base64 32`)                     |
| `AZURE_OPENAI_API_KEY`   | Optional. Azure OpenAI / Foundry API key, referenced from `openclaw.json`      |
| `AZURE_OPENAI_ENDPOINT`  | Optional. Azure OpenAI / Foundry endpoint URL, referenced from `openclaw.json` |
| `COPILOT_GITHUB_TOKEN`   | Optional headless Copilot fallback; not set by default                         |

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

4. Run the canonical final deployment:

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

### 3. Control UI configuration

The gateway runs with `--bind lan` behind Traefik, so it needs explicit allowed
origins and the proxy IP.

1. Find the Traefik IP on `openclaw-frontend`:

    ```sh
    sudo docker network inspect openclaw-frontend
    ```

    Use the IPv4 address (without the prefix length) of the `traefik` container
    in the `Containers` section.
2. Apply the settings. Substitute `<DOMAINNAME>` with the real base domain and
    `<Traefik IP on openclaw-frontend>` with the address from the previous step:

    ```sh
    sudo docker exec openclaw node dist/index.js config set --batch-json '[{"path":"gateway.mode","value":"local"},{"path":"gateway.controlUi.allowedOrigins","value":["https://openclaw.<DOMAINNAME>"]},{"path":"gateway.trustedProxies","value":["<Traefik IP on openclaw-frontend>"]}]'
    sudo docker restart openclaw
    ```

<!-- dprint-ignore -->
!!! warning "Confirm the config paths on first run"
    The `gateway.*` config paths come from the upstream documentation and have
    not been verified against this image version. Confirm them with
    `sudo docker exec openclaw node dist/index.js config get gateway` before
    relying on them.

### 4. Open the Control UI and pair the browser

1. Open `https://openclaw.${DOMAINNAME}`, choose Entra ID or Pocket ID on the
    forward-auth page, and paste the gateway token
    (`OPENCLAW_GATEWAY_TOKEN`) in **Settings**.
2. Approve the pending browser device:

    ```sh
    sudo docker exec openclaw node dist/index.js devices list
    sudo docker exec openclaw node dist/index.js devices approve <id>
    ```

3. Complete the onboarding in the Control UI.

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
        `github-copilot`.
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

The commands in this section are upstream-derived. `config set` and
`memory search` were run on `svlnas`. The one-off rebuild is untested.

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
state, including the protected secret store) are a database. This is a
**reviewed snapshot-only exception**. It is provisional and not an open gap.

There is no `openclaw-db-backup` sidecar. The repository's tiredofit/nfrastack
sidecars need exact, verified SQLite file paths, and OpenClaw's file layout is
not yet verified on this host.

### Why snapshots are acceptable for now

- OpenClaw runs as a single-user gateway.
- The Copilot token is recreated with the device login.
- Conversation history and workspace data are low to moderate value.
- ZFS snapshots of `vm-pool/apps/services/openclaw` give crash-consistent
    recovery, not application-consistent recovery. SQLite recovers from its WAL
    after a crash.

<!-- dprint-ignore -->
!!! warning "Snapshots and replicas contain the Copilot token"
    The protected SQLite secret store is unencrypted at rest, so every
    snapshot, replica, and off-site copy of this dataset holds the Copilot
    token. Treat them as sensitive. See [Backup](../BACKUP.md).

### Revisit trigger

After the first run, list the stores:

```sh
sudo find /mnt/vm-pool/apps/services/openclaw/data -name '*.sqlite*'
```

If conversation history or memory becomes valuable, add a db-backup sidecar for
those paths, or evaluate the upstream `openclaw backup sqlite create` command
with a verified restore. Update [Backup](../BACKUP.md) when the status changes.

### Application-consistent manual capture

Both options are optional. The upstream command is upstream-derived and
untested on this host.

- Stop the container before copying `./data`:

    ```sh
    sudo docker stop openclaw
    ```

- Use upstream `openclaw backup sqlite create` (upstream-derived, untested).

### Restore from a ZFS snapshot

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
