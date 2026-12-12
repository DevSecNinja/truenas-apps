# Immich

Immich is a self-hosted photo and video management solution with mobile backup, facial recognition, and smart search.

## Why

Google Photos and iCloud lock your personal photos into proprietary ecosystems with opaque privacy policies. Immich provides the same mobile backup, facial recognition, and smart search experience — but entirely self-hosted. Your photos stay on your own storage, organised by year/month on the filesystem so they're accessible even without Immich running. Authentication uses [Pocket ID](pocket-id.md) as the OAuth provider, so sign-in is centrally managed with passkeys. The earlier Microsoft Entra ID integration is kept as a documented rollback path.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/immich/compose.yaml)

## Access

| URL                                   | Description                                                                           |
| ------------------------------------- | ------------------------------------------------------------------------------------- |
| `https://photos.${DOMAINNAME}`        | Web UI (Traefik forward-auth + Immich OAuth via Pocket ID)                            |
| `https://photos-mobile.${DOMAINNAME}` | Mobile app endpoint (no Traefik forward-auth — Immich handles its own authentication) |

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

- **`oauth`**: Pocket ID OIDC login (`issuerUrl` is `https://id.${DOMAINNAME}`) with credentials from
    `secret.sops.env`; `autoLaunch` skips the login page (use `/auth/login?autoLaunch=0` to see it);
    `autoRegister` is `true`, so any member of the Pocket ID `immich-users` group is created on first login;
    `signingAlgorithm` is `RS256` and `tokenEndpointAuthMethod` is `client_secret_post`;
    `mobileRedirectUri` points to `photos-mobile` so the OAuth callback relay bypasses forward-auth.
    `roleClaim` is omitted, admin access is managed in the Immich web UI
