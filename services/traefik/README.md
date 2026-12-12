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
- **Networks**: Joins every service's frontend network individually for per-service isolation (see [Architecture](../ARCHITECTURE.md#networking-per-service-isolation))
- **Ports**: `80` (HTTP → HTTPS redirect), `443` (HTTPS), `8444` (internal monitoring entrypoint — not published), `8082` (internal metrics entrypoint — not published)
- **Reverse proxy**: Self-proxied dashboard with `chain-auth@file` middleware

### Key Features

- **Automatic TLS**: Wildcard certificate for `*.${DOMAINNAME}` via Cloudflare DNS challenge (`dns-cloudflare` resolver)
- **Docker provider**: Auto-discovers services from Docker labels via socket proxy
- **Per-service networks**: Each service gets its own frontend network — containers can only talk to Traefik, not to each other
- **Monitoring entrypoint**: Port 8444 with IP allowlist restricted to the `gatus-frontend` subnet for auth-free health checks
- **Metrics entrypoint**: Port 8082 with IP allowlist restricted to the `alloy-frontend` subnet — Prometheus scrape target for Alloy (per-router / per-service / per-entrypoint labels enabled)

### Services

| Container              | Role                                                                                            |
| ---------------------- | ----------------------------------------------------------------------------------------------- |
| `traefik-init`         | One-shot init: creates `acme.json`, chowns `./data/acme` to `3100:3100`, sets `600` permissions |
| `traefik`              | Reverse proxy — routes traffic to all services, manages TLS certificates                        |
| `traefik-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access (`CONTAINERS=1`)                         |

### Config Structure

| Path                           | Purpose                                                                                          |
| ------------------------------ | ------------------------------------------------------------------------------------------------ |
| `config/traefik.yml`           | Static configuration — entrypoints, providers, certificate resolvers                             |
| `config/rules/middlewares.yml` | Middleware chains (`chain-auth`, `chain-no-auth`, rate limiting, headers, IP allowlists)         |
| `config/rules/tls-options.yml` | Default TLS option (TLS 1.3 minimum, strict SNI, hybrid post-quantum + P-521/P-384 key exchange) |
| `data/acme/acme.json`          | Let's Encrypt certificate store (runtime, `600` permissions)                                     |

### TLS Policy and Post-Quantum Key Exchange

The `default` TLS option in `config/rules/tls-options.yml` applies to every TLS-enabled router on the `https` entrypoint (`:443`). It does not cover the `8444` monitoring entrypoint, which serves plaintext HTTP on the internal network. It sets `minVersion: VersionTLS13`, `sniStrict: true` and these `curvePreferences`: `X25519MLKEM768`, `SecP256r1MLKEM768`, `SecP384r1MLKEM1024`, `CurveP521`, `CurveP384`. Go ignores the list order and applies its own preference, with hybrids first.

| Client                                                                         | Result                             |
| ------------------------------------------------------------------------------ | ---------------------------------- |
| TLS 1.3 offering `X25519MLKEM768`, `SecP256r1MLKEM768` or `SecP384r1MLKEM1024` | Hybrid ML-KEM group negotiated     |
| TLS 1.3 offering only P-521 or P-384                                           | Classical key exchange (as before) |
| X25519-only or P-256-only classical clients                                    | Rejected (unchanged)               |
| TLS 1.2, unknown SNI, missing SNI                                              | Rejected (unchanged)               |

Modern browsers and OpenSSL 3.5+ offer `X25519MLKEM768` by default. Post-quantum key exchange is not required, and pure `MLKEM1024` is not enabled.

<!-- dprint-ignore -->
!!! note "Scope"
    Hybrid key exchange protects session keys against "harvest now, decrypt later" attacks. It does not make the Let's Encrypt certificates and signatures, client authentication, Traefik-to-backend connections (Go defaults, not configurable) or any other traffic post-quantum.

Verify after deployment:

```sh
openssl s_client -connect traefik.${DOMAINNAME}:443 -servername traefik.${DOMAINNAME} -groups X25519MLKEM768 </dev/null 2>&1 | grep -E "Negotiated TLS1.3 group|Peer Temp Key|alert"
```

Expected output contains `Negotiated TLS1.3 group: X25519MLKEM768`. With `-groups P-384`, expect `Peer Temp Key: ECDH, secp384r1`.

**Test coverage (2026-12-07):**

- **Version compatibility**: the v3.7 migration guide says `curvePreferences` accepts post-quantum names from v3.7.21. That note comes from a v2.11.65 backport, which added pure `MLKEM1024` and a warning when no PQ group is listed. The `CurveIDs` map in `pkg/tls/certificate.go` at the v3.7.0, v3.7.9 and v3.7.10 tags already contains `X25519MLKEM768`, `SecP256r1MLKEM768` and `SecP384r1MLKEM1024`, so the pinned 3.7.10 accepts them. An unknown name fails the TLS option with `invalid CurveID in curvePreferences` and its routers refuse TLS; Traefik does not fall back to defaults.
- **Validated** against an isolated upstream `docker.io/library/traefik:v3.7.10`, `linux/amd64` manifest `sha256:0ae6898c4a6ad568e8eabad0839b1660eb54a72aa43089ead05c6f624f866b23` from index `sha256:9c3b91d5fb7770853ca5c1124a23c34bf2d9b47ffaebeab2614cbaf410dcb2ac` (checked against Docker Hub on 2026-12-07; `traefik version` reports 3.7.10, Go 1.26.5, built 2026-07-31T12:42:19Z). The image has no VCS revision label or signature, so its link to the v3.7.10 tag commit `2a2349356c01` rests on the version label and build time, not cryptographic proof. Tests used a synthetic self-signed certificate and OpenSSL 3.5.6 clients, comparing four configs: Go defaults (no TLS option), the previous P-521/P-384 config, the new config, and the new config plus an invalid curve name:
    - New config: all three hybrid groups negotiated; P-384 and P-521 fallback worked; Traefik logged the five curves and no errors.
    - Previous config (negative control): every hybrid-only client was rejected; a client offering a hybrid plus P-384 got P-384.
    - Rejections come from the configured policy: with Go defaults, X25519-only, P-256-only, TLS 1.2, unknown SNI and no SNI all connected (default cert served). With the previous and new configs they were rejected (handshake failure, protocol version alert, and `unrecognized_name` alert 112 for SNI). Pure `MLKEM1024` was rejected in all configs.
    - Invalid curve control: every handshake failed and the error above was logged.
    - Windows Schannel curl connected (HTTP 418) but cannot report the negotiated group.
- **Pinned DHI image (source-level check only)**: the v3.7.10 `CurveIDs` map refers to the Go `tls.SecP256r1MLKEM768` and `tls.SecP384r1MLKEM1024` constants, which exist only in Go 1.26 and later, and its `go.mod` declares `go 1.26`. Any build of 3.7.10, including the non-FIPS `dhi.io/traefik:3.7.10-debian13`, therefore links a TLS stack that implements all three hybrid groups. The default GODEBUG settings from `go 1.26` leave ML-KEM enabled, and explicitly configured `curvePreferences` are used as given.
- **Not verified**: the pinned DHI image digest at runtime (the registry requires authentication and the pull was denied), including whether the image sets a GODEBUG override, and the production hosts (svlnas, svlazext). Run the verification command above after rollout.

See [Traefik TLS algorithms](https://doc.traefik.io/traefik/security/tls-algorithms/) for details.

### Multi-Server Deployment

Traefik runs on multiple servers with compose overrides:

- **svlnas** (TrueNAS) — primary instance, joins all service frontend networks
- **svlazext** — Azure VM, joins AdGuard and public app backend frontend networks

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

No special upgrade procedures. Traefik handles configuration changes gracefully on restart. Check the [Traefik migration guides](https://doc.traefik.io/traefik/migrate/v2-to-v3/) when upgrading across major versions (e.g. v2 → v3). Image updates are managed by Renovate. When upgrading to Traefik 3.7.21+, a warning is logged if `curvePreferences` lists no post-quantum group; keep the hybrid entries in `config/rules/tls-options.yml`.
