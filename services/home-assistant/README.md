# Home Assistant

Home Assistant is an open-source home automation platform that integrates with thousands of smart home devices and services.

## Why

Home Assistant consolidates control of all your smart home devices — lights, sensors, locks, thermostats, media players — into a single local interface. Running it locally means automations execute without internet latency or cloud dependency, and your device data stays on your network. The self-hosted approach also avoids vendor lock-in from closed-ecosystem hubs.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/home-assistant/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://home-assistant.${DOMAINNAME}` | Web UI and API (no forward-auth — HA handles its own authentication) |

## Architecture

- **Image**: [home-assistant/home-assistant](https://github.com/home-assistant/core) (s6-overlay)
- **Networks**: `home-assistant-frontend` (Traefik-facing), `iot-backend` (internal IoT communication — connects to Mosquitto, ESPHome, Frigate, wmbusmeters), `openclaw-home-assistant` (internal, shared only with OpenClaw for the read-only MCP endpoint)
- **Reverse proxy**: Traefik with dedicated `chain-no-auth-home-assistant@file` middleware for the frontend — uses existing `middlewares-rate-limit-loose` (500 average / 300 burst) to accommodate parallel frontend requests, plus `middlewares-home-assistant-secure-headers`, a copy of `middlewares-secure-headers` (including CSP) whose Permissions-Policy allows `camera=(self)` for the QR scanner, `microphone=(self)` for Assist voice and `geolocation=(self)` for onboarding and zone location (see [Permissions-Policy](../ARCHITECTURE.md#permissions-policy)). HA enforces its own login, MFA, and long-lived access tokens. Forward-auth would break the Companion mobile app's direct OAuth flow. The chain starts with `middlewares-encoded-characters-home-assistant`, which allows `%2F`, `%3B`, `%25`, `%3F` and `%23` for Media Browser folder and local media URLs and still rejects `%00` and `%5C` (see [Encoded Characters in Request Paths](../ARCHITECTURE.md#encoded-characters-in-request-paths)). The shared `chain-no-auth@file` and HA monitoring router remain unchanged.
- **Webhook router**: `home-assistant-webhook-rtr` matches `/api/webhook/` on the same host, entrypoint, chain and service as `home-assistant-rtr`, and sets `observability.accesslogs=false`. The webhook ID in the path is the credential (Companion app, Gatus custom alerts), and Traefik's query-string dropping does not cover paths. Failed webhook calls therefore do not appear in Traefik's access log (see [Traefik: Access Log](traefik.md#access-log)).

### OpenClaw Read-Only Access

The `openclaw-home-assistant` network is `internal: true`, owned by `_bootstrap`, and joined only by `home-assistant` and `openclaw`. Its sole purpose is to let OpenClaw call Home Assistant's built-in Model Context Protocol Server at `http://home-assistant:8123/api/mcp` without a Traefik hop.

- **Dedicated user**: OpenClaw must use a non-admin Home Assistant user (`openclaw`, created by `scripts/openclaw-ha-token.sh`) with its own long-lived access token. The token carries that user's permissions, and Home Assistant has no per-entity read-only role.
- **Entity allowlist**: only entities exposed to Assist (Settings > Voice assistants > Expose) are visible to the MCP server. Keep the list small.
- **Production guard**: the production Home Assistant on VLAN50 must stay unreachable from OpenClaw. OpenClaw keeps routed egress through its non-internal `openclaw-frontend` bridge, so the internal network does not block VLAN50 by itself. A verified router or UniFi firewall block is a prerequisite, which this repository cannot enforce.
- **No trusted-proxy entry for OpenClaw**: OpenClaw calls Home Assistant directly and sends no `X-Forwarded-For`, so it is not a proxy and must not be listed as one (see [Reverse Proxy Trust](#reverse-proxy-trust)).

See [OpenClaw: Home Assistant Access](openclaw.md#home-assistant-access-read-only) for the MCP server settings, agent configuration, and setup steps.

### Reverse Proxy Trust

Home Assistant uses the client IP for failed-login tracking, IP bans and trusted networks, so it must trust `X-Forwarded-For` only from Traefik. `home-assistant-frontend` is pinned to `172.30.100.232/29` (dynamic range `172.30.100.232/30`), and Traefik has the static `172.30.100.238` on it.

Since Home Assistant 2026.8 the setting lives in the UI, not in `configuration.yaml` (the YAML `http:` block is deprecated and stops working in 2027.2). The template keeps the old block commented out for reference, and this repository does not write Home Assistant's UI settings. The owner sets it in **Settings > System > Network > HTTP server**. Home Assistant restarts to apply each change, and after it restarts the **Confirm new HTTP server configuration** dialog must be confirmed within five minutes, or it reverts to the previous settings. This stack publishes no direct port, so add the new address before the network changes and narrow the list afterwards:

1. Before deploying the pinned network, check the trusted proxies. Unless an entry already covers `172.30.100.238` (the broad `172.16.0.0/12` does), add `172.30.100.238` alongside the existing entries and select **Confirm** after the restart. Otherwise Home Assistant rejects Traefik's forwarded requests from its new address with HTTP 400 once the network is recreated.
2. Deploy the pinned network, then reload `https://home-assistant.${DOMAINNAME}` and confirm it loads.
3. Keep **Use X-Forwarded-For** on and set the trusted proxies to exactly `172.30.100.238`. Remove Traefik's old address and any `172.16.0.0/12` entry, which trusts every Docker bridge.
4. After the restart, reload the page and select **Confirm** in the **Confirm new HTTP server configuration** dialog. Without it, Home Assistant rolls back to the previous proxy trust after five minutes, including any broad range.
5. Make one failed login from a private browser window. The "Login attempt failed" notification must name your real client IP, not `172.30.100.238`.
6. Check that OpenClaw's MCP calls still work (see [OpenClaw: Home Assistant Access](openclaw.md#home-assistant-access-read-only)).

If the URL returns HTTP 400 because Traefik's address is not trusted, reach Home Assistant without Traefik through an SSH tunnel to the TrueNAS host. Find its address with `sudo docker inspect -f '{{(index .NetworkSettings.Networks "home-assistant-frontend").IPAddress}}' home-assistant`, run `ssh -L 8123:<address>:8123 svlnas`, and open `http://localhost:8123`. The tunnelled request carries no `X-Forwarded-For`, so Home Assistant accepts it. Fix the trusted proxies there, then confirm the change through the tunnel.

Keep the subnet, Traefik's `ipv4_address` and the UI value in step.

### s6-overlay Exceptions

Home Assistant uses s6-overlay internally. See [Architecture](../ARCHITECTURE.md) for the full rationale:

- **`user:` is omitted**: s6-overlay starts as root and drops privileges internally
- **`read_only` is omitted**: s6-overlay needs a writable root filesystem
- **`cap_add`**: `CHOWN`, `SETUID`, `SETGID`, `SETPCAP` (standard s6-overlay set) + `NET_RAW` (required by HA's DHCP watcher integration for raw `AF_PACKET` sockets — without it HA logs `[Errno 1] Operation not permitted`)

### Init Container

`home-assistant-init` seeds template config files from `./config` into `./data/config/` on first deploy only (`cp -n` — never overwrites). These templates include `configuration.yaml` (with `http: trusted_proxies` for Traefik), and empty stub files (`automations.yaml`, `scripts.yaml`, `scenes.yaml`) required by HA's `!include` directives. Without these stubs, HA enters recovery mode and ignores the `http:` block.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `NOTIFICATIONS_EMAIL_HOST` — SMTP server hostname for db-backup notifications
- `NOTIFICATIONS_EMAIL_DOMAIN` — SMTP domain
- `NOTIFICATIONS_EMAIL_PORT` — SMTP port
- `NOTIFICATIONS_EMAIL_USERNAME` — SMTP username
- `NOTIFICATIONS_EMAIL_PASSWORD` — SMTP password
- `NOTIFICATIONS_EMAIL_TO` — notification recipient email address
- `NOTIFICATIONS_EMAIL_FROM` — notification sender email address
- `DB_ENC_PASSPHRASE` — encryption passphrase for backup files

## Database Backup

The `home-assistant-db-backup` sidecar (tiredofit/db-backup with s6-overlay) runs a one-shot `sqlite3 .dump` of the Home Assistant recorder database (`home-assistant_v2.db`), producing a consistent SQL snapshot even while HA is running in WAL mode. The backup is compressed with ZSTD and encrypted with `${DB_ENC_PASSPHRASE}`.

- **Mode**: `MANUAL` with `MANUAL_RUN_FOREVER=FALSE` — runs one backup and exits. The nightly CD script (`dccd.sh`) restarts the container fresh each run.
- **Notifications**: Sends email notifications on backup success/failure via SMTP.
- **Storage**: Backups are written to `./backups/db-backup/` (gitignored). Old backups are cleaned up after 48 hours (`DEFAULT_CLEANUP_TIME=2880`).
- **Network**: `network_mode: none` — the backup container has no network access.

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/home-assistant` in TrueNAS
2. Deploy the stack — no TrueNAS service account needed (s6-overlay manages permissions internally)
3. Complete the HA onboarding wizard in the web UI
4. Configure integrations for your smart home devices

## Upgrade Notes

Home Assistant is pinned to exact stable releases (`YYYY.M.P`), not the `beta` channel: the first-seen release ledger can soak versions but can't serve a `beta` digest to Renovate. Review the [release notes](https://www.home-assistant.io/blog/) before deploying major version changes — breaking changes to integrations are common. The init container uses `cp -n`, so config updates from the repo are only applied on first deploy — subsequent config changes should be made through the HA UI or by manually updating `./data/config/`.
