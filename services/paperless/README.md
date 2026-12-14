# Paperless-ngx

[Paperless-ngx](https://github.com/paperless-ngx/paperless-ngx) is a document
management system that OCRs, indexes, tags, and archives scanned and digital
documents.

## Why

- Keep a personal document archive (letters, invoices, contracts) on TrueNAS
    with full-text search over OCR output.
- Accept documents from the browser and from a network scanner without a
    cloud service in between.
- Prepare a later, read-only OpenClaw integration
    ([#1322](https://github.com/DevSecNinja/truenas-apps/issues/1322)). That
    integration is a follow-up PR stacked on
    [#1272](https://github.com/DevSecNinja/truenas-apps/issues/1272), routed
    through the internal API gateway from
    [#1278](https://github.com/DevSecNinja/truenas-apps/issues/1278); it is
    not part of this change.

## History

Paperless previously ran on the former `svlprod` host, before this repository
existed. The only trace in this repository was a pair of old AdGuard/Unbound
records, `paperless` and `paperless-noauth`, removed in `a1f45d37`. No
configuration or data is migrated: this is a fresh install, and the owner
confirmed there is nothing to import.

## Owner Decisions (2026-12-13)

| Topic            | Decision                                                                                                                                                                                                               |
| ---------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Volume           | A few hundred documents at start, about 20 per month                                                                                                                                                                   |
| Formats          | Office documents and `.eml` supported through Tika and Gotenberg                                                                                                                                                       |
| OCR              | Dutch OCR through a [derived image](#dutch-ocr-image)                                                                                                                                                                  |
| Inbound          | Web upload and an SMB scanner consume share now; an assistant mailbox later ([#1321](https://github.com/DevSecNinja/truenas-apps/issues/1321): IMAP needs direct egress, which the Squid proxy pattern cannot provide) |
| OpenClaw scope   | Opt-in per document through tag `openclaw` ([#1322](https://github.com/DevSecNinja/truenas-apps/issues/1322))                                                                                                          |
| Outer gate       | Plain `chain-auth@file`                                                                                                                                                                                                |
| Document backups | Storage layers protect the document files; no `document_exporter` job                                                                                                                                                  |

## Compose Files

- `services/paperless/compose.yaml`: init, app, database, broker, parsers, and backup.
- `services/paperless/image/Dockerfile`: the derived image with Dutch OCR.
- `.github/workflows/paperless-image.yml`: builds, tests, and publishes that image.
- `services/paperless/secret.sops.env`: encrypted secrets.
- `services/traefik/compose.yaml`: joins the external `paperless-frontend` network.
- `services/adguard/config/unbound/conf.d/a-records.conf`: `paperless.${DOMAINNAME}` A record to `${IP_SVLNAS}`.

## Architecture

```mermaid
flowchart TD
    Init["paperless-init: validate secrets, prepare paths"] --> DB["paperless-db (healthy)"]
    Init --> App["paperless"]
    DB --> App
    Redis["paperless-redis (healthy)"] --> App
    Parsers["paperless-tika + paperless-gotenberg (healthy)"] --> App
    App -->|healthy| Backup["paperless-db-backup: one-shot"]
```

### Services

All image references are digest-pinned in Compose.

| Service               | Image                                                                          | Role and isolation                                                                                                                                                                                                       |
| --------------------- | ------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `paperless`           | `ghcr.io/devsecninja/truenas-apps/paperless-ngx` (derived from upstream 3.6.0) | Web server, consumer, and Celery worker; rootless `user: 3138:3203`; read-only root with `S6_READ_ONLY_ROOT=1`; tmpfs `/run` (exec), `/tmp`, `/var/cache/fontconfig`                                                     |
| `paperless-db`        | `docker.io/library/postgres:18.7-alpine3.25`                                   | PostgreSQL as `70:70`; data checksums and SCRAM authentication                                                                                                                                                           |
| `paperless-db-backup` | `docker.io/nfrastack/db-backup:4.9.2`                                          | One-shot PostgreSQL dump; the same reviewed writable-root s6 exception as Open Archiver; mounts only backup output                                                                                                       |
| `paperless-gotenberg` | `docker.io/gotenberg/gotenberg:8.40.0`                                         | Office and e-mail to PDF conversion; JavaScript disabled; Chromium may load only `file:///tmp` URLs; `pids_limit: 256` for Chromium and LibreOffice                                                                      |
| `paperless-init`      | `docker.io/library/busybox:1.38.0`                                             | Validates secrets; chowns `./data/app` to `3138:3203` and `./data/postgres` to `70:70`; sets the documents directory to `2750` and the consume directory to `2770`, both `3138:3203` with setgid; no network             |
| `paperless-redis`     | `dhi.io/redis:8.10.0-debian13`                                                 | Celery broker and cache only, with persistence disabled. A restart drops queued tasks; files still in the consume folder are consumed again at startup                                                                   |
| `paperless-tika`      | `docker.io/apache/tika:3.4.0.0`                                                | Minimal image (no Tesseract) as `35002:35002`; Paperless runs OCR itself. Separate from Open Archiver's Tika, which uses the `-full` image on its own internal network, so two private-data stacks never share a network |

Every container sets `no-new-privileges`, drops all capabilities, and has a
memory and PID limit. Init adds only `CHOWN`, `FOWNER`, and `DAC_OVERRIDE`.
Only the backup sidecar has a writable root filesystem.

### Networks

| Network              | Type     | Members                                                                               |
| -------------------- | -------- | ------------------------------------------------------------------------------------- |
| `paperless-backend`  | Internal | App, PostgreSQL, Redis, backup                                                        |
| `paperless-frontend` | Bridge   | App and Traefik; also the app's route to Pocket ID at `id.${DOMAINNAME}`, as for TREK |
| `paperless-parser`   | Internal | App, Tika, Gotenberg                                                                  |

No Squid egress proxy is needed. The derived image needs no runtime OCR
language downloads, and upstream removed the NLTK data download in 3.2.
Upstream GitHub version lookups happen only when the UI asks for them and fail
gracefully. See the
[Paperless-ngx network and access model](../ARCHITECTURE.md#paperless-ngx-network-and-access-model).

### Storage and Persistent State

| Path                                                    | Contents                                        | Classification                 | Coverage                                                                                |
| ------------------------------------------------------- | ----------------------------------------------- | ------------------------------ | --------------------------------------------------------------------------------------- |
| `/mnt/archive-pool/private/documents/paperless`         | Originals, archive PDFs, thumbnails             | Critical external/private data | archive-pool (private): snapshots plus Cloud Sync Task B (`archive-private`)            |
| `/mnt/archive-pool/private/documents/paperless-consume` | Inbox for uploads and the scanner SMB share     | Transient                      | archive-pool (private)                                                                  |
| `./backups/db-backup`                                   | GPG-encrypted, ZSTD-compressed PostgreSQL dumps | Database backup                | vm-pool 3-layer                                                                         |
| `./data/app`                                            | Search index and classifier model               | Regeneratable                  | vm-pool 3-layer; rebuild with `document_index reindex` and `document_create_classifier` |
| `./data/postgres`                                       | PostgreSQL data directory                       | Database                       | vm-pool 3-layer plus the [db-backup sidecar](#database-backup)                          |

See [Backup coverage reference](../BACKUP.md#storage-layer-coverage-reference)
for the coverage labels.

### Identity

| Account / group             | ID   | Use                                                                                        |
| --------------------------- | ---- | ------------------------------------------------------------------------------------------ |
| `svc-app-paperless`         | 3138 | UID of `paperless` and the backup process; registry key `paperless` in `truenas-apps.json` |
| `private-documents` (group) | 3203 | Container GID of `paperless`; group of the document and consume directories                |

The registry declares `svc-app-paperless` with `admin_group_member: false`.
The preparation helper always creates the matching `svc-app-paperless` group
as the primary group, so the `private-documents` group and the archive-pool
directories are manual owner steps, as for Immich and its `private-photos`
group. The container gets GID 3203 from its `user:` setting. See
[Paperless-ngx Identity](../INFRASTRUCTURE.md#paperless-ngx-identity) and
[Private Storage: Access Model](../INFRASTRUCTURE.md#private-storage-access-model).

## Dutch OCR Image

The upstream image bundles OCR data for English, German, French, Italian, and
Spanish. `PAPERLESS_OCR_LANGUAGES` would install extra languages with
`apt-get` at every start, which needs root, a writable root filesystem, and
Debian mirror egress. Upstream documents this as incompatible with rootless
mode.

`services/paperless/image/Dockerfile` adds `tesseract-ocr-nld` on top of the
pinned upstream image and checks that Tesseract lists `nld`. It also sets
`USER 3138:3203` and a health check, so the image defaults to upstream's
rootless mode even outside this Compose file. The
`paperless-image.yml` workflow:

- builds and tests the image on pull requests, running `tesseract --list-langs`
    as `3138:3203` with no network and a read-only root;
- publishes `ghcr.io/devsecninja/truenas-apps/paperless-ngx:<commit-sha>` with
    SBOM and provenance on pushes to `main`. The first pin was bootstrapped
    from the feature branch, as Open Archiver did, and that trigger was then
    removed;
- writes the immutable `tag@digest` reference to the workflow summary. It
    never changes Compose.

After a Renovate bump of the Dockerfile base merges, the owner copies the new
digest from the workflow summary and pins it in `compose.yaml`. Compose sets
`PAPERLESS_OCR_LANGUAGE: nld+eng`.

## Access and Authentication

| Setting        | Value                                                                                   |
| -------------- | --------------------------------------------------------------------------------------- |
| Application    | `https://paperless.${DOMAINNAME}`                                                       |
| Outer gate     | `chain-auth@file` (Traefik Forward Auth)                                                |
| App login      | Pocket ID OIDC through django-allauth; `provider_id` `pocket-id`; PKCE                  |
| Issuer         | `https://id.${DOMAINNAME}`                                                              |
| Exact callback | `https://paperless.${DOMAINNAME}/accounts/oidc/pocket-id/login/callback/`               |
| Monitoring     | `paperless-monitor` router on the `monitoring` entrypoint, path `/accounts/login/` only |

Forward Auth is the outer gate, following the repository's outer-gate policy
([#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280)). Inside,
Paperless signs users in only through Pocket ID:

- `PAPERLESS_DISABLE_REGULAR_LOGIN` and `PAPERLESS_REDIRECT_LOGIN_TO_SSO` are
    on.
- Local signups, social signups, and social auto-signup are all off.
- `PAPERLESS_COOKIE_SECURE` is on.

`PAPERLESS_DISABLE_REGULAR_LOGIN` only hides the login form. A higher-priority
router, `paperless-local-login-deny` (priority `200`), returns `403` for
`/admin/login/`, `/api/token/`, `/accounts/password/…`, the browser and
social signup pages, and the headless (`/api/auth/headless/…`) signup and
password endpoints. Signup needs this proxy block: on a fresh database
Paperless opens signup regardless of the signup settings and makes the first
account a superuser. The router uses the same TEST-NET deny allowlist pattern
as TREK's register deny. A staff user with an OIDC session can still reach
`/admin/`.

Access logs are off on the browser router because OIDC callbacks carry
authorization codes in the query string.

There is no mobile route. Under the outer-gate policy, any mobile app route is
an exception that needs owner approval; it is not a default.

### Pocket ID Client

Create a dedicated confidential client in Pocket ID:

| Setting       | Value                                                                     |
| ------------- | ------------------------------------------------------------------------- |
| Name          | **Paperless-ngx**                                                         |
| PKCE          | Enabled                                                                   |
| Public client | Off                                                                       |
| Callback URL  | `https://paperless.${DOMAINNAME}/accounts/oidc/pocket-id/login/callback/` |
| Allowed group | A group that contains only the owner                                      |

Paperless and Forward Auth use separate confidential clients:

| Consumer              | Credentials                                                 | Exact callback                                                            |
| --------------------- | ----------------------------------------------------------- | ------------------------------------------------------------------------- |
| Paperless native OIDC | `PAPERLESS_OIDC_CLIENT_ID` / `PAPERLESS_OIDC_CLIENT_SECRET` | `https://paperless.${DOMAINNAME}/accounts/oidc/pocket-id/login/callback/` |
| Traefik Forward Auth  | `POCKET_ID_CLIENT_ID` / `POCKET_ID_CLIENT_SECRET`           | `https://auth.${DOMAINNAME}/oauth2/callback`                              |

Do not reuse the Forward Auth client for Paperless.

## Secrets

`secret.sops.env` is decrypted to the ignored `.env` by dccd.

| Variable                       | Source                     | Purpose                                    |
| ------------------------------ | -------------------------- | ------------------------------------------ |
| `DB_ENC_PASSPHRASE`            | Generated, 36 random bytes | GPG encryption of database dumps           |
| `DOMAINNAME`                   | User-supplied              | Hostnames, Pocket ID issuer, Traefik rules |
| `PAPERLESS_OIDC_CLIENT_ID`     | User-supplied (Pocket ID)  | Paperless OIDC client                      |
| `PAPERLESS_OIDC_CLIENT_SECRET` | User-supplied (Pocket ID)  | Paperless OIDC client secret               |
| `PAPERLESS_SECRET_KEY`         | Generated, 48 random bytes | Django session and token signing           |
| `POSTGRES_PASSWORD`            | Generated, 32 random bytes | PostgreSQL `paperless` role                |
| `REDIS_PASSWORD`               | Generated, 32 random bytes | Redis authentication                       |

The committed file holds encrypted `GENERATE` sentinels for the generated
values and empty slots for the user-supplied ones. `paperless-init` fails
closed until every value is populated and none is `GENERATE` or `CHANGE_ME`.

The owner fills them on Windows in a fresh PowerShell session, from the
repository root. `<vault>/<item>/<field>` is the 1Password reference to the Age
key. `Add-SopsGeneratedEnvSecret` replaces the existing `GENERATE` sentinels
and preserves every other value:

```powershell
Import-Module .\scripts\SopsSecrets.psm1 -Force
Add-SopsGeneratedEnvSecret -TargetPath 'services/paperless/secret.sops.env' -AgeKeyReference 'op://<vault>/<item>/<field>' -GeneratedSecrets ([ordered] @{ PAPERLESS_SECRET_KEY = 48; POSTGRES_PASSWORD = 32; REDIS_PASSWORD = 32; DB_ENC_PASSPHRASE = 36 }) -RequiredVariables @('PAPERLESS_SECRET_KEY', 'POSTGRES_PASSWORD', 'REDIS_PASSWORD', 'DB_ENC_PASSPHRASE')
```

Then store the user-supplied values with the owner's `Invoke-SopsOp` helper
(from his dotfiles module, not this repository):

```powershell
Invoke-SopsOp -File services/paperless/secret.sops.env -Variable DOMAINNAME,PAPERLESS_OIDC_CLIENT_ID,PAPERLESS_OIDC_CLIENT_SECRET
```

The in-repo alternative is `Open-SopsEncryptedFile` from
`scripts/SopsSecrets.psm1`, which opens the file through SOPS in VS Code; save
and close the editor to re-encrypt it. Commit only the ciphertext to the PR
branch. See [Safe human review](../CONTRIBUTING.md#safe-human-review).

## Inbound Documents

| Path        | How                                                                                           |
| ----------- | --------------------------------------------------------------------------------------------- |
| Web upload  | Drag and drop in the Paperless UI                                                             |
| SMB scanner | The scanner writes to an SMB share on `/mnt/archive-pool/private/documents/paperless-consume` |
| Mailbox     | Later, through [#1321](https://github.com/DevSecNinja/truenas-apps/issues/1321)               |

The consume directory is setgid `2770`, so new files keep the
`private-documents` group and Paperless can read them. Paperless watches the
directory with inotify; writes on the host are visible inside the bind mount.
If events are missed, set `PAPERLESS_CONSUMER_POLLING_INTERVAL` (seconds, for
example `30`) in Compose as the fallback.

### Scanner Share (Owner Host Steps)

Samba needs execute (traverse) permission on every parent directory of a share
path. The parent `/mnt/archive-pool/private` is `770 truenas_admin`, so the
scanner account gets traverse-only access through `private-documents`,
without read or list rights, and the parent mode stays `770`.

1. Check that no sibling directory under the private dataset grants anything
    to "other". Traverse access lets members reach any path they can name, so
    the last mode digit of every entry must be `0`:

    ```sh
    sudo stat -c '%a %U:%G %n' /mnt/archive-pool/private/* /mnt/archive-pool/private/*/*
    ```

2. Make the documents directory traversable, but not listable, for the group:

    ```sh
    sudo chown truenas_admin:private-documents /mnt/archive-pool/private/documents
    sudo chmod 0710 /mnt/archive-pool/private/documents
    ```

3. On the `/mnt/archive-pool/private` dataset root, add a single ACL entry for
    group `private-documents` with execute (traverse) only: no read, no write,
    no inheritance. Do not change the `770` mode.
4. Create a dedicated scanner account in TrueNAS with SMB access, a member of
    `private-documents` only.
5. Create an SMB share on `/mnt/archive-pool/private/documents/paperless-consume`
    that only the scanner account (and administrators, if needed) can use.
    Point the scanner at it and test with one page.

If the owner prefers not to change the parent, skip this section and use web
upload only.

## Database Backup

| Property               | Configuration                                                               |
| ---------------------- | --------------------------------------------------------------------------- |
| Image                  | `docker.io/nfrastack/db-backup:4.9.2`, digest-pinned                        |
| Job                    | `01`: PostgreSQL (`pgsql`) database `paperless`                             |
| Execution              | `backup01-now now`, once on every deploy after `paperless` is healthy       |
| Compression / checksum | ZSTD / SHA1                                                                 |
| Encryption             | GPG with `${DB_ENC_PASSPHRASE}`                                             |
| Retention              | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours)                              |
| Output                 | `./backups/db-backup`                                                       |
| Backup identity        | Image-local `paperlessbackup`, `3138:3138`, created and checked by pre-init |
| Freshness check        | Label `dccd.backup-jobs=01`; checked by the DCCD `-B` run (`dccd-all`)      |

Redis is not backed up: it holds only the task broker and cache. The dump
does not include document files; those are covered by the archive-pool
storage layers. Follow
[Restore Paperless-ngx](../BACKUP.md#restore-paperless-ngx) to recover.

### Synthetic Restore Evidence

Run on 2026-12-13 in a disposable rootless Podman 5.8.6 stack (Compose
5.5.1). It used this Compose file with a local build of the same Dockerfile
(before the `USER` and `HEALTHCHECK` metadata lines were added; Compose sets
both anyway), a public Redis 8.10 image in place of DHI, and synthetic
secrets and documents only. Everything was removed afterwards.

- The stack reached healthy in about 64 seconds. `paperless` ran with all 21
    processes as `3138:3203` on a read-only root, with no added capabilities.
    Peak PIDs were 46 (limit 100); Gotenberg peaked at 140 (limit 256).
- `paperless-init` refused a `GENERATE` value and exited 1.
- Tesseract listed `nld`. A synthetic Dutch scan was OCRed to the exact
    Dutch text, and a synthetic `.eml` went through Tika and Gotenberg. Both
    got archive PDFs and thumbnails under `/documents`.
- The login page returned 200, offered Pocket ID and had no password field.
- `createsuperuser --noinput` produced an account without a usable password.
    The `SocialAccount` link was stored with provider `pocket-id`, the value
    allauth 65.21.1 uses for this app.
- `paperless-db-backup` exited 0. It wrote a `pgsql_paperless_…sql.zst.gpg`
    dump and its SHA1 sidecar as `3138:3138`, mode `0600`.
- The dump was decrypted with `DB_ENC_PASSPHRASE`, decompressed (333 KB SQL)
    and restored into a scratch PostgreSQL 18.7. The restored database held
    both documents and the social account link.

Not tested: a real Pocket ID sign-in, the real Forward Auth and Traefik
routes, the DHI Redis image, the scanner SMB share, and TrueNAS itself.

## Upstream Maintenance Review (2026-12-13)

| Component           | Evidence                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | Verdict                                 |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------- |
| Paperless-ngx       | [v3.6.0 released 2026-12-11](https://github.com/paperless-ngx/paperless-ngx/releases); roughly monthly minor releases and patch releases every one to two weeks. [Dependabot](https://github.com/paperless-ngx/paperless-ngx/blob/main/.github/dependabot.yml) covers uv, npm, the base image, and Actions; CodeQL and zizmor run in CI. A security policy with [GitHub advisories](https://github.com/paperless-ngx/paperless-ngx/security); several advisories per year, patched in the next patch release. Base Debian trixie with Python 3.14 | Well maintained; confidence medium-high |
| Gotenberg           | [gotenberg/gotenberg](https://github.com/gotenberg/gotenberg); frequent releases                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | Well maintained                         |
| Apache Tika         | Apache project; image from [apache/tika-docker](https://github.com/apache/tika-docker)                                                                                                                                                                                                                                                                                                                                                                                                                                                            | Well maintained                         |
| PostgreSQL          | Official image, already adopted in this repository                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | Adopted                                 |
| Redis (DHI)         | Docker Hardened Image, already adopted in this repository                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         | Adopted                                 |
| nfrastack/db-backup | `4.9.2`; the same reviewed compatibility exception as Open Archiver                                                                                                                                                                                                                                                                                                                                                                                                                                                                               | Reviewed exception                      |

## Adoption Status: Blocked Candidate (2026-12-13)

Trivy (HIGH and CRITICAL only, `linux/amd64`) scanned the pinned, published
image `ghcr.io/devsecninja/truenas-apps/paperless-ngx@sha256:401aecf9…`, whose
base is `ghcr.io/paperless-ngx/paperless-ngx:3.6.0@sha256:1b19c277…`. It found
findings that already have fixed versions available:

| Area                       | Packages                                          | Fixed in                 | Applicability                                                                                                                                                                                 |
| -------------------------- | ------------------------------------------------- | ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Python (upstream lockfile) | Django 5.2.19 (one CRITICAL, one HIGH)            | Django 5.2.20            | One advisory targets GeoDjango, which Paperless does not use. The other concerns specific ORM lookups; signed-in users could possibly reach it, so treat it as relevant until shown otherwise |
| Python (upstream lockfile) | urllib3, msgpack, setuptools                      | Newer upstream releases  | Low: no proxy is configured, no installer runs at runtime, and the broker is private                                                                                                          |
| Debian base                | FFmpeg libraries (one CRITICAL), libdbus, libzstd | Newer `deb13u1` packages | Low: Paperless does not process video, and there is no message bus in the container                                                                                                           |

The remaining findings have no fixed version yet. Upstream `dev` still pins
Django 5.2.19 as of this review.

Under the
[adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership),
known fixable relevant HIGH/CRITICAL findings block rollout. Remediation stays
upstream: this repository does not patch Python dependencies or run a
distribution upgrade in the derived image. Two ways to clear the gate:

1. **Wait for upstream.** Once a Paperless-ngx release ships Django 5.2.20 or
    later, Renovate bumps the Dockerfile base, the workflow rebuilds (which
    also picks up current Debian packages), and the owner pins the new digest
    and re-runs the scan.
2. **Owner-approved exception.** The owner approves a narrow, expiring
    exception for this exact digest. It would rest on: the single signed-in
    user, Forward Auth in front of Pocket ID, and no machine or mobile
    routes. An agent never fills in the approval.

Until one of these happens, **do not merge or roll out**. Merging adds the
`paperless-frontend` network to Traefik, which forces the rollout below.

## Homepage and Gatus

- Homepage: group **Productivity**, icon `sh-paperless-ngx-light` (the
    selfh.st light variant, for the dark theme).
- Gatus: the `paperless-monitor` router on the `monitoring` entrypoint serves
    only `/accounts/login/` with `chain-no-auth@file`; Gatus expects `200`
    within 2 seconds.

## First-Run Setup

> **Do not execute** these steps until the
> [adoption gate](#adoption-status-blocked-candidate-2026-12-13) is cleared.

Run the TrueNAS steps on `svlnas` with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

Traefik joins the external `paperless-frontend` network, which exists only
after the Custom App starts. Until then, a scheduled DCCD run records a Traefik
deploy failure while the running Traefik keeps serving. Either pause the
scheduled DCCD job before merging, or run the steps below promptly after merge.

### Before Merge

1. Generate the random secrets (see [Secrets](#secrets)).
2. Create the [Pocket ID client](#pocket-id-client).
3. Store `DOMAINNAME` and the client ID and secret through SOPS, then commit
    the ciphertext to the PR branch.

### TrueNAS Host Preparation (Manual, Once)

1. In **Credentials > Groups**, create group `private-documents` with GID
    `3203`, and add `truenas_admin` as an auxiliary member.
2. Create the document and consume directories. The parent
    `/mnt/archive-pool/private` stays `truenas_admin` with mode `770`;
    `paperless-init` sets the ownership and modes of both directories:

    ```sh
    sudo mkdir -p /mnt/archive-pool/private/documents/paperless /mnt/archive-pool/private/documents/paperless-consume
    ```

3. Optional: set up the [scanner share](#scanner-share-owner-host-steps).

### Rollout After Merge

1. Pull and decrypt, limited to Paperless:

    ```sh
    dccd-app paperless
    ```

    Expected: dccd reports that the TrueNAS app config directory for
    `paperless` is missing and skips deployment.

2. Provision the `svc-app-paperless` account, group, and dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh paperless
    ```

3. In the TrueNAS UI, create a Custom App named **`paperless`** with:

    ```yaml
    include:
        - /mnt/vm-pool/apps/services/paperless/compose.yaml
    services: {}
    ```

4. Deploy all apps so Traefik joins `paperless-frontend`:

    ```sh
    dccd-all
    ```

### First Login

Paperless has no automatic connection by e-mail and signups are off, so the
owner creates the account without a password and links it to the Pocket ID
subject once. The values in angle brackets are the owner's own username,
e-mail address, and Pocket ID user ID.

1. In Pocket ID, open your user and copy its ID (a UUID; it is the `sub`
    claim).
2. On `svlnas`:

    ```sh
    sudo docker exec -it paperless python3 manage.py createsuperuser --noinput --username <your-username> --email <your-email>
    sudo docker exec -i paperless python3 manage.py shell -c "from django.contrib.auth.models import User; from allauth.socialaccount.models import SocialAccount; SocialAccount.objects.get_or_create(user=User.objects.get(username='<your-username>'), provider='pocket-id', uid='<pocket-id-user-id>')"
    ```

    `--noinput` leaves the account with an unusable password, so no local
    credential exists at all.

3. Sign in at `https://paperless.${DOMAINNAME}`: Forward Auth first, then
    Paperless redirects to Pocket ID.

The account creation and link were validated in a disposable test stack (see
[Synthetic Restore Evidence](#synthetic-restore-evidence)); a real Pocket ID
sign-in was not part of that test.

### After First Login

1. Create an owner-assignment workflow so no document is ownerless; ownerless
    documents are visible to every user. In **Workflows**, add a trigger
    **Consumption Started** for all sources and an **Assignment** action that
    sets the owner to your user.
2. Check that the local-credential and signup paths are denied through
    Traefik. Every command must print `403`:

    ```sh
    for path in admin/login/ api/token/ accounts/signup/ accounts/password/reset/ api/auth/headless/browser/v1/auth/signup; do
        curl -s -o /dev/null -w "%{http_code} /${path}\n" "https://paperless.${DOMAINNAME}/${path}"
    done
    ```

3. Check the Homepage tile and the Gatus endpoint.

## Upgrade Notes

- Renovate bumps the base image in `image/Dockerfile`; a package rule
    requires manual review.
- After merge, `paperless-image.yml` publishes the derived image on `main`.
    Pin the new digest from the workflow summary in `compose.yaml`.
- Take a snapshot of the app dataset and the archive-pool private dataset
    before a major upgrade. Paperless runs database migrations at startup;
    rolling back the image does not undo them.
- `document_exporter` output is tied to the Paperless version that wrote it.
    The restore path is the database dump plus the document files; see
    [Restore Paperless-ngx](../BACKUP.md#restore-paperless-ngx).
- Review PostgreSQL major-version upgrades separately; see
    [Database Upgrades](../DATABASE-UPGRADES.md).
