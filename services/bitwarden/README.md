# Bitwarden Lite

[Bitwarden Lite](https://bitwarden.com/help/install-and-deploy-lite/) is the official single-container self-hosted Bitwarden server, designed for personal use and home labs. It bundles nginx and all Bitwarden backend services (api, identity, admin, icons, notifications, sso, scim, events) into one image orchestrated by `supervisord`.

> Bitwarden Lite was renamed from "Bitwarden Unified" in December 2025 when it exited beta.

## Why

The standard Bitwarden self-hosted deployment runs ~10 containers and requires MSSQL, with substantial memory overhead. Bitwarden Lite trades that footprint for simplicity:

- Single container, multi-arch (amd64, arm64, arm/v7)
- ~200 MB minimum RAM
- Choice of database backend — SQLite, PostgreSQL, MySQL/MariaDB, or MSSQL
- Official Bitwarden image — full client compatibility (web vault, browser extensions, mobile, desktop)

This deployment uses **SQLite** for zero database management. The `vault.db` file lives in `./data/` alongside attachments and the IdentityServer certificate.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/bitwarden/compose.yaml)

## Access

| URL | Auth | Description |
| - | - | - |
| `https://vault.${DOMAINNAME}` | Bitwarden built-in (account password) | Web vault, mobile/desktop/browser-extension API |
| `https://vault.${DOMAINNAME}/admin` | Traefik Forward Auth + Bitwarden admin | System administrator portal (defence in depth) |

The `/admin` panel sits behind both Traefik Forward Auth (Microsoft Entra ID SSO) and Bitwarden's built-in admin token authentication. The rest of the host is exposed via `chain-no-auth@file` so the Bitwarden API and Identity service can authenticate clients themselves — placing forward-auth in front of those endpoints would break every Bitwarden client.

## Architecture

