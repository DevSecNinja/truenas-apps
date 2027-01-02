# Immich

Immich is a self-hosted photo and video management solution with mobile backup, facial recognition, and smart search.

## Why

Google Photos and iCloud lock your personal photos into proprietary ecosystems with opaque privacy policies. Immich provides the same mobile backup, facial recognition, and smart search experience — but entirely self-hosted. Your photos stay on your own storage, organised by year/month on the filesystem so they're accessible even without Immich running. Sign-in goes through the self-hosted [Pocket ID](pocket-id.md) passkey provider, so authentication is centrally managed; the earlier Microsoft Entra ID registration stays as the [rollback path](#rollback-to-entra-id).

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/immich/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://photos.${DOMAINNAME}` | Web UI (Traefik forward-auth + Immich OAuth via Pocket ID) |
| `https://photos-mobile.${DOMAINNAME}` | Mobile app endpoint (no Traefik forward-auth — Immich handles its own authentication) |

TREK's Immich photo provider uses the internal-only router `immich-api-trek` on
Traefik's `internal-api` entrypoint (`:8446`, not published) at
`http://immich.internal-api:8446`. It allows a read-only path list, and every
request still needs the user's Immich API key. See
[TREK: Immich integration](trek.md#immich-integration) and
[Internal API gateway](../ARCHITECTURE.md#internal-api-gateway).

## Architecture

- **Images**: [immich-app/immich-server](https://github.com/immich-app/immich), [immich-app/immich-machine-learning](https://github.com/immich-app/immich), [immich-app/postgres](https://github.com/immich-app/immich) (custom Postgres with pgvecto.rs + vectorchord extensions), [valkey/valkey](https://github.com/valkey-io/valkey)
- **Hardware transcoding**: Intel QuickSink via `/dev/dri` — switch the `extends.service` entry in `compose.yaml` to match your GPU (cpu, nvenc, rkmpp, vaapi)
- **User/Group**: `3106:3202` (`svc-app-immich:private-photos`) — all writable paths are owned to this UID:GID by the init container on every deploy
- **Networks**: `immich-ingress` (Traefik-facing, internal), `immich-backend` (internal: server, ML, Redis, Postgres, exporter, backup, schema check), and one internal outbound network plus one egress bridge per proxy. See [Egress Controls](#egress-controls).

### Config File

Immich settings that would normally live in the admin UI are instead managed via a git-tracked
YAML config file (`config/immich.yaml`). This makes the configuration auditable, version-controlled,
and reproducible across rebuilds.

The config file uses `${VAR}` placeholders for secrets. The `immich-config-init` container runs
`config/envsubst.sh` at deploy time to substitute values from `secret.sops.env` and writes the
processed output to `data/immich.yaml`, which `immich-server` mounts read-only via `IMMICH_CONFIG_FILE`.

Key settings in `config/immich.yaml`:

- **`oauth`**: Pocket ID OIDC login (`issuerUrl: https://id.${DOMAINNAME}`) with credentials from `secret.sops.env`;
    `autoLaunch` skips the login page; `roleClaim: immich_role` re-evaluates the admin flag on every
    login when the identity provider sends that claim (see [Role Sync](#role-sync));
    `mobileRedirectUri` points to `photos-mobile` so the OAuth callback relay bypasses forward-auth
- **`passwordLogin`**: Disabled; Pocket ID OAuth is the only login method (see [Lockout Recovery](#lockout-recovery))
- **`storageTemplate`**: Enabled with `{{y}}/{{MM}}/{{filename}}` — organizes originals by year/month
    on disk, keeping the raw file tree readable by any future tool without Immich running
- **`integrityChecks`**: Missing file, untracked file, and checksum checks pinned to a nightly 04:00
    schedule (see [Integrity Checks](#integrity-checks))
- **`server.externalDomain`**: Set to `https://photos.${DOMAINNAME}` for correct share link generation

### Services

| Container | Role |
| - | - |
| `immich-init` | One-shot init: chowns all writable paths to `3106:3202` and substitutes config placeholders |
| `immich-server` | Main API server and web UI |
| `immich-schema-check` | Post-rollout database check: runs `immich-admin schema-check` once `immich-server` is healthy; fails the deploy on schema drift or pending migrations |
| `immich-machine-learning` | Face recognition, CLIP embeddings, smart search |
| `immich-server-proxy` | Squid egress proxy for `immich-server`; allows HTTPS only to Microsoft Entra ID, kept for the [Entra rollback](#rollback-to-entra-id) |
| `immich-ml-proxy` | Squid egress proxy for `immich-machine-learning`; allows HTTPS only to model download hosts |
| `immich-redis` | Valkey (Redis-compatible) — job queue cache, ephemeral only |
| `immich-db` | Custom Postgres with pgvecto.rs and vectorchord vector extensions |
| `immich-db-backup` | One-shot nightly backup sidecar (restarted by `dccd.sh`, then exits) |
| `immich-db-exporter` | `postgres_exporter` sidecar: exposes Postgres metrics on `immich-backend:9187` for vmagent to scrape as job `postgres_immich` (reuses `IMMICH_DB_PASSWORD`; no host port published) |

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

As a defense-in-depth measure, `immich-server` and `immich-machine-learning` join only internal networks and have no direct route to the internet. Each reaches the internet through its own Squid sidecar, which permits HTTPS `CONNECT` on port 443 to an explicit host allowlist and denies everything else. The database, Redis, exporter, backup, and schema check containers stay on `immich-backend` only and are unaffected.

```mermaid
flowchart LR
    Traefik -->|immich-ingress| Server[immich-server]
    Server -->|immich-backend| ML[immich-machine-learning]
    Server -->|immich-server-outbound| SP[immich-server-proxy]
    SP -->|immich-server-egress| Entra[Microsoft Entra ID, rollback]
    Server -->|immich-ingress| TraefikID[Traefik] --> PocketID[Pocket ID]
    ML -->|immich-ml-outbound| MP[immich-ml-proxy]
    MP -->|immich-ml-egress| Models[Hugging Face and ModelScope]
```

| Network | Internal | Members |
| - | - | - |
| `immich-ingress` | Yes | `immich-server`, Traefik |
| `immich-backend` | Yes | Server, ML, Redis, Postgres, exporter, backup, schema check, and vmagent (metrics only) |
| `immich-server-outbound` | Yes | `immich-server`, `immich-server-proxy` |
| `immich-server-egress` | No | `immich-server-proxy` only |
| `immich-ml-outbound` | Yes | `immich-machine-learning`, `immich-ml-proxy` |
| `immich-ml-egress` | No | `immich-ml-proxy` only |

#### Allowlists

| Proxy | Allowed host | Used for |
| - | - | - |
| `immich-server-proxy` | `login.microsoftonline.com` | Entra ID rollback: OIDC discovery, token exchange, JWKS |
| `immich-server-proxy` | `graph.microsoft.com` | Entra ID rollback: OIDC userinfo and profile picture |
| `immich-ml-proxy` | `huggingface.co` | CLIP and facial recognition models via `huggingface_hub` |
| `immich-ml-proxy` | `.hf.co` | Hugging Face CDN hosts that model file downloads redirect to |
| `immich-ml-proxy` | `.modelscope.cn` | RapidOCR models; `www.modelscope.cn` redirects to `cdn-lfs-*.modelscope.cn` |

A leading dot matches the domain and all of its subdomains. Both configs also deny private, loopback, link-local, and other special-use destinations, even for allowlisted names.

<!-- dprint-ignore -->
!!! warning "OAuth login depends on Traefik and Pocket ID"
    Pocket ID is the only login method. `immich-server` reaches `https://id.${DOMAINNAME}` directly through Traefik, not through `immich-server-proxy`: `extra_hosts` maps that name to Traefik's static `immich-ingress` address (see [Trusted Proxy](#trusted-proxy)) and `NO_PROXY` lists it, because the proxy denies private destinations. If Traefik or Pocket ID is down, nobody can start a new login; existing sessions stay valid. `immich-server` still waits for a healthy proxy before starting.

#### Client Settings

| Container | Variable | Value |
| - | - | - |
| `immich-server` | `NODE_USE_ENV_PROXY` | `1` |
| `immich-server` | `HTTP_PROXY`, `HTTPS_PROXY` | `http://immich-server-proxy:3128` |
| `immich-server` | `NO_PROXY` | `localhost,127.0.0.1,immich-machine-learning,id.${DOMAINNAME}` |
| `immich-machine-learning` | `HTTP_PROXY`, `HTTPS_PROXY` | `http://immich-ml-proxy:3128` |
| `immich-machine-learning` | `NO_PROXY` | `localhost,127.0.0.1` |

`NODE_USE_ENV_PROXY=1` is required: the built-in `fetch` in Node 24 ignores the proxy variables without it. `immich-machine-learning` in `NO_PROXY` keeps server-to-ML requests direct over `immich-backend`.

Server features that would otherwise need general egress are covered as follows:

- **Version check**: `newVersionCheck.enabled` is `false` in `config/immich.yaml`; Renovate tracks new releases
- **SMTP notifications**: disabled in `config/immich.yaml`
- **Reverse geocoding**: uses data bundled in the image
- **Map tiles**: loaded by the browser, not the server

#### Proxy Hardening

Both proxies use the digest-pinned `docker.io/ubuntu/squid` image with the same runtime hardening as the Karakeep and changedetection.io browser proxies: user `65534:65534`, read-only root, `/tmp` tmpfs, a `/var/spool/squid` tmpfs where Squid saves `netdb.state` hourly, `cap_drop: ALL`, `no-new-privileges`, 100 PIDs, and `${PROXY_MEM_LIMIT:-256m}`. The health check requires a `403` from a loopback-destination request, so it proves the deny policy is loaded rather than only that the port is open. Access logging and caching are disabled.

The proxies are deliberately per-service and not shared, so each allowlist stays minimal. Configs live in `config/squid/` (`server.conf`, `ml.conf`); because they sit under `./config`, the [config hash](../ARCHITECTURE.md#config-change-container-recreation) recreates the proxies on the next deploy after a change.

#### Adding an Allowed Host

1. Add the host to the `allowed_domains` ACL in `config/squid/server.conf` or `config/squid/ml.conf`, after the `-n` flag. `-n` makes Squid match only the requested hostname, so an IP-literal request can't pass through a reverse-DNS (PTR) name that claims an allowed host; `tests/repo/squid.bats` fails without it
2. Update the expected `allowed_domains` line in `tests/immich/egress-policy.bats`
3. Run the static checks with `task test:file -- tests/immich/egress-policy.bats`
4. Deploy Immich; the config hash change recreates the affected proxy

#### Troubleshooting

`access_log` is disabled, so the proxies do not record denied requests. A denial surfaces in the client instead, as a `403` or tunnel connection error in `docker logs immich-machine-learning` or `docker logs immich-server`.

A model download failure most likely means the upstream moved files to a CDN host that is not on the allowlist. To identify the host, temporarily set `access_log stdio:/dev/stdout` in `config/squid/ml.conf`, redeploy, retry the download, and read `docker logs immich-ml-proxy`. Add the host as described in [Adding an Allowed Host](#adding-an-allowed-host), then restore `access_log none`. An OAuth login failure after an [Entra ID rollback](#rollback-to-entra-id) follows the same pattern with `immich-server-proxy` and `config/squid/server.conf`; Pocket ID logins do not use the proxy.

### Security Headers

`immich-server` sets `IMMICH_HELMET_FILE=true`, which loads the `server/helmet.json` file bundled with each Immich release (see `IMMICH_HELMET_FILE` in the [Immich environment variables docs](https://docs.immich.app/install/environment-variables)). It provides a Content-Security-Policy maintained by the Immich project, plus helmet defaults such as `Cross-Origin-Opener-Policy`, `Cross-Origin-Resource-Policy`, and `X-Frame-Options: SAMEORIGIN`. The policy follows Immich upgrades without changes in this repository.

The Traefik middleware `middlewares-immich-secure-headers` (`services/traefik/config/rules/middlewares.yml`) no longer sets a Content-Security-Policy, because its permissive policy replaced the one Immich sends. Traefik still sets HSTS, `X-Content-Type-Options: nosniff`, the referrer policy, and the permissions policy. The permissions policy allows `geolocation=(self)` so the map's locate-me button (a MapLibre `GeolocateControl`) works on Immich's own origin (see [Permissions-Policy](../ARCHITECTURE.md#permissions-policy)).

The Immich policy allows the map styles and tiles at `tiles.immich.cloud`. Map tiles load in the browser, so this does not affect the server egress allowlist.

**Verify after a deploy.** Forward auth blocks a plain `curl -sI` of the page, so check in the browser instead:

1. Log in at `https://photos.${DOMAINNAME}` and open the devtools **Network** tab
2. Reload and select the document request; its `Content-Security-Policy` response header contains `tiles.immich.cloud`
3. Browse the timeline, the map, and a video, and confirm the **Console** shows no CSP violations

**Rollback.** Remove `IMMICH_HELMET_FILE=true` from `immich-server` in `compose.yaml`. The Traefik middleware then sends no CSP for Immich either. To restore the previous behavior completely, also re-add the previous `Content-Security-Policy` entry under `customResponseHeaders` in `middlewares-immich-secure-headers`.

### Trusted Proxy

`immich-server` trusts `X-Forwarded-For` only from Traefik. `immich-ingress` is pinned to `172.30.100.240/29` (dynamic range `172.30.100.240/30`), Traefik has the static `172.30.100.246` on it, and `IMMICH_TRUSTED_PROXIES` lists only that address. The former `172.16.0.0/12` trusted every Docker bridge, including the pinned `172.30.100.0/24` blocks. Keep the subnet, Traefik's `ipv4_address` and the setting in step; `tests/immich/egress-policy.bats` checks them.

## Storage Layout

All Immich media is stored under a single bind-mount on archive-pool. Immich creates its subdirectory
layout (`library/`, `thumbs/`, `encoded-video/`, etc.) automatically within that tree.

| What | Host Path | Pool | Backed up? |
| - | - | - | - |
| All media | `/mnt/archive-pool/private/photos/immich` | archive-pool | ✅ ZFS snapshots |
| ML model cache | `./data/model-cache` | vm-pool SSD | ❌ Regeneratable |
| Postgres database | `./data/db` | vm-pool SSD | ✅ `immich-db-backup` sidecar |

Thumbnails and encoded video are regeneratable but stored on archive-pool alongside the originals.
This avoids cross-pool Docker nested bind mounts, which are unreliable on TrueNAS/ZFS due to mount
propagation constraints. The ML model cache and database are on vm-pool SSD as they are small,
frequently accessed, and never need snapshotting.

The `private-photos` group (GID 3202) on the originals path means any future tool (e.g. PhotoPrism)
can be granted read access by joining that group — no ownership restructuring needed.

## Integrity Checks

Immich v3.0.0 added library integrity checks (see [System Integrity](https://docs.immich.app/administration/system-integrity)). `config/immich.yaml` pins their settings, and because the processed file is mounted read-only they cannot be changed in the admin UI.

- **`missingFiles`**: database entries whose file is missing on disk
- **`untrackedFiles`**: files on disk that Immich does not track
- **`checksumFiles`**: originals whose checksum no longer matches the one stored in the database. Each run stops after one hour (`timeLimit: 3600000`) and the next night continues, so the whole library (`percentageLimit: 1`) is covered over successive nights

All three are enabled and run at `0 04 * * *` with `job.integrityCheck.concurrency: 1`. The schedule moves Immich's 03:00 default to 04:00. The vm-pool to archive-pool replication runs hourly and its incrementals take seconds, so the checks don't need to avoid it.

Results appear in the integrity report under **Administration → Maintenance**. Immich does not send alerts for them, so review the report:

- After the first night following a deploy of these settings
- Monthly
- After any disk replacement, pool problem, or restore

Handling findings, following the Immich docs:

- **Untracked files**: usually leftover thumbnails or encoded videos. Run the "missing" thumbnail and transcode jobs first; leftover thumbnails and encoded videos still reported afterwards are usually safe to delete. Investigate any other untracked file before removing it
- **Missing files and checksum mismatches**: investigate case by case, as they can point to a storage problem. Never edit or delete files in the library on disk directly. For an original that was edited on disk, the supported fix is to delete the asset in Immich and upload it again

These checks complement the monthly [ZFS scrub](../BACKUP.md#zfs-scrub-tasks). A scrub verifies and repairs pool blocks; the integrity checks compare Immich's own file checksums against its database, which also catches files that were changed, replaced, or removed through the filesystem.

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

Immich application updates may include database migrations that run automatically on startup. Check the [Immich release notes](https://github.com/immich-app/immich/releases) before deploying major version bumps. After every rollout, [`immich-schema-check`](#schema-check) confirms that the migrations completed and that the schema matches the release.

### Schema Check

`immich-schema-check` uses the same digest-pinned `immich-server` image and runs `config/schema-check.sh`, a wrapper around `immich-admin schema-check` (added in Immich 3.x, see [Server Commands](https://docs.immich.app/administration/server-commands)).

- **Trigger**: starts after `immich-server` is healthy, so the startup migrations have already run. The `depends_on` condition uses `restart: true`, which re-runs the check whenever `immich-server` is recreated, including every image upgrade
- **Pass**: `immich-admin schema-check` always exits 0, so the wrapper requires the lines `Migrations are up to date` and `No schema drift detected` verbatim. It then writes `/tmp/immich-schema-check.ok`, which the health check tests, and stays up idle (`sleep infinity` under `init: true`)
- **Fail**: anything else (pending or deleted migrations, schema drift, a database error) makes the wrapper exit 1. `docker compose up --wait` reports the Immich deploy as failed, `dccd.sh` logs the error, and the container stays in `Exited (1)`. The next Immich deploy, or `sudo docker start immich-schema-check` after a fix, runs the check again
- **Hardening**: user `65534:65534`, read-only root, `/tmp` tmpfs, `cap_drop: ALL`, `no-new-privileges`, `immich-backend` only, `${SCHEMA_CHECK_MEM_LIMIT:-512m}`, and 100 PIDs. It needs the database and Redis settings because the CLI also opens a BullMQ connection
- **Tests**: `tests/immich/schema-check.bats` covers the wrapper logic and `tests/immich/security-config.bats` the compose wiring

The check was exercised on a disposable v3.2.4 stack: a clean database passed, a dropped index was reported as drift and failed, and a wrong database password failed.

Read the result, or run the check by hand:

```sh
sudo docker logs immich-schema-check
sudo docker exec immich-server immich-admin schema-check
```

If the check fails:

1. Read the report in `sudo docker logs immich-schema-check`
2. Look for failed migrations in `sudo docker logs immich-server` and recall any recent manual database changes
3. Read [Schema drift](https://docs.immich.app/errors#schema-drift) in the Immich docs. Do not run the SQL from the report without understanding what it changes
4. If the schema cannot be repaired safely, restore the encrypted database backup as described in [Restore a Database Dump](../BACKUP.md#restore-a-database-dump)

### Migrating to immich-ingress

The Traefik-facing network was the non-internal `immich-frontend` and is now the internal `immich-ingress`. The name deviates from the `<app>-frontend` convention because Docker cannot change an existing network to internal in place while Traefik, another Compose project, is attached to it; Compose would try to remove and recreate it and fail.

`dccd-all` deploys Immich (creating `immich-ingress`) before Traefik. Traefik cannot route to Immich during the short window until Traefik redeploys. After Traefik is redeployed, `immich-frontend` has no members left; remove the orphan:

```sh
sudo docker network rm immich-frontend
```

## Pocket ID Sign-In

Immich supports one OAuth provider, and that provider is now
[Pocket ID](pocket-id.md). Traefik Forward Auth stays the outer gate on
`photos.${DOMAINNAME}`; `photos-mobile.${DOMAINNAME}` keeps relying on Immich's
own login. Facts below were checked against the upstream source at tag
`v3.4.3`, the pinned image version (`server/src/services/auth.service.ts`,
`web/src/routes/auth/login/+page.svelte`).

### How Account Linking Works

On every OAuth login, Immich:

1. Looks up the account whose `oauthId` equals the token `sub`
2. Otherwise looks up the account with the same email. If that account already
    has an `oauthId` (for example its Entra ID link), the login fails with
    `OAuth authentication failed`; if not, Immich stores the new `sub` on it
3. Otherwise creates a new account (`autoRegister: true`)

Immich ignores `email_verified`. **User Settings → OAuth → Link to OAuth** is
the explicit alternative: it stores the Pocket ID `sub` on the signed-in
account, whatever the email, and refuses a `sub` that is already linked to
another account.

This deployment relies on the explicit link. Every existing account with an
Entra ID link keeps its `oauthId` until its owner, while signed in, clicks
**Unlink OAuth** and then **Link to OAuth**. Until then the email fallback in
step 2 cannot take the account, because the stored Entra link makes the login
fail instead. An account that never signed in through Entra has no `oauthId`
and links by email on its first Pocket ID login, so compare its email before
adding the user to a Pocket ID group. The per-app Pocket ID groups limit who
can reach Immich's callback at all.

### Logout

Immich sends the user to Pocket ID's end-session endpoint with the stored
`id_token_hint` but without `post_logout_redirect_uri`. Pocket ID then ends its
session for this client and redirects to the client's first Logout Callback
URL. That URL carries `?autoLaunch=0`, so Immich shows its login page instead of
starting a new Pocket ID login right away. The Forward Auth session is separate
and stays.

### Owner Setup

1. In Pocket ID (`https://id.${DOMAINNAME}`), open **Administration → Clients →
    Add client** and set:

    - Name: `Immich`
    - **Callback URLs**, all three exactly:
        - `https://photos.${DOMAINNAME}/auth/login`
        - `https://photos.${DOMAINNAME}/user-settings` (used by **Link to OAuth**)
        - `https://photos-mobile.${DOMAINNAME}/api/oauth/mobile-redirect`
            (mobile app relay; do not add `app.immich:///oauth-callback`)
    - **Logout Callback URLs**:
        `https://photos.${DOMAINNAME}/auth/login?autoLaunch=0`
    - **PKCE**: on (Immich always sends S256)
    - **Public Client**: off
    - **Logo**, **Light** slot (shown on the light theme): paste
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/immich.svg` into
        **Search icons or paste an image URL** and choose **Use as light
        logo**.
    - **Logo**, **Dark** slot (shown on the dark theme): paste the same
        `https://cdn.jsdelivr.net/gh/selfhst/icons/svg/immich.svg` and choose
        **Use as dark logo**. The official multicolour pinwheel reads on both
        themes and is what the Homepage tile uses (`sh-immich`); the white
        `immich-light.svg` would drop the brand colours.

    If a URL is rejected, use
    `https://cdn.jsdelivr.net/gh/selfhst/icons/png/immich.png` instead.

    Create the client and copy the Client ID and Client secret. Pocket ID shows
    the secret only once. Set **Client Launch URL** to
    `https://photos.${DOMAINNAME}` and save.
2. Create the group `immich-users` if it does not exist yet, then follow
    [Cutover Steps](#cutover-steps) 1 to 4: `immich-admins`
    (`immich_role` = `admin`, with your own account) and `immich-users`
    (`immich_role` = `user`). On the client's **Access** tab,
    under **Allowed User Groups**, tick only these two groups (not
    **All users**) and save.
3. For every Pocket ID user who will use Immich, compare the Pocket ID email
    with the Immich account email (**Administration → Users** in Immich), then
    in Pocket ID open **Administration → Users**, select the user, click
    **Mark as verified** (newer Pocket ID releases show an **Email address is
    verified** checkbox instead), and click **Save**. Immich does not read the
    flag, but other Pocket ID clients do. Do not turn on **Emails verified by
    default**.
4. Open `https://id.${DOMAINNAME}/.well-known/openid-configuration` and confirm
    that `id_token_signing_alg_values_supported` lists `RS256` and
    `token_endpoint_auth_methods_supported` lists `client_secret_post`, which
    `config/immich.yaml` sets.
5. Before merging, store both values from the repository root on the
    workstation:

    ```powershell
    mise install sops
    Invoke-SopsOp -File services/immich/secret.sops.env -Variable IMMICH_POCKET_ID_CLIENT_ID,IMMICH_POCKET_ID_CLIENT_SECRET
    ```

    The command opens the file in the editor with both keys added as empty
    lines; fill them in and close the editor. It writes the values
    SOPS-encrypted to `secret.sops.env`. Commit the re-encrypted file to the PR
    branch. `immich-init` fails closed, and Immich does not start, if either
    value is missing. Merge only with, or after, the
    [Trusted Proxy](#trusted-proxy) change: Immich reaches Pocket ID through
    Traefik's static `immich-ingress` address.
6. Before deploying, make sure you are signed in to Immich in the browser you
    will use for step 8, and ask every other existing user to stay signed in
    too. Do not sign out: that session is how each account gets linked. Anyone
    without a session uses [Lockout Recovery](#lockout-recovery).
7. After merging, and after the Trusted Proxy network recreation, deploy on
    svlnas with `dccd-app immich`.
8. In the signed-in browser, open **User Settings → OAuth**, click
    **Unlink OAuth** (removes the Entra ID link), then **Link to OAuth**, and complete
    the Pocket ID login. You return to User Settings with the account linked.
    Every other existing user does the same from their own signed-in session.
9. Verify:

    - Sign out: Pocket ID ends its session and returns you to Immich's login
        page.
    - Click **Login with Pocket ID**: you land in the same account with your
        photos, and **Administration** is visible.
    - Mobile app: sign out and back in, then upload a test photo.
    - A Pocket ID user outside both groups is refused by Pocket ID.

### Rollback to Entra ID

1. Ask every user to stay signed in, then revert the Immich change
    (`config/immich.yaml` `oauth` block and the `immich-server` `NO_PROXY` and
    `extra_hosts` entries) and redeploy with `dccd-app immich`. The
    `IMMICH_OAUTH_*` secrets and the Entra registration must still be valid.
2. Each user, while signed in, clicks **Unlink OAuth** and then
    **Link to OAuth**, which now links their Entra ID account. Users without a
    session use [Lockout Recovery](#lockout-recovery) with Entra ID in place of
    Pocket ID.

### Lockout Recovery

- **`OAuth authentication failed` after the switch:** the account still holds
    its Entra ID link and its owner has no session to relink from. This is the
    one owner-checked email link: compare the Pocket ID and Immich emails,
    confirm the table and column, take a fresh backup, and clear the link for
    that one account only if the backup succeeded. `docker start -a` waits for
    the backup and returns its exit code, so a failed backup stops the update.
    Then log in with Pocket ID, which links the account by email:

    ```sh
    sudo docker exec immich-db psql -U immich -d immich -c '\d "user"'
    sudo docker start -a immich-db-backup &&
        sudo docker exec immich-db psql -U immich -d immich -c "UPDATE \"user\" SET \"oauthId\" = NULL WHERE lower(email) = lower('you@example.com');"
    ```

- **Pocket ID down with no valid session:** set `passwordLogin.enabled` to
    `true` in `config/immich.yaml`, redeploy, open
    `https://photos.${DOMAINNAME}/auth/login?autoLaunch=0`, and sign in with the
    account password. If the admin account has no usable
    password, run `sudo docker exec -it immich-server immich-admin reset-admin-password`.
    Revert the setting once Pocket ID works again.

## Entra ID App Registration

Immich no longer signs in through Entra ID. Keep this registration and its
`IMMICH_OAUTH_*` secrets valid only for the
[rollback to Entra ID](#rollback-to-entra-id), or recreate it with these steps
after a rebuild.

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
    - Redirect URI 3: `https://photos-mobile.YOURDOMAIN/api/oauth/mobile-redirect` (OAuth callback relay for the mobile app)
    - Click **Configure**

    > **Important**: All three URIs must be under the **Web** platform. The mobile relay is a
    > server-side endpoint — Immich exchanges the code using its `client_secret`. Registering it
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

## Role Sync

`config/immich.yaml` sets `oauth.roleClaim: immich_role`, which is also Immich's default. Since Immich v3.1.0 ([immich-app/immich#29991](https://github.com/immich-app/immich/pull/29991)), Immich re-evaluates this claim on every OAuth login and accepts a string or an array:

| `immich_role` claim | Existing account | New account |
| - | - | - |
| Includes `admin` | Admin | Admin |
| Includes `user`, not `admin` | Regular user | Regular user |
| Missing or any other value | Unchanged | Regular user |

A missing claim therefore changes nothing, and a new account is never an admin unless the identity provider sends `admin`. Immich requests the `profile` scope (`openid email profile`), which Pocket ID requires before it adds custom claims to the token.

Browser access still passes Traefik Forward Auth before Immich's own OIDC login. Role sync only controls the admin flag inside Immich.

### Current State

Immich logs in through Pocket ID, so role sync is active for every account
whose token carries `immich_role`. Admin access follows the Pocket ID groups
below; a manual admin toggle in the Immich UI lasts only until that user's next
login.

### Pocket ID Group Design

Pocket ID v2.19.3 can set custom claims on users and on groups. Values that parse as JSON are emitted as JSON, others as strings, and group claims are only emitted with the `profile` scope. When a user belongs to several groups that define the same claim key, a user-level claim wins; otherwise Pocket ID picks one group's value in no guaranteed order.

The design uses two disjoint groups:

| Pocket ID group | Custom claim | Immich role |
| - | - | - |
| `immich-admins` | `immich_role` = `admin` | Admin |
| `immich-users` | `immich_role` = `user` | Regular user |

- Add both groups to the Allowed User Groups of the `Immich` OIDC client
- Put each person in exactly one of the two groups
- Do not set a user-level `immich_role` claim

This gives the following properties:

- Only members of `immich-admins` can ever receive admin
- Moving someone from `immich-admins` to `immich-users` demotes them at their next login
- Someone in neither group cannot sign in
- Someone accidentally in both groups may get a different role on each login, but nobody outside `immich-admins` is granted admin
- A manual admin toggle in the Immich UI is overwritten at the next login for anyone whose token carries the claim

### Cutover Steps

Steps 1 to 4 are part of [Owner Setup](#owner-setup) step 2 and must be
complete before the first Pocket ID login:

1. In Pocket ID, create the group `immich-admins`
2. Add your own account to `immich-admins` and remove it from `immich-users`
3. Add the custom claim `immich_role` = `user` to `immich-users` and `immich_role` = `admin` to `immich-admins`
4. Add `immich-admins` to the Allowed User Groups of the `Immich` OIDC client
5. Log in to Immich and confirm **Administration** is visible
6. Log in as a test non-admin user and confirm **Administration** is not visible

<!-- dprint-ignore -->
!!! warning "Do not leave the only admin in immich-users"
    Password login is disabled, so OAuth is the only way in. If the only admin account is in `immich-users`, its next login demotes it and nobody can reach Administration. Finish steps 1 to 4 before that account logs in through Pocket ID.

### Recovering Admin Access

1. Fix the group membership in Pocket ID first: the account belongs in `immich-admins` only
2. Log in to Immich again; the claim restores admin

If that is not enough, grant admin from the host. The command prompts for the account email:

```sh
sudo docker exec -it immich-server immich-admin grant-admin
```

The next login re-applies the claim, so this only lasts if the group membership was fixed first.

## First-Run Setup

1. Create the Pocket ID client, groups and claims with [Owner Setup](#owner-setup) steps 1 to 5 and populate `secret.sops.env`
2. Deploy the stack and confirm `immich-init` exits cleanly (no unresolved placeholder errors in its logs) before `immich-server` starts
3. Navigate to `https://photos.<DOMAINNAME>` — you will be presented with an **onboarding wizard** asking
    for Admin Email, Password, and Name. This is Immich's hardcoded first-boot flow that fires when there
    are zero users in the database. It runs before `autoLaunch` applies and cannot be bypassed via config.
    - Enter your **real email address** (must match the `email` claim Pocket ID sends for your user)
    - Set any password — it will be immediately unusable for login since `passwordLogin: false` is set in `config/immich.yaml`
4. After completing the wizard, all subsequent visits will trigger the `autoLaunch` OAuth redirect to Pocket ID
5. Log in via OAuth — Immich links the OAuth identity to the admin account by matching the email claim, because the new account has no `oauthId` yet
6. Verify hardware transcoding is working by uploading a test video and checking the Jobs page in the admin panel

## Volumes

| Container Path | Host Path | Mode | Purpose |
| - | - | - | - |
| `/usr/src/app/upload` | `/mnt/archive-pool/private/photos/immich` | rw | All media (library, thumbs, encoded video) |
| `/config/immich.yaml` | `./data/immich.yaml` | ro | Processed config file (from envsubst) |
| `/cache` | `./data/model-cache` | rw | ML model cache (vm-pool SSD) |
| `/var/lib/postgresql` | `./data/db` | rw | Postgres database |
| `/backup` | `./backups/db-backup` | rw | Nightly encrypted database backups |

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time).
To add or change values, run `sops services/immich/secret.sops.env`.

| Variable | Purpose |
| - | - |
| `DOMAINNAME` | Base domain for Traefik routing rules and config file substitution |
| `IMMICH_DB_PASSWORD` | Postgres password for the `immich` user |
| `IMMICH_REDIS_PASSWORD` | Valkey (Redis) password |
| `DB_ENC_PASSPHRASE` | Encryption passphrase for database backups |
| `NOTIFICATIONS_EMAIL_*` | SMTP settings for backup job email alerts |
| `IMMICH_POCKET_ID_CLIENT_ID` | Pocket ID `Immich` client ID; `immich-init` fails closed if it is missing |
| `IMMICH_POCKET_ID_CLIENT_SECRET` | Pocket ID `Immich` client secret; `immich-init` fails closed if it is missing |
| `IMMICH_OAUTH_CLIENT_ID` | Entra ID app registration client ID, kept for the [rollback](#rollback-to-entra-id) |
| `IMMICH_OAUTH_CLIENT_SECRET` | Entra ID app registration client secret, kept for the rollback |
| `IMMICH_OAUTH_ISSUER_URL` | Entra ID OIDC issuer (`https://login.microsoftonline.com/<TENANT_ID>/v2.0`), kept for the rollback |
