<div align="center">

<img src="assets/truenas-logo.png" alt="TrueNAS" width="300" />

### Home Lab Apps

_... managed with Docker Compose, SOPS, Renovate, and a sprinkle of GitOps_ 🤖

</div>

---

## 📖 Overview

This repo contains the Docker Compose stacks that run on my [TrueNAS](https://www.truenas.com/) home lab server. Each app lives under `services/` with its own `compose.yaml`, environment files, and SOPS-encrypted secrets. A cron-driven continuous deployment script pulls changes from this repo and redeploys apps automatically.

The setup follows [Techno Tim's guide on running Docker on TrueNAS like a pro](https://technotim.com/posts/truenas-docker-pro/) — huge thanks to him for the excellent walkthrough. Over the years I've run increasingly complex setups with Ansible and Kubernetes, but I've since settled on this simpler approach: Docker Compose on TrueNAS, straightforward CI/CD pipelines, and a handful of VMs that also pull their containers from this repo (see [`servers.yaml`](servers.yaml)).
With [GitHub Copilot](https://github.com/features/copilot) (Claude Opus & Sonnet 4.6) accelerating the migration, I was able to get everything across in just a few days. Hope you find something useful here!

---

## ✅ Benefits

- 🚀 **GitOps without Kubernetes** — Git-driven, automated deployments without the operational overhead of running a Kubernetes cluster — compose definitions stay in git, not buried in the TrueNAS UI.
- 🔐 **Secrets & automated updates** — SOPS + Age encrypts secrets at rest; Renovate automatically opens PRs for new image digests, keeping maintenance low.
- 💾 **TrueNAS-native storage** — Containers bind-mount ZFS datasets directly — no NFS in the data path, avoiding latency and corruption risks for stateful apps like databases. Each app gets its own dataset for independent snapshots and rollback.
- 🛡️ **3-2-1 backups** — ZFS snapshots, cross-pool replication, and encrypted off-site sync to Azure Blob Storage. See [docs/BACKUP.md](docs/BACKUP.md) for the full strategy.
- 🖥️ **Managed platform** — TrueNAS maintains the host OS and provides built-in container views, removing the need to manage the underlying system or add extra monitoring tooling.
- 🔧 **Flexibility** — Standard Docker Compose means the setup works with tools like Portainer or Dockge without significant rework.

---

## 🐳 Apps

| App                                                                                           | Purpose                                                                                                                                                            |
| --------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| [AdGuard Home](https://adguard.com/en/adguard-home/overview.html)                             | DNS filtering and ad blocking with Unbound resolver                                                                                                                |
| [AirTrail](services/airtrail/README.md)                                                       | Self-hosted flight log with a read-only TREK integration; **image gate cleared by an owner-accepted exception**                                                    |
| [Bitwarden Lite](https://bitwarden.com/help/install-and-deploy-lite/)                         | Self-hosted password manager (SQLite-backed, single container)                                                                                                     |
| [changedetection.io](https://changedetection.io/)                                             | Website change monitoring with browser fetching and notifications                                                                                                  |
| [Cloudflared](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/) | Cloudflare Tunnel agent for exposing services via edge network                                                                                                     |
| [Dawarich](https://dawarich.app/)                                                             | Self-hosted location history and GPS tracking                                                                                                                      |
| [Deploy verifier](services/deploy-verifier/README.md)                                         | Renovate agent's one-shot check of what DCCD last deployed: health, restarts, error counts and Gatus, as a local report; **implemented, first deployment pending** |
| [Dozzle](https://dozzle.dev/)                                                                 | Real-time container log viewer                                                                                                                                     |
| [Draw.io](https://www.drawio.com/)                                                            | Flowchart and diagram maker                                                                                                                                        |
| [Echo Server](https://github.com/mendhak/docker-http-https-echo)                              | HTTP echo server for testing Traefik routing                                                                                                                       |
| [ESPHome](https://esphome.io/)                                                                | ESP device management and firmware builder                                                                                                                         |
| [Excalidraw](https://excalidraw.com/)                                                         | Virtual whiteboard for hand-drawn diagrams                                                                                                                         |
| [Frigate](https://frigate.video/)                                                             | NVR with real-time AI object detection                                                                                                                             |
| [Gatus](https://gatus.io/)                                                                    | Uptime monitoring with alerting and a status page                                                                                                                  |
| [Home Assistant](https://www.home-assistant.io/)                                              | Open source home automation platform                                                                                                                               |
| [Homepage](https://gethomepage.dev/)                                                          | Customizable dashboard for home lab services                                                                                                                       |
| [Immich](https://immich.app/)                                                                 | Self-hosted photo and video management                                                                                                                             |
| [jwt-gate](services/jwt-gate/README.md)                                                       | Pocket ID access-token gate (ForwardAuth) for machine clients such as MCP                                                                                          |
| [Karakeep](https://karakeep.app/)                                                             | Bookmark manager for links, notes, images, and full-text search                                                                                                    |
| [Matter Server](https://github.com/home-assistant-libs/python-matter-server)                  | Matter/Thread smart home device bridge                                                                                                                             |
| [Memos](https://usememos.com/)                                                                | Private note-taking and knowledge service                                                                                                                          |
| [MeTube](https://github.com/alexta69/metube)                                                  | YouTube downloader via yt-dlp with a web UI                                                                                                                        |
| [Mosquitto](https://mosquitto.org/)                                                           | MQTT broker for IoT device communication                                                                                                                           |
| [Open Archiver](https://hub.docker.com/r/logiclabshq/open-archiver)                           | Encrypted email archive with search/OCR — **blocked candidate; adoption approval and reviewed activation required**                                                |
| [OpenClaw](https://github.com/openclaw/openclaw)                                              | Self-hosted personal AI assistant and gateway                                                                                                                      |
| [Outline](https://www.getoutline.com/)                                                        | Knowledge base and wiki with Azure AD authentication                                                                                                               |
| [Plex](https://www.plex.tv/)                                                                  | Media server with hardware transcoding                                                                                                                             |
| [Pocket ID](services/pocket-id/README.md)                                                     | Passkey OIDC provider alongside Entra for Forward Auth and native app sign-in                                                                                      |
| [SQLite Web](https://github.com/coleifer/sqlite-web)                                          | SQLite database browser for Home Assistant                                                                                                                         |
| [Traefik](https://traefik.io/)                                                                | Reverse proxy with automatic SSL via Cloudflare DNS                                                                                                                |
| [Traefik Forward Auth](https://github.com/ItalyPaleAle/traefik-forward-auth)                  | SSO authentication via Microsoft Entra ID or Pocket ID                                                                                                             |
| [TREK](services/trek/README.md)                                                               | Collaborative travel planner with native Pocket ID OIDC                                                                                                            |
| [TREK exporter](services/trek-export/README.md)                                               | Read-only export of every TREK trip to JSON, Markdown, GPX and ICS; **implemented, first deployment pending**                                                      |
| [TubeSync](https://github.com/meeb/tubesync)                                                  | YouTube channel and playlist synchronisation                                                                                                                       |
| [Unifi](https://ui.com/)                                                                      | Ubiquiti network controller with MongoDB backend                                                                                                                   |
| [Vector](services/vector/README.md)                                                           | Log collector shipping svlnas Docker container logs to the local VictoriaLogs                                                                                      |
| [Victoria](services/victoria/README.md)                                                       | Per-host VictoriaMetrics and VictoriaLogs store with read-only UIs                                                                                                 |
| [vmagent](services/vmagent/README.md)                                                         | Metrics collector (vmagent and node_exporter) writing svlnas metrics to the local VictoriaMetrics                                                                  |
| [Warehouse](services/warehouse/README.md)                                                     | Personal data warehouse on PostgreSQL 18; **TripIt, Untappd and certifications loaders; first deployment is pending**                                              |
| [wmbusmeters](https://github.com/wmbusmeters/wmbusmeters)                                     | Wireless M-Bus smart meter reader (water/gas/heat)                                                                                                                 |

---

Open Archiver is listed as a candidate, not a running service. Do not provision
its listed dataset or create its Custom App until the
[activation prerequisites](services/open-archiver/README.md#first-run-setup)
are complete, including image/runtime clearance, the approved image pin,
and the administrator-only Entra app-role assignment. Follow the existing
app-first sequence: `dccd-app open-archiver`, preparation, then Custom App
creation. Let the Custom App create its network before applying the reviewed,
tracked Traefik network entries and running the final `dccd-all`. Coordinate
scheduled redeploys to prevent Traefik from referencing a missing network.

AirTrail runs on svlnas. Its image gate is cleared by owner-approved
exceptions; see its
[adoption status](services/airtrail/README.md#adoption-status-2026-12-16).

The enrollment guard applies only to TrueNAS-mode dccd. Raw Compose and
generic/unscoped deployment outside TrueNAS mode can start this stack before
its Custom App exists; do not use those paths before the activation
prerequisites are complete.

[Pocket ID](services/pocket-id/README.md), introduced by
[PR #949](https://github.com/DevSecNinja/truenas-apps/pull/949), is the
production passkey identity provider on svlnas. [Traefik Forward Auth](services/pocket-id/README.md#traefik-forward-auth-oidc-client)
offers it next to Entra ID, and Dozzle, AirTrail, Dawarich and TREK sign in
with it natively. The [adoption review](services/pocket-id/README.md#current-adoption-review-2026-11-22)
records scoped app/init clearance and the backup-only exception requiring
review before **2026-12-21**, with no automatic renewal.
For a rebuild, follow the [fresh deployment runbook](services/pocket-id/README.md#fresh-deployment-runbook);
its [bootstrap decision](services/pocket-id/README.md#bootstrap-decision-2026-11-22)
accepts first-admin claim risk on a fresh instance. Keep independent recovery
of the original app key and backup passphrase.

The unused arr stack (Bazarr, Lidarr, Prowlarr, qBittorrent, Radarr, SABnzbd,
Sonarr, and Spottarr) was retired from the repository on **2026-10-25**.
**Plex stays active.** All datasets, media/download data, service accounts,
groups, and ownership IDs are retained for a possible restart. See
[Retired Services](docs/RETIRED-SERVICES.md#arr-stack-retirement)
for the operator handoff and restoration procedure; production teardown still
requires operator verification.

## TREK

[TREK](services/trek/README.md) ([#948](https://github.com/DevSecNinja/truenas-apps/issues/948))
is a travel planner that signs users in through a dedicated Pocket ID client.
TREK `5.3.0` runs on svlnas: it has no Compose profile, registry key `trek`
declares its account and dataset, and its DNS record and Traefik
`trek-frontend` attachment are in place. The adopted image had no fixable HIGH/CRITICAL findings in a
Trivy scan on 2026-12-12; see the
[adopted release review](services/trek/README.md#adopted-release-530-2026-12-12).
TREK sets `TREK_SERVICES: "off"` to avoid automatic enrollment in upstream
hosted map services; no community-sharing consent is granted.
TREK's separate [backup-only exception](services/trek/README.md#temporary-backup-risk-exception-2026-11-22)
expires **2026-12-22** with no automatic renewal. The owner must review it
by that date, and immediately because the app image changed to `5.3.0`.
Pocket's backup exception (**2026-12-21**) applies only to Pocket ID.

## Personal Home Folders

[Personal Home Folders](docs/HOME-FOLDERS.md) documents the approved native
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

---

## 🏗️ Setup

### 1. Create the dataset structure and clone the repo

Create a nested dataset hierarchy in the TrueNAS UI for granular snapshot and backup control:

```text
vm-pool/apps          # root — holds the git repo
vm-pool/apps/services      # parent for all app datasets
vm-pool/apps/services/adguard
vm-pool/apps/services/airtrail      # not provisioned yet (pending PR #1397)
vm-pool/apps/services/bitwarden
vm-pool/apps/services/changedetection
vm-pool/apps/services/dawarich
vm-pool/apps/services/deploy-verifier   # not provisioned yet (truenas-prep-app.sh after merge)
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

#### Retained datasets — retired apps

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
existing ownership and the [reserved accounts/groups](docs/INFRASTRUCTURE.md#retained-arr-account-reservations).

Then clone the repo into the root dataset:

```sh
git clone git@github.com:DevSecNinja/truenas-apps.git /mnt/vm-pool/apps
```

Because each app has its own child dataset, you can snapshot or replicate apps independently. The Compose definitions are checked into git; each app's persistent data lives in its dataset.

### 2. Add a new app

1. Create the dataset `vm-pool/apps/services/<app-name>` in the TrueNAS UI
2. Add a `services/<app-name>/compose.yaml` (and optional `compose.env` / `secret.sops.env`) to this repo

### 3. Add apps via TrueNAS Custom App (YAML)

Create a Custom App in the TrueNAS UI and use the `include` directive to point at each compose file. For example, for Traefik:

```yaml
include:
  - /mnt/vm-pool/apps/services/traefik/compose.yaml
services: {}
```

Repeat for each approved app under `services/`, respecting its service-specific
activation prerequisites.

---

## 🔐 Secrets

Secrets are encrypted with [SOPS](https://github.com/getsops/sops) and [Age](https://github.com/FiloSottile/age). Each app that needs secrets has a `secret.sops.env` file which is decrypted to `.env` at deploy time by the CD script.

```sh
# Encrypt
sops -e -i $(full-path)secret.sops.env

# Decrypt (manual)
sops -d $(full-path)secret.sops.env > .env
```

The Age private key is stored on the TrueNAS host and referenced via the `-k` flag in `dccd.sh`.

---

## 🔄 Continuous Deployment

The [dccd.sh](scripts/dccd.sh) script (based on [loganmarchione/dccd](https://github.com/loganmarchione/dccd)) handles GitOps-style CD:

1. Fetches the latest commit from `main`
2. Compares local and remote hashes
3. Pulls changes if they differ
4. Decrypts SOPS secrets with Age
5. Redeploys each TrueNAS app via `docker compose`
6. Removes images it built locally (`build:`) that no container uses any more, and prunes build cache unused for 7 days (see [Local Build Cleanup](docs/INFRASTRUCTURE.md#local-build-cleanup))

Run it as a TrueNAS cron job:

```sh
bash /mnt/vm-pool/apps/scripts/dccd.sh -d /mnt/vm-pool/apps -x shared -t -f -k /mnt/vm-pool/apps/age.key
```

### Multi-Server Deployment

Beyond TrueNAS, apps can be deployed to additional servers. Server-app mappings are defined in `servers.yaml`:

| Server   | Platform        | Apps                                                                               | Purpose                                  |
| -------- | --------------- | ---------------------------------------------------------------------------------- | ---------------------------------------- |
| svlnas   | TrueNAS         | TrueNAS Custom Apps (automatic discovery)                                          | Primary home lab (TrueNAS mode)          |
| svlazext | Azure VM Debian | AdGuard, Traefik, Traefik Forward Auth (Cloudflared paused — no tunneled services) | DNS filtering + Unbound and edge routing |

Each server runs its own `dccd.sh` cron job with the `-S <server>` flag:

```sh
# Example: Azure DNS server
bash /opt/apps/scripts/dccd.sh -d /opt/apps -S svlazext -k /opt/apps/age.key -x shared -f
```

See [docs/INFRASTRUCTURE.md](docs/INFRASTRUCTURE.md#multi-server-deployment) for full details on compose overrides, per-server Age keys, and Ansible integration.

---

## 🤖 Renovate

[Renovate](https://github.com/renovatebot/renovate) watches the repo for dependency updates — container image digests in compose files and the SOPS version in `dccd.sh`. When updates are found, a PR is automatically created.

---

## 📁 Structure

```sh
📁 truenas-apps
├── 📁 scripts        # CD script (dccd.sh)
└── 📁 services            # App stacks
    ├── 📁 echo-server
    ├── 📁 gatus
    ├── 📁 homepage
    ├── 📁 immich
    ├── 📁 plex
    ├── 📁 traefik
    └── 📁 shared     # Shared env files (TZ, PUID/PGID)
```

---

## 🛠️ Development

This repo uses [go-task](https://taskfile.dev) as a task runner (managed by mise). List all available commands:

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

See [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md) for testing details, commit conventions, and the release process.

---

## 🙏 Thank You

| Project                                                                                            | Role                                                                                                                  |
| -------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| [Age](https://github.com/FiloSottile/age)                                                          | Encryption key provider for SOPS                                                                                      |
| [DevSecNinja/home](https://web.archive.org/web/20250705181508/https://github.com/DevSecNinja/home) | My (former) personal home repo — source of many compose configurations built up over the years                        |
| [GitHub Copilot](https://github.com/features/copilot)                                              | AI coding assistant (Claude Sonnet & Opus models) — code may be AI-authored but is always reviewed and verified by me |
| [Home Operations](https://discord.gg/home-operations)                                              | Discord community                                                                                                     |
| [Let's Encrypt](https://letsencrypt.org/)                                                          | Free, automated SSL certificates                                                                                      |
| [LinuxServer.io](https://www.linuxserver.io/)                                                      | Docker socket proxy keeping Traefik secure                                                                            |
| [loganmarchione/dccd](https://github.com/loganmarchione/dccd)                                      | The CD script this setup is based on                                                                                  |
| [onedr0p/home-ops](https://github.com/onedr0p/home-ops)                                            | README inspiration & foundation for configs                                                                           |
| [SOPS](https://github.com/getsops/sops)                                                            | Secret encryption                                                                                                     |
| [Techno Tim](https://technotim.com/posts/truenas-docker-pro/)                                      | The guide this setup is built on                                                                                      |
| [TrueNAS](https://www.truenas.com/)                                                                | The platform powering this home lab                                                                                   |
