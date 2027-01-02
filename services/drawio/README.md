# Draw.io

Draw.io is a browser-based flowchart and diagram editor with export to PNG, SVG, PDF, and more.

## Why

Having a self-hosted diagramming tool means your diagrams never leave your network, and there's no dependency on draw.io's public servers being available. It's fully stateless — no database, no persistent storage — making it one of the simplest services to run.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/drawio/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://draw.${DOMAINNAME}` | Web UI (Traefik forward-auth) |

## Architecture

- **Image**: [jgraph/drawio](https://github.com/jgraph/docker-drawio) (draw.io's own server on workerd; no Java or Tomcat since 33.0)
- **User/Group**: `3119:3119` (`svc-app-drawio`)
- **Networks**: `drawio-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware, to plain http on port 8080
- **Stateless**: No persistent volumes, no init container. The root filesystem is read-only and the server writes only to the `/tmp` tmpfs (the self-signed certificate for port 8443, which Traefik does not use)
- **Health check**: the image's own `/opt/drawio/healthcheck.sh`, which requests the editor page with `curl`. The image has no `wget`
- **`/proxy` and `/embed2.js` `fetch=`**: both off, because `ENABLE_DRAWIO_PROXY`, `DRAWIO_SERVER_URL` and `DRAWIO_BASE_URL` are unset. The start-up NOTICE about `DRAWIO_PROXY_DENIED_ADDRESSES` and the missing public IPv4 address therefore needs no action. Set `DRAWIO_PROXY_DENIED_ADDRESSES` before turning either feature on (see the [upstream README](https://github.com/jgraph/docker-drawio/blob/v33.0.3/README.md))

<!-- dprint-ignore -->
!!! note "Chat dictation is blocked on purpose"
    The shared Permissions-Policy denies the microphone (`microphone=()`), so the
    chat dictate button (Web Speech API) does not work. This is an accepted loss;
    the shared policy is not loosened for it. See
    [Permissions-Policy](../ARCHITECTURE.md#permissions-policy).

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/drawio` in TrueNAS
2. Create a `svc-app-drawio` group (GID 3119) and user (UID 3119) on the TrueNAS host
3. Deploy — no additional configuration needed

## Upgrade Notes

No special upgrade procedures. Stateless container — redeploy replaces it cleanly. Image updates are managed by Renovate.
