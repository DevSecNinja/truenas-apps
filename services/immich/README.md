# Immich

Immich is a self-hosted photo and video management solution with mobile backup, facial recognition, and smart search.

## Why

Google Photos and iCloud lock your personal photos into proprietary ecosystems with opaque privacy policies. Immich provides the same mobile backup, facial recognition, and smart search experience — but entirely self-hosted. Your photos stay on your own storage, organised by year/month on the filesystem so they're accessible even without Immich running. The Microsoft Entra ID integration means authentication is centrally managed with your existing identity provider.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/immich/compose.yaml)

## Access

| URL                                   | Description                                                                     |
| ------------------------------------- | ------------------------------------------------------------------------------- |
| `https://photos.${DOMAINNAME}`        | Web UI (Traefik forward-auth + Immich OAuth)                                    |
| `https://photos-mobile.${DOMAINNAME}` | Mobile app (proxy header after gate deployment + Immich session authentication) |

### Mobile access gate

**Before merging the gate:** cron deploys `main`. The operator must use SOPS to add `IMMICH_MOBILE_PROXY_TOKEN` to `services/immich/secret.sops.env` and land the **encrypted change on `main` first**. Generate a high-entropy random token of at least 32 characters from `A-Za-z0-9._~+/=-`. The optional `IMMICH_MOBILE_PROXY_HEADER` defaults to `X-Immich-Proxy-Token`; overrides must match `^X-Immich-Proxy-[A-Za-z0-9][A-Za-z0-9-]*$` (case-sensitive prefix).