- **`passwordLogin`**: Disabled. Pocket ID OAuth is the only login method (see [Lockout recovery](#lockout-recovery))
- **`storageTemplate`**: Enabled with `{{y}}/{{MM}}/{{filename}}` — organizes originals by year/month
    on disk, keeping the raw file tree readable by any future tool without Immich running
- **`server.externalDomain`**: Set to `https://photos.${DOMAINNAME}` for correct share link generation

### Services

| Container                 | Role                                                                                                                                                      |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `immich-init`             | One-shot init: chowns all writable paths to `3106:3202` and substitutes config placeholders                                                               |
| `immich-server`           | Main API server and web UI                                                                                                                                |
| `immich-machine-learning` | Face recognition, CLIP embeddings, smart search                                                                                                           |
| `immich-server-proxy`     | Squid egress proxy for `immich-server`; allows HTTPS only to Microsoft Entra ID (rollback path; Pocket ID bypasses it via Traefik)                        |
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
!!! warning "OAuth login depends on the Pocket ID path"
    Pocket ID is the login method after the cutover. `immich-server` reaches `https://id.<DOMAINNAME>` directly through Traefik, not through `immich-server-proxy`: Traefik carries the network alias `id.<DOMAINNAME>` on `immich-ingress`, and `NO_PROXY` lists that host. The proxy denies private destinations, so routing the issuer through it would fail. If Traefik or Pocket ID is down, nobody can log in. The Entra hosts stay on the proxy allowlist only so the [rollback to Entra](#rollback-to-entra) keeps working.

#### Client Settings

| Container                 | Variable                    | Value                                                         |
| ------------------------- | --------------------------- | ------------------------------------------------------------- |
| `immich-server`           | `NODE_USE_ENV_PROXY`        | `1`                                                           |
| `immich-server`           | `HTTP_PROXY`, `HTTPS_PROXY` | `http://immich-server-proxy:3128`                             |
| `immich-server`           | `NO_PROXY`                  | `localhost,127.0.0.1,immich-machine-learning,id.<DOMAINNAME>` |
| `immich-machine-learning` | `HTTP_PROXY`, `HTTPS_PROXY` | `http://immich-ml-proxy:3128`                                 |
| `immich-machine-learning` | `NO_PROXY`                  | `localhost,127.0.0.1`                                         |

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

## Pocket ID OAuth Client

Create the client manually in the Pocket ID admin UI. Use one client per app. Never reuse the Entra
app registration or the Traefik Forward Auth client credentials. See the
[Pocket ID client pattern](pocket-id.md#immich-oidc-client) for the shared rules.

| Setting             | Value                                                                  |
| ------------------- | ---------------------------------------------------------------------- |
| Client name         | `Immich`                                                               |
| Client type         | Confidential, PKCE enabled                                             |
| Callback URL 1      | `https://photos.<DOMAINNAME>/auth/login`                               |
| Callback URL 2      | `https://photos.<DOMAINNAME>/user-settings`                            |
| Callback URL 3      | `https://photos-mobile.<DOMAINNAME>/api/oauth/mobile-redirect`         |
| Allowed User Groups | `immich-users` (create it and add only the intended users first)       |
| Scopes              | `openid email profile`                                                 |
| Credentials         | `IMMICH_POCKET_ID_CLIENT_ID` and `IMMICH_POCKET_ID_CLIENT_SECRET` only |

- Register the callbacks exactly as shown. Do not add `app.immich:///oauth-callback`: the mobile override
    relays the callback through `photos-mobile`.
- An empty Allowed User Groups list allows every Pocket ID user. Set the group before the first login.
- Before cutover, open `https://id.<DOMAINNAME>/.well-known/openid-configuration` and confirm it lists
    `RS256` under `id_token_signing_alg_values_supported` and `client_secret_post` under
    `token_endpoint_auth_methods_supported`. `config/immich.yaml` sets both explicitly.
- `immich-server` must be able to reach `https://id.<DOMAINNAME>` from inside its container. This uses
    Docker's default DNS, the same caveat as Traefik Forward Auth. See
    [Pocket ID](pocket-id.md#traefik-forward-auth-oidc-client).

## Migrating from Entra to Pocket ID

### How Immich Links Accounts

Immich supports **one** OAuth provider, so Entra and Pocket ID cannot both be offered in Immich
(the edge forward-auth still offers both). On OAuth login Immich does the following:

1. Looks up a user by `oauthId` equal to the token `sub`
2. If none matches, looks up a user by lowercased email
3. If that user already has a non-empty `oauthId`, login **fails** with `OAuth authentication failed`
4. If `oauthId` is empty, the new `sub` is stored, which links the account by email

Immich does not check `email_verified`. The Entra link must therefore be removed first: while logged
in via Entra, open **User Settings → OAuth → Unlink**, which sets `oauthId` to null. The user row,
assets, admin flag, quota, and storage label are unchanged, and existing sessions stay valid.

<!-- dprint-ignore -->
!!! warning "Email linking is an approved exception"
    This is the only place besides Outline where an account is linked by email alone. It is accepted
    for Immich because the per-app `immich-users` group limits who can sign in, the Pocket ID email
    verified flag is admin-controlled, and the sole intended user is verified before cutover. See
    [Pocket ID](pocket-id.md#optional-per-app-cutover-and-rollback).

### Risks

- **Lockout**: if the unlink is skipped, or Pocket ID is down, new logins fail. Existing sessions stay valid
- **Pilot dependency**: Pocket ID is still a pilot, and new Immich logins now depend on it
- **Email trust**: Immich ignores `email_verified`, so the `immich-users` group is mandatory

### Migration Runbook

Do not paste or print secret values, full `oauthId` values, or tokens at any step.

1. **Pre-flight**
    - Confirm a fresh `immich-db-backup` (the dccd backup freshness check passes)
    - Confirm the Pocket ID user email equals the Immich email (case-insensitive)
2. **Pocket ID and secrets**
    - Create the client and the `immich-users` group as described in [Pocket ID OAuth Client](#pocket-id-oauth-client)
    - Add `IMMICH_POCKET_ID_CLIENT_ID` and `IMMICH_POCKET_ID_CLIENT_SECRET` with `sops services/immich/secret.sops.env`
        **before** the config change deploys. `immich-init` fails closed if either key is missing
3. **Read-only check before.** Confirm the column names with `\d "user"` first:
    ```sh
    docker exec immich-db psql -U immich -d immich -c "SELECT email, \"isAdmin\", (\"oauthId\"<>'') AS linked, left(\"oauthId\",8) AS id_prefix, (\"password\"<>'') AS has_password FROM \"user\" WHERE \"deletedAt\" IS NULL;"
    docker exec immich-db psql -U immich -d immich -c 'SELECT count(*) FROM asset WHERE "deletedAt" IS NULL;'
    ```
    Note the asset count and the `isAdmin` and `has_password` values
4. **Unlink Entra.** While still logged in via Entra, use **User Settings → OAuth → Unlink**, then re-run the first query. Expect `linked = f`
5. **Deploy.** Merge the change, then run `dccd-app traefik immich`. Traefik must deploy first so it carries the `id.<DOMAINNAME>` alias on `immich-ingress` before Immich switches its issuer; `dccd-app immich` alone leaves the running Traefik without the alias and Pocket ID unreachable from `immich-server`. `immich-ingress` already exists, so Traefik can attach to it
6. **Verify.** Log in with **Login with Pocket ID** and expect:
    - The same user and the same `isAdmin` value
    - `linked = t` with a different `id_prefix`
    - The same asset count, and photos visible in the web UI
    - Mobile app: log out and back in, then test an upload
7. **Authorization test.** Confirm a Pocket ID user outside `immich-users` is denied

Once the migration is verified, `autoRegister` can optionally be set to `false` in `config/immich.yaml`.

### Rollback to Entra

1. While logged in via Pocket ID, use **User Settings → OAuth → Unlink**. Fallback only after a fresh backup:
    ```sh
    docker exec immich-db psql -U immich -d immich -c "UPDATE \"user\" SET \"oauthId\"='' WHERE email='<email>';"
    ```
2. Revert the config commit and redeploy with `dccd-app immich`
3. Log in via Entra. Immich links by email again

The old `IMMICH_OAUTH_*` secrets are kept in `secret.sops.env` as rollback material. The template no
longer references them, but the Entra app registration and its client secret must still be valid.

### Lockout Recovery

- **`OAuth authentication failed`** after cutover: the unlink was skipped. Unlink or clear `oauthId` (see rollback), then retry
- **Pocket ID unavailable and no valid session**: if `has_password` is `t` for the admin, temporarily set
    `passwordLogin.enabled` to `true` in `config/immich.yaml` and redeploy. If no password is set, use the
    SQL fallback above and revert the config

## Entra ID App Registration (Rollback / Legacy)

Immich no longer uses Entra by default. Follow these steps only to restore the rollback path or recreate
the registration after a rebuild. Create an App Registration in the [Azure Portal](https://portal.azure.com/) → **Microsoft Entra ID → App registrations → New registration**:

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

### App Roles (admin/user assignment)

Immich's `roleClaim` feature does not work with Entra ID: Entra emits app roles as a JSON
array (e.g. `["admin"]`), but Immich's claim validator requires a scalar string. The check
silently fails and the account is created as a regular user regardless of the assigned role.

Admin access is assigned in two ways instead:

- **First user**: The onboarding wizard (first boot) automatically creates an admin account
- **Subsequent admins**: Go to **Administration → Users → Edit user → toggle Admin** in the Immich web UI

No App Roles configuration in Entra is needed or useful.

## First-Run Setup

1. Create the Pocket ID client and `immich-users` group ([Pocket ID OAuth Client](#pocket-id-oauth-client)) and populate `secret.sops.env`
2. Deploy the stack and confirm `immich-init` exits cleanly (no unresolved placeholder errors in its logs) before `immich-server` starts
3. Navigate to `https://photos.<DOMAINNAME>` — you will be presented with an **onboarding wizard** asking
    for Admin Email, Password, and Name. This is Immich's hardcoded first-boot flow that fires when there
    are zero users in the database. It runs before `autoLaunch` applies and cannot be bypassed via config.
    - Enter your **real email address** (must match the `email` claim Pocket ID returns for your user)
    - Set any password — it will be immediately unusable for login since `passwordLogin: false` is set in `config/immich.yaml`
4. After completing the wizard, all subsequent visits will trigger the `autoLaunch` OAuth redirect to Pocket ID
5. Log in via OAuth — Immich links the OAuth identity to the admin account by matching the email claim
6. Verify hardware transcoding is working by uploading a test video and checking the Jobs page in the admin panel

For an existing Entra-linked instance, follow [Migrating from Entra to Pocket ID](#migrating-from-entra-to-pocket-id) instead.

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

| Variable                         | Purpose                                                                                          |
| -------------------------------- | ------------------------------------------------------------------------------------------------ |
| `DOMAINNAME`                     | Base domain for Traefik routing rules and config file substitution                               |
| `IMMICH_DB_PASSWORD`             | Postgres password for the `immich` user                                                          |
| `IMMICH_REDIS_PASSWORD`          | Valkey (Redis) password                                                                          |
| `DB_ENC_PASSPHRASE`              | Encryption passphrase for database backups                                                       |
| `NOTIFICATIONS_EMAIL_*`          | SMTP settings for backup job email alerts                                                        |
| `IMMICH_POCKET_ID_CLIENT_ID`     | Pocket ID `Immich` client ID. Required: `immich-init` fails closed if missing                    |
| `IMMICH_POCKET_ID_CLIENT_SECRET` | Pocket ID `Immich` client secret. Required: `immich-init` fails closed if missing                |
| `IMMICH_OAUTH_CLIENT_ID`         | Legacy Entra ID client ID, kept for rollback, not referenced by the config template              |
| `IMMICH_OAUTH_CLIENT_SECRET`     | Legacy Entra ID client secret, kept for rollback, not referenced by the config template          |
| `IMMICH_OAUTH_ISSUER_URL`        | Legacy Entra ID issuer (`https://login.microsoftonline.com/<TENANT_ID>/v2.0`), kept for rollback |
