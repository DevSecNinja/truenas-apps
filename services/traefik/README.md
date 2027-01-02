# Traefik

Traefik is a modern reverse proxy and load balancer that automatically discovers services via Docker labels and handles TLS certificate management.

## Why

Exposing 20+ services to the network without a reverse proxy would mean managing individual ports, TLS certificates, and authentication for each one. Traefik consolidates all of this — every service gets a clean `https://<app>.${DOMAINNAME}` URL with automatic Let's Encrypt certificates via Cloudflare DNS challenge. Adding a new service to Traefik requires only Docker labels in the compose file, not proxy configuration changes.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik/compose.yaml)
- [compose.svlazext.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik/compose.svlazext.yaml) — Azure external VM override

## Access

| URL | Description |
| - | - |
| `https://traefik.${DOMAINNAME}` | Dashboard (Traefik forward-auth) |

## Architecture

- **Image**: [traefik](https://github.com/traefik/traefik) (official)
- **User/Group**: `3100:3100` (`svc-app-traefik`)
- **Networks**: Joins every service's frontend network individually for per-service isolation (see [Architecture](../ARCHITECTURE.md#networking-per-service-isolation)), plus the internal `api-<consumer>` networks of the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) (currently `api-openclaw` at static address `172.30.100.46` with alias `karakeep.internal-api`, and `api-trek` at static address `172.30.100.38` with aliases `dawarich.internal-api`, `airtrail.internal-api` and `immich.internal-api`). The internal `airtrail-frontend` network carries alias `id.${DOMAINNAME}` so AirTrail reaches the Pocket ID issuer through Traefik (AirTrail is not deployed yet)
- **Ports**: `80` (HTTP → HTTPS redirect), `443` (HTTPS), `8444` (internal monitoring entrypoint — not published), `8082` (internal metrics entrypoint — not published), `8446` (`internal-api` entrypoint, not published)
- **Reverse proxy**: Self-proxied dashboard with `chain-auth@file` middleware

### Key Features

- **Automatic TLS**: Wildcard certificate for `*.${DOMAINNAME}` via Cloudflare DNS challenge (`dns-cloudflare` resolver). A second resolver issues ECDSA certificates for clients that cannot take the wildcard; see [Certificate Resolvers](#certificate-resolvers)
- **Post-quantum key exchange**: The default TLS options offer the hybrid `X25519MLKEM768` and `SecP384r1MLKEM1024` key exchanges before the classical `CurveP521` and `CurveP384`. A connection that negotiates a hybrid is protected against "harvest now, decrypt later": traffic recorded today cannot be decrypted later with a quantum computer. Clients without ML-KEM support fall back to a classical curve, and those connections get no post-quantum protection. An explicit `curvePreferences` replaces Go's default list, so every TLS option that sets one must include a hybrid; `tests/traefik/config.bats` enforces this.
- **Docker provider**: Auto-discovers services from Docker labels via socket proxy
- **Per-service networks**: Each service gets its own frontend network — containers can only talk to Traefik, not to each other
- **Header alias filtering**: The global default `global.aliasHeadersStrategy: delete` covers every entrypoint, including the implicit `traefik` entrypoint and any added later. It removes request headers whose names contain a character other than a letter, digit or dash before routing. Backends that normalize header names therefore cannot read a client-supplied alias of a header that middlewares set or strip (such as the forward-auth identity headers). An entrypoint that sets its own `http.aliasHeadersStrategy` overrides the default, so do not set one to `keep`.
- **Identity header stripping**: Every shared chain runs `middlewares-strip-identity-headers` before `middlewares-forward-auth`. It deletes client-supplied identity headers: the three that Traefik Forward Auth emits, other common `X-Forwarded-*` identity names and proxy-auth names that backends trust (`Remote-*` for Dozzle, `X-Remote-User`, `X-WEBAUTH-USER`). Forward-auth then sets only its `authResponseHeaders`, so no route passes a client-supplied identity to a backend. Order matters: stripping after forward-auth would delete `X-Forwarded-User`. `tests/traefik/config.bats` enforces the order and the list.
- **Monitoring entrypoint**: Port 8444 with IP allowlist restricted to the `gatus-frontend` subnet for auth-free health checks. Monitor routers on it must never route to `api@internal`, because the API lists every router rule, including header-secret values. `traefik-monitor` serves `ping@internal` only (``Path(`/ping`) && Method(`GET`)``), and `traefik-rtr` (dashboard) is limited to the `https` entrypoint on svlnas and svlazext. Every router on this entrypoint is scoped to the Host, the exact health path and `GET`, and every router must set its `entrypoints` (see [Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint))
- **Metrics entrypoint**: Port 8082 with IP allowlist restricted to the collector subnet, `vmagent-frontend` (`172.30.100.144/29`). Prometheus scrape target for vmagent on svlnas (per-router / per-service / per-entrypoint labels enabled). svlazext has the same entrypoint but no collector while the VM is offline. With `metrics.prometheus.manualRouting: true`, the `/metrics` router is defined in `config/rules/routers-internal.yml` (router label `metrics@file`). It then loads in the same file-provider configuration as `metrics-ipallowlist@file`. A router generated by the internal provider could load before that middleware and was disabled at startup with `middleware "metrics-ipallowlist@file" does not exist` (see [Metrics Scrape Entrypoint](../ARCHITECTURE.md#metrics-scrape-entrypoint))
- **Internal API gateway**: Port 8446 (`internal-api` entrypoint) with IP allowlist `internal-api-ipallowlist` restricted to the `api-<consumer>` subnets and every encoded character rejected; serves only explicit `<provider>-api-<consumer>` routers, currently `dawarich-api-trek`, `airtrail-api-trek` and `immich-api-trek` for TREK's read-only Dawarich and AirTrail add-ons and Immich photo provider (AirTrail is not deployed yet), `karakeep-api-openclaw` for OpenClaw's read-only Karakeep MCP server, and `trek-api-trek-export` and `trek-api-dawarich` for read-only TREK API access (see [Architecture](../ARCHITECTURE.md#internal-api-gateway))
- **Encoded characters**: Entrypoints and every shared chain reject risky percent-encodings in the request path, with narrow per-service exemptions (see [Encoded Characters](#encoded-characters))

### Services

| Container | Role |
| - | - |
| `traefik-init` | One-shot init: creates `acme.json` and `acme-ec256.json`, chowns `./data/acme` to `3100:3100`, sets `700` on the directory and `600` on both files |
| `traefik` | Reverse proxy — routes traffic to all services, manages TLS certificates |
| `traefik-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access (`CONTAINERS=1`) |

### Config Structure

| Path | Purpose |
| - | - |
| `config/traefik.yml` | Static configuration — entrypoints, providers, certificate resolvers |
| `config/rules/middlewares.yml` | Middlewares (rate limiting, headers, IP allowlists, forward-auth, encoded characters) |
| `config/rules/middlewares-chains.yml` | Middleware chains (`chain-auth`, `chain-no-auth` and per-service variants) |
| `config/rules/routers-internal.yml` | File-provider router for Prometheus `/metrics` on the `metrics` entrypoint (`manualRouting: true`) |
| `config/rules/tls-options.yml` | Default TLS options (TLS 1.3 only, strict SNI and key exchange curves) and per-client options; see [Certificate Resolvers](#certificate-resolvers) |
| `data/acme/acme.json` | Let's Encrypt certificate store for `dns-cloudflare` (runtime, `600` permissions) |
| `data/acme/acme-ec256.json` | Let's Encrypt certificate store for `dns-cloudflare-ec256` (runtime, `600` permissions) |

The `https` entrypoint raises `readTimeout` to `600s` so large uploads (Immich videos) are not cut off at Traefik's 60s default, and keeps `writeTimeout` at `0s` (no limit) for long downloads and streams. See [Entrypoint Timeouts](../ARCHITECTURE.md#entrypoint-timeouts).

### Certificate Resolvers

Both resolvers use the Cloudflare DNS challenge. Each has its own storage file,
so the ECDSA resolver can never touch the wildcard's `acme.json`.

| Resolver | Key type | Storage | Used by |
| - | - | - | - |
| `dns-cloudflare` | Traefik default (RSA-4096) | `/acme/acme.json` | Wildcard `*.${DOMAINNAME}`, requested by `traefik-rtr` and served to every other router on that domain |
| `dns-cloudflare-ec256` | `EC256` (ECDSA P-256) | `/acme/acme-ec256.json` | Only routers that name it in `tls.certresolver`; currently `yourownweigh-scale-rtr` for `wbs.${DOMAINNAME}` |

A router that needs a client-specific TLS setup names its own option from
`config/rules/tls-options.yml`:

| TLS option | Settings | Used by |
| - | - | - |
| `default` | TLS 1.3 only; curves `X25519MLKEM768`, `SecP384r1MLKEM1024`, `CurveP521`, `CurveP384`; `sniStrict` | Every router without its own option |
| `yourownweigh-scale` | TLS 1.2 or later; ECDHE-ECDSA AEAD suites only (AES-128-GCM, AES-256-GCM, ChaCha20-Poly1305); curves `X25519MLKEM768`, `X25519`, `CurveP256`; `sniStrict` | `yourownweigh-scale-rtr`. The Withings Body+ accepts handshake records of at most 4096 bytes and is not known to offer P-384, P-521 or ML-KEM. See [YourOwnWeigh](yourownweigh.md#tls-for-the-scale) |

### Encoded Characters

Traefik rejects some percent-encoded characters in the request path, so a backend cannot decode a different path than the one Traefik routed or authorized. The check covers the escaped path only, never the query string. A rejected request gets a bare `400`. Rationale, upstream evidence and the watch list: [Encoded Characters in Request Paths](../ARCHITECTURE.md#encoded-characters-in-request-paths).

| Scope | Setting | Rejects |
| - | - | - |
| `https`, `http` entrypoints | `entryPoints.<name>.http.encodedCharacters` | `%00`, `%5C` |
| `monitoring`, `metrics` entrypoints | `entryPoints.<name>.http.encodedCharacters` | All seven |
| `internal-api` entrypoint | `entryPoints.<name>.http.encodedCharacters` | All seven |
| Every shared chain | `middlewares-encoded-characters` (first in the chain) | All seven |

The entrypoint check runs before router middlewares, and a middleware can only add denials. The `https` entrypoint therefore allows the five encodings that some apps need, and the strict middleware rejects them again for every other router.

Exemptions (each still rejects every other encoding):

| App | Chain | Allows | Reason |
| - | - | - | - |
| Home Assistant | `chain-no-auth-home-assistant` | `%2F`, `%3B`, `%25`, `%3F`, `%23` | Media Browser URLs encode media-source IDs, folder names and file names |
| MeTube | `chain-auth-metube` | `%2F`, `%23`, `%25`, `%3B` | Download links encode playlist/channel folders and yt-dlp titles |
| OpenClaw | `chain-auth-openclaw` | `%2F` | Control UI deep links encode scoped plugin names (main router only) |
| TREK | `chain-no-auth-trek` | `%2F`, `%3B`, `%3F`, `%23` | Packing and todo API paths encode category names |

To find rejected requests, search the access log (see [Access Log](#access-log)). It keeps status `400-599` in Common Log Format and includes the router name. Logged paths omit the query string:

```sh
docker logs --since 1h traefik 2>&1 | grep '" 400 '
```

`trek-rtr`, `pocket-id-rtr`, `dawarich-auth-rtr` and `home-assistant-webhook-rtr` disable their access logs, and the `monitoring` and `metrics` entrypoints have none, so 400s there do not appear. To add an exemption, follow the steps in [Encoded Characters in Request Paths](../ARCHITECTURE.md#encoded-characters-in-request-paths).

### Access Log

The `accessLog` block in `config/traefik.yml` controls what Traefik records. The log is visible in Dozzle (UI and MCP) and shipped to VictoriaLogs (svlnas, via Vector), so it must not contain credentials.

- **Status filter**: only `400-599` responses, in Common Log Format
- **Query strings**: dropped (`fields.queryParameters.defaultMode: drop`). Clients put secrets there, such as Plex `X-Plex-Token` and OAuth `state` and `code`. 4xx and 5xx lines therefore show no query parameters for any router
- **Headers**: only `User-Agent` and `Content-Type` are kept. `Authorization` is dropped explicitly, and Traefik drops all unlisted headers by default

These routers set `observability.accesslogs=false`, either because a credential sits in the path (query dropping does not cover paths) or as defense in depth:

| Router | Reason |
| - | - |
| `dawarich-auth-rtr` | OIDC callback and account-link query strings carry one-time credentials (defense in depth) |
| `home-assistant-webhook-rtr` | The webhook ID in `/api/webhook/` is the credential (Companion app, Gatus custom alerts) |
| `pocket-id-monitor` | Same as `pocket-id-rtr`; the `monitoring` entrypoint already has no access log |
| `pocket-id-rtr` | Rejected recovery-token paths carry the token |
| `trek-rtr` | A rejected invitation `token` sits in the path (`/api/auth/invite/:token`) |

Failed requests on these routers do not appear in the access log. `tests/traefik/config.bats` checks the query-string setting and the Home Assistant webhook router.

### Multi-Server Deployment

Traefik runs on multiple servers with compose overrides:

- **svlnas** (TrueNAS) — primary instance, joins all service frontend networks
- **svlazext** — Azure VM, joins AdGuard and public app backend frontend networks

Changes to `config/traefik.yml` recreate Traefik on both hosts through the `config.watch=config/traefik.yml` and `config.sha256=${CONFIG_HASH:-}` labels. `compose.svlazext.yaml` uses `labels: !override`, so it must repeat both labels. Before this was fixed, svlazext needed a manual restart after static config changes. See [Config-Change Container Recreation](../ARCHITECTURE.md#config-change-container-recreation).

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for routing and wildcard certificate
- `CF_DNS_API_TOKEN` — Cloudflare API token for DNS challenge TLS certificate issuance

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/traefik` in TrueNAS
2. Create a `svc-app-traefik` group (GID 3100) and user (UID 3100) on the TrueNAS host
3. Create a Cloudflare API token with `Zone:DNS:Edit` permissions for your domain
4. Set `CF_DNS_API_TOKEN` and `DOMAINNAME` in `secret.sops.env`
5. Deploy — Traefik requests a wildcard certificate on first start (check `docker logs traefik` for ACME status)
6. Point your domain's DNS to the host IP (or use split-horizon via AdGuard/Unbound)

## Upgrade Notes

No special upgrade procedures. Traefik handles configuration changes gracefully on restart. Check the [Traefik migration guides](https://doc.traefik.io/traefik/migrate/v2-to-v3/) when upgrading across major versions (e.g. v2 → v3). Image updates are managed by Renovate.

The global default `global.aliasHeadersStrategy` requires Traefik 3.7.17 or later. Do not pin an older image.
