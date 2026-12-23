# TrueNAS Home Lab Apps

Docker Compose stacks for a [TrueNAS](https://www.truenas.com/) home lab server, managed with
SOPS, Renovate, and GitOps.

## Overview

Each app lives under `services/` with its own `compose.yaml`, environment files, and SOPS-encrypted
secrets. A cron-driven continuous deployment script pulls changes from this repo and redeploys apps
automatically — on TrueNAS and a handful of VMs (see `servers.yaml`).

The setup follows
[Techno Tim's guide on running Docker on TrueNAS like a pro](https://technotim.com/posts/truenas-docker-pro/).

## Benefits

- **GitOps without Kubernetes** — Git-driven, automated deployments without the operational
    overhead of running a Kubernetes cluster. Compose definitions stay in git, not buried in the
    TrueNAS UI.
- **Secrets & automated updates** — SOPS + Age encrypts secrets at rest; Renovate automatically
    opens PRs for new image digests, keeping maintenance low.
- **TrueNAS-native storage** — Containers bind-mount ZFS datasets directly — no NFS in the data
    path, avoiding latency and corruption risks for stateful apps like databases. Each app gets its
    own dataset for independent snapshots and rollback.
- **3-2-1 backups** — ZFS snapshots, cross-pool replication, and encrypted off-site sync to
    Azure Blob Storage. See [Backup Strategy](BACKUP.md).
- **Managed platform** — TrueNAS maintains the host OS and provides built-in container views,
    removing the need to manage the underlying system or add extra monitoring tooling.
- **Flexibility** — Standard Docker Compose means the setup works with tools like Portainer or
    Dockge without significant rework.

## Apps

| App                                                                                           | Purpose                                                                                                               |
| --------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| [AdGuard Home](https://adguard.com/en/adguard-home/overview.html)                             | DNS filtering and ad blocking with Unbound resolver                                                                   |
| [AirTrail](services/airtrail.md)                                                              | Self-hosted flight log with a read-only TREK integration; **image gate cleared by an owner-accepted exception**       |
| [Alloy](https://grafana.com/oss/alloy/)                                                       | Telemetry collector — host metrics, container metrics, logs                                                           |
| [Bitwarden Lite](https://bitwarden.com/help/install-and-deploy-lite/)                         | Self-hosted password manager (SQLite-backed, single container)                                                        |
| [changedetection.io](https://changedetection.io/)                                             | Website change monitoring with browser fetching and notifications                                                     |
| [Cloudflared](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/) | Cloudflare Tunnel agent for exposing services via edge network                                                        |
| [Dawarich](https://dawarich.app/)                                                             | Self-hosted location history and GPS tracking                                                                         |
| [Dozzle](https://dozzle.dev/)                                                                 | Real-time container log viewer                                                                                        |
| [Draw.io](https://www.drawio.com/)                                                            | Flowchart and diagram maker                                                                                           |
| [Echo Server](https://github.com/mendhak/docker-http-https-echo)                              | HTTP echo server for testing Traefik routing                                                                          |
| [ESPHome](https://esphome.io/)                                                                | ESP device management and firmware builder                                                                            |
| [Excalidraw](https://excalidraw.com/)                                                         | Virtual whiteboard for hand-drawn diagrams                                                                            |
| [Frigate](https://frigate.video/)                                                             | NVR with real-time AI object detection                                                                                |
| [Gatus](https://gatus.io/)                                                                    | Uptime monitoring with alerting and a status page                                                                     |
| [Home Assistant](https://www.home-assistant.io/)                                              | Open source home automation platform                                                                                  |
| [Homepage](https://gethomepage.dev/)                                                          | Customizable dashboard for home lab services                                                                          |
| [Immich](https://immich.app/)                                                                 | Self-hosted photo and video management                                                                                |
| [jwt-gate](services/jwt-gate.md)                                                              | Pocket ID access-token gate (ForwardAuth) for machine clients such as MCP                                             |
| [Karakeep](https://karakeep.app/)                                                             | Bookmark manager for links, notes, images, and full-text search                                                       |
| [Matter Server](https://github.com/home-assistant-libs/python-matter-server)                  | Matter/Thread smart home device bridge                                                                                |
| [Memos](https://usememos.com/)                                                                | Private note-taking and knowledge service                                                                             |
| [MeTube](https://github.com/alexta69/metube)                                                  | YouTube downloader via yt-dlp with a web UI                                                                           |
| [Mosquitto](https://mosquitto.org/)                                                           | MQTT broker for IoT device communication                                                                              |
| [Open Archiver](https://hub.docker.com/r/logiclabshq/open-archiver)                           | Encrypted email archive with search/OCR — **blocked candidate; adoption approval and reviewed activation required**   |
| [OpenClaw](https://github.com/openclaw/openclaw)                                              | Self-hosted personal AI assistant and gateway                                                                         |
| [Outline](https://www.getoutline.com/)                                                        | Knowledge base and wiki with Azure AD authentication                                                                  |
| [Plex](https://www.plex.tv/)                                                                  | Media server with hardware transcoding                                                                                |
| [Pocket ID](services/pocket-id.md)                                                            | Passkey OIDC provider alongside Entra for Forward Auth and native app sign-in                                         |
| [SQLite Web](https://github.com/coleifer/sqlite-web)                                          | SQLite database browser for Home Assistant                                                                            |
| [Traefik](https://traefik.io/)                                                                | Reverse proxy with automatic SSL via Cloudflare DNS                                                                   |
| [Traefik Forward Auth](https://github.com/ItalyPaleAle/traefik-forward-auth)                  | SSO authentication via Microsoft Entra ID or Pocket ID                                                                |
| [TREK](services/trek.md)                                                                      | Collaborative travel planner with native Pocket ID OIDC                                                               |
| [TREK exporter](services/trek-export.md)                                                      | Read-only export of every TREK trip to JSON, Markdown, GPX and ICS; **implemented, first deployment pending**         |
| [TubeSync](https://github.com/meeb/tubesync)                                                  | YouTube channel and playlist synchronisation                                                                          |
| [Unifi](https://ui.com/)                                                                      | Ubiquiti network controller with MongoDB backend                                                                      |
| [Vector](services/vector.md)                                                                  | Log collector shipping svlnas Docker container logs to the local VictoriaLogs                                         |
| [Victoria](services/victoria.md)                                                              | Per-host VictoriaMetrics and VictoriaLogs store with read-only UIs                                                    |
| [vmagent](services/vmagent.md)                                                                | Metrics collector (vmagent and node_exporter) writing svlnas metrics to the local VictoriaMetrics                     |
| [Warehouse](services/warehouse.md)                                                            | Personal data warehouse on PostgreSQL 18, one schema per source; **TripIt and Untappd loaders; first deploy pending** |
| [wmbusmeters](https://github.com/wmbusmeters/wmbusmeters)                                     | Wireless M-Bus smart meter reader (water/gas/heat)                                                                    |

Open Archiver is listed as a candidate, not a running service. Do not provision
its listed dataset or create its Custom App until the
[activation prerequisites](services/open-archiver.md#first-run-setup)
are complete, including image/runtime clearance, the approved image pin,
and the administrator-only Entra app-role assignment. Follow the existing
app-first sequence: `dccd-app open-archiver`, preparation, then Custom App
creation. Let the Custom App create its network before applying the reviewed,
tracked Traefik network entries and running the final `dccd-all`. Coordinate
scheduled redeploys to prevent Traefik from referencing a missing network.

AirTrail runs on svlnas. Its image gate is cleared by owner-approved
exceptions; see its
[adoption status](services/airtrail.md#adoption-status-2026-12-16).

The enrollment guard applies only to TrueNAS-mode dccd. Raw Compose and
generic/unscoped deployment outside TrueNAS mode can start this stack before
its Custom App exists; do not use those paths before the activation
prerequisites are complete.

[Pocket ID](services/pocket-id.md), introduced by
[PR #949](https://github.com/DevSecNinja/truenas-apps/pull/949), is the
production passkey identity provider on svlnas. [Traefik Forward Auth](services/pocket-id.md#traefik-forward-auth-oidc-client)
offers it next to Entra ID, and Dozzle, AirTrail, Dawarich and TREK sign in
with it natively. The [adoption review](services/pocket-id.md#current-adoption-review-2026-11-22)
records scoped app/init clearance and the backup-only exception requiring
review before **2026-12-21**, with no automatic renewal.
For a rebuild, follow the [fresh deployment runbook](services/pocket-id.md#fresh-deployment-runbook);
its [bootstrap decision](services/pocket-id.md#bootstrap-decision-2026-11-22)
accepts first-admin claim risk on a fresh instance. Keep independent recovery
of the original app key and backup passphrase.

The unused arr stack (Bazarr, Lidarr, Prowlarr, qBittorrent, Radarr, SABnzbd,
Sonarr, and Spottarr) was retired from the repository on **2026-10-25**.
**Plex stays active.** All datasets, media/download data, service accounts,
groups, and ownership IDs are retained for a possible restart. See
[Retired Services](RETIRED-SERVICES.md#arr-stack-retirement)
for the operator handoff and restoration procedure; production teardown still
requires operator verification.

## TREK

[TREK](services/trek.md) ([#948](https://github.com/DevSecNinja/truenas-apps/issues/948))
is a travel planner that signs users in through a dedicated Pocket ID client.
TREK `5.3.0` runs on svlnas: it has no Compose profile, registry key `trek`
declares its account and dataset, and its DNS record and Traefik
`trek-frontend` attachment are in place. The adopted image had no fixable HIGH/CRITICAL findings in a
Trivy scan on 2026-12-12; see the
[adopted release review](services/trek.md#adopted-release-530-2026-12-12).
TREK sets `TREK_SERVICES: "off"` to avoid automatic enrollment in upstream
hosted map services; no community-sharing consent is granted.
TREK's separate [backup-only exception](services/trek.md#temporary-backup-risk-exception-2026-11-22)
expires **2026-12-22** with no automatic renewal. The owner must review it
by that date, and immediately because the app image changed to `5.3.0`.
Pocket's backup exception (**2026-12-21**) applies only to Pocket ID.

## Personal Home Folders

[Personal Home Folders](HOME-FOLDERS.md) documents the approved native
TrueNAS 25.10 setup for persistent, non-admin SSH homes and private SMB personal
files. This is an operator guide, not a Docker app or GitOps deployment;
host configuration and access/backup tests remain pending.

```text
vm-pool/homes                 # One shared Multiprotocol/NFSv4/Passthrough dataset
  <username>/                # Ordinary home directory created by TrueNAS
```

`<username>` is a placeholder. For each personal account, check **Create Home
Directory** and select the parent `/mnt/vm-pool/homes`; TrueNAS appends the
username and creates a private directory, not a per-user dataset. Separately
create its ordinary `Files/` directory and private `<username>-files` SMB share.
`.ssh`, `.config`, and shell dotfiles remain SSH/local-only. The shared dataset
supports user quotas; snapshots cover all homes, so a rollback affects every user.
The `homes` dataset is a sibling of `vm-pool/apps`, outside the repository and
apps table. The existing `truenas_admin` home and boot-time mirror stay unchanged.

## Dataset Layout

Create a nested dataset hierarchy for granular snapshot and backup control.
Each app's Compose definition is tracked in Git; persistent data lives in its
dataset. For registry-supported new apps, use the
[brand-new Custom App rollout](INFRASTRUCTURE.md#brand-new-custom-app-rollout)
to provision the account and dataset while preserving the checkout.

```text
vm-pool/apps          # root — holds the git repo
vm-pool/apps/services      # parent for all app datasets
vm-pool/apps/services/adguard
vm-pool/apps/services/airtrail      # not provisioned yet (pending PR #1397)
vm-pool/apps/services/alloy
vm-pool/apps/services/bitwarden
vm-pool/apps/services/changedetection
vm-pool/apps/services/dawarich
vm-pool/apps/services/dozzle
vm-pool/apps/services/drawio
vm-pool/apps/services/echo-server
vm-pool/apps/services/esphome
vm-pool/apps/services/frigate
vm-pool/apps/services/gatus
vm-pool/apps/services/home-assistant
vm-pool/apps/services/homepage
vm-pool/apps/services/immich
vm-pool/apps/services/karakeep
vm-pool/apps/services/matter-server
vm-pool/apps/services/memos
vm-pool/apps/services/metube
vm-pool/apps/services/mosquitto
vm-pool/apps/services/open-archiver
vm-pool/apps/services/openclaw
vm-pool/apps/services/outline
vm-pool/apps/services/plex
vm-pool/apps/services/pocket-id
vm-pool/apps/services/sqlite-web
vm-pool/apps/services/traefik
vm-pool/apps/services/traefik-forward-auth
vm-pool/apps/services/trek
vm-pool/apps/services/trek-export
vm-pool/apps/services/tubesync
vm-pool/apps/services/unifi
vm-pool/apps/services/vector        # not provisioned yet (truenas-prep-app.sh after merge)
vm-pool/apps/services/victoria      # not provisioned yet (truenas-prep-app.sh after merge)
vm-pool/apps/services/vmagent       # not provisioned yet (truenas-prep-app.sh after merge)
vm-pool/apps/services/warehouse
vm-pool/apps/services/wmbusmeters
# ... one dataset per app
```

### Retained datasets — retired apps

Keep these existing datasets and their contents; they are not new-app setup
requirements. Do not recreate Custom Apps just because their dataset mount
directories remain.

```text
vm-pool/apps/services/bazarr
vm-pool/apps/services/lidarr
vm-pool/apps/services/prowlarr
vm-pool/apps/services/qbittorrent
vm-pool/apps/services/radarr
vm-pool/apps/services/sabnzbd
vm-pool/apps/services/sonarr
vm-pool/apps/services/spottarr
```

Also retain `archive-pool/content`, including all `media/` and `downloads/`
directories, and the active `vm-pool/apps/services/plex` dataset. Preserve
existing ownership and the [reserved accounts/groups](INFRASTRUCTURE.md#retained-arr-account-reservations).

## Documentation

| Page                                      | Description                                          |
| ----------------------------------------- | ---------------------------------------------------- |
| [Architecture](ARCHITECTURE.md)           | Compose patterns, container security, networking     |
| [Infrastructure](INFRASTRUCTURE.md)       | UID/GID allocation, storage, multi-server deployment |
| [Contributing](CONTRIBUTING.md)           | Renovate, commit conventions, release process        |
| [Database Upgrades](DATABASE-UPGRADES.md) | PostgreSQL major version upgrade procedures          |
| [Disaster Recovery](DISASTER-RECOVERY.md) | Full rebuild procedures for a fresh TrueNAS          |
| [Home Folders](HOME-FOLDERS.md)           | Native private SMB folders and persistent SSH homes  |
| [Troubleshooting](TROUBLESHOOTING.md)     | Docker, DNS, and permissions diagnostics             |
| [Retired Services](RETIRED-SERVICES.md)   | Log of retired services and last active state        |

## Development

This repo uses [go-task](https://taskfile.dev) as a task runner (managed by mise). List all
available commands:

```sh
task --list
```

Common workflows:

```sh
task test        # Run the BATS test suite (unit + integration)
task lint        # Run all linters
task format      # Auto-format all files
task ci:local    # Run the full CI pipeline locally
```

See [Contributing](CONTRIBUTING.md) for testing details, commit conventions, and the release process.
