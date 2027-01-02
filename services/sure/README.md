# Sure

[Sure](https://github.com/we-promise/sure) is a self-hosted personal finance
and budgeting app, the community fork of Maybe Finance. It tracks accounts,
transactions, budgets and net worth. This stack is layers 1 and 2 of
[#1845](https://github.com/DevSecNinja/truenas-apps/issues/1845): the app,
its worker, Redis, PostgreSQL and an encrypted database backup on svlnas, with
native Pocket ID sign-in behind Forward Auth.

<!-- dprint-ignore -->
!!! warning "Real financial data only after the first backup"
    Put real financial data in Sure only after `sure-db-backup` has completed
    successfully once on the host. See [Database Backup](#database-backup).

## Why

- Keep personal finance and budgeting data on TrueNAS instead of a hosted
    service.
- Replaces the dropped Firefly III plan
    ([#1365](https://github.com/DevSecNinja/truenas-apps/issues/1365)).
- Sure's API keys can be scoped read-only, which the planned OpenClaw
    integration (#1845 layer 3) needs.

## Compose Files

- `services/sure/compose.yaml`:
    init, web, worker, Redis, database upgrade, database and database backup.
- `services/sure/secret.sops.env`:
    encrypted secrets.
- `services/traefik/compose.yaml`: joins the external `sure-frontend` network
    with alias `id.${DOMAINNAME}`.
- `services/adguard/config/unbound/conf.d/a-records.conf`:
    `sure.${DOMAINNAME}` A record to `${IP_SVLNAS}`.
- `truenas-apps.json`: registry key `sure` (account `svc-app-sure`,
    `admin_group_member: false`).

## Access

| Route | Entrypoint | Authentication | Purpose |
| - | - | - | - |
| `https://sure.${DOMAINNAME}` (`sure-rtr`) | `https` | `chain-auth@file` (Forward Auth), then Pocket ID OIDC | Web UI and every other path, including `/api/v1` |
| `/auth/openid_connect/callback` on `sure.${DOMAINNAME}` (`sure-auth-rtr`) | `https` | `chain-auth@file`; access logs off | Pocket ID callback; the query string carries the authorization code and state |
| `GET /up` on `sure.${DOMAINNAME}` (`sure-monitor`) | `monitoring` (`:8444`, not published) | `chain-no-auth@file`, exact path and method | Gatus |

Rails host authorization (`ALLOWED_HOSTS=sure.${DOMAINNAME}`) answers `403`
to any other `Host` header. `/up` is exempt upstream, so the container
health check on `127.0.0.1` keeps working. Traefik terminates TLS and sets
`X-Forwarded-Proto: https`; `RAILS_ASSUME_SSL=true` keeps cookies secure and
`RAILS_FORCE_SSL=false` avoids a second redirect and HSTS layer.

- **Gatus**: `GET /up` with `Host: sure.${DOMAINNAME}` through the monitoring
    entrypoint; conditions `[STATUS] == 200` and `[RESPONSE_TIME] < 2000`;
    email and custom alerts.
- **Homepage**: group **Productivity**, name **Sure**, icon `sure.svg`
    (dashboard-icons), description "Personal Finance".

## Architecture

```mermaid
flowchart LR
    Browser --> Traefik["Traefik (alias id.${DOMAINNAME})"]
    Traefik -->|"sure-frontend"| Web["sure"]
    Web -->|"sure-frontend"| Traefik
    Traefik --> PID["Pocket ID"]
    Web -->|"sure-backend"| DB["sure-db"]
    Web -->|"sure-backend"| Redis["sure-redis"]
    Worker["sure-worker"] -->|"sure-backend"| DB
    Worker -->|"sure-backend"| Redis
    Backup["sure-db-backup"] -->|"sure-backend"| DB
```

### Services

All images are digest-pinned in Compose. Every container sets
`no-new-privileges=true`.

| Container | Image | Role and isolation |
| - | - | - |
| `sure-init` | `docker.io/library/busybox:1.38.0` | Root one-shot, `network_mode: none`, read-only root; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. Refuses empty, `CHANGE_ME` or `GENERATE` secrets and a non-alphanumeric Redis password, then chowns only `./data/storage` to `3151:3151`, mode `u=rwX,g=rwX,o=` |
| `sure` | `ghcr.io/we-promise/sure:2026.12.9` | Rails/Puma on port `3000`; runs `db:prepare` (migrations) on start. `user: 3151:3151`, read-only root, tmpfs `/tmp` and `/rails/tmp` (mode `1777`), `cap_drop: ALL`, memory `1024m`, PIDs `100`. Health check: `curl` on `/up` |
| `sure-worker` | `ghcr.io/we-promise/sure:2026.12.9` | Sidekiq for imports, syncs, rules and scheduled jobs. Same identity and hardening as `sure`; backend network only. Health check: PID 1 is `sidekiq` |
| `sure-redis` | `dhi.io/redis:8.12.2-debian13` | Sidekiq queue and Rails cache with `requirepass`; no RDB or AOF. Same digest as AdGuard and Outline |
| `sure-db-upgrade` | `docker.io/pgautoupgrade/pgautoupgrade:18.6-alpine` | One-shot, `network_mode: none`; starts as root to upgrade the data directory when needed |
| `sure-db` | `docker.io/library/postgres:18.6-alpine` | Read-only root, tmpfs `/tmp` and `/run`, `--data-checksums`; starts as root and drops to its image user |
| `sure-db-backup` | `docker.io/nfrastack/db-backup:4.9.2` | One-shot `backup-now` after `sure` is healthy; backend network only, `restart: "no"`, memory `512m`, PIDs `100`. The s6-overlay image starts as root with a writable root (documented exception: no `cap_drop`, no `read_only`) and runs the job as image-local `surebackup` (`3151:3151`). See [Database Backup](#database-backup) |

The image user is `rails` (`1000`). Compose runs the web app and worker as
`svc-app-sure` (`3151:3151`) instead, which owns `./data/storage`.

### Networks

| Network | Type | Members and purpose |
| - | - | - |
| `sure-backend` | `internal: true`, IPv6 off | Web app, worker, Redis, database and backup |
| `sure-frontend` | `internal: true`, IPv6 off | `sure` and Traefik. Traefik carries alias `id.${DOMAINNAME}`, so Sure reaches the Pocket ID issuer through Traefik. No internet egress |

The Sure stack owns both networks. Traefik references `sure-frontend` as an
external network, so it exists only after the Custom App starts; see
[First-Run Setup](#first-run-setup).

The app has no route to the internet, and its outbound features are off.
`POSTHOG_FEEDBACK_ENABLED=false` turns off the daily UI usage reports that Sure `2026.12.9` otherwise sends to its
bundled PostHog project from the server and the browser
(`config/initializers/00_posthog.rb`). `OPENAI_ACCESS_TOKEN`, `MCP_API_TOKEN`
and `MCP_USER_EMAIL` are empty (no AI, no built-in MCP server), and no
bank-sync provider keys are set.

Vector does not ship the `sure` Compose project's container logs to
VictoriaLogs, because Rails logs request parameters such as transaction names
and amounts. `sudo docker logs sure` still shows them on the host.

### Persistent State

All paths live in the `vm-pool/apps/services/sure` dataset, which
`truenas-prep-app.sh sure` creates.

| Host path | Container path | Classification | Protection |
| - | - | - | - |
| `./data/db` | `/var/lib/postgresql` | Database | Encrypted dumps by `sure-db-backup` in `./backups/db-backup`, plus ZFS layers |
| `./data/storage` | `/rails/storage` | Critical mutable file state: Active Storage uploads (imported statements, attachments) | ZFS layers only; not in the database dump |
| `./backups/db-backup` | `/backup` (`sure-db-backup`) | Backup artifacts: GPG-encrypted, ZSTD-compressed dumps with SHA1 sidecars; 48-hour retention | ZFS layers |
| none (Redis) | none | Sidekiq queue and Rails cache, not persisted | None needed; a lost queued job is retried from the UI |

See the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

## Database Backup

`sure-db-backup` writes one encrypted PostgreSQL dump of `sure` per full
`dccd.sh` deployment. It uses the same nfrastack image and pattern as
AirTrail's sidecar; see
[Application-Level Database Backups](../BACKUP.md#application-level-database-backups).

| Setting | Value |
| - | - |
| Trigger | `backup-now` with `MODE=MANUAL` and `MANUAL_RUN_FOREVER=FALSE`: one run per full `dccd.sh` deployment, after `sure` is healthy, so `db:prepare` has migrated the schema |
| Format | `DEFAULT_COMPRESSION=ZSTD`, `DEFAULT_CHECKSUM=SHA1`, `DEFAULT_ENCRYPT=TRUE` with `DEFAULT_ENCRYPT_PASSPHRASE=${DB_ENC_PASSPHRASE}` (GPG symmetric) |
| Output | `./backups/db-backup/pgsql_sure_sure-db_*.sql.zst.gpg` with a `.sha1` sidecar, mounted at `/backup` |
| Retention | `DEFAULT_CLEANUP_TIME=2880` (48 hours) |
| Source | `DB01_TYPE=pgsql`, host `sure-db`, database and user `sure`, password `${SURE_DB_PASSWORD}` |
| Network | `sure-backend` only; `ENABLE_NOTIFICATIONS=FALSE` |
| Identity | Image-local `surebackup`, UID and GID `3151` (same as `svc-app-sure`) |

The image ignores `USER_DBBACKUP`/`GROUP_DBBACKUP`
([#1382](https://github.com/DevSecNinja/truenas-apps/issues/1382)).
`CONTAINER_INIT_PRE_COMMAND` creates the `surebackup` user and group and checks
their IDs; `DBBACKUP_USER`/`DBBACKUP_GROUP` select them. On a mismatch the
container exits with `ERROR: Invalid Sure backup identity`. Like AirTrail's
sidecar, the s6-overlay image starts as root with a writable root filesystem;
see the
[nfrastack exception](../ARCHITECTURE.md#volume-permissions-init-container-pattern).

`dccd-all` runs `dccd.sh -B` by default. The check discovers every
`*-db-backup` container and fails the deploy if one exited non-zero or its
last run is stale; see [How They Run](../BACKUP.md#how-they-run).

The dump covers only the database. `./data/storage` (Active Storage uploads)
stays covered only by the ZFS storage layers. Redis holds nothing to back up.

### Restore

The engine-generic steps are in
[Restore a Database Dump](../BACKUP.md#restore-a-database-dump). For Sure:

1. Pause the scheduled DCCD job, as in [First-Run Setup](#first-run-setup),
    so a deployment does not restart the app. Then stop `sure` and
    `sure-worker` so nothing writes to the database.
2. Pick the newest
    `./backups/db-backup/pgsql_sure_sure-db_*.sql.zst.gpg` and verify its
    `.sha1` sidecar.
3. Decrypt with `DB_ENC_PASSPHRASE`, decompress, and pipe the SQL into
    `psql -h sure-db -U sure -d sure`:

    ```sh
    gpg --batch --pinentry-mode loopback --passphrase "<DB_ENC_PASSPHRASE>" \
      -d pgsql_sure_sure-db_<timestamp>.sql.zst.gpg \
      | zstd -dc \
      | psql -h sure-db -U sure -d sure
    ```

    `psql` must run where `sure-db` resolves, on `sure-backend`. The synthetic
    test restored into an empty scratch database; restoring over existing
    tables was not tested.

4. Restore into the same or a newer Sure version; missing migrations run when
    the web app starts (`db:prepare`). Keep the same `SURE_SECRET_KEY_BASE`
    and `SURE_AR_ENCRYPTION_*` keys, or encrypted columns stay unreadable.
5. For uploads, restore `./data/storage` from a ZFS snapshot taken at the same
    time as the dump; see
    [Selective File Restore](../BACKUP.md#selective-file-restore).
6. Start the stack, then check `GET /up`, Pocket ID sign-in and the accounts.
    Re-enable the DCCD job.

### Synthetic Evidence

Tested on 2027-01-02 on rootless Podman with synthetic secrets, using the
Compose file from this branch (Redis swapped for
`docker.io/library/redis:8.12-alpine`, because the test VM has no `dhi.io`
login):

- The web app migrated the schema and became healthy. A synthetic family was
    created with `bin/rails runner`.
- `sure-db-backup` exited `0` in about 2 seconds and wrote a 47 KB
    `pgsql_sure_sure-db_*.sql.zst.gpg`, its `.sha1` sidecar and a `latest-`
    link, owned by `3151:3151` with mode `0600`.
- `sha1sum -c` passed, and the dump did not contain the family name in clear
    text.
- The dump was decrypted with the passphrase, decompressed and restored into
    an empty scratch PostgreSQL `18.6`. Source and restore matched: 1
    synthetic family, 522 schema migrations and 166 public tables.

No backup or restore has run on the TrueNAS host yet.

## Adoption Status (2026-12-30)

The image gate record is in
[#1845](https://github.com/DevSecNinja/truenas-apps/issues/1845).

<!-- dprint-ignore -->
!!! warning "Upload CSV exports, not PDFs"
    `pdf-reader` in `2026.12.9` has denial-of-service advisories reachable
    through PDF uploads (account statements, documents), and Sure has no
    switch to turn PDF parsing off. Upload ING CSV exports, not PDFs, until
    the move to the `2026.12.31` build (follow-up in #1845).

### Upstream Maintenance (2026-12-30)

**Rating: well maintained. Confidence: medium.**

| Area | Evidence |
| - | - |
| Releases | 16 stable releases in the 12 months to 2026-12-30, monthly plus hotfixes. Tags are now date-based: `v2026.12.9` is `0.7.7-hotfix.1`, published 2026-12-10 ([releases](https://github.com/we-promise/sure/releases)) |
| Activity | About 3,400 commits in 52 weeks |
| Dependency automation | Weekly Dependabot for Bundler and GitHub Actions ([`dependabot.yml`](https://github.com/we-promise/sure/blob/v2026.12.9/.github/dependabot.yml)); updates are merged, for example [we-promise/sure#6598](https://github.com/we-promise/sure/pull/6598) (2026-12-17) |
| Image | `ghcr.io/we-promise/sure`, multi-arch `amd64` and `arm64`, base `ruby:3.4.13-slim` (Debian 13), `USER 1000:1000`; built by [`publish.yml`](https://github.com/we-promise/sure/blob/v2026.12.9/.github/workflows/publish.yml) |
| Image gaps | The Debian layer is the 2026-11-23 snapshot without `apt upgrade`. The Dockerfile sets only `BUNDLE_WITHOUT="development"`, so test gems (`selenium-webdriver` with `selenium-manager`) ship in production images |
| Security reporting | [`SECURITY.md`](https://github.com/we-promise/sure/blob/v2026.12.9/SECURITY.md) asks for reports by Discord DM; its supported-versions table is stale (0.7.0 and 0.7.1) |
| Advisories | [GHSA-v84h-gfv8-x79x](https://github.com/advisories/GHSA-v84h-gfv8-x79x) (medium, 2026-10-14): bulk-update authorization in 0.7.0 to 0.7.6-alpha.6. The pinned `0.7.7-hotfix.1` is outside that range |

## Secrets

Secrets live in `secret.sops.env`, committed SOPS-encrypted and decrypted to
`.env` during deployment. Random values are committed as `GENERATE` sentinels
until the owner fills them; see [First-Run Setup](#first-run-setup).

| Variable | Kind | Purpose |
| - | - | - |
| `DB_ENC_PASSPHRASE` | Random (32 bytes) | GPG passphrase of the `sure-db-backup` dumps |
| `DOMAINNAME` | User-supplied | Base domain for routing, host authorization and OIDC URLs |
| `SURE_AR_ENCRYPTION_DETERMINISTIC_KEY` | Random (32 bytes) | `ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY` |
| `SURE_AR_ENCRYPTION_KEY_DERIVATION_SALT` | Random (32 bytes) | `ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT` |
| `SURE_AR_ENCRYPTION_PRIMARY_KEY` | Random (32 bytes) | `ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY` |
| `SURE_DB_PASSWORD` | Random (24 bytes) | PostgreSQL password for the `sure` user |
| `SURE_OIDC_CLIENT_ID` | User-supplied | Client ID of the Pocket ID client **Sure** |
| `SURE_OIDC_CLIENT_SECRET` | User-supplied | Client secret of the same Pocket ID client |
| `SURE_REDIS_PASSWORD` | Random (24 bytes) | Redis `requirepass`, embedded in `REDIS_URL`; must stay hex or alphanumeric |
| `SURE_SECRET_KEY_BASE` | Random (64 bytes) | Rails `SECRET_KEY_BASE` |

`sure-init` refuses to start the stack while any value, including
`DB_ENC_PASSPHRASE`, is empty, `CHANGE_ME` or `GENERATE`, or while
`SURE_REDIS_PASSWORD` contains a non-alphanumeric character.

<!-- dprint-ignore -->
!!! danger "Encryption keys are data dependencies"
    Set `SURE_SECRET_KEY_BASE` and the three `SURE_AR_ENCRYPTION_*` keys
    before the first start and never change them afterwards. Changing them
    invalidates sessions and makes encrypted columns unreadable.

<!-- dprint-ignore -->
!!! warning "Keep the backup passphrase"
    Every dump needs `DB_ENC_PASSPHRASE` to decrypt. Without it the dumps are
    useless. Keep the passphrase as long as any dump may be needed; its SOPS
    file and the TrueNAS snapshots cover it.

## Pocket ID Sign-In

| Setting | Value |
| - | - |
| Issuer | `https://id.${DOMAINNAME}` (`OIDC_ISSUER`) |
| Callback URL | `https://sure.${DOMAINNAME}/auth/openid_connect/callback` (`OIDC_REDIRECT_URI`) |
| Button | "Sign in with Pocket ID" (`OIDC_BUTTON_LABEL`) |
| Password login | Off (`AUTH_LOCAL_LOGIN_ENABLED=false`, `AUTH_LOCAL_ADMIN_OVERRIDE_ENABLED=false`) |
| Account creation | `AUTH_JIT_MODE=create_and_link`: the first Pocket ID sign-in creates the first account and family; `ONBOARDING_STATE=invite_only` |

Forward Auth gates every browser route, including the callback. The OIDC flow
works through it because the browser returns from Pocket ID in the same
Forward Auth session. With password login and the admin override off, Sure has
no break-glass sign-in: if Pocket ID is down, Sure is unreachable until it is
back. The allowed group on the Pocket ID client limits who can sign in.

Create the client in Pocket ID (`https://id.${DOMAINNAME}`) under
**Administration → Clients → Add client**:

- Name: `Sure`
- **Description**: `Personal finance: accounts, budgets and net worth`
- **Callback URLs**: `https://sure.${DOMAINNAME}/auth/openid_connect/callback`
- **Logout Callback URLs**: `https://sure.${DOMAINNAME}/auth/logout/callback`.
    Sure signs out at Pocket ID's end-session endpoint and returns here.
- **PKCE**: on
- **Public Client**: off (Sure sends the client secret)
- **Logo**, **Light** and **Dark** slots: selfh.st has no Sure icon, so paste
    `https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/sure.svg`
    (green and grey, readable on both themes) into **Search icons or paste an
    image URL**, choose **Use as light logo**, then paste it again and choose
    **Use as dark logo**. If the SVG is rejected, use
    `https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/sure.png`.

Create the client and copy the Client ID and Client secret; Pocket ID shows the
secret only once. Set **Client Launch URL** to `https://sure.${DOMAINNAME}`
and save. On the **Access** tab, under **Allowed User Groups**, tick only the
owner's group (not **All users**) and save.

Before the first sign-in, open **Administration → Users**, select your own
user and click **Mark as verified** (or tick **Email address is verified**)
if the email is not verified yet. Sure 2026.12.9 does not check
`email_verified`, but the account it creates takes this email. Do not turn on
**Emails verified by default**.

## First-Run Setup

Run the host steps on `svlnas` with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).
Traefik references `sure-frontend` as an external network that only the Sure
Custom App creates. Until it exists, a scheduled DCCD run records a Traefik
deploy failure while the running containers keep serving. Before merging,
pause the scheduled DCCD job (**System → Advanced Settings → Cron Jobs**, edit
the `dccd.sh` job and clear **Enabled**) and wait until `pgrep -af dccd.sh`
prints nothing. Re-enable the job after step 6.

1. Before merge, on the Windows workstation, from the repository root with the
    SOPS age key, create the [Pocket ID client](#pocket-id-sign-in) and fill
    the secrets on the pull request branch:

    ```powershell
    Invoke-SopsOp -Mode Generate -File services/sure/secret.sops.env -Variable SURE_SECRET_KEY_BASE=64,SURE_DB_PASSWORD=24,SURE_REDIS_PASSWORD=24,SURE_AR_ENCRYPTION_PRIMARY_KEY=32,SURE_AR_ENCRYPTION_DETERMINISTIC_KEY=32,SURE_AR_ENCRYPTION_KEY_DERIVATION_SALT=32
    Invoke-SopsOp -File services/sure/secret.sops.env -Variable DOMAINNAME,SURE_OIDC_CLIENT_ID,SURE_OIDC_CLIENT_SECRET
    ```

    The first command replaces each `GENERATE` sentinel with lowercase hex,
    which keeps the Redis password alphanumeric. The second prompts for each
    value. Commit the re-encrypted file to the pull request branch. These
    secrets were filled on 2 January 2027 with layer 1.
2. Before the layer 2 merge, on the Windows workstation from the repository
    root, generate the backup passphrase on the layer 2 pull request branch:

    ```powershell
    Invoke-SopsOp -Mode Generate -File services/sure/secret.sops.env -Variable DB_ENC_PASSPHRASE=32
    ```

    Commit the re-encrypted file to the pull request branch.
3. After merge, pull and decrypt, limited to Sure:

    ```sh
    dccd-app sure
    ```

    Expected: dccd reports that the TrueNAS app config directory for `sure` is
    missing and skips the app. Do not run `dccd-all` first.
4. Provision the `svc-app-sure` account, group and dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh sure
    ```

5. In the TrueNAS UI, create a Custom App named **`sure`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/sure/compose.yaml
    services: {}
    ```

6. Deploy all apps so Traefik joins `sure-frontend`, then check that
    `sure-db-backup` exited `0` and wrote a dump:

    ```sh
    dccd-all
    sudo docker inspect sure-db-backup --format '{{.State.ExitCode}}'
    sudo ls -l /mnt/vm-pool/apps/services/sure/backups/db-backup
    ```

    Expected: `dccd-all` passes its backup check, `docker inspect` prints
    `0`, and the listing shows a `pgsql_sure_sure-db_*.sql.zst.gpg` file.

7. App first run:
    1. Open `https://sure.${DOMAINNAME}`, pass Forward Auth and choose
        **Sign in with Pocket ID**. The first sign-in creates the first
        account (family).
    2. Clear the encryption startup warning once:

        ```sh
        sudo docker exec sure bin/rails security:backfill_encryption DRY_RUN=false
        ```

    3. In the settings, set the currency to EUR and the locale and date
        format.
    4. Create test accounts with made-up names.
    5. Check the CSV import with synthetic data only: under **Import**,
        upload a small hand-made CSV in the ING layout (not a real export
        and not a PDF), set the separator to semicolon, the decimal
        separator to comma and the date format to `dd-mm-yyyy`, then map
        the columns.
    6. Verify: the login page shows only **Sign in with Pocket ID** and no
        password field, the Gatus Sure endpoint is green and `sudo docker ps`
        shows the Sure containers healthy.

    Import real ING CSV exports only after step 6 showed a successful
    `sure-db-backup` run.

## Validation Evidence (2026-12-30)

Tested on rootless Podman with synthetic secrets. Redis ran as
`docker.io/library/redis:8.12-alpine`, because the test VM has no `dhi.io`
login.

- The stack was healthy. `sure-init` rejected `GENERATE`, `CHANGE_ME` and a
    non-alphanumeric Redis password.
- Web and worker ran as UID `3151` with a read-only root: writing to `/rails`
    failed, `/rails/tmp` and `/rails/storage` were writable.
- `GET /up` returned `200`; a wrong `Host` returned `403`.
- The login page showed only "Sign in with Pocket ID" and no password field.
- A `read`-scoped API key read `/api/v1/accounts` (`200`) and was refused on
    `POST /api/v1/tags` (`403`).
- A synthetic family, account, transaction and Active Storage upload persisted
    across a restart. The PostHog clients were nil.
- `bin/rails security:backfill_encryption DRY_RUN=false` completed and removed
    the startup warning.
- Steady memory: about 615 MB web and 606 MB worker (limits `1024m` each),
    61 MB PostgreSQL, 4 MB Redis.

Not covered: Pocket ID sign-in, Traefik and Forward Auth.

## Not in This Layer

- OpenClaw read-only integration with a `read`-scoped API key (#1845
    layer 3).
- Enable Banking bank sync (optional).
- The move to the `2026.12.31` build (follow-up in #1845), which lifts the
    PDF upload restriction.

## Upgrade Notes

- Keep `SURE_SECRET_KEY_BASE` and the `SURE_AR_ENCRYPTION_*` keys forever.
- Migrations run on web start (`db:prepare`). `sure` uses `stop-first`
    replacement, so migrations finish before a replacement serves traffic;
    the worker starts only after the web app is healthy.
- Before an upgrade, take a ZFS snapshot and confirm that a recent
    `sure-db-backup` dump exists in `./backups/db-backup`.
- Every new digest needs a fresh image-gate check before it is pinned.
- Treat a PostgreSQL major-version change as a database migration; see
    [Database Upgrades](../DATABASE-UPGRADES.md).
