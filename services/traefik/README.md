# Traefik

Traefik is a modern reverse proxy and load balancer that automatically discovers services via Docker labels and handles TLS certificate management.

## Why

Exposing 20+ services to the network without a reverse proxy would mean managing individual ports, TLS certificates, and authentication for each one. Traefik consolidates all of this — every service gets a clean `https://<app>.${DOMAINNAME}` URL with automatic Let's Encrypt certificates via Cloudflare DNS challenge. Adding a new service to Traefik requires only Docker labels in the compose file, not proxy configuration changes.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik/compose.yaml)
- [compose.svlazext.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik/compose.svlazext.yaml) — Azure external VM override

## Access

| URL                             | Description                      |
| ------------------------------- | -------------------------------- |
| `https://traefik.${DOMAINNAME}` | Dashboard (Traefik forward-auth) |

## Architecture

- **Image**: [traefik](https://github.com/traefik/traefik) (official)
- **User/Group**: `3100:3100` (`svc-app-traefik`)
- **Networks**: Joins every service's frontend network individually for per-service isolation (see [Architecture](../ARCHITECTURE.md#networking-per-service-isolation)); on `warehouse-frontend` it has the fixed address `172.30.100.70`, the only source the warehouse `pg_hba.conf` admits for `dw_mcp`
- **Ports**: `80` (HTTP → HTTPS redirect), `443` (HTTPS), `5432` (Postgres TCP for the warehouse mTLS route, published on svlnas only as `${HOST_POSTGRES_PORT:-5432}`), `8444` (internal monitoring entrypoint — not published), `8082` (internal metrics entrypoint — not published)
- **Reverse proxy**: Self-proxied dashboard with `chain-auth@file` middleware

### Key Features

- **Automatic TLS**: Wildcard certificate for `*.${DOMAINNAME}` via Cloudflare DNS challenge (`dns-cloudflare` resolver)
- **Docker provider**: Auto-discovers services from Docker labels via socket proxy
- **Per-service networks**: Each service gets its own frontend network — containers can only talk to Traefik, not to each other
- **Monitoring entrypoint**: Port 8444 with IP allowlist restricted to the `gatus-frontend` subnet for auth-free health checks
- **Metrics entrypoint**: Port 8082 with IP allowlist restricted to the `alloy-frontend` subnet — Prometheus scrape target for Alloy (per-router / per-service / per-entrypoint labels enabled)
- **Postgres entrypoint**: Port 5432 carries the TCP router `warehouse-pg-rtr`, which requires a client certificate through the TLS option `mtls-warehouse` in `config/rules/warehouse.yml`. The entrypoint applies the HTTP middleware `postgres-entrypoint-deny-http@file`, because HTTP routers without explicit entrypoints join every entrypoint and would otherwise be served in plaintext on 5432. See the [Warehouse README](warehouse.md#workstation-access)

### Services

| Container              | Role                                                                                            |
| ---------------------- | ----------------------------------------------------------------------------------------------- |
| `traefik-init`         | One-shot init: creates `acme.json`, chowns `./data/acme` to `3100:3100`, sets `600` permissions |
| `traefik`              | Reverse proxy — routes traffic to all services, manages TLS certificates                        |
| `traefik-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access (`CONTAINERS=1`)                         |

### Config Structure

| Path                           | Purpose                                                                                                       |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------- |
| `config/traefik.yml`           | Static configuration — entrypoints, providers, certificate resolvers                                          |
| `config/rules/middlewares.yml` | Middleware chains (`chain-auth`, `chain-no-auth`, rate limiting, headers, IP allowlists)                      |
| `config/rules/warehouse.yml`   | Warehouse route: TLS option `mtls-warehouse`, TCP `warehouse-pg-ipallowlist`, `postgres-entrypoint-deny-http` |
| `config/certs/`                | Public client CA certificates for mTLS options, mounted read-only at `/certs`; never private keys             |
| `data/acme/acme.json`          | Let's Encrypt certificate store (runtime, `600` permissions)                                                  |

### Multi-Server Deployment

Traefik runs on multiple servers with compose overrides:

- **svlnas** (TrueNAS) — primary instance, joins all service frontend networks; publishes 80, 443, and 5432
- **svlazext** — Azure VM, joins AdGuard and public app backend frontend networks; `ports: !override` publishes only 80 and 443, so 5432 is never exposed there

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

The warehouse route depends on two Traefik behaviours: the TCP servers transport cannot re-encrypt to PostgreSQL because it sends no ALPN, and `clientAuth` has no CRL support. Re-check both when upgrading; see [TLS Ends at Traefik](warehouse.md#tls-ends-at-traefik).