- **Image**: [`ghcr.io/bitwarden/lite`](https://github.com/bitwarden/self-host/tree/main/bitwarden-lite), digest-pinned
- **Runtime user**: `user: "3126:3126"` (`svc-app-bitwarden`). The container starts directly as the service account. There are no `PUID`/`PGID` variables and no in-container privilege drop. Upstream supports rootless mode since v2026.8.1 ([bitwarden/self-host#358](https://github.com/bitwarden/self-host/pull/358)).
- **Hardening**: `read_only: true`, `cap_drop: ALL` with no `cap_add`, and `no-new-privileges=true`. The only writable paths are the `./data` mounts and a single `/tmp` tmpfs (`rw,noexec,nosuid,nodev,size=768m`). supervisord, nginx and the entrypoint keep their sockets, pid files, temp files and generated CA bundle under `/tmp/bitwarden`. The 768 MB size matches upstream: nginx buffers request bodies there, and the attachment limit (`client_max_body_size`) is 505 MB.
- **Init container**: `bitwarden-init` (`docker.io/library/busybox:1.38.0`, digest-pinned) gives `./data` (including `./data/logs`) to `3126:3126` before every start. It uses the ownership-filtered `find` form from [Architecture](../ARCHITECTURE.md#volume-permissions-init-container-pattern), so it chowns only paths with another owner and logs one count line; a failed chown stays fatal. It has no network, a read-only root filesystem, and only `CHOWN` and `DAC_OVERRIDE`. `DAC_OVERRIDE` lets root traverse `0700` directories owned by `3126`, such as a data-protection key directory created by an older image or a restored copy; a synthetic test showed `CHOWN` alone fails on such a directory. The rootless entrypoint exits with an error when any file under `/etc/bitwarden` or `/var/log/bitwarden` is not owned by the running UID/GID, so the init keeps restored or host-copied files startable. This stack has no `./config`, and the init never touches one.
- **Volumes**: `./data` → `/etc/bitwarden`, `./data/logs` → `/var/log/bitwarden`
- **Database**: SQLite at `/etc/bitwarden/vault.db` (auto-created on first start)
- **Built-in backup**: disabled with `BACKUP_DB=0`; see [Database Backup](#database-backup)
- **Networks**: `bitwarden-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik with split routing — `chain-no-auth@file` for the public Bitwarden services, `chain-auth@file` for `/admin`

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

| Variable | Description |
| - | - |
| `DOMAINNAME` | Base domain for Traefik routing |
| `BW_INSTALLATION_ID` | Installation ID from <https://bitwarden.com/host/> |
| `BW_INSTALLATION_KEY` | Installation key from <https://bitwarden.com/host/> |
| `BW_ADMIN_EMAILS` | Comma-separated admin emails for `/admin` panel access |
| `BW_DISABLE_USER_REGISTRATION` | `false` until your account is created, then flip to `true` to lock down the deployment |
| `NOTIFICATIONS_EMAIL_*` | SMTP settings (host/port/username/password/from) — required for verification emails |
| `DB_ENC_PASSPHRASE` | Encryption passphrase for `bitwarden-db-backup` dump files |

## Database Backup

The `bitwarden-db-backup` sidecar is the single application-level backup for this stack. The image's built-in backup is disabled.

### Built-in Lite Backup (Disabled)

Since v2026.10.1 ([bitwarden/self-host#563](https://github.com/bitwarden/self-host/pull/563)), the Lite image ships a supervisord `backup` program that runs `/backup-db.sh loop` daily. It writes a gzipped tar of a SQLite snapshot plus the whole `/etc/bitwarden` tree to `/backups`. It is enabled by default (`BACKUP_DB=1`). With nothing mounted at `/backups`, the entrypoint warns at every start and each nightly run fails.

This stack sets `BACKUP_DB=0`. The supervisord program then exits with code 0 and the start warning disappears. Reasons for keeping the sidecar instead:

- Repository policy requires GPG-encrypted, ZSTD-compressed dumps with SHA1 checksums that `dccd.sh -B` checks for freshness. The built-in archives are not encrypted and include the data-protection keys.
- The built-in loop needs a writable `/backups` mount inside the hardened app container.
- It uses its own 32-day retention and has no `dccd.sh -B` freshness check or notifications.

### Sidecar (`bitwarden-db-backup`)

The sidecar (`tiredofit/db-backup` 4.1.100 with s6-overlay) snapshots `vault.db` with the SQLite Online Backup API. The snapshot is consistent even while Bitwarden is writing in WAL mode. Output is compressed with ZSTD, encrypted with `${DB_ENC_PASSPHRASE}`, and accompanied by a SHA1 checksum.

- **Mode**: `MANUAL` with `MANUAL_RUN_FOREVER=FALSE`: runs one backup and exits. The nightly CD script (`dccd.sh`) restarts the container fresh each run, and `dccd.sh -B` checks backup freshness.
- **Notifications**: Sends email notifications on backup success/failure via SMTP.
- **Source mount**: `./data` is mounted read-write, not `:ro`. SQLite can open the WAL-mode `vault.db` only when `vault.db-wal` and `vault.db-shm` exist or can be created, and Bitwarden deletes both files once its connections have been idle for a few minutes, so a read-only mount made backups fail intermittently ([#1420](https://github.com/DevSecNinja/truenas-apps/issues/1420)). `SHOW_OUTPUT=TRUE` logs the real `sqlite3` error; do not use `DEBUG_BACKUP_SQLITE3`, because its `set -x` tracing can write SMTP settings to the logs when a failure notification is sent. The sidecar runs as root on an end-of-life image with default capabilities, so this write access is a recorded risk acceptance until the db-backup v5 migration ([#1555](https://github.com/DevSecNinja/truenas-apps/pull/1555)):
    - **Impact**: a compromised or faulty sidecar can now modify or delete `vault.db`, the data-protection key ring, attachments and the IdentityServer certificate, not only read them. Every vault would become unusable until restored from the dataset's ZFS snapshots or the off-site copy, which works only while a clean copy is still within their retention (the off-site copy keeps prior versions for 14 days; see [Backup](../BACKUP.md#layer-3-off-site-azure-blob-cloud-sync)). Confidentiality does not change: the sidecar could already read all of `./data`.
    - **Exposure**: `isolated` (`scripts/image-exposure.sh`, 2026-12-22): `network_mode: none`, no router, no published port, egress `none`.
    - **Reachability**: no network connection reaches the sidecar. Its only input is the content of `vault.db`, which Bitwarden clients shape indirectly; the Online Backup API copies its pages without interpreting the vault data. It runs a single `backup-now` per deploy from a digest-pinned image and exits. Its writes to `./data` are SQLite's: it creates and removes `vault.db-wal`/`vault.db-shm`, and when it closes the last connection it checkpoints the WAL into `vault.db`, as Bitwarden itself would.
    - **Exploitation**: not a CVE, so CISA KEV and EPSS do not apply (checked 2026-12-22).
    - **Likelihood**: low (`isolated` tier).
    - **Risk**: low. The impact is high, but the likelihood is low and the data is recoverable from snapshots while a clean copy is within retention.
    - **Accepted** by the owner for [#1639](https://github.com/DevSecNinja/truenas-apps/pull/1639) on 2026-12-22 at 12:56, verbatim: "1639 risk for now is accepted as I believe I merged that PR."
- **Storage**: Backups are written to `./backups/db-backup/` (gitignored). Old backups are cleaned up after 48 hours (`DEFAULT_CLEANUP_TIME=2880`).
- **Network**: `network_mode: none`. The `./data` mount is read-write; see **Source mount** above.

### What the Sidecar Does Not Cover

The dump contains `vault.db` only. Bitwarden encrypts `User.Key` and `User.MasterPassword` at rest with the ASP.NET Core data-protection key ring. A dump restored without the matching key ring starts, but nobody can log in and no vault can be decrypted.

| Path | Contents | Classification |
| - | - | - |
| `./data/data-protection` | Data-protection key ring (`/etc/bitwarden/data-protection`) | Critical; a dump is unusable without it |
| `./data/attachments` | File attachments, including Send files in `attachments/send` | Critical mutable file state |
| `./data/identity.pfx` | IdentityServer signing certificate | Critical; losing it signs every client out |
| `./data/licenses` | License files | Critical mutable file state |
| `./data/logs` | Application logs | Regeneratable cache |

These paths, and `./backups`, live on the `vm-pool/apps/services/bitwarden` dataset. They are covered by the vm-pool 3-layer storage protection: ZFS snapshots, local replication, and off-site Azure sync. See [Persistent State Inventory](../BACKUP.md#additional-persistent-paths-in-covered-database-apps).

**Restore rule:** pair a dump with a key ring copy at least as new as the dump. ASP.NET Core keeps retired keys in the ring, so a newer ring can still unprotect older data. An older ring may lack a key created later. Attachments follow a different rule: keep the live tree and merge in missing files from a snapshot close to the dump. See [Restore Bitwarden](#restore-bitwarden) for the full procedure.

### Restore Bitwarden

The Bitwarden dump covers `vault.db` only. Bitwarden encrypts user keys and
master password hashes at rest with the ASP.NET Core data-protection key ring
in `./data/data-protection`. A restored database therefore needs a key ring
copy **at least as new as the dump**. ASP.NET Core keeps retired keys in the
ring, so a newer ring can still unprotect older data; an older ring may lack a
key created after it. A restore with the wrong key ring starts normally, but
nobody can log in or decrypt a vault.

Bitwarden has `admin_group_member=false` and its `./data` tree belongs to
`svc-app-bitwarden` (`3126:3126`), so the file operations below need `sudo`.
Run them from `/mnt/vm-pool/apps` on `svlnas` with
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. TrueNAS runs the app as the
Compose project `ix-bitwarden`; the `dccd-down` and `dccd-app` aliases use
that project name, so a plain `docker compose -f ... down` would leave the
live vault running.

1. Pause both scheduled DCCD cron jobs (hourly and nightly) in the TrueNAS
    UI and wait until no deployment is running (`pgrep -af dccd.sh` prints nothing). A scheduled
    run would otherwise redeploy `main` and reopen or back up a half-restored
    vault. Then stop the app so nothing holds `vault.db` or its WAL open:

    ```sh
    dccd-down bitwarden
    sudo docker ps --filter name=bitwarden --format '{{.Names}} {{.Status}}'
    ```

    The second command must print nothing.

2. Preserve the current state. Take a ZFS snapshot of the dataset (or copy
    `services/bitwarden/data` aside). This is the rollback point:

    ```sh
    sudo zfs snapshot vm-pool/apps/services/bitwarden@pre-restore-<timestamp>
    ```

3. Make sure `./data/data-protection` comes from a copy at least as new as the
    dump. The live key ring normally qualifies. If it is lost, first restore
    `./data/data-protection`, `./data/identity.pfx` and `./data/licenses` from
    a [ZFS snapshot](../BACKUP.md#selective-file-restore), the
    [local replica](../BACKUP.md#restore-from-replica) or the
    [off-site copy](../BACKUP.md#restore-from-azure-blob), choosing a recovery point at
    least as new as the dump:

    ```sh
    SNAP=/mnt/vm-pool/apps/services/bitwarden/.zfs/snapshot/<snapshot-name>/data
    sudo cp -a "$SNAP/data-protection" "$SNAP/identity.pfx" "$SNAP/licenses" \
      services/bitwarden/data/
    ```

    Attachments are never in the dump and need a different recovery point.
    The restored `vault.db` can reference attachment files that were deleted
    after the dump was taken, so neither the live tree nor a newer snapshot
    is guaranteed to have them. Keep the live `./data/attachments` tree, and
    merge in missing files from a snapshot taken close to the dump without
    overwriting existing files:

    ```sh
    ASNAP=/mnt/vm-pool/apps/services/bitwarden/.zfs/snapshot/<snapshot-near-dump>/data
    sudo rsync -a --ignore-existing "$ASNAP/attachments/" \
      services/bitwarden/data/attachments/
    ```

    Attachment files added after the chosen snapshot and not present in the
    live tree cannot be recovered.

4. Decrypt and decompress the dump in a restricted scratch directory outside
    the Git checkout. File names follow the tiredofit pattern
    `sqlite3_vault_YYYYMMDD-HHMMSS.sqlite3.zst.gpg`, each with a `.sha1`
    sidecar; replace `<dump>` with the actual base name. The commands read the
    passphrase without echo and pass it to `gpg` on a file descriptor, so it
    stays out of shell history and the process list. They work in bash and
    zsh:

    ```sh
    sha1sum -c <dump>.sqlite3.zst.gpg.sha1
    printf 'DB_ENC_PASSPHRASE: '; stty -echo; IFS= read -r BW_PASS; stty echo; echo
    printf '%s' "$BW_PASS" | gpg --batch --pinentry-mode loopback \
      --passphrase-fd 0 --output <dump>.sqlite3.zst \
      --decrypt <dump>.sqlite3.zst.gpg
    unset BW_PASS
    zstd -d <dump>.sqlite3.zst
    ```

5. Replace the database. Run this from the step 4 scratch directory; the live
    data path is absolute. Remove the stale `vault.db-wal` and `vault.db-shm`
    files, which belong to the old database. `vault.db.bak` alone lacks the
    removed WAL contents, so the step 2 snapshot remains the real rollback
    point. Then check the database's integrity before starting, and give the
    whole tree back to `3126:3126`: `bitwarden-init` re-applies this on start,
    and the rootless entrypoint refuses to start if any file has another owner:

    ```sh
    BW_DATA=/mnt/vm-pool/apps/services/bitwarden/data
    sudo mv "$BW_DATA/vault.db" "$BW_DATA/vault.db.bak"
    sudo rm -f "$BW_DATA/vault.db-wal" "$BW_DATA/vault.db-shm"
    sudo cp <dump>.sqlite3 "$BW_DATA/vault.db"
    sudo sqlite3 "$BW_DATA/vault.db" "PRAGMA integrity_check;"
    sudo chown -R 3126:3126 "$BW_DATA"
    ```

6. Start the app after `integrity_check` returns `ok`:

    ```sh
    dccd-app bitwarden
    ```

7. Log in to the web vault as an existing user and open an item. This is the
    only meaningful check: a healthy container and a passing
    `integrity_check` do not show that the key ring matches the dump. If
    login fails, stop the app with `dccd-down bitwarden` and check the key
    ring before changing anything else. Then download one attachment, since
    item reads do not check attachment files. Re-enable both DCCD cron jobs
    only after these checks succeed.

## First-Run Setup

1. Generate an installation ID and key at <https://bitwarden.com/host/> and save them.
2. Create the dataset `vm-pool/apps/services/bitwarden` in TrueNAS.
3. Create the `svc-app-bitwarden` group (GID 3126), then user (UID 3126) on the TrueNAS host. See [Infrastructure § TrueNAS Host Setup](../INFRASTRUCTURE.md#truenas-host-setup) for the standard creation order.
4. Populate `secret.sops.env` with the installation ID/key, admin emails, and SMTP settings, then encrypt it:

    ```sh
    sops -e -i services/bitwarden/secret.sops.env
    ```

5. Deploy. Visit `https://vault.${DOMAINNAME}` and register your account.
6. Once your account exists, set `BW_DISABLE_USER_REGISTRATION=true` in `secret.sops.env` and redeploy to disable further signups.

## Upgrade Notes

- **Image updates** are managed by Renovate. All three images (`bitwarden/lite`, `busybox`, `tiredofit/db-backup`) are pinned by tag and `@sha256:` digest.
- **Rootless mode** relies on upstream entrypoint support. Review release notes for entrypoint, supervisord or nginx path changes before accepting an upgrade, because only `/tmp` and the `./data` mounts are writable.
- **Database backups**: The `bitwarden-db-backup` sidecar produces encrypted, ZSTD-compressed SQLite Online Backup API snapshots of `vault.db` in `./backups/db-backup/` on every deploy cycle (see [Database Backup](#database-backup) above). The key ring, attachments, identity certificate and licenses rely on the dataset's ZFS snapshot, replication and off-site layers. An encrypted export from the Bitwarden web vault (`Settings → Export vault`) remains an optional extra copy.
- **Schema migrations** run automatically at container start. The entrypoint applies pending migrations against the SQLite file before launching `supervisord`.
- **Memory tuning**: the default `mem_limit: 1024m` is comfortable. Reduce via `MEM_LIMIT` if needed — Bitwarden Lite requires at least 200 MB.

## Rootless migration (owner steps)

This change ([#1291](https://github.com/DevSecNinja/truenas-apps/issues/1291), [#1292](https://github.com/DevSecNinja/truenas-apps/issues/1292)) moves the container from a root start to a rootless, read-only start and disables the built-in backup. The scheduled DCCD run deploys `main` automatically, so take the pre-change backup **before merging**. Run the commands on `svlnas` with `/mnt/vm-pool/apps/scripts/aliases.sh` sourced.

### Before merging: pre-change backup

1. Take a fresh application-level backup with the current stack and confirm a new encrypted dump exists:

    ```sh
    sudo docker start -a bitwarden-db-backup; echo "exit=$?"
    sudo ls -lt /mnt/vm-pool/apps/services/bitwarden/backups/db-backup | head -n 4
    ```

    Expect `exit=0` and a new `sqlite3_vault_<timestamp>.sqlite3.zst.gpg` with its `.sha1` file.

2. Snapshot the dataset. The snapshot holds `vault.db`, the data-protection key ring, attachments, `identity.pfx` and the dumps together, and is the rollback point:

    ```sh
    SNAP="pre-rootless-$(date +%Y%m%d-%H%M)"
    sudo zfs snapshot "vm-pool/apps/services/bitwarden@${SNAP}"
    sudo zfs list -t snapshot -o name,creation "vm-pool/apps/services/bitwarden@${SNAP}"
    echo "${SNAP}"
    ```

    Note the printed snapshot name for the rollback steps.

3. Record the current ownership and modes. `bitwarden-init` changes ownership to `3126:3126`:

    ```sh
    sudo stat -c '%a %u:%g %n' /mnt/vm-pool/apps/services/bitwarden/data \
      /mnt/vm-pool/apps/services/bitwarden/data/data-protection
    ```

4. Optional extra copy: export the vault from the web vault (**Settings → Export vault**, password-protected encrypted JSON) and store it offline.

### After merging: deploy and verify

1. Deploy the app:

    ```sh
    dccd-app bitwarden
    ```

    Expect `bitwarden-init` to exit `0` and `bitwarden` to become healthy.

2. Verify the rootless start and the disabled built-in backup:

    ```sh
    sudo docker exec bitwarden id
    sudo docker logs bitwarden 2>&1 | grep -c 'automatic backups will not run'
    sudo docker exec bitwarden supervisorctl status backup
    ```

    Expect `uid=3126 gid=3126`, a count of `0`, and `backup EXITED`.

3. Log in to `https://vault.${DOMAINNAME}`, open an existing item, and sync one desktop or mobile client.

4. Run the normal full deployment, which also runs the backup freshness check:

    ```sh
    dccd-all
    ```

    Expect it to finish without errors and `bitwarden-db-backup` to report exit code `0`.

### Rollback

Both paths were exercised in the synthetic test below.

- **Configuration only** (the vault works but something else is wrong): merge a revert PR of this change, then run `dccd-app bitwarden`. The previous root-start entrypoint re-chowns `./data` to `3126:3126` itself, and data written under the rootless configuration stays readable.
- **Data damaged:** this discards vault changes made after the snapshot.
    1. Merge the revert PR first, so the scheduled DCCD run does not redeploy the rootless configuration. Pause both DCCD cron jobs (hourly and nightly) in the TrueNAS UI until the restore is finished, and wait until `pgrep -af dccd.sh` prints nothing.
    2. Stop the app and restore `./data` from the pre-change snapshot (replace `<snapshot>` with the name from step 2 above):

        ```sh
        dccd-down bitwarden
        sudo rsync -a --delete \
          /mnt/vm-pool/apps/services/bitwarden/.zfs/snapshot/<snapshot>/data/ \
          /mnt/vm-pool/apps/services/bitwarden/data/
        dccd-app bitwarden
        ```

    3. Log in and open an item, then re-enable both DCCD cron jobs.

### Synthetic validation

Run on **2026-12-13** with rootless Podman 5.8.6 and the images pinned at the time (`bitwarden/lite` 2026.11.0, `tiredofit/db-backup` 4.1.100, `busybox` 1.38.0), using the container settings from `compose.yaml` on that date and synthetic data only. It is evidence for `bitwarden/lite` 2026.11.0, not for the 2026.11.3 digest `compose.yaml` pins now, and it predates the read-write sidecar mount from [#1420](https://github.com/DevSecNinja/truenas-apps/issues/1420): the sidecar ran with `./data` mounted `:ro`. A throwaway TLS proxy stood in for Traefik, and the official Bitwarden CLI 2026.11.2 did the logins and item reads, which decrypt the user key and every item.

| Step | Result |
| - | - |
| Previous config (root start, six added capabilities): register a user, create an item | Passed. The start log warned that automatic backups will not run (no `/backups` mount). |
| Pre-change backup: sidecar dump and dataset copy | Passed: encrypted `.sqlite3.zst.gpg` with `.sha1`, exit code `0` |
| `bitwarden-init` with only `CHOWN` on a `0700` directory owned by `3126` | Failed with `Permission denied`; passed with `CHOWN` and `DAC_OVERRIDE` |
| `bitwarden-init`, then rootless start on the same data | Passed: `uid=3126`, root filesystem read-only (`touch /etc/passwd` denied), only `/tmp` writable, no backup warning, supervisord `backup` program `EXITED` with `BACKUP_DB=0` |
| Log in, read the old item, create a second item | Passed |
| Sidecar backup under the rootless config | Passed: exit code `0`, encrypted dump with `.sha1` |
| Restore into a fresh directory: `./data` from the dataset copy without `vault.db`, `vault.db` from the decrypted dump (`sha1sum -c` OK, `integrity_check` ok), `bitwarden-init`, rootless start | Passed: login works and both items decrypt |
| Same dump restored **without** the key ring | Container healthy, login fails with HTTP 500, as expected |
| Rollback 1: previous config on the migrated data | Passed: login works and both items decrypt |
| Rollback 2: pre-change dataset copy with the previous config | Passed: login works and the original item decrypts |

This test does not cover the TrueNAS host, the Custom App wrapper, Traefik routing, SMTP, attachments, or the `dccd.sh -B` checker.

## 1Password Mirror

This vault also holds a copy of the owner's 1Password account. How to make
and check that copy, the server's field-length limits and how to diagnose a
failed import are in [1Password Mirror](../1PASSWORD-MIRROR.md).