Keep the plaintext token out of Git, commands, logs, and URLs. At deploy time the SOPS-derived `.env` supplies both Compose (router labels) and `immich-init` (validation). Anyone who can read the Docker labels can read the token. [#1179](https://github.com/DevSecNinja/truenas-apps/issues/1179) tracks a label-free alternative.

With the gate deployed, an unset or blank token disables mobile app access only; the web UI and monitoring still work. A malformed token or header name instead blocks `immich-init` and can interrupt web access too. After merge, wait for cron or run `dccd-app immich` on the TrueNAS host to force a sync. No Traefik restart or new app setup is needed.

1. **Before selecting the server**, open **Settings → Advanced → Custom proxy headers** on the app's pre-login server screen. Enter the configured header name and the operator-supplied token, then [back out to save](https://github.com/immich-app/immich/blob/db355f79d910bbfc6378117ed10868493c97b922/mobile/lib/pages/common/headers_settings.page.dart#L83-L98). Select `https://photos-mobile.${DOMAINNAME}` and sign in. The native client applies headers globally, not per URL, so configured auxiliary endpoints also receive the token. Use only trusted endpoints and clear the header before changing servers.
2. **Verify the gate:** open `https://photos-mobile.${DOMAINNAME}/api/server/ping` in a browser without the header; expect a Traefik `404`. A wrong value also returns `404`. Only requests with the correct header reach the mobile API. Traefik strips that header but leaves the app's session credentials intact: a `401` from Immich on a protected request is an app authentication failure, not a gate rejection.
3. **Rotate:** the operator replaces the token using SOPS, lands the encrypted change on `main`, and syncs Immich. Update the header on every device and repeat the check; the old token no longer matches after deployment.
4. **After rollout and after each rotation**, check the installed app on each phone: load an uncached thumbnail, download a photo, and stream a video. Queue a new backup, lock the screen, and check from the web UI that the upload completes while the phone is locked. Disconnect and restore the phone's network, then confirm live updates resume.

In the v3.2.4 client, [discovery and ping](https://github.com/immich-app/immich/blob/db355f79d910bbfc6378117ed10868493c97b922/mobile/lib/services/api.service.dart#L115-L153) use the same client. [Android background uploads](https://github.com/immich-app/immich/blob/db355f79d910bbfc6378117ed10868493c97b922/mobile/lib/domain/services/background_worker.service.dart#L292-L320) reuse the foreground path; [iOS snapshots headers per queued task](https://github.com/immich-app/immich/blob/db355f79d910bbfc6378117ed10868493c97b922/mobile/lib/services/background_upload.service.dart#L351-L415), so requeue stale iOS uploads after rotation. Thumbnails and downloads explicitly use the headers, the [video player receives them](https://github.com/immich-app/immich/blob/db355f79d910bbfc6378117ed10868493c97b922/mobile/lib/presentation/widgets/asset_viewer/video_viewer.widget.dart#L162-L166), and WebSocket connections use the native client. The inspected v3.4.2 native client paths for startup, login, [server discovery](https://github.com/immich-app/immich/blob/b6b4b80df113656bfa4872cab31c7319e89438a9/mobile/lib/services/api.service.dart#L119-L159), uploads, and OAuth remain compatible with the gate. These are source findings, not verification on physical phones.

The external OAuth browser does **not** need the header. With `mobileOverrideEnabled: true`, keep `https://photos-mobile.${DOMAINNAME}/api/oauth/mobile-redirect` registered at the identity provider, not the `app.immich` URI. Only an exact `GET /api/oauth/mobile-redirect` on the mobile host takes this header-free route: Traefik (`noop@internal`) redirects to the fixed `app.immich:///oauth-callback` and preserves the query string. The browser hands the callback to the app; the request never reaches the Immich backend.

## Architecture

- **Images**: [immich-app/immich-server](https://github.com/immich-app/immich), [immich-app/immich-machine-learning](https://github.com/immich-app/immich), [immich-app/postgres](https://github.com/immich-app/immich) (custom Postgres with pgvecto.rs + vectorchord extensions), [valkey/valkey](https://github.com/valkey-io/valkey)
- **Hardware transcoding**: Intel QuickSink via `/dev/dri` — switch the `extends.service` entry in `compose.yaml` to match your GPU (cpu, nvenc, rkmpp, vaapi)
- **User/Group**: `3106:3202` (`svc-app-immich:private-photos`) — all writable paths are owned to this UID:GID by the init container on every deploy
- **Networks**: `immich-ingress` (Traefik-facing, internal), `immich-backend` (internal: server, ML, Redis, Postgres, exporter, backup), and one internal outbound network plus one egress bridge per proxy. See [Egress Controls](#egress-controls).

### Config File

Immich settings that would normally live in the admin UI are instead managed via a git-tracked
YAML config file (`config/immich.yaml`). This makes the configuration auditable, version-controlled,
and reproducible across rebuilds.

The config file uses `${VAR}` placeholders for secrets. The `immich-config-init` container runs
`config/envsubst.sh` at deploy time to substitute values from `secret.sops.env` and writes the
processed output to `data/immich.yaml`, which `immich-server` mounts read-only via `IMMICH_CONFIG_FILE`.

Key settings in `config/immich.yaml`:

- **`oauth`**: Microsoft Entra ID OIDC login — credentials from `secret.sops.env`; `autoLaunch` skips
    the login page; `roleClaim: roles` maps Entra App Roles to Immich admin/user at account creation;
    `mobileRedirectUri` points to the HTTPS callback on `photos-mobile` (see [Mobile access gate](#mobile-access-gate))
- **`passwordLogin`**: Disabled — Entra OAuth is the only login method
- **`storageTemplate`**: Enabled with `{{y}}/{{MM}}/{{filename}}` — organizes originals by year/month
    on disk, keeping the raw file tree readable by any future tool without Immich running
- **`server.externalDomain`**: Set to `https://photos.${DOMAINNAME}` for correct share link generation

### Services

| Container                 | Role                                                                                                                                                      |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `immich-init`             | One-shot init: chowns all writable paths to `3106:3202` and substitutes config placeholders                                                               |
| `immich-server`           | Main API server and web UI                                                                                                                                |
| `immich-machine-learning` | Face recognition, CLIP embeddings, smart search                                                                                                           |
| `immich-server-proxy`     | Squid egress proxy for `immich-server`; allows HTTPS only to Microsoft Entra ID                                                                           |
| `immich-ml-proxy`         | Squid egress proxy for `immich-machine-learning`; allows HTTPS only to model download hosts                                                               |
| `immich-redis`            | Valkey (Redis-compatible) — job queue cache, ephemeral only                                                                                               |
| `immich-db`               | Custom Postgres with pgvecto.rs and vectorchord vector extensions                                                                                         |
| `immich-db-backup`        | One-shot nightly backup sidecar (restarted by `dccd.sh`, then exits)                                                                                      |
| `immich-db-exporter`      | `postgres_exporter` sidecar — exposes Postgres metrics on `immich-backend:9187` for Alloy to scrape (reuses `IMMICH_DB_PASSWORD`; no host port published) |

### Init Container

`immich-init` runs once before the main services start and does two things in sequence:

1. **Chowns all writable paths** to `3106:3202` — recovers from any host-level permission reset on every deploy
2. **Runs `config/envsubst.sh`** — substitutes `${VAR}` placeholders in `config/immich.yaml` and writes the result to `data/immich.yaml`

`DAC_OVERRIDE` is required because the originals path is owned by `truenas_admin:truenas_admin 770` — UID 0 inside the container has no permissions to traverse it without this cap. It also allows overwriting the existing `data/immich.yaml` on redeployments.

`CHOWN` is required to transfer ownership to `3106:3202`.

The GID `3202` is hardcoded in the `command:` block because `env_file` values are injected into the container environment and do not feed into Docker Compose variable substitution for `user:` and `command:` fields.

### Database

The `immich-db` image is a custom Postgres build from the Immich project that bundles the `pgvecto.rs` and `vectorchord` extensions required for ML-powered search. Standard `pgautoupgrade` images do not include these extensions, so **automated Postgres major version upgrades are not used here**. See [Database Upgrades](../DATABASE-UPGRADES.md) and the [Immich database backup and restore docs](https://docs.immich.app/administration/backup-and-restore/) before performing any major version upgrade.

### Database Backup

`immich-db-backup` uses [tiredofit/db-backup](https://github.com/tiredofit/docker-db-backup) in `MODE=MANUAL` with `MANUAL_RUN_FOREVER=FALSE` — it runs one backup and exits cleanly. The nightly CD script (`dccd.sh`) restarts it each run. Backups are ZSTD-compressed, SHA1-checksummed, AES-encrypted with `DB_ENC_PASSPHRASE`, and retained for 48 hours.

### Egress Controls

As a defense-in-depth measure, `immich-server` and `immich-machine-learning` join only internal networks and have no direct route to the internet. Each reaches the internet through its own Squid sidecar, which permits HTTPS `CONNECT` on port 443 to an explicit host allowlist and denies everything else. The database, Redis, exporter, and backup containers stay on `immich-backend` only and are unaffected.

```mermaid
flowchart LR
    Traefik -->|immich-ingress| Server[immich-server]
    Server -->|immich-backend| ML[immich-machine-learning]
    Server -->|immich-server-outbound| SP[immich-server-proxy]
    SP -->|immich-server-egress| Entra[Microsoft Entra ID]
    ML -->|immich-ml-outbound| MP[immich-ml-proxy]
    MP -->|immich-ml-egress| Models[Hugging Face and ModelScope]
```

| Network                  | Internal | Members                                                                 |
| ------------------------ | -------- | ----------------------------------------------------------------------- |
| `immich-ingress`         | Yes      | `immich-server`, Traefik                                                |
| `immich-backend`         | Yes      | Server, ML, Redis, Postgres, exporter, backup, and Alloy (metrics only) |
| `immich-server-outbound` | Yes      | `immich-server`, `immich-server-proxy`                                  |
| `immich-server-egress`   | No       | `immich-server-proxy` only                                              |
| `immich-ml-outbound`     | Yes      | `immich-machine-learning`, `immich-ml-proxy`                            |
| `immich-ml-egress`       | No       | `immich-ml-proxy` only                                                  |

#### Allowlists

| Proxy                 | Allowed host                | Used for                                                                    |
| --------------------- | --------------------------- | --------------------------------------------------------------------------- |
| `immich-server-proxy` | `login.microsoftonline.com` | OIDC discovery, token exchange, JWKS                                        |
| `immich-server-proxy` | `graph.microsoft.com`       | OIDC userinfo and profile picture                                           |
| `immich-ml-proxy`     | `huggingface.co`            | CLIP and facial recognition models via `huggingface_hub`                    |
| `immich-ml-proxy`     | `.hf.co`                    | Hugging Face CDN hosts that model file downloads redirect to                |
| `immich-ml-proxy`     | `.modelscope.cn`            | RapidOCR models; `www.modelscope.cn` redirects to `cdn-lfs-*.modelscope.cn` |

A leading dot matches the domain and all of its subdomains. Both configs also deny private, loopback, link-local, and other special-use destinations, even for allowlisted names.

<!-- dprint-ignore -->
!!! warning "OAuth login depends on immich-server-proxy"
    Entra ID is the only login method. If `immich-server-proxy` is down or its allowlist is wrong, OAuth discovery and token exchange fail and nobody can log in. `immich-server` waits for a healthy proxy before starting.

#### Client Settings

| Container                 | Variable                    | Value                                         |
| ------------------------- | --------------------------- | --------------------------------------------- |
| `immich-server`           | `NODE_USE_ENV_PROXY`        | `1`                                           |
| `immich-server`           | `HTTP_PROXY`, `HTTPS_PROXY` | `http://immich-server-proxy:3128`             |
| `immich-server`           | `NO_PROXY`                  | `localhost,127.0.0.1,immich-machine-learning` |
| `immich-machine-learning` | `HTTP_PROXY`, `HTTPS_PROXY` | `http://immich-ml-proxy:3128`                 |
| `immich-machine-learning` | `NO_PROXY`                  | `localhost,127.0.0.1`                         |

`NODE_USE_ENV_PROXY=1` is required: the built-in `fetch` in Node 24 ignores the proxy variables without it. `immich-machine-learning` in `NO_PROXY` keeps server-to-ML requests direct over `immich-backend`.

Server features that would otherwise need general egress are covered as follows:

- **Version check**: `newVersionCheck.enabled` is `false` in `config/immich.yaml`; Renovate tracks new releases
- **SMTP notifications**: disabled in `config/immich.yaml`
- **Reverse geocoding**: uses data bundled in the image
- **Map tiles**: loaded by the browser, not the server

#### Proxy Hardening

Both proxies use the digest-pinned `docker.io/ubuntu/squid` image with the same runtime hardening as the Karakeep and changedetection.io browser proxies: user `65534:65534`, read-only root, `/tmp` tmpfs, `cap_drop: ALL`, `no-new-privileges`, 100 PIDs, and `${PROXY_MEM_LIMIT:-256m}`. The health check requires a `403` from a loopback-destination request, so it proves the deny policy is loaded rather than only that the port is open. Access logging and caching are disabled.

The proxies are deliberately per-service and not shared, so each allowlist stays minimal. Configs live in `config/squid/` (`server.conf`, `ml.conf`); because they sit under `./config`, the [config hash](../ARCHITECTURE.md#config-change-container-recreation) recreates the proxies on the next deploy after a change.

#### Adding an Allowed Host

1. Add the host to the `allowed_domains` ACL in `config/squid/server.conf` or `config/squid/ml.conf`
2. Update the expected `allowed_domains` line in `tests/immich/egress-policy.bats`
3. Run the static checks with `task test:file -- tests/immich/egress-policy.bats`
4. Deploy Immich; the config hash change recreates the affected proxy

#### Troubleshooting

`access_log` is disabled, so the proxies do not record denied requests. A denial surfaces in the client instead, as a `403` or tunnel connection error in `docker logs immich-machine-learning` or `docker logs immich-server`.

A model download failure most likely means the upstream moved files to a CDN host that is not on the allowlist. To identify the host, temporarily set `access_log stdio:/dev/stdout` in `config/squid/ml.conf`, redeploy, retry the download, and read `docker logs immich-ml-proxy`. Add the host as described in [Adding an Allowed Host](#adding-an-allowed-host), then restore `access_log none`. An OAuth login failure follows the same pattern with `immich-server-proxy` and `config/squid/server.conf`.

## Storage Layout

All Immich media is stored under a single bind-mount on archive-pool. Immich creates its subdirectory
layout (`library/`, `thumbs/`, `encoded-video/`, etc.) automatically within that tree.

| What              | Host Path                                 | Pool         | Backed up?                    |
| ----------------- | ----------------------------------------- | ------------ | ----------------------------- |
| All media         | `/mnt/archive-pool/private/photos/immich` | archive-pool | ✅ ZFS snapshots              |
| ML model cache    | `./data/model-cache`                      | vm-pool SSD  | ❌ Regeneratable              |
| Postgres database | `./data/db`                               | vm-pool SSD  | ✅ `immich-db-backup` sidecar |

Thumbnails and encoded video are regeneratable but stored on archive-pool alongside the originals.
This avoids cross-pool Docker nested bind mounts, which are unreliable on TrueNAS/ZFS due to mount
propagation constraints. The ML model cache and database are on vm-pool SSD as they are small,
frequently accessed, and never need snapshotting.

The `private-photos` group (GID 3202) on the originals path means any future tool (e.g. PhotoPrism)
can be granted read access by joining that group — no ownership restructuring needed.

## TrueNAS Host Setup

Perform these steps once on the TrueNAS host before first deploy:

1. Create a `private-photos` group (GID 3202) and add `truenas_admin` as an auxiliary member
2. Create a dedicated `svc-app-immich` user (UID 3106) with primary group `private-photos` (GID 3202)
3. Set Unix permissions on the parent private dataset (`/mnt/archive-pool/private`):
    - User: `truenas_admin`, Group: `truenas_admin`, mode `770` (no access for others)
    - No NFSv4 ACLs needed — subdirectory access is managed by init containers
4. Create the dataset `vm-pool/apps/services/immich` in TrueNAS

## Upgrade Notes

The `immich-db` image is a custom Postgres build that bundles `pgvecto.rs` and `vectorchord` extensions. Standard `pgautoupgrade` images do not include these extensions, so **automated Postgres major version upgrades are not supported**. Follow the [Immich database backup and restore docs](https://docs.immich.app/administration/backup-and-restore/) and [Database Upgrades](../DATABASE-UPGRADES.md) before performing any major version upgrade.

Immich application updates may include database migrations that run automatically on startup. Check the [Immich release notes](https://github.com/immich-app/immich/releases) before deploying major version bumps.

### Migrating to immich-ingress

The Traefik-facing network was the non-internal `immich-frontend` and is now the internal `immich-ingress`. The name deviates from the `<app>-frontend` convention because Docker cannot change an existing network to internal in place while Traefik, another Compose project, is attached to it; Compose would try to remove and recreate it and fail.

`dccd-all` deploys Immich (creating `immich-ingress`) before Traefik. Traefik cannot route to Immich during the short window until Traefik redeploys. After Traefik is redeployed, `immich-frontend` has no members left; remove the orphan:

```sh
sudo docker network rm immich-frontend
```

## Entra ID App Registration

Create an App Registration in the [Azure Portal](https://portal.azure.com/) → **Microsoft Entra ID → App registrations → New registration**:

1. **Name**: `Immich` (or any name you prefer)
2. **Supported account types**: Accounts in this organizational directory only (single tenant)
3. **Redirect URI**: leave blank for now — add them after creation (see below)
4. Click **Register**

After registration:

5. **Overview tab** — note the **Application (client) ID** and **Directory (tenant) ID**
6. **Authentication tab → Add a platform → Web**:
    - Redirect URI 1: `https://photos.YOURDOMAIN/auth/login`
    - Redirect URI 2: `https://photos.YOURDOMAIN/user-settings` (for manually linking OAuth in the web UI)
    - Redirect URI 3: `https://photos-mobile.${DOMAINNAME}/api/oauth/mobile-redirect` (mobile HTTPS callback; substitute your domain)
    - Click **Configure**

    > **Important**: All three URIs must be under the **Web** platform. Traefik redirects the mobile
    > callback to the app, but Immich still exchanges the code using its `client_secret`. Registering the HTTPS URI
    > under "Mobile and desktop applications" enables public client mode and causes Entra to reject
    > the `client_secret` with `AADSTS700025`.

7. **Authentication tab** — under **Advanced settings**, set **Allow public client flows** to **No**
8. **Certificates & secrets tab → New client secret**:
    - Description: `Immich`
    - Expiry: choose your preferred rotation period
    - Note the **Value** immediately — it is only shown once
9. Add all three values to `secret.sops.env`:
    ```sh
    sops services/immich/secret.sops.env
    ```
    Set:
    - `IMMICH_OAUTH_CLIENT_ID` — Application (client) ID from step 5
    - `IMMICH_OAUTH_CLIENT_SECRET` — Secret value from step 8
    - `IMMICH_OAUTH_ISSUER_URL` — `https://login.microsoftonline.com/TENANT_ID/v2.0` (substitute Directory (tenant) ID from step 5)

### App Roles (admin/user assignment)

Immich's `roleClaim` feature does not work with Entra ID: Entra emits app roles as a JSON
array (e.g. `["admin"]`), but Immich's claim validator requires a scalar string. The check
silently fails and the account is created as a regular user regardless of the assigned role.

Admin access is assigned in two ways instead:

- **First user**: The onboarding wizard (first boot) automatically creates an admin account
- **Subsequent admins**: Go to **Administration → Users → Edit user → toggle Admin** in the Immich web UI

No App Roles configuration in Entra is needed or useful.

## First-Run Setup

1. Complete the [Entra ID App Registration](#entra-id-app-registration) above and populate `secret.sops.env`
2. Deploy the stack and confirm `immich-init` exits cleanly (no unresolved placeholder errors in its logs) before `immich-server` starts
3. Navigate to `https://photos.<DOMAINNAME>` — you will be presented with an **onboarding wizard** asking
    for Admin Email, Password, and Name. This is Immich's hardcoded first-boot flow that fires when there
    are zero users in the database. It runs before `autoLaunch` applies and cannot be bypassed via config.
    - Enter your **real email address** (must match what Entra returns as the `email` claim in your OAuth token)
    - Set any password — it will be immediately unusable for login since `passwordLogin: false` is set in `config/immich.yaml`
4. After completing the wizard, all subsequent visits will trigger the `autoLaunch` OAuth redirect to Microsoft
5. Log in via OAuth — Immich links the OAuth identity to the admin account by matching the email claim
6. Verify hardware transcoding is working by uploading a test video and checking the Jobs page in the admin panel

## Volumes

| Container Path        | Host Path                                 | Mode | Purpose                                    |
| --------------------- | ----------------------------------------- | ---- | ------------------------------------------ |
| `/usr/src/app/upload` | `/mnt/archive-pool/private/photos/immich` | rw   | All media (library, thumbs, encoded video) |
| `/config/immich.yaml` | `./data/immich.yaml`                      | ro   | Processed config file (from envsubst)      |
| `/cache`              | `./data/model-cache`                      | rw   | ML model cache (vm-pool SSD)               |
| `/var/lib/postgresql` | `./data/db`                               | rw   | Postgres database                          |
| `/backup`             | `./backups/db-backup`                     | rw   | Nightly encrypted database backups         |

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time).
To add or change values, run `sops services/immich/secret.sops.env`.

| Variable                     | Purpose                                                                     |
| ---------------------------- | --------------------------------------------------------------------------- |
| `DOMAINNAME`                 | Base domain for Traefik routing rules and config file substitution          |
| `IMMICH_DB_PASSWORD`         | Postgres password for the `immich` user                                     |
| `IMMICH_MOBILE_PROXY_HEADER` | Optional mobile header name; defaults to `X-Immich-Proxy-Token`             |
| `IMMICH_MOBILE_PROXY_TOKEN`  | Shared mobile proxy token; see [Mobile access gate](#mobile-access-gate)    |
| `IMMICH_REDIS_PASSWORD`      | Valkey (Redis) password                                                     |
| `DB_ENC_PASSPHRASE`          | Encryption passphrase for database backups                                  |
| `NOTIFICATIONS_EMAIL_*`      | SMTP settings for backup job email alerts                                   |
| `IMMICH_OAUTH_CLIENT_ID`     | Entra ID app registration client ID                                         |
| `IMMICH_OAUTH_CLIENT_SECRET` | Entra ID app registration client secret                                     |
| `IMMICH_OAUTH_ISSUER_URL`    | Entra ID OIDC issuer — `https://login.microsoftonline.com/<TENANT_ID>/v2.0` |
