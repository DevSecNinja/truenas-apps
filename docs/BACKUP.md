# Backup Strategy

This page documents the 3-2-1 backup strategy for the TrueNAS home lab: three copies of data, on two different storage media, with one copy off-site. For host-level storage layout and dataset conventions, see [Infrastructure](INFRASTRUCTURE.md). For full rebuild procedures, see [Disaster Recovery](DISASTER-RECOVERY.md).

## Risk Assessment

| Pool           | Disks                             | Redundancy                   | Risk                                                                                          | Impact                                                               |
| -------------- | --------------------------------- | ---------------------------- | --------------------------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| `vm-pool`      | 1 × Samsung 970 Evo 2TB SSD       | **None**                     | Single-drive failure loses all app data, databases, secrets, and the git repo checkout        | **Critical** — all services down, data unrecoverable without backups |
| `archive-pool` | 2 × Seagate IronWolf 4TB (mirror) | Single-drive fault tolerance | Mirror degradation or double-drive failure loses media library, private photos, and documents | **High** — irreplaceable personal data at risk                       |

The vm-pool's lack of hardware redundancy makes cross-pool replication and off-site backup essential — not optional.

<!-- dprint-ignore -->
!!! danger "Known gap: TrueNAS VMs are NOT covered by off-site backup"
    ZFS VMs are stored as **zvols** (block devices), not regular files. rclone cannot
    read zvol data when traversing `/mnt/vm-pool/vms/`, so the `vm-pool-to-azure` Cloud
    Sync task silently skips the entire `vms/` directory without error.

    **What IS covered:** ZFS snapshots (Layer 1) and local replication to archive-pool
    (Layer 2) work correctly for zvols — `zfs send` includes zvol data. VMs survive an
    SSD failure but **not a total site loss (fire, theft).**

    **Current stance:** All VMs are treated as rebuildable. Any files inside a VM that
    must survive a site loss must be backed up out-of-band (e.g. copied to folders in `vm-pool/` or `archive-pool/`, which are picked up by Cloud Sync, or pushed to an external service directly from the VM).

    If a VM containing irreplaceable state is added in the future, revisit this with a VM-level backup agent.

---

## Recovery Objectives

| Metric                             | Target       | Rationale                                                                                                                                                              |
| ---------------------------------- | ------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **RPO** (Recovery Point Objective) | **24 hours** | Daily backups are sufficient for a home lab. Hourly snapshots on vm-pool provide finer granularity for local rollback.                                                 |
| **RTO** (Recovery Time Objective)  | **≤ 1 week** | DNS runs also on a separate Azure VM (svlazext), so core network services survive a NAS failure. Full app stack rebuild can be done over several days without urgency. |

**What these targets mean in practice:**

- A vm-pool SSD failure loses at most 24 hours of data (last replication to archive-pool).
- A total site loss (fire/theft) loses at most 24 hours of data across all categories (app data, private photos, and media).
- Full rebuild from Azure Blob takes up to a week due to download bandwidth and the manual TrueNAS setup steps in [Disaster Recovery](DISASTER-RECOVERY.md).

---

## Architecture Overview

```mermaid
flowchart LR
    subgraph NAS["TrueNAS (svlnas)"]
        VM["vm-pool/apps\n1× SSD 2TB\n(no redundancy)"]
        ARC["archive-pool\n2× 4TB mirror"]
    end

    subgraph Azure["Azure Blob Storage\n(encrypted uploads)"]
        B1["vm-pool\nCool tier"]
        B2["archive-private\nCool tier"]
        B3["archive-media\nCool → Cold"]
        B4["archive-pool\nCool tier"]
    end

    VM -- "Hourly\nsnapshots" --> VM
    ARC -- "Daily\nsnapshots" --> ARC
    VM -- "Daily 03:00\nZFS replication" --> ARC
    VM -- "Daily 04:00\nCloud Sync" --> B1
    ARC -- "Daily 05:00\nCloud Sync" --> B2
    ARC -- "Daily 06:00\nCloud Sync" --> B3
    ARC -- "Daily 07:00\nCloud Sync" --> B4
```

| Copy                  | Location                               | Protects against                 |
| --------------------- | -------------------------------------- | -------------------------------- |
| **1 — Original**      | vm-pool (SSD) or archive-pool (mirror) | —                                |
| **2 — Local replica** | archive-pool/replication (mirror)      | SSD failure, accidental deletion |
| **3 — Off-site**      | Azure Blob Storage (encrypted)         | Fire, theft, flood, ransomware   |

<!-- TODO: [backup] Add a second off-site destination using Restic to a separate cloud provider tech & provider diversification -->

---

## TrueNAS Host Backup

The backup layers below protect pool data, but the TrueNAS system configuration itself (users, groups, network settings, cron jobs, Cloud Sync credentials, SMART/scrub schedules) also needs to be backed up.

### System Configuration File

Export the TrueNAS config after initial setup and after every significant change:

1. Go to **System → General Settings → Manage Configuration → Download File**
2. Enable **Export Password Secret Seed** (required to restore on a different boot device)
3. Upload the downloaded `.tar` file to your online password manager, then **delete the local copy** (including from trash) — it contains sensitive credentials

Also save an initial **system debug file** (~6 MB `.tgz`) via **System → Advanced Settings → Save Debug** as a baseline reference. Upload it to the same password manager entry.

To include the config file in automated off-site backups, save it into the git repo tree (e.g. `/mnt/vm-pool/apps/truenas-config/`) so it gets picked up by the `vm-pool` Cloud Sync task. The file is client-side encrypted before upload.

### Boot Environments

Before major TrueNAS upgrades, create a boot environment (System → Boot → clone the current BE) as an OS-level rollback point. TrueNAS creates one automatically on upgrade, but a manual pre-upgrade snapshot is a safety net if the automatic one fails.

---

<!-- TODO: [backup] Evaluate pull-based off-site backup where a second ZFS host initiates replication -->

## Layer 1: ZFS Periodic Snapshots

Snapshots provide instant, zero-cost local rollback. They protect against accidental deletion, bad upgrades, application-level corruption, and ransomware. Snapshots are **read-only** — a compromised application or malware process cannot modify or delete them. Only a root/admin ZFS user can destroy snapshots, which is why off-site backup (Layer 3) remains essential. Snapshots do **not** protect against drive failure.

### Configuration

Create these tasks in TrueNAS → Data Protection → Periodic Snapshot Tasks. Use naming schema `auto-%Y-%m-%d_%H-%M` (TrueNAS default) and **Allow Empty Snapshots: Yes** on every task. Click **Run Now** (▶) on each task after creating it to take an initial snapshot and verify the task works — then confirm the snapshots appeared in Storage → Snapshots.

When multiple tasks fire at the same minute (e.g. daily + weekly both at midnight Sunday), TrueNAS creates one snapshot and assigns it the longest lifetime — no duplicates.

**vm-pool** — 4 tasks, Recursive: Yes, Exclude: _(none)_

| # | Schedule | Lifetime | Effective retention | Expected "Frequency" in TrueNAS UI |
| - | -------- | -------- | ------------------- | ---------------------------------- |
| 1 | Hourly   | 1 day    | 24 rolling hourlies | Every hour, every day              |
| 2 | Daily    | 1 month  | 30 rolling dailies  | At 00:00, every day                |
| 3 | Weekly   | 1 month  | 4 rolling weeklies  | At 00:00, only on Sunday           |
| 4 | Monthly  | 3 months | 3 rolling monthlies | At 00:00, on day 1 of the month    |

**archive-pool** — 3 tasks, Recursive: Yes, Exclude: `archive-pool/replication`

| # | Schedule | Lifetime | Effective retention | Expected "Frequency" in TrueNAS UI |
| - | -------- | -------- | ------------------- | ---------------------------------- |
| 5 | Daily    | 1 month  | 30 rolling dailies  | At 00:00, every day                |
| 6 | Weekly   | 2 months | 8 rolling weeklies  | At 00:00, only on Sunday           |
| 7 | Monthly  | 3 months | 3 rolling monthlies | At 00:00, on day 1 of the month    |

The documented tasks select the **pool level with Recursive enabled**. Coverage
of child datasets depends on the actual recursion and exclusion settings, not
just the selected pool. After adding datasets, verify snapshots exist for each
child, including the shared `vm-pool/homes` dataset. Personal homes are ordinary
directories within its snapshots, not child datasets with their own timelines; see
[Personal Home Protection](#personal-home-protection).

> **Exclude replication datasets**: The archive-pool tasks **must** exclude `archive-pool/replication` (and its children). Snapshotting a replication target creates namespace collisions that can break subsequent replication runs — the replication task expects to manage snapshots on its target exclusively.

### Cleaning Up Old Snapshots

When you delete a Periodic Snapshot Task, TrueNAS stops creating new snapshots but does **not** delete existing ones — they become unmanaged orphans that persist indefinitely. If you deleted previous tasks and want a clean slate before the new tasks take over:

```sh
# Review existing snapshots first
zfs list -t snapshot -r vm-pool
zfs list -t snapshot -r archive-pool

# Bulk-destroy all auto-* snapshots (DESTRUCTIVE — review the list above first)
zfs list -t snapshot -r -H -o name vm-pool | grep '@auto-' | xargs -n1 zfs destroy
zfs list -t snapshot -r -H -o name archive-pool | grep '@auto-' | xargs -n1 zfs destroy
```

Similarly, any replicated datasets from deleted Replication Tasks persist and must be destroyed manually before creating the new replication task.

### Selective File Restore

Snapshots are browsable as read-only directories:

```sh
# List available snapshots for a dataset
ls /mnt/vm-pool/apps/.zfs/snapshot/

# Copy a single file from a snapshot (no rollback needed)
cp /mnt/vm-pool/apps/.zfs/snapshot/auto-2026-04-11_03-00/services/outline/data/db/PG_VERSION ./restored-file

# Browse a specific app's snapshot
ls /mnt/vm-pool/apps/services/immich/.zfs/snapshot/
```

Child datasets have their own independent snapshot timelines (accessible via `.zfs/snapshot/` within each dataset mountpoint), so you can restore one app without affecting others.

### Snapshot-Protected App Recovery

`scripts/truenas-recover-app.sh` coordinates recovery of an **existing TrueNAS
Custom App** using the repository's reviewed Compose configuration. It
protects the current state **before Git sync or secret decryption**, preserving
the old service configuration and decrypted secrets within the dataset. It
does not restore an earlier backup or invent database-major migration
procedures. For Karakeep's approved Meilisearch migration and manual fallback, see
[Karakeep startup recovery](services/karakeep.md#meilisearch-upgrades-and-startup-recovery).

**Validation status:** the workflow below describes the implementation, not a
completed production recovery or a validated TrueNAS ZFS restore.

#### First Installation of Recovery Locking

<!-- dprint-ignore -->
!!! warning "Old DCCD processes cannot honor the new lock"
    Before fetching, merging, or installing the helper and locking changes on
    the host, pause scheduled DCCD jobs and let any existing deployment finish.
    Take a manual protective snapshot before updating the checkout: the helper
    cannot protect old configuration until its code is installed.
    Do not run `dccd-all` or `dccd-app karakeep` to obtain the helper: that
    could apply the migration before its protective snapshot exists.

1. Pause cron and other deployment automation, wait for active deployments to
    finish, and prevent manual app restarts.
2. Let the selected app's backup jobs finish, stop all its containers, and
    create and verify a recursive manual snapshot of its dedicated dataset.
    Preserve old configuration, decrypted secrets, data, and backups; record
    the old Git revision and container image references/IDs. For Karakeep,
    follow the first two steps of the
    [manual snapshot-first path](services/karakeep.md#manual-fallback-without-the-helper).
3. As the deployment user, install the reviewed repository changes **without
    deploying**. The helper, `scripts/lib/deployment-lock.sh`, and the matching
    `scripts/dccd.sh` changes must be present together in a clean checkout.
    After the manual snapshot, the existing alias provides a sync/decrypt-only
    bootstrap:

    ```bash
    source /mnt/vm-pool/apps/scripts/aliases.sh
    dccd-decrypt
    ```

    The updated `dccd.sh -D` skips deployment **and orphan cleanup**. When
    starting with older DCCD, this path relies on its built-in re-exec loading
    the changed `dccd.sh` before cleanup. Confirm that behavior in the version
    being replaced; otherwise install the reviewed changes through a Git-only
    update while automation remains paused. Sync/decrypt still changes Git,
    secrets, and registry login state; it is not read-only.
4. Run the helper below, retaining the manual bootstrap snapshot: the helper's
    own snapshot now sees the installed configuration, not the original
    pre-install files. If the helper remains unavailable, continue the manual
    fallback only with its verified protective snapshot. If a helper attempt
    fails, follow the failure handling below rather than bypassing its marker.
5. Re-enable the manually paused cron jobs only after recovery succeeds and
    application/backup acceptance checks pass. On failure, leave them paused.

After this one-time bootstrap, normal helper use does **not** require editing
cron or a separate manual snapshot: the shared lock and maintenance marker
coordinate DCCD, and the helper snapshots before syncing. Its cleanup command
does not manage the manual bootstrap snapshot.

#### Run Recovery

Run from the TrueNAS checkout as the **deployment user**, not with `sudo bash`.
The helper uses `sudo -v` and elevates Docker/ZFS operations itself. It expects
the existing `age.key`, registry credentials, Custom App configuration, and a
dedicated ZFS dataset with `mounted=yes` at the selected service directory.
Ambiguous matches and unrelated nested dataset mounts are rejected.

```sh
cd /mnt/vm-pool/apps
bash scripts/truenas-recover-app.sh karakeep
```

Generic syntax (substitute the service directory name and, for cleanup, the
exact snapshot printed by the helper):

```text
bash scripts/truenas-recover-app.sh <app>
bash scripts/truenas-recover-app.sh --cleanup <app> <exact printed snapshot>
```

`RECOVERY_WAIT_TIMEOUT` defaults to **900 seconds** and accepts a positive
integer of at most five digits. It controls bounded waits, not a total runtime
limit. A longer wait can be selected for Karakeep without changing Compose:

```sh
RECOVERY_WAIT_TIMEOUT=1800 bash scripts/truenas-recover-app.sh karakeep
```

The helper's sequence is:

1. Acquire the checkout-wide deployment lock and create a persistent
    `.dccd-maintenance` marker identifying the app and recovery snapshot.
2. Validate current storage coverage against the existing Compose model and
    container mounts, then wait for active selected-app backup jobs.
    Stop the selected project's containers, including orphaned services, and
    verify none remain running.
3. Recursively snapshot the dedicated dataset **before any Git sync or
    decryption**. `org.truenas-apps:recovery-revision` records the old Git
    `HEAD`; the snapshot retains the old service configuration and decrypted
    secrets alongside data and backups. Properties also record the app and
    pending status.
    `org.truenas-apps:recovery-images` stores JSON with pre-recovery container
    service names, image references, and image IDs for manual rollback planning.
    These records do not implement rollback.
4. Run an app-scoped DCCD `-D` sync/decrypt pass **without deploying or orphan
    cleanup**, under the inherited lock. Validate the target's storage coverage
    and strictly pull its images; a pull failure stops recovery.
    Resolve and persist the pulled image IDs in
    `org.truenas-apps:recovery-target-images` before freezing the new Git `HEAD` in
    `org.truenas-apps:recovery-target-revision`. Git/SOPS/shared configuration
    remain checkout-wide concerns, not an isolated per-app checkout.
5. Deploy that frozen source with app-scoped DCCD `-n -B -w` using the
    configured timeout: no second Git sync or image pull. Compare container
    image IDs against the retained inventory, not mutable tags. Check
    running/healthy services, successful one-shot exits, and backup
    completion from this attempt. Services without health checks receive only
    running-state verification. Meilisearch migration tasks receive a separate
    check, including before redeployment on retry. Detection recognizes
    `getmeili/meilisearch` with Docker Hub registry aliases or short repository
    spelling, using tags or digests; repository image conventions are unchanged.
6. Mark the snapshot complete and remove the marker only after those checks
    pass. Inspect application data/functionality and actual backup artifacts
    before accepting recovery or deleting the snapshot.

| Outcome                                | Deployment coordination                                                 | Snapshot handling                                                                                 |
| -------------------------------------- | ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- |
| Success                                | Marker removed; scheduled DCCD may run again                            | Retained indefinitely by the helper; no TTL                                                       |
| Failure after maintenance begins       | Marker remains; ordinary DCCD stays blocked                             | Any created snapshot is retained; no automatic rollback                                           |
| Retry before target revision is frozen | Helper may sync again under the shared lock                             | Reuses the original snapshot; target coverage and image pull must pass before freezing a revision |
| Retry after target revision is frozen  | Git revision and resolved target images must match; Git sync is skipped | Reuses the original snapshot; target validation and image pull are repeated, refusing image drift |

The kernel lock is released when its last inherited file descriptor closes,
but **`.dccd.lock` intentionally remains on disk**. Never delete it to
"unlock" recovery: recreating it would split coordination across different
inodes. A failed run's maintenance marker continues excluding DCCD.

The marker can remain after an initial validation failure before downtime or
snapshot creation; such a failure provides no recovery point. **Before the
first deployment attempt, sync, target-coverage, or image-pull failures leave
the app stopped**, with its pre-sync snapshot and marker retained. A later
retry can encounter containers already started by a previous deployment
attempt. Rerunning the same app is the default; it may resync until the target
revision is frozen.
Unsupported storage or intentionally abandoned recovery requires an
operator-reviewed resolution of source, container, and snapshot state, not
blindly removing the marker or changing the frozen target revision. If a
Meilisearch task is still processing, inspect/wait rather than interrupting it.

#### Scope and Explicit Cleanup

- Only the selected app is stopped; other apps keep running, but **all other
    DCCD operations for this checkout** are excluded during recovery.
    See [deployment coordination](INFRASTRUCTURE.md#existing-app-recovery-helper).
- The snapshot covers only the dedicated service dataset and its ZFS
    descendants, not shared configuration elsewhere, TrueNAS app metadata,
    or external media. Writable external bind mounts, named/anonymous volumes,
    and unrelated datasets mounted beneath the service directory are rejected.
    Do not assume this covers Immich's external media.
- Profile-based setups, local builds, and scaled services are unsupported;
    use a reviewed app-specific plan instead. Read-only external mounts are
    not backed up by this snapshot.
- The helper orchestrates **existing approved migration settings**.
    Other app-specific migrations still need compatible Compose configuration
    and manual data/functionality verification.
- Completion checks do not prove artifact encryption, decryption, integrity,
    or an isolated restore. Existing database backup policies and the
    [restore checks](#restore-a-database-dump) are unchanged.

After acceptance, copy the **exact cleanup command printed by the helper**.
Cleanup requires no active maintenance marker and accepts only a helper-owned
snapshot marked complete for that app. It removes that snapshot and matching
child snapshots, not datasets; it performs no rollback or recursive dataset
destruction. It does not delete older/manual snapshots automatically. Retain
earlier known-good recovery points and monitor snapshot space separately from
the database sidecars' 48-hour artifact retention.

### Pre-Destroy Safety Snapshots

The [App Destroy Helper](INFRASTRUCTURE.md#app-destroy-helper) (`destroy-app`)
handles snapshots differently from the recovery helper above.

- **Default wipe:** before wiping `./data`, it takes a ZFS snapshot named
    `<dataset>@pre-destroy-<UTC timestamp>-<pid>` with the user properties
    `org.truenas-apps:destroy-app` and `org.truenas-apps:destroy-mode`. The
    helper never removes it. Local `./backups` are wiped only with
    `--include-backups`.
- **`--purge`:** no snapshot is taken, because it would be destroyed together
    with the dataset. Local `./backups` (including `db-backup` dumps) are lost
    with the dataset. Confirm that the periodic snapshots are replicated and
    that fresh application-level backups exist **before** purging. The helper
    refuses a purge when a `*-db-backup` service has no completed dump
    (non-empty, newer than 48 hours, with a non-empty sibling `<dump>.sha1`) under
    `./backups/db-backup`, and when `compose.yaml` is missing so backups cannot
    be classified (override for both: `--skip-backup-check`). It also refuses
    datasets that still have snapshots unless `--recursive` is given, because
    those snapshots are the 3-2-1 backups. Run the purge before the retirement
    PR is merged, because the helper needs the app in `truenas-apps.json`.

List and remove leftover pre-destroy snapshots after you have verified the app:

```sh
zfs list -t snapshot -o name,org.truenas-apps:destroy-app,org.truenas-apps:destroy-mode -r vm-pool/apps/services/<app>
sudo zfs destroy <dataset>@pre-destroy-<timestamp>-<pid>
```

Use the exact snapshot name printed by the helper. A snapshot also holds the old decrypted `.env` files, so remove it once it is no longer needed.

---

## Layer 2: Local Cross-Pool Replication

Replication copies vm-pool snapshots to the mirrored archive-pool, providing hardware redundancy for the single-SSD vm-pool. This is the **highest-priority** backup layer.

### Configuration

1. Create the **parent container** dataset in TrueNAS → Datasets → Add Dataset. The replication task will create the child (`vm-pool`) automatically on first run — do not pre-create it.

    | Setting            | Value                                                                                  |
    | ------------------ | -------------------------------------------------------------------------------------- |
    | Parent             | `archive-pool`                                                                         |
    | Name               | `replication`                                                                          |
    | Dataset Preset     | Generic                                                                                |
    | Compression        | Inherit (LZ4 from archive-pool — adequate for a container dataset)                     |
    | Enable Atime       | Off                                                                                    |
    | Snapshot Directory | `--` (Inherit — resolves to Invisible; `.zfs` accessible by path but hidden from `ls`) |
    | ACL Type           | Off (plain Unix permissions; safe — does not propagate to replicated child datasets)   |
    | ACL Mode           | Discard                                                                                |
    | Exec               | Off                                                                                    |
    | Encryption         | **None** — do not encrypt the container. The replicated child receives its encryption  |
    |                    | state from the replication stream (`vm-pool/apps` is ZFS-encrypted, so the replica     |
    |                    | arrives encrypted automatically)                                                       |

2. Create a Replication Task in TrueNAS → Data Protection → Replication Tasks (use Advanced mode):

    | Setting                                    | Value                                                                                                                                       |
    | ------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------- |
    | Name                                       | `vm-pool → archive-pool`                                                                                                                    |
    | Transport                                  | LOCAL                                                                                                                                       |
    | Allow Blocks Larger than 128KB             | Yes — improves throughput for large datasets                                                                                                |
    | Allow Compressed WRITE Records             | Yes — sends blocks pre-compressed, faster and lower CPU                                                                                     |
    | Source                                     | `vm-pool`                                                                                                                                   |
    | Recursive                                  | Yes                                                                                                                                         |
    | Include Dataset Properties                 | Yes — replicates compression, atime, etc.                                                                                                   |
    | Full Filesystem Replication                | No                                                                                                                                          |
    | Periodic Snapshot Tasks                    | Select all 4 vm-pool snapshot tasks                                                                                                         |
    | Only Replicate Snapshots Matching Schedule | No — replicates all snapshots from all 4 tasks (hourly, daily, weekly, monthly); enabling this would skip all but the 03:00 daily snapshots |
    | Save Pending Snapshots                     | No                                                                                                                                          |
    | Destination                                | `archive-pool/replication/vm-pool` (created automatically on first run)                                                                     |
    | Destination Dataset Read-only              | REQUIRE — prevents accidental writes to the replica                                                                                         |
    | Encryption                                 | No — source encryption is carried in the replication stream automatically                                                                   |
    | Replication from scratch                   | No                                                                                                                                          |
    | Snapshot Retention Policy                  | Same as Source — replica prunes in sync with source task lifetimes                                                                          |
    | Run Automatically                          | Yes                                                                                                                                         |
    | Schedule                                   | Daily at 03:00                                                                                                                              |

    Replication is strictly one-way: vm-pool → archive-pool/replication/vm-pool. The archive-pool snapshot tasks snapshot archive-pool's own datasets (private, content) independently — none of that flows through this task.

3. Run the task manually once to complete the initial full replication (this may take a while on first run). Subsequent runs are incremental (only changed blocks).

### Restore from Replica

If vm-pool fails:

1. Replace the failed SSD and create a new `vm-pool` pool
2. Create the `vm-pool/apps` dataset (with encryption — see [Disaster Recovery § Step 1](DISASTER-RECOVERY.md#step-1-create-zfs-datasets))
3. Create a one-time Replication Task in reverse: `archive-pool/replication/vm-pool` → `vm-pool`
4. Continue with [Disaster Recovery § Step 2](DISASTER-RECOVERY.md#step-2-create-users-and-groups) onward

---

## Layer 3: Off-Site — Azure Blob Cloud Sync

Cloud Sync tasks upload encrypted copies to Azure Blob Storage, providing geographic disaster recovery (fire, theft, flood).

### Azure Storage Account Setup

Create a **new** Storage Account (e.g. `truenasbackupsprod`). Version-level immutability **must be enabled at account creation** — it cannot be added to an existing account.

**Basics tab:**

| Setting          | Value                                                                                                                      |
| ---------------- | -------------------------------------------------------------------------------------------------------------------------- |
| Storage type     | Azure Blob Storage or Azure Data Lake Storage Gen 2                                                                        |
| Primary workload | Backup & Archive                                                                                                           |
| Performance      | Standard                                                                                                                   |
| Redundancy       | LRS (locally redundant — cost-effective for backup; RA-GRS adds cost for no benefit since ZFS replication is the HA layer) |

**Advanced tab:**

| Setting                             | Value                                                              |
| ----------------------------------- | ------------------------------------------------------------------ |
| Storage account key access          | Enabled (required — TrueNAS Cloud Sync only supports account keys) |
| Permitted scope for copy operations | From storage accounts in the same Microsoft Entra tenant           |
| Access tier                         | Cool                                                               |

**Networking tab:**

| Setting               | Value                                                                                   |
| --------------------- | --------------------------------------------------------------------------------------- |
| Public network access | Enabled from selected virtual networks and IP addresses                                 |
| IP allowlist          | Add the external IP of your home network (shared by both client and TrueNAS behind NAT) |
| Routing preference    | Microsoft network routing                                                               |

> **Dynamic IP risk**: Home ISPs typically assign dynamic IPs. If your external IP changes, Cloud Sync will fail with 403 errors. Update the firewall allowlist when your IP changes, or switch to "Enable from all networks" if this becomes a maintenance burden (still protected by account key + blob versioning + soft delete).

**Data Protection tab:**

| Setting                              | Value                                                                                                                                                                                 |
| ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Point-in-time restore for containers | **Disabled** — incompatible with version-level immutability                                                                                                                           |
| Soft delete for blobs                | Enabled — 14 days                                                                                                                                                                     |
| Soft delete for containers           | Enabled — 7 days                                                                                                                                                                      |
| Soft delete for file shares          | Enabled — 7 days (not used, but harmless)                                                                                                                                             |
| Enable versioning for blobs          | Enabled                                                                                                                                                                               |
| Enable blob change feed              | Enabled, keep all logs (audit trail of all create/modify/deletes)                                                                                                                     |
| Enable version-level immutability    | **Enabled** (Access control section) — enables WORM capability per container; no container policies are currently active (see [Step 2](#step-2--worm-retention-policies-not-applied)) |

**Encryption tab:**

| Setting                   | Value                                                                  |
| ------------------------- | ---------------------------------------------------------------------- |
| Encryption key management | Microsoft-managed keys                                                 |
| Infrastructure encryption | Enabled (double encryption at infrastructure layer — defense-in-depth) |

> **Important**: Version-level immutability (the account-level WORM capability) cannot be disabled once enabled. No container-level retention policies are currently configured — see [Step 2](#step-2--worm-retention-policies-not-applied) for the reasoning.

#### Step 1 — Create Four Containers

For each container, use Azure Portal → Storage Account → Data Storage → Containers → **+ Container**:

| Container         | Anonymous access level | Notes                                                        |
| ----------------- | ---------------------- | ------------------------------------------------------------ |
| `vm-pool`         | Private                | Apps, VMs, db dumps, secrets, config (whole pool)            |
| `archive-pool`    | Private                | Catch-all: docs, config — excl. replication/media/private/dl |
| `archive-private` | Private                | Immich photos, private documents                             |
| `archive-media`   | Private                | Media library (movies, music, TV, YouTube)                   |

Settings per container:

- **Anonymous access level**: Private (disabled at account level)
- **Encryption scope**: leave empty (uses the account default)
- **Enable version-level immutability support**: checked (inherited from account, cannot be unchecked)

#### Step 2 — WORM Retention Policies (Not Applied)

No container-level time-based retention policies are configured on any container.

**Why:** rclone (used by TrueNAS Cloud Sync) issues hard delete calls when propagating deletions in SYNC mode. Azure rejects these calls with a 409/412 error when a WORM policy is active — even if the deletion is intentional and the credential is valid. This causes the Cloud Sync task to fail every night for every file deleted from the NAS within the WORM retention window. There is no rclone flag to ignore only WORM-blocked deletes; `--ignore-errors` suppresses all errors, which masks real failures.

Policies were added initially (30 days on `vm-pool`, 90 days on `archive-private`) and removed on 2026-04-13 after observing the first run errors.

The account-level version-level immutability capability remains enabled — this is permanent and cannot be undone. If a WORM-compatible backup tool is adopted in the future (e.g. Restic, which uses an append-only model and never issues deletes during a backup run), per-container policies can be re-added at that time.

For now, ransomware protection relies on blob versioning, 14-day soft delete, and the resource lock. See [Azure-Side Ransomware Protection](#azure-side-ransomware-protection).

#### Step 3 — Verify Blob and Container Soft Delete

Blob soft delete (14 days) and container soft delete (7 days) were already configured during [storage account creation](#azure-storage-account-setup) on the Data Protection tab. Verify the settings are active:

Azure Portal → Storage Account → Data management → **Data protection** → under **Recovery**:

| Setting                           | Expected value |
| --------------------------------- | -------------- |
| Enable soft delete for blobs      | Enabled        |
| Days to retain deleted blobs      | **14**         |
| Enable soft delete for containers | Enabled        |
| Days to retain deleted containers | **7**          |

These are account-level settings — they apply to all containers equally.

#### Step 4 — Lifecycle Management for `archive-media`

Navigate to Storage Account → Data Management → **Lifecycle management** → switch to **Code view** and paste the following policy JSON:

```json
{
  "rules": [
    {
      "name": "archive-media-tier-to-cold",
      "enabled": true,
      "type": "Lifecycle",
      "definition": {
        "actions": {
          "baseBlob": {
            "tierToCold": {
              "daysAfterModificationGreaterThan": 7
            }
          }
        },
        "filters": {
          "blobTypes": ["blockBlob"],
          "prefixMatch": ["archive-media/"]
        }
      }
    },
    {
      "name": "archive-media-delete-old-versions",
      "enabled": true,
      "type": "Lifecycle",
      "definition": {
        "actions": {
          "version": {
            "delete": {
              "daysAfterCreationGreaterThan": 7
            }
          }
        },
        "filters": {
          "blobTypes": ["blockBlob"],
          "prefixMatch": ["archive-media/"]
        }
      }
    }
  ]
}
```

Two rules in this policy:

| Rule                                | What it does                          | Condition                                                                                              |
| ----------------------------------- | ------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| `archive-media-tier-to-cold`        | Cool → Cold after 7 days              | Still online (ms access, no rehydration), ~half the cost of Cool                                       |
| `archive-media-delete-old-versions` | Delete previous versions after 7 days | Blob versioning is mandatory (account-level) but media doesn't need version history — keeps costs flat |

Archive tier is not used — at current data volumes (< 4 TB) the savings over Cold (~$10/month) don't justify the 180-day minimum retention and hours-long rehydration delay. This can be revisited if media grows significantly.

#### Step 5 — Create Cloud Credential

Create a Cloud Credential in TrueNAS → Credentials → Cloud Credentials using a **Storage Account access key**. TrueNAS Cloud Sync only supports account keys for Azure Blob Storage.

Account keys are data-plane credentials — they grant full read/write/delete access to blob data (including blob versions), but they **cannot** modify storage account settings (management plane). This means a compromised key cannot disable versioning, remove resource locks, or delete the account. The gap — that account keys _can_ delete individual blob versions — is closed by version-level immutability (WORM retention policies). See [Azure-Side Ransomware Protection](#azure-side-ransomware-protection).

### Cloud Sync Tasks

Create these tasks in TrueNAS → Data Protection → Cloud Sync Tasks → **Add**. Switch to **Advanced** mode. All four tasks share the same credential, encryption settings, and advanced options — only the fields listed per task differ.

#### Task A — `vm-pool-to-azure`

**Transfer:**

| Field           | Value              |
| --------------- | ------------------ |
| Description     | `vm-pool-to-azure` |
| Direction       | PUSH               |
| Transfer Mode   | SYNC               |
| Directory/Files | `/mnt/vm-pool`     |

**Remote:**

| Field      | Value                                  |
| ---------- | -------------------------------------- |
| Credential | _(your Azure Blob Storage credential)_ |
| Container  | `vm-pool`                              |
| Folder     | `/`                                    |

**Control:**

| Field    | Value               |
| -------- | ------------------- |
| Schedule | Custom: `0 4 * * *` |
| Enabled  | Yes                 |

**Advanced Options:**

| Field                                   | Value            |
| --------------------------------------- | ---------------- |
| Use Snapshot                            | No               |
| Create empty source dirs on destination | No               |
| Follow Symlinks                         | No               |
| Pre-script                              | _(empty)_        |
| Post-script                             | _(empty)_        |
| Exclude                                 | `iso/` ↵ `.zfs/` |

**Advanced Remote Options:**

| Field               | Value                     |
| ------------------- | ------------------------- |
| Use --fast-list     | No                        |
| Remote Encryption   | Yes                       |
| Filename Encryption | No                        |
| Encryption Password | _(from password manager)_ |
| Encryption Salt     | _(from password manager)_ |
| Transfers           | Low Bandwidth (4)         |
| Bandwidth Limit     | _(empty)_                 |

Covers files under `vm-pool`: apps, personal homes, db dumps, secrets, and the
git repo (not VM zvol contents; see the known gap above). Verify new homes,
including hidden files, are present remotely as described in
[Personal Home Protection](#personal-home-protection). `iso/` is excluded —
installer images have no restore value. All content is client-side encrypted
before upload. The documented TrueNAS cron runs `dccd.sh` every 15 minutes
with `-f`, so its one-shot database backup containers may run on every forced
full deployment. The latest successful dumps present when this task starts
are included in Cloud Sync.

---

#### Task B — `archive-private-to-azure`

**Transfer:**

| Field           | Value                       |
| --------------- | --------------------------- |
| Description     | `archive-private-to-azure`  |
| Direction       | PUSH                        |
| Transfer Mode   | SYNC                        |
| Directory/Files | `/mnt/archive-pool/private` |

**Remote:**

| Field      | Value                                  |
| ---------- | -------------------------------------- |
| Credential | _(your Azure Blob Storage credential)_ |
| Container  | `archive-private`                      |
| Folder     | `/`                                    |

**Control:**

| Field    | Value               |
| -------- | ------------------- |
| Schedule | Custom: `0 5 * * *` |
| Enabled  | Yes                 |

**Advanced Options:**

| Field                                   | Value     |
| --------------------------------------- | --------- |
| Use Snapshot                            | No        |
| Create empty source dirs on destination | No        |
| Follow Symlinks                         | No        |
| Pre-script                              | _(empty)_ |
| Post-script                             | _(empty)_ |
| Exclude                                 | `.zfs/`   |

**Advanced Remote Options:** _(same as Task A)_

Immich photos and private documents. Highest WORM retention (90 days) — irreplaceable personal data.

---

#### Task C — `archive-media-to-azure`

**Transfer:**

| Field           | Value                             |
| --------------- | --------------------------------- |
| Description     | `archive-media-to-azure`          |
| Direction       | PUSH                              |
| Transfer Mode   | SYNC                              |
| Directory/Files | `/mnt/archive-pool/content/media` |

**Remote:**

| Field      | Value                                  |
| ---------- | -------------------------------------- |
| Credential | _(your Azure Blob Storage credential)_ |
| Container  | `archive-media`                        |
| Folder     | `/`                                    |

**Control:**

| Field    | Value               |
| -------- | ------------------- |
| Schedule | Custom: `0 6 * * *` |
| Enabled  | Yes                 |

**Advanced Options:**

| Field                                   | Value     |
| --------------------------------------- | --------- |
| Use Snapshot                            | No        |
| Create empty source dirs on destination | No        |
| Follow Symlinks                         | No        |
| Pre-script                              | _(empty)_ |
| Post-script                             | _(empty)_ |
| Exclude                                 | `.zfs/`   |

**Advanced Remote Options:** _(same as Task A)_

Full media library. No WORM retention — old versions cleaned up by lifecycle rule after 7 days. Lifecycle policy moves blobs to Cold tier after 7 days. `downloads/` is not under `media/` so it's excluded by path scope.

---

#### Task D — `archive-pool-to-azure`

**Transfer:**

| Field           | Value                   |
| --------------- | ----------------------- |
| Description     | `archive-pool-to-azure` |
| Direction       | PUSH                    |
| Transfer Mode   | SYNC                    |
| Directory/Files | `/mnt/archive-pool`     |

**Remote:**

| Field      | Value                                  |
| ---------- | -------------------------------------- |
| Credential | _(your Azure Blob Storage credential)_ |
| Container  | `archive-pool`                         |
| Folder     | `/`                                    |

**Control:**

| Field    | Value               |
| -------- | ------------------- |
| Schedule | Custom: `0 7 * * *` |
| Enabled  | Yes                 |

**Advanced Options:**

| Field                                   | Value                                                                                            |
| --------------------------------------- | ------------------------------------------------------------------------------------------------ |
| Use Snapshot                            | No                                                                                               |
| Create empty source dirs on destination | No                                                                                               |
| Follow Symlinks                         | No                                                                                               |
| Pre-script                              | _(empty)_                                                                                        |
| Post-script                             | _(empty)_                                                                                        |
| Exclude                                 | `replication/` ↵ `content/media/` ↵ `private/` ↵ `content/downloads/` ↵ `TimeMachine/` ↵ `.zfs/` |

**Advanced Remote Options:** _(same as Task A)_

Catch-all for everything on `archive-pool` not captured by Tasks B and C, including the
operator-created `archives/` dataset when unlocked.
Excludes: `replication/` (ZFS replication target), `content/media/` (Task C), `private/`
(Task B), `content/downloads/` (transient), `TimeMachine/` (already a Mac backup), and
`.zfs/` (snapshot directories). The documented exclusions do not name `archives/`;
confirm the actual host filters and follow [Historical Archive Protection](#historical-archive-protection).
No WORM retention is active — versioning and soft delete offer limited recovery, not
permanent or immutable archive retention.

---

#### Cloud Sync Notes

**Exclude trailing slashes**: Every exclude entry must end with `/` (e.g. `.zfs/`, not `.zfs`). In rclone, the trailing slash marks it as a directory filter — without it, rclone may still recurse into the directory. The ↵ symbol above means press Enter between each exclude entry in the TrueNAS UI.

**Encryption**: Use the same password and salt across all four tasks (simpler key management) or unique ones per task (stronger isolation). **Store the password and salt in your password manager** — without them, encrypted blobs cannot be restored. Leave **Filename Encryption** deselected — plaintext filenames allow browsing and verifying backups in Azure Portal, but names remain visible even though content is encrypted. Use neutral filenames for sensitive exports.

**Use Snapshot**: Disabled on all tasks. TrueNAS only supports this on leaf datasets with no child datasets. Pool-level paths have nested children, producing the error _"This option is only available for datasets that have no further nesting."_ Database sidecars provide per-engine recovery points, but live file sync does not coordinate databases with separate file state. In particular, Open Archiver requires a [coordinated checkpoint](#coordinated-open-archiver-checkpoint) for its database, archive files, and any queue state being restored.

**Exclusions**: `archive-pool/content/downloads/` and `archive-pool/TimeMachine/` are excluded — transient downloads have no backup value, and Time Machine backups are already a redundant copy of a Mac.

**Notifications**: Enable email notifications on task failure for all four tasks.

### Azure-Side Ransomware Protection

Blob versioning and soft delete protect against accidents, but a compromised account key could delete individual blob versions, removing the recovery points. Two hardening layers close this gap:

<!-- dprint-ignore -->
!!! warning "No WORM retention policies are active"
    Container-level time-based retention policies were intentionally removed because
    rclone SYNC mode issues hard deletes that Azure rejects when WORM is active, causing
    nightly task failures for every file deleted from the NAS. See
    [Step 2](#step-2--worm-retention-policies-not-applied) for full context.

    WORM-based immutability will be reconsidered when a WORM-compatible backup tool
    (such as Restic) is adopted — see [issue #154](https://github.com/DevSecNinja/truenas-apps/issues/154).

**1. Blob versioning + soft delete**

Blob versioning is enabled at the account level. Every overwrite creates a new current version; the previous version is retained for 14 days by soft delete. A compromised account key can delete the current version, but it becomes a soft-deleted previous version — still recoverable from Azure Portal or via API within the retention window.

How this protects against ransomware:

- Ransomware encrypts all NAS files → Cloud Sync uploads the encrypted versions as new current versions → the pre-encryption versions become soft-deleted previous versions → recoverable for 14 days
- A compromised account key cannot disable versioning or extend the soft delete window (management-plane operations)

The 14-day window is shorter than a WORM policy would provide. This is an accepted trade-off until a WORM-compatible backup tool is in place.

**2. Resource lock on the Storage Account**

In Azure Portal → Storage Account → Settings → Locks, create:

| Setting   | Value               |
| --------- | ------------------- |
| Lock name | `backup-protection` |
| Lock type | Delete              |

The lock prevents deletion of the storage account and its containers — even by users with Owner role. It must be manually removed before any destructive operation, adding a deliberate step that automated ransomware cannot perform. Account keys (data-plane) cannot remove locks (management-plane).

**Note on container soft delete**

Container soft delete (7 days) was already configured during [storage account creation](#azure-storage-account-setup) and verified in [Step 3](#step-3--verify-blob-and-container-soft-delete). This recovers an entire container if it is deleted — separate from blob-level soft delete.

**Recovery after a ransomware event:**

1. Identify the last clean version timestamp (before encryption date)
2. In Azure Portal, browse blob versions for the affected container
3. For each blob, select the last clean version → **Make current version**
4. Or use rclone/Cloud Sync Pull filtered by version timestamp to bulk-restore

### Restore from Azure Blob

1. Create a Cloud Sync task in **Pull** direction pointing at the desired Azure container
2. Set a local destination path (e.g. `/mnt/vm-pool/apps-restore/` or the final dataset directly)
3. Enable encryption with the same passphrase and salt used during upload
4. Run the task — TrueNAS decrypts blobs during download

For selective restore, use the **rclone** CLI directly on the TrueNAS host:

```sh
# List files in the encrypted remote (decrypted view)
rclone ls azure-crypt:vm-pool/apps/services/outline/backups/

# Copy a single directory
rclone copy azure-crypt:vm-pool/apps/services/outline/backups/ /mnt/vm-pool/apps/services/outline/backups/
```

This requires configuring an rclone remote with the crypt wrapper and appropriate credentials. See the [rclone crypt documentation](https://rclone.org/crypt/).

For the `archive-media` container, blobs move from Cool to Cold tier after 7 days via lifecycle policy. Cold tier is still online — blobs can be downloaded directly without rehydration, just like Cool tier blobs.

---

## Historical Archive Protection

The operator confirmed creation and ACL setup of `archive-pool/archives` on **2026-09-13**;
backup coverage has not yet been verified. See
[Historical Archives over SMB](INFRASTRUCTURE.md#historical-archives-over-smb)
for setup status, private ACLs, and safe imports. Classify these imported exports as
**critical retained file state / external historical archives**: they are original backup
files, not running databases. No live-database backup sidecar is required.

Expected coverage under the documented configuration:

- **Local snapshots:** the recursive `archive-pool` tasks exclude only `replication`,
    so they include `archives`. Retention is daily for **1 month**, weekly
    for **2 months**, and monthly for **3 months**; there are no hourly snapshots.
- **Off-site:** [Task D — `archive-pool-to-azure`](#task-d-archive-pool-to-azure)
    runs daily at **07:00**, in **SYNC** mode to the Azure `archive-pool` container.
    Contents are client-side encrypted; **filename encryption is off**, so use neutral
    filenames for sensitive files. No new Azure task is needed if the actual filters
    match the documented configuration.
- **Limits:** the mirror is hardware redundancy, not an independent backup, and snapshots
    share the pool's failure domain. Layer 2 only replicates `vm-pool` to `archive-pool`;
    it does **not** replicate `archives` back to `vm-pool`. SYNC mirrors deletions;
    Azure versioning/soft delete are limited recovery mechanisms, not immutable retention.

Retain imported archive files until deliberate manual cleanup; do not apply the sidecars'
48-hour dump cleanup policy to this dataset. Snapshot expiry is separate from file retention.

After each ingest, before declaring the files protected or deleting source originals:

1. Confirm the dataset is unlocked and the host's recursive snapshot tasks and Task D are
    enabled. Check their actual source, exclusions, and any additional filters include
    `archives`; this guide alone is not evidence of host configuration.
2. Finish copying, verify source/destination hashes or representative readback/restore,
    then run an archive-pool snapshot task and Task D. Confirm a snapshot exists for
    `archive-pool/archives`, Cloud Sync succeeds, and the expected off-site files are present.
3. Restore a sample from the Azure `archive-pool` container's `archives/` directory to an
    **isolated target** using [Restore from Azure Blob](#restore-from-azure-blob).
    Decrypt with the Cloud Sync password/salt, then the independent client encryption
    key if used. Verify hashes and a representative application restore before source cleanup.

For local recovery, copy individual files from
`/mnt/archive-pool/archives/.zfs/snapshot/<snapshot-name>/` into an isolated restore target,
or use the Azure procedure above. Verify the recovered files before copying selected files
back over SMB. **Do not roll back the entire archive dataset** to recover a single archive.

---

## Personal Home Protection

The [Personal Home Folders](HOME-FOLDERS.md) design is native TrueNAS storage,
not an app. **Home configuration, backup coverage, and restores have not been
tested on the live host.** The following is the required operator acceptance
procedure, not a claim that the documented tasks already protect new homes.

One `vm-pool/homes` snapshot includes **all users' ordinary home directories**.
They share the dataset's snapshot schedule, replication policy, and encryption
root; there are no per-user snapshots or independent rollbacks. User quotas
limit ownership-based live usage, not per-user snapshot-retention space.
Monitor shared snapshot growth, the dataset quota, and pool reserve.

| Path under `/mnt/vm-pool/homes/<username>`                      | Classification                                                  | Protection                                                  |
| --------------------------------------------------------------- | --------------------------------------------------------------- | ----------------------------------------------------------- |
| `.ssh`, `.config`, shell dotfiles, other personal configuration | Critical mutable file state, including credentials/SSH material | Snapshots, replication, encrypted off-site copy             |
| `Files/`                                                        | Critical mutable file state (personal documents)                | Same layers; SMB access does not change backup requirements |
| Proven regeneratable cache paths only                           | Regeneratable cache                                             | Optional narrowly scoped exclusion after review             |

Do not exclude all hidden files or `.config` as caches. No databases are
introduced and no database backup sidecar is needed. If a user later runs a
live database in a home, require a separate reviewed application-consistent
backup; file sync and raw snapshots alone are not that backup.

### Verify Home Coverage

1. Confirm the shared `vm-pool/homes` dataset is mounted/unlocked. Check the actual
    **recursive** `vm-pool` snapshot tasks, exclusions, and snapshots for
    `homes`, then find each user's ordinary directory inside those snapshots.
    Do not look for a separate snapshot per username dataset. The documented
    retention is hourly for 1 day, daily/weekly for 1 month, and monthly for
    3 months, shared by all homes.
2. Check the actual recursive replication source, selected snapshots,
    exclusions, destination, and successful runs. The documented daily
    **03:00** task targets `archive-pool/replication/vm-pool`; verify the
    `archive-pool/replication/vm-pool/homes` dataset and its snapshots contain
    all users' ordinary directories.
    Protect destination permissions and retain the read-only replication
    target; do not expose backup copies in SMB shares.
3. Verify [Task A](#task-a-vm-pool-to-azure), daily at **04:00**, reads the
    unlocked shared dataset and uploads each user's files to the Azure
    `vm-pool` container's `homes/<username>/` prefix. Inspect filters and actual
    remote contents for **hidden files, SSH configuration, and `Files`**, not
    just a successful pool-level task.
    The documented exclusions are `iso/` and `.zfs/`; do not accidentally
    broaden these to personal configuration.
4. Protect backup destination access and store the shared encryption root's
    ZFS unlock keys, Cloud Sync password/salt, and recovery credentials
    independently of the NAS.
    Contents are encrypted but **filenames are not**. SYNC propagates
    deletions; versioning/soft delete are not immutable retention.
5. Export the updated [system configuration and password secret seed](#system-configuration-file).
    Securely record personal usernames, exact UID/GID values, home paths,
    share definitions, shared-root and personal ACLs, and dataset/user quotas
    for recovery.

Task A reads live files rather than snapshots. Finish/quiesce writes before a
representative restore test; do not promise transaction consistency for
applications writing several related home files.

### Restore Home Files

Before relying on the backups, restore **one `Files` document and one existing
SSH-only file** (for example `.ssh/config`, if present) from both a snapshot
and the encrypted off-site copy:

1. Select a known-good recovery point. Browse the user's directory **inside
    the shared dataset snapshot** at
    `/mnt/vm-pool/homes/.zfs/snapshot/<snapshot-name>/<username>/`, or use
    [Restore from Azure Blob](#restore-from-azure-blob) with the saved
    encryption password/salt and that user's `homes/<username>/` prefix.
2. Copy to an **isolated, access-restricted restore path**, not into a live
    home or SMB export. Verify contents/checksums, including hidden files.
3. Check numeric ownership against the recorded personal UID/GID, NFSv4
    ACLs and inheritance, and modes: home/`.ssh` `0700`, `authorized_keys`
    `0600`. File-copy/cloud restores may not preserve UID/GID or NFSv4 ACLs.
    Reapply and verify the intended folder/file permissions before enabling
    shares/logins or copying selected recovered files back. Inspect the home
    itself and the share's `Files` filesystem ACL, not the dataset root as if
    it were one user's home; never blanket-recursively chown/reset all homes.
4. For a full recovery, restore the same identities and follow
    [Personal Home Recovery](DISASTER-RECOVERY.md#personal-home-recovery).
    Recheck SSH-only versus SMB access with both the owner and another
    ordinary user, and record restore evidence in the operator inventory.

**Rolling back `vm-pool/homes` affects every user.** For one home or file,
copy out selected files without rolling back the shared dataset or discarding
other users' newer work. Retention of home files is independent of the app
database sidecars' 48-hour cleanup policy.

---

## Application-Level Database Backups

The following stateful databases have application-consistent backup sidecars
in their compose files today. AirTrail, Dawarich, Open Archiver, Pocket ID, TREK, and Warehouse use
`docker.io/nfrastack/db-backup:4.9.2`; the other stacks currently use
`tiredofit/db-backup` v4. These are configured to produce compressed, encrypted
dump files independent of ZFS snapshots — providing an application-consistent recovery
point that a raw filesystem snapshot may not guarantee (especially for
PostgreSQL WAL consistency). **Not every service with an embedded database has
this layer yet** — see [Persistent State Inventory](#persistent-state-inventory-beyond-application-level-backups)
below for the full audit of what currently relies on storage-layer (ZFS
snapshot/replication/off-site) coverage only, and note that coverage itself
is not uniform across every path. These are per-engine backups, not atomic
backups of an entire multi-store application. Open Archiver's
[earlier synthetic restore passed](#open-archiver-synthetic-restore-evidence);
it remains an unapproved candidate, and those results do not validate the
revised backup runner/freshness checker, init/repair behavior, target-host
deployment, or storage-layer recovery.

### Covered Databases

The table describes configured coverage, not proof of deployment or that the
latest run succeeded. Pocket ID, TREK and AirTrail run on svlnas; their
documented restore evidence is synthetic, not a production restore.
Warehouse's sidecar is configured for post-merge deployment; its
[evidence is synthetic](#warehouse-synthetic-restore-evidence), and host
coverage is not yet verified. Warehouse's sidecar starts only after
`warehouse-load` completes successfully, so a failed load skips that
deployment's backup and the `-B` check reports it as missing or stale. Started
on its own, the sidecar waits up to 15 minutes for the loader's advisory lock
`727500101`, then fails; see
[Backup Ordering](services/warehouse.md#backup-ordering).

| Service        | Database                                            | Backup sidecar             | Image family    | Encryption | Output path                                  |
| -------------- | --------------------------------------------------- | -------------------------- | --------------- | ---------- | -------------------------------------------- |
| AirTrail       | PostgreSQL                                          | `airtrail-db-backup`       | nfrastack 4.9.2 | GPG        | `services/airtrail/backups/db-backup/`       |
| Bitwarden      | SQLite                                              | `bitwarden-db-backup`      | tiredofit v4    | GPG        | `services/bitwarden/backups/db-backup/`      |
| Dawarich       | PostgreSQL                                          | `dawarich-db-backup`       | nfrastack 4.9.2 | GPG        | `services/dawarich/backups/db-backup/`       |
| Gatus          | PostgreSQL                                          | `gatus-db-backup`          | tiredofit v4    | GPG        | `services/gatus/backups/db-backup/`          |
| Home Assistant | SQLite                                              | `home-assistant-db-backup` | tiredofit v4    | GPG        | `services/home-assistant/backups/db-backup/` |
| Immich         | PostgreSQL                                          | `immich-db-backup`         | tiredofit v4    | GPG        | `services/immich/backups/db-backup/`         |
| Karakeep       | SQLite                                              | `karakeep-db-backup`       | tiredofit v4    | GPG        | `services/karakeep/backups/db-backup/`       |
| Memos          | SQLite                                              | `memos-db-backup`          | tiredofit v4    | GPG        | `services/memos/backups/db-backup/`          |
| Open Archiver  | PostgreSQL (DB01), Valkey via Redis protocol (DB02) | `open-archiver-db-backup`  | nfrastack 4.9.2 | GPG        | `services/open-archiver/backups/db-backup/`  |
| Outline        | PostgreSQL                                          | `outline-db-backup`        | tiredofit v4    | GPG        | `services/outline/backups/db-backup/`        |
| Pocket ID      | SQLite                                              | `pocket-id-db-backup`      | nfrastack 4.9.2 | GPG        | `services/pocket-id/backups/db-backup/`      |
| TREK           | SQLite                                              | `trek-db-backup`           | nfrastack 4.9.2 | GPG        | `services/trek/backups/db-backup/`           |
| Unifi          | MongoDB                                             | `unifi-db-backup`          | tiredofit v4    | GPG        | `services/unifi/backups/db-backup/`          |
| Warehouse      | PostgreSQL                                          | `warehouse-db-backup`      | nfrastack 4.9.2 | GPG        | `services/warehouse/backups/db-backup/`      |

### Pocket ID Coverage and Restore

Pocket ID runs on svlnas in production. The
[service adoption record](services/pocket-id.md#current-adoption-review-2026-11-22)
owns exact artifacts, approval bounds and dated evidence; this section owns
the restore procedure. Storage-layer coverage must be verified separately, and
no recovery objective is set.

| Recovery input | Requirement                                                                                                        |
| -------------- | ------------------------------------------------------------------------------------------------------------------ |
| Snapshot       | Guard-verified binary SQLite `.sqlite3.zst.gpg` artifact and matching SHA1 sidecar; not SQL text                   |
| State          | `DB_CONNECTION_STRING=/app/data` folder: `pocket-id.db` holding identity state and `FILE_BACKEND=database` uploads |
| Runtime state  | `francis.db` (admin settings, sessions, login codes) is not in the job `01` artifact; storage-layer coverage only  |
| Secrets        | Independently recoverable original `ENCRYPTION_KEY` and matching `DB_ENC_PASSPHRASE`                               |
| Compatibility  | Recorded image/schema revision; no unreviewed v5/latest substitution                                               |

The [guarded Online Backup API job](services/pocket-id.md#database-backup)
runs once per deployment, with GPG/ZSTD/SHA1 and 2880-minute (48-hour)
retention at `services/pocket-id/backups/db-backup`. The backup container
does not receive the app key; restoring the app still requires it.
Keep the healthy writer and readable WAL/SHM available during backup.
Missing SHM can cause a read-only open failure; do not bypass it with
read-write mounts, `immutable` mode or arbitrary sleeps.

The unsupported 4.9.2 tag is conditionally accepted only under the
[backup-only exception](services/pocket-id.md#temporary-backup-risk-exception-2026-11-21),
with review before **2026-12-21**, no automatic renewal and no other-stack
coverage. Synthetic recovery/JWKS/retention proof does not establish real
passkey/client recovery. For a rebuild, follow the
[fresh deployment runbook](services/pocket-id.md#fresh-deployment-runbook),
including a new post-enrollment backup and recovery check.

<!-- dprint-ignore -->
!!! warning "Restore procedure not yet exercised on production data"
    Run it only with valid backup exception clearance. Establish independent recovery of
    the original app key and backup passphrase before relying on recovery.
    Stop all writers before replacing live state. Successful synthetic restore
    does not establish first-admin, passkey or client acceptance.

1. Recover the compatible image/schema revision, a successful backup artifact
    and checksum, original `ENCRYPTION_KEY`, and matching `DB_ENC_PASSPHRASE`
    through independent operator recovery. A fresh app key cannot substitute
    for the original. Preserve client identities and mappings. A v2 artifact
    (`schema_migrations`) restores only with v2 and its verifier; after that
    restore, v3 upgrades it on first start (see the
    [v3 upgrade review](services/pocket-id.md#v3-upgrade-review-2026-12-20)).
2. Suspend deployment/backup automation and stop the Pocket ID application
    before replacing SQLite state. Ensure no app, backup process or other
    writer has the database open. Preserve the existing `pocket-id.db`,
    `francis.db` and their WAL/SHM together as a protective checkpoint,
    separate from the replacement.
3. Verify the selected artifact's checksum according to the backup tool's
    actual format, then decrypt/decompress **outside the tracked checkout** in
    restricted scratch: directory `0700`, plaintext files `0600`. Never log
    passphrases, keys, recovery tokens or identity data. Confirm a binary
    SQLite snapshot; do not run `.read` or import it as SQL. Stop on an
    unexpected format.
4. Open the **new scratch binary SQLite snapshot** with a compatible SQLite
    tool; run integrity and foreign-key checks and validate representative
    users, passkey records, OIDC clients, uploads and signing-key continuity.
    An intact checksum alone is insufficient. Keep plaintext in restricted
    recovery storage only, never Git or tracked configuration.
5. With the app still stopped, install the verified database as
    `pocket-id.db` in the host folder mapped to `/app/data`. Never combine it
    with stale WAL/SHM:
    after preserving the rollback set, remove old sidecars from the live
    replacement path while all writers remain stopped. For a job `01`-only
    restore, also move the existing `francis.db` and its WAL/SHM out of the
    folder, so v3 starts a fresh runtime instead of pairing older identities
    with newer settings, sessions and login codes. Keep a `francis.db` only
    when it comes from the same stopped point as the restored
    `pocket-id.db`. Set data directories
    to `0700`, database files to `0600`, and ownership to the
    [Pocket ID identity](INFRASTRUCTURE.md#pocket-id-identity).
    Verify the app can create new journal/WAL files. Do not recursively chown
    tracked configuration; the database belongs only in ignored runtime data.
6. Start only the compatible app against the recovered state with the **same
    `ENCRYPTION_KEY`** using a controlled, origin-correct test plan. Passkeys
    are origin/RP-ID bound: an arbitrary scratch hostname does not prove
    recovery. Do not expose a second live issuer or change production DNS.
    In v3 the Francis lease lives in `francis.db`, not `pocket-id.db` as in
    v2. A job `01`-only restore starts a fresh `francis.db`; the synthetic
    restore started healthy at once. Admin settings revert to defaults and
    must be reapplied; sessions and login codes are lost. If a consistent
    `francis.db` from the same stopped point, such as a ZFS snapshot, is
    restored with it and startup reports “already one instance Pocket ID
    running” from the copied Francis lease, use bounded readiness checks
    while it naturally expires: up to **90 seconds** after the snapshot
    host's last heartbeat.
    The diagnostic's **95-second** wait is not a generic deployment sleep.
    If refusal persists beyond that bound, stop and investigate. Do not edit
    the snapshot, delete Francis tables, regenerate keys or weaken the guard.
7. Verify native administrator and spare-passkey access, client issuer and
    signing behavior, explicit identity mappings, denial tests and a new
    encrypted backup. Record results before resuming automation. On failure,
    keep the app stopped and preserve evidence; do not reopen enrollment or
    route production clients to it. Restore the original checkpoint only as
    a consistent database/WAL recovery set while stopped.

Independently recoverable host access, the original app key, backup passphrase,
and spare passkeys must not depend solely on this IdP. Verify dataset snapshots,
replication and off-site inclusion separately.

### v4 Compatibility Constraint

Dawarich and Open Archiver are restored to the exact prior
`docker.io/nfrastack/db-backup:4.9.2@sha256:cc95be0b5f551f432a218fc2811d63a2946233c8260598d5eda0ff624bb47412`
pin. Renovate restricts this image to `allowedVersions: /^4\./`.
Version 5 is not a drop-in replacement for the configured v4 commands,
environment variables, completion logs, and restore workflow.

Compatibility does not establish upstream support or security: the
[2026-11-21 Pocket ID backup exception record](services/pocket-id.md#temporary-backup-risk-exception-2026-11-21)
records raw HIGH/CRITICAL backup findings and bounded musl/sudo applicability,
not whole-image clearance.
This exact 4.9.2 tag remains unsupported under upstream's latest-only fixes
policy. Successful guarded synthetic restore alone does not establish
dependency safety or production acceptance. Pocket ID's
[dated backup-only exception](services/pocket-id.md#temporary-backup-risk-exception-2026-11-21)
does not cover Dawarich, Open Archiver, TREK or any other 4.9.2 stack,
and does not approve v5 migration. Warehouse has its own
[proposed, not yet approved exception](services/warehouse.md#proposed-backup-exception);
its rollout is blocked until the owner approves it.

Keep this constraint until an intentional migration validates:

- GPG encryption and passphrase decryption, compression, checksums, and retention.
- Exactly one backup per configured job and a successful isolated restore of
    every engine's artifact.
- Job failure propagation and matching freshness-checker log parsing, including
    duplicate/missing completion detection.

Do not loosen the v4 freshness checker or disable it to accept v5 output.
The checker recognizes v5 records only in the fail-closed form described under
[How They Run](#how-they-run), based on the v5 CI evidence in
[#1055](https://github.com/DevSecNinja/truenas-apps/pull/1055). Recognizing the
log format alone does not establish encryption or recoverability, and does not
approve a v5 migration.

### db-backup v5 Image Review

Reviewed **2026-12-20**. No service runs v5 yet. The only v5 user is the CI
restore test, `scripts/gha-backup-restore-test-v5.sh`, pinned to
`docker.io/nfrastack/db-backup:5.2.0@sha256:947ca860df6379ea85863985c0e3c10b66ac37fb08d81b37cd47244f782c8c54`.

| Item               | Result                                                                                                                                                                                                                       |
| ------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Image              | Created 2026-12-13T07:13:47Z; Docker Hub tag pushed 2026-12-13 07:14 UTC                                                                                                                                                     |
| Scan               | Trivy 0.77.0, `--image-src remote`, linux/amd64, HIGH/CRITICAL; saved JSON SHA256 `522c43ce5a8072d3849603f32341b34624b82f6697f0e8cf5f4c77964ccbaa66`                                                                         |
| Alpine 3.24.4      | 7 HIGH, 0 CRITICAL, all fixable: CVE-2026-124747 and CVE-2026-38754 in `busybox`, `busybox-binsh` and `ssl_client` (1.37.0-r32, fixed in r33/r35); CVE-2026-137717 in `krb5-libs` (1.22.3-r0, fixed in 1.22.4-r0)            |
| Go binaries        | `/app/dbb`, `age`, `mts`, `yq`: no HIGH/CRITICAL findings                                                                                                                                                                    |
| Previous 5.1.0 pin | 16 fixable HIGH/CRITICAL Alpine entries and 26 fixable entries in its Go binaries                                                                                                                                            |
| Maintenance        | **Partial (medium confidence).** Releases roughly weekly (5.0.9 on 2026-11-04 through 5.2.0 on 2026-12-13); nfrastack/db-backup#607 and #608 fixed in 5.1.0 within days; no evidence of base-image rebuilds between releases |
| Support policy     | Upstream fixes only the latest release ([SECURITY.md](https://github.com/nfrastack/db-backup/blob/5.0.11/SECURITY.md))                                                                                                       |
| Digest soak        | 14-day soak would end **2026-12-27**; waived by the owner on 2026-12-22 for this digest only (see [Soak waiver](#db-backup-520-soak-waiver))                                                                                 |

**Decision:** 5.2.0 is adopted only as the CI restore-test pin. It does not
clear production rollout. The 7 fixable HIGH Alpine findings gate the Gatus
pilot until upstream ships a rebuilt image or the owner accepts a reviewed
exception. No exception is approved here.

#### db-backup 5.2.0 Soak Waiver

The owner granted a one-time soak waiver on **2026-12-22 at 12:52**, after 9 of
the 14 days: "[#1555] lets accept the soak for now as this update has been in
for quite a few days." It covers exactly this digest:

```text
docker.io/nfrastack/db-backup:5.2.0@sha256:947ca860df6379ea85863985c0e3c10b66ac37fb08d81b37cd47244f782c8c54
```

The waiver covers only the soak. It does not clear the vulnerability gate or
the Gatus pilot rollout above. It does not apply to other digests or later
updates, which soak as normal.

**Synthetic evidence (local Podman, 2026-12-20, throwaway post-quantum key):**

- The PostgreSQL scenario (non-root UID 1000) and the concurrent-write
    consistency scenario passed on 5.2.0 with `DBBACKUP_HOME` set.
- The JSON sidecar listed exactly the 1959-character recipient.
- Decryption with the post-quantum identity and restore (bigint edge values,
    foreign key) succeeded.
- A wrong-password run exited `1` with `status=failed`.
- SQLite runs in CI only.

**Host evidence:** none. 5.2.0 has not run on a TrueNAS host.

`dccd.sh -B` needs no change for 5.2.0 or post-quantum recipients. Its log
patterns match the 5.2.0 records, which add `status=starting` and
`status=finished` lines. Its artifact check compares sidecar recipients to
`DB_BACKUP_AGE_RECIPIENT*` by plain string comparison. A unit test covers two
1959-character post-quantum recipients with 5.2.0 log records.

### October 2026 Backup Incidents

- **Bitwarden:** user-supplied host evidence from **2026-10-10 (CEST)** shows
    that retrying the existing backup container at **22:09** still failed its
    SQLite backup. Earlier failures reported a misleading overall exit code
    `0`; SMTP errors were secondary because the sidecar has `network_mode: none`.
    An isolated read-only raw SQLite `.backup` succeeded, followed by a fresh
    Compose one-off at **22:17** that produced an encrypted `.gpg` artifact
    and SHA1 sidecar. The user then recreated **only `bitwarden-db-backup`**,
    using Compose `up` with `--no-deps`, `--force-recreate`,
    `--abort-on-container-exit`, and `--exit-code-from bitwarden-db-backup`.
    The **22:18:53 CEST** run succeeded with exit code `0`, producing a
    **29,017-byte `.sqlite3.zst.gpg`** artifact and SHA1 sidecar. Recreating
    the backup container recovered the job without a Bitwarden code change.
    The underlying old-container failure remains unproven; these runs do not
    establish a vault restore, vault-integrity diagnosis, or global backup
    freshness-check result. The December 2026 recurrences
    ([#1420](https://github.com/DevSecNinja/truenas-apps/issues/1420))
    identified the cause: the sidecar mounted `./data` read-only, and SQLite
    can open the WAL-mode `vault.db` only when `vault.db-wal` and
    `vault.db-shm` exist or can be created. Bitwarden deletes both files once
    its connections have been idle for a few minutes, after which `sqlite3`
    failed with `unable to open database file`. Retries most likely succeeded
    because Bitwarden held a connection again. The sidecar now mounts
    `./data` read-write and logs `sqlite3` output (`SHOW_OUTPUT=TRUE`).
- **Dawarich / Open Archiver:** [PR #849](https://github.com/DevSecNinja/truenas-apps/pull/849)
    (`c334cc4`, 2026-10-10) bumped their backup image to `5.0.4` despite the
    documented v4 restore workflow. Dawarich's supplied logs show duplicate
    startup backup runs and completed `.sql.zst` files, not `.gpg` artifacts.
    The new structured logs also lack the v4 completion records expected by
    the checker. Restoring the v4 pins addresses configuration compatibility;
    a fresh encrypted backup and isolated restore still need verification.
- **Karakeep:** after [PR #823](https://github.com/DevSecNinja/truenas-apps/pull/823)
    (`b50af84`, 2026-10-06), Meilisearch rejected the older index database.
    Web/browser/worker health did not prove search readiness, and startup
    dependencies blocked new backup runs; the reported latest backup remained
    at October 6. Take an existing-state protective snapshot before deployment
    and follow [Karakeep startup recovery](services/karakeep.md#meilisearch-upgrades-and-startup-recovery).
    Repairing the search index does not require wiping the bookmark database.

<!-- dprint-ignore -->
!!! warning "Treat v5-created dumps as potentially unencrypted sensitive data"
    ZSTD compression is not encryption. Restrict access to any v5-created
    dumps and account for copies in snapshots, replication, and off-site
    storage. Returning to v4 does not encrypt or remove earlier artifacts.
    Review actual artifact protection and retention separately; no cleanup
    or encryption of those copies is claimed here.

The earlier v4 synthetic backup/restore results below remain historical
evidence, not validation of this recovery, a new runtime test, or proof of
deployment on TrueNAS.

### How They Run

The db-backup sidecars run their configured backups and exit. They are started
by each full `dccd.sh` deployment, so backup cadence follows the administrator's dccd cron
schedule rather than an intrinsic nightly schedule. The documented TrueNAS
cron runs every 15 minutes with `-f`, so a one-shot backup may run on every
forced full deployment. The v4 configuration is intended to produce dumps that are:

- Compressed with zstd (gzip for MongoDB — `mongodump --gzip` is invoked directly)
- SHA1-checksummed
- Encrypted with `DB_ENC_PASSPHRASE` from each app's `secret.sops.env`
- Retained for 2880 minutes (48 hours), which bounds the stored backup count
    according to the actual dccd cadence

`dccd-all` enables the `dccd.sh -B` end-of-run check by default. It waits up to
the configured `WAIT_TIMEOUT` for active `*-db-backup` services and requires
each container to have exited with status 0, have a `FinishedAt` timestamp
within the previous 48 hours, and have successful job completion records in
Docker logs. Logs are read since the container's latest `StartedAt`, excluding
retained older-run success markers while allowing final buffered output after
`FinishedAt`. Successful records use the image's marker
`Backup NN routines finish time: ... with exit code 0`. ANSI SGR sequences
immediately after the numeric exit code, including the reset `\e[0m`, are
accepted for both zero and nonzero codes; color formatting does not make a
valid completion record malformed.

With `-a <app> -B`, discovery is scoped to that Compose project (`ix-<app>`
in TrueNAS mode). Unscoped `-B` / `dccd-all` retains the full backup check.
The [recovery helper](#snapshot-protected-app-recovery) additionally requires
the selected app's backup containers to have started during its current
attempt; a recent older completion is insufficient. None of these completion
checks alone proves that an artifact decrypts or restores successfully.

- **All sidecars:** any current-run nonzero or malformed job completion fails
    the check, even if another job succeeds.
- **Operation errors:** current-run messages of the form
    `DB Backup of 'filename' reported errors` or
    `Moving of backup 'filename' reported errors` fail the check for any sidecar,
    even if all completion records report `0`. The pinned nfrastack compatibility
    image can log these errors while its scheduler still reports completion code `0`.
- **Expected-job opt-in:** a non-empty `dccd.backup-jobs` label must list unique
    numeric job IDs separated by commas, such as `01,02`. Each declared ID must
    have exactly one successful completion. Invalid labels, missing expected
    completions, and duplicate completions for an expected ID fail.
- **Unlabeled sidecars:** retain the requirement for at least one successful
    completion, but any nonzero/malformed completion or known operation-error
    diagnostic still fails.
- **nfrastack/db-backup v5:** a completion is a current-run logfmt record with
    `action=backup job=dbNN type=backup status=complete`, so v5 jobs must be
    named `db01`, `db02` and so on, matching `dccd.backup-jobs`. A completion
    for any other job name is malformed. Successful `action=prune` and
    `action=archive` records are not completions; their failures still fail
    the check. A second completion of the same job
    in one run fails even without a label: it means a second scheduler ran, as
    `backup-now` does next to the `MODE=MANUAL` service. Because a failed v5
    one-shot run still exits `0` (5.0.12), any `status=failed`, any
    `[ERROR] session=` record and `One shot backup run failed` fail the check.
- **v5 artifacts, without decrypting:** every v5 completion must name a
    `file=…` ending in `.age`. For each such file, a throwaway container runs
    the sidecar's own image with its volumes mounted read-only
    (`--volumes-from …:ro`, `--network none`) and checks that the file is
    non-empty, starts with the AGE header `age-encryption.org/v1`, and that its
    JSON sidecar reports `status: ok` and exactly the recipients listed as
    `DB_BACKUP_AGE_RECIPIENT*` in `services/shared/env/db-backup.env`. These
    checks can't prove a backup restores; see the restore drill.

<!-- dprint-ignore -->
!!! warning "Use post-quantum AGE recipients on db-backup 5.2.0 or later"
    v5 sidecars encrypt to post-quantum recipients (`age1pq1...`). These need
    nfrastack/db-backup 5.2.0 or later. Older releases fail every backup at the
    encrypt stage with `age: parse recipient ...: invalid type "age1pq"`.
    One job can't mix post-quantum and classic recipients. Every
    `DB_BACKUP_AGE_RECIPIENT*` value, including a break-glass key, must be
    post-quantum. Generate keys with the mise-pinned `age-keygen -pq`.
    Restoring needs age 1.3 or later wherever the identity is used.

<!-- dprint-ignore -->
!!! warning "Set `DBBACKUP_HOME` for non-root db-backup 5.2.0 sidecars"
    5.2.0 opens an execution journal in a state directory. It resolves that
    directory from the config value, then `DBBACKUP_HOME`, then `/var/lib/dbb`
    if writable, else `$HOME/.local/state/dbb`. A sidecar that runs the backup
    as a non-root `DBBACKUP_USER` keeps `HOME=/root`, so the run fails with
    `create state directory: mkdir /root/.local: permission denied` and
    `msg="execution journal open failed"`, then exits `1`. Set
    `DBBACKUP_HOME` to a path every backup identity can write. The CI restore
    test uses `/tmp/dbb`. A read-only container needs that path on a tmpfs.
    `journal.enabled: false` is not a workaround: it panics with a nil pointer
    in `journal.(*Store).RecordStartup`. See the upstream
    [state directory resolution](https://github.com/nfrastack/db-backup/blob/5.2.0/src/internal/config/config.go)
    and the upstream reports for the
    [non-root failure (nfrastack/db-backup#616)](https://github.com/nfrastack/db-backup/issues/616)
    and the
    [`journal.enabled: false` panic (nfrastack/db-backup#617)](https://github.com/nfrastack/db-backup/issues/617).
    Remove `DBBACKUP_HOME` only after a release fixes #616.

If any check fails, `dccd.sh` fails. The failed run is reported to the Gatus
`docker-compose-cd` endpoint, which alerts on the first failed run and
resolves after five consecutive successful runs. Disable the check for one
invocation with:

```sh
DCCD_CHECK_BACKUPS=0 dccd-all
```

`false` and `no` are also accepted instead of `0`.

#### Per-app backup check hooks

Apps without a `*-db-backup` sidecar can opt in to the same `-B` check by
shipping `services/<app>/backup-check.sh`. After the sidecar check, `dccd.sh -B`
runs every hook (or only the `-a` app's hook; `-x` exclusions and `-S` server
assignments apply):

- It runs with `bash` as the dccd host user, from the app directory, with a
    120-second timeout (override with the `BACKUP_CHECK_TIMEOUT` environment
    variable). A hook that ignores `SIGTERM` is killed with `SIGKILL` 10 seconds
    after the timeout.
- Exit code `0` passes; any other code or a timeout fails the whole `dccd.sh`
    run, like a failed sidecar check.
- Output lines are logged. A hook must never print secrets or decrypted data.
- An app with no running container is skipped with a warning.
- Environment: `DCCD_APP`, `DCCD_APP_DIR`, `DCCD_BASE_DIR`, `DCCD_PROJECT`,
    `DCCD_SUDO` (prefix for `docker`, since dccd only has passwordless sudo for
    docker), and `DCCD_BACKUP_MAX_AGE_HOURS` (48).

OpenClaw's hook asks the running container for `backup list --json` and
requires the newest archive to be under 48 hours old and non-empty. It warns
below 3 retained archives and retries briefly because the Gateway runs SQLite
maintenance at startup. `BACKUP_CHECK_VERIFY=1` adds `backup verify latest`,
which decrypts the whole archive and is meant for manual use. Like the sidecar
checks, this proves freshness, not restorability.

Dawarich's nfrastack `4.9.2` compatibility sidecar runs `backup-now` with
`MODE=MANUAL` on every full `dccd.sh` deployment. It uses
`DEFAULT_COMPRESSION=ZSTD`, `DEFAULT_CHECKSUM=SHA1`,
`DEFAULT_ENCRYPT=TRUE`, and
`DEFAULT_ENCRYPT_PASSPHRASE=${DB_ENC_PASSPHRASE}` to produce a
ZSTD-compressed, GPG-encrypted PostgreSQL dump with a SHA1 sidecar.
`DEFAULT_CLEANUP_TIME=2880` retains the artifacts for 2880 minutes. The
sidecar maps its internal identity with `USER_DBBACKUP=3128` and
`GROUP_DBBACKUP=3128`. `ENABLE_NOTIFICATIONS=FALSE` keeps it backend-only;
Dawarich's remaining `NOTIFICATIONS_EMAIL_*` variables are application-only.

Open Archiver's pinned nfrastack `4.9.2` sidecar uses an inline Bash runner
calling `backup01-now now`, then `backup02-now now`, with
`MODE=MANUAL`, `MANUAL_RUN_FOREVER=FALSE`, and internal scheduling disabled.
Each job is attempted exactly once; DB02 still runs if DB01 fails. The runner
emits an `ERROR` diagnostic for each nonzero job-command exit and returns
nonzero if either command does. The pinned image's upstream combined
`backup-now` wrapper lacks failure aggregation; this local invocation change
is not an upstream fix or an application dependency fork.
The label `dccd.backup-jobs=01,02` opts into the
exact-per-job completion check above. Deployment commands and the operator-only
one-off invocation remain unchanged; the service invokes the runner automatically.

The intended cadence is a nightly host dccd run; it also runs when a full
`dccd-all` deployment starts it. Compose does not set a nightly timer:
confirm the host cron, since the generic example above forces deployments
every 15 minutes. The default `dccd-all` freshness check applies.
DB01 dumps the `openarchiver` PostgreSQL database as its nonsuperuser owner;
DB02 backs up Valkey using Redis protocol. Both use GPG encryption via
`${DB_ENC_PASSPHRASE}`, ZSTD compression, SHA1 sidecars, and
`DEFAULT_CLEANUP_TIME=2880` (48 hours), writing to `./backups/db-backup`.
The normal job waits for a healthy application, after migrations.

Valkey stores actual queue and transient MFA state, not just cache. Its
backup is independent of the PostgreSQL dump and encrypted archive files;
successful exit/freshness does not prove a coordinated full-archive backup.
Archive files require separate storage-layer protection. See
[Restore Open Archiver](#restore-open-archiver).

The Open Archiver backup job has an approved writable-root exception because
`/init` writes `/etc/bash/bashrc`; read-only startup failed in testing. It
retains `no-new-privileges`, drops all capabilities, and adds only `CHOWN`,
`DAC_OVERRIDE`, `FOWNER`, `SETUID`, and `SETGID` for startup and privilege
dropping. The **2026-09-27** quiesced local rootless Podman one-shot exited `0`
and produced one PostgreSQL and one Redis-protocol GPG+ZSTD dump, each with a
SHA1 sidecar.
Earlier Open Archiver dumps retained image-default ownership because
`USER_DBBACKUP`/`GROUP_DBBACKUP` were ignored. The current configuration
explicitly creates and checks `archivebackup`, selected by
`DBBACKUP_USER`/`DBBACKUP_GROUP`; see
[Open Archiver Identity](INFRASTRUCTURE.md#open-archiver-identity).
The mapped-identity synthetic run verified output directory ownership
`3132:3132`, mode `0700`, and fresh dump mode `0600`.
[Synthetic database/archive/queue recovery passed](#open-archiver-synthetic-restore-evidence);
these historical results predate the runner/checker changes and do not prove
target-host backup or storage-layer recovery.

The tiredofit v4 sidecars are configured to produce GPG-encrypted backups.
Notification behavior is configured per app; Karakeep and Memos disable sidecar notifications and
rely on the `dccd.sh -B` freshness check.

Karakeep's hardened backup configuration separately passed a synthetic Podman
5.8.6 end-to-end test with a live WAL-mode source and the exact pinned
`tiredofit/db-backup:4.1.100` image. s6 started as root with all capabilities
dropped except `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETGID`, `SETUID`, and
`SETPCAP`, then dropped the backup process to the app-owned `3130:3130`
identity through `USER_DBBACKUP` and `GROUP_DBBACKUP`. `DAC_OVERRIDE` was
runtime-proven necessary for s6 to create root-owned runtime paths before that
privilege drop; the remaining capabilities are the documented s6
path-preparation and privilege-drop set.

The test produced an encrypted GPG+ZSTD artifact and SHA1 sidecar, restored the
database, returned `ok` from the integrity check, and matched the sentinel row.
The sidecar used the production parent mount and
`DEFAULT_FILESYSTEM_PATH=/backup-data/db-backup`; the child retained the
ownership prepared by `karakeep-init`, and host output remained exactly
`./backups/db-backup`. This was not a production deployment or a test on the
TrueNAS host.

<!-- dprint-ignore -->
!!! note "Why Dawarich remains on the v4 workflow"
    Version 5.0.0 was intentionally not selected because runtime restore
    validation failed with an invalid bigint conversion. The
    nfrastack `4.9.2` compatibility release preserves the proven v4 workflow.
    Earlier runtime testing successfully decrypted its dump and restored it
    into a fresh PostgreSQL database; this is historical evidence, not a
    post-incident validation of the restored pin.

#### Labelled one-shot backup jobs (`dccd.backup=oneshot`)

One-shot services that are not database sidecars join the same `-B` check
with the Compose label `dccd.backup=oneshot`:

- Discovery: `check_backup_jobs` selects labelled containers alongside
    `*-db-backup` services. If a service matches both, the `-db-backup` naming
    wins; any other label value fails the check.
- Same checks as the sidecars: wait up to `WAIT_TIMEOUT`, exit `0`, valid
    start and finish timestamps, finish within 48 hours, and `-a` project
    scoping.
- Logs since the latest start must contain exactly one line starting
    `dccd.backup: complete` and no line starting `dccd.backup: failed`. An
    exit `0` without the marker fails.
- Success prints `<service>: successful backup job confirmed in logs (Xm ago)`.
    A failure makes `dccd.sh` exit `1`, which is reported to the Gatus
    `docker-compose-cd` endpoint like any other failed run. The endpoint
    alerts on the first failure (see [How They Run](#how-they-run)).
- The job must never print secrets; the marker carries only counts or a reason.

Use the label rather than a `backup-check.sh` hook for a job that exits after
each run, because hooks skip apps without a running container. Current
consumer: the [TREK exporter](services/trek-export.md#how-it-runs).

### Restore a Database Dump

For Open Archiver, use [Restore Open Archiver](#restore-open-archiver)
instead of restoring only its SQL dump with this generic procedure. For
Warehouse, use [Restore Warehouse](#restore-warehouse).

1. Locate the dump file (locally or download from Azure Blob — see [Layer 3 restore](#restore-from-azure-blob)):

    ```sh
    ls services/immich/backups/db-backup/
    ```

2. Decrypt with GPG using `DB_ENC_PASSPHRASE`, then decompress the dump:
    - **Dawarich nfrastack 4.9.2 and tiredofit v4 PostgreSQL/SQLite backups:**
        GPG-encrypted and zstd-compressed.
    - **MongoDB backups:** GPG-encrypted and gzip-compressed because the sidecar
        invokes `mongodump --gzip`.

    The following commands apply to the GPG-encrypted backups:

    ```sh
    # PostgreSQL / SQLite — *.zst.gpg
    gpg --batch --passphrase "<DB_ENC_PASSPHRASE>" \
      --output pgsql_immich_immich_20260411-020000.sql.zst \
      --decrypt pgsql_immich_immich_20260411-020000.sql.zst.gpg
    zstd -d pgsql_immich_immich_20260411-020000.sql.zst

    # MongoDB — *.archive.gz.gpg
    gpg --batch --passphrase "<DB_ENC_PASSPHRASE>" \
      --output mongo_unifi_unifi_20260411-020000.archive.gz \
      --decrypt mongo_unifi_unifi_20260411-020000.archive.gz.gpg
    gunzip mongo_unifi_unifi_20260411-020000.archive.gz
    ```

3. Restore — the procedure depends on the database engine:

    **PostgreSQL** (Dawarich, Gatus, Immich, Outline) — plain-text `pg_dump` SQL
    after decrypting and decompressing with the matching image-generation
    workflow:

    ```sh
    # Copy the plain-text SQL dump into the container
    docker cp pgsql_immich_immich_20260411-020000.sql immich-db:/tmp/

    # Restore the plain-text pg_dump output with psql
    docker exec -it -e PGPASSWORD='<password>' immich-db psql \
      -U immich -d immich -f /tmp/pgsql_immich_immich_20260411-020000.sql
    ```

    **MongoDB** (Unifi) — `mongodump --archive --gzip` single-file binary archive (gzip already removed in step 2):

    ```sh
    docker cp mongo_unifi_unifi_20260411-020000.archive unifi-db:/tmp/restore.archive

    docker exec -it unifi-db mongorestore \
      --username root --password '<password>' \
      --authenticationDatabase admin \
      --drop \
      --archive=/tmp/restore.archive
    ```

    **SQLite** (Home Assistant, Karakeep, Memos) — binary copy via the SQLite
    Online Backup API. The `.sqlite3`/`.db` file is a complete database, not a
    `.dump`, so it can replace the live DB while the application is stopped:

    ```sh
    # Stop the Home Assistant stack first so the recorder DB isn't being written.
    docker compose -f services/home-assistant/compose.yaml down

    # Move the existing DB aside and drop in the restored copy.
    mv services/home-assistant/data/config/home-assistant_v2.db{,.bak}
    cp sqlite3_home-assistant_home-assistant_20260411-020000.sqlite3 \
      services/home-assistant/data/config/home-assistant_v2.db

    # Verify integrity, then restart.
    sqlite3 services/home-assistant/data/config/home-assistant_v2.db \
      "PRAGMA integrity_check;"
    docker compose -f services/home-assistant/compose.yaml up -d
    ```

    Karakeep runs SQLite in WAL mode. Stop the stack and remove the stale
    `db.db-wal` and `db.db-shm` files before installing the restored database;
    those sidecars belong to the previous `db.db`. Restore ownership to
    `3130:3130` and the init container's restrictive modes across the Karakeep
    data directory so the non-root processes can write the database and create
    new WAL/SHM files. The normal `truenas_admin` operator requires elevated
    privileges for the file operations and integrity check because Karakeep has
    `admin_group_member=false`, and the restored tree becomes accessible only to
    `svc-app-karakeep`.

    ```sh
    # Stop Karakeep so nothing holds the database or WAL open.
    docker compose -f services/karakeep/compose.yaml down

    # Preserve the current database and remove sidecars from that old database.
    sudo mv services/karakeep/data/karakeep/db.db{,.bak}
    sudo rm -f services/karakeep/data/karakeep/db.db-wal \
      services/karakeep/data/karakeep/db.db-shm

    # Install the decrypted, decompressed database backup.
    sudo cp /path/to/restored-karakeep-db.db \
      services/karakeep/data/karakeep/db.db

    # Verify the restored database.
    sudo sqlite3 services/karakeep/data/karakeep/db.db \
      "PRAGMA integrity_check;"

    # Match karakeep-init before restart. Directory write access is required
    # for SQLite to create new WAL/SHM files.
    sudo chown -R 3130:3130 services/karakeep/data/karakeep
    sudo chmod -R u=rwX,g=,o= services/karakeep/data/karakeep

    # Restart Karakeep after integrity_check returns "ok".
    docker compose -f services/karakeep/compose.yaml up -d
    ```

    This restores only the SQLite database. Restore
    `services/karakeep/data/karakeep/assets` separately from the corresponding
    storage-layer recovery point when asset files also need recovery. The
    Meilisearch index is regeneratable.

    Memos follows the same pattern but runs SQLite in WAL mode, so the live
    directory may still contain `memos_prod.db-wal`/`memos_prod.db-shm`
    sidecar files from the running (or crashed) process. Restoring only the
    main `.db` file while leaving stale WAL/SHM files in place can reapply old
    uncommitted writes on top of the restored database or make SQLite refuse
    to open it cleanly — remove them before restarting. Memos also runs as
    the non-root `3129:3129` (`svc-app-memos`) account, so the restored file
    must be `chown`'d back to that UID/GID before the container can write to
    it again:

    ```sh
    # Stop Memos so nothing holds the SQLite file (or its WAL) open.
    docker compose -f services/memos/compose.yaml down

    # Move the existing DB aside; remove stale WAL/SHM sidecar files — they
    # belong to the old database file, not the restored one.
    mv services/memos/data/memos_prod.db{,.bak}
    rm -f services/memos/data/memos_prod.db-wal services/memos/data/memos_prod.db-shm

    # Drop in the restored (decrypted, decompressed) database file copy.
    cp sqlite3_memos_memos_20260411-020000.db services/memos/data/memos_prod.db

    # Memos runs as non-root 3129:3129 (svc-app-memos) — restore that ownership
    # on the copied file before the container starts writing to it again.
    chown 3129:3129 services/memos/data/memos_prod.db

    # Verify integrity before restarting Memos.
    sqlite3 services/memos/data/memos_prod.db "PRAGMA integrity_check;"
    docker compose -f services/memos/compose.yaml up -d
    ```

    Memos 0.30 defaults attachment storage to SQLite blobs rather than local
    files, so restoring `memos_prod.db` alone restores both notes and
    attachments as of that backup — there is no separate attachment directory
    to reconcile under the default configuration. If the storage driver is
    later changed to local disk or S3, this restore procedure must be revisited.

The `Backup Restore Test` GitHub Actions workflow
(`scripts/gha-backup-restore-test.sh`) exercises the tiredofit v4 GPG workflow
for PostgreSQL, MongoDB, and SQLite every Saturday. Dawarich's
nfrastack `4.9.2` compatibility image uses the same proven v4 GPG workflow; its
runtime-produced dump has also been decrypted and restored into a fresh
PostgreSQL database.

---

## AirTrail Backup and Restore

AirTrail runs on svlnas. The image gate is cleared by an owner-accepted
exception (see
[adoption status](services/airtrail.md#adoption-status-2026-12-16)).

AirTrail's nfrastack `4.9.2` compatibility sidecar, `airtrail-db-backup`, runs
`backup-now` with `MODE=MANUAL` and `MANUAL_RUN_FOREVER=FALSE` once per full
`dccd.sh` deployment, after `airtrail` is healthy.
It uses `DEFAULT_COMPRESSION=ZSTD`, `DEFAULT_CHECKSUM=SHA1`,
`DEFAULT_ENCRYPT=TRUE`, and `DEFAULT_ENCRYPT_PASSPHRASE=${DB_ENC_PASSPHRASE}`
to write a ZSTD-compressed, GPG-encrypted PostgreSQL dump of `airtrail` with a
SHA1 sidecar to `./backups/db-backup`. `DEFAULT_CLEANUP_TIME=2880` retains
artifacts for 48 hours. `ENABLE_NOTIFICATIONS=FALSE` keeps the job on
`airtrail-backend` only.

The backup identity follows the named-identity pattern of
[Open Archiver](INFRASTRUCTURE.md#open-archiver-identity) and TREK rather
than `USER_DBBACKUP`, because this image ignores `USER_DBBACKUP`/`GROUP_DBBACKUP`
([#1382](https://github.com/DevSecNinja/truenas-apps/issues/1382)).
`CONTAINER_INIT_PRE_COMMAND` creates and checks image-local `airtrailbackup`
(`3140:3140`), selected by `DBBACKUP_USER`/`DBBACKUP_GROUP`. The
[v4 compatibility constraint](#v4-compatibility-constraint) applies.

The dump covers only the database. `./data/uploads` (airline icons and any
custom uploads) is protected only by the ZFS storage layers; see the
[Persistent State Inventory](#additional-persistent-paths-in-covered-database-apps).

Synthetic evidence (2026-12-16, rootless Podman): the job exited `0` and wrote
a `.sql.zst.gpg` owned by `3140`. The dump was decrypted, decompressed and
restored into a scratch PostgreSQL 18.6, which held 1 flight, 86,551 airports
and 2 API keys. No restore has been run on the TrueNAS host.

To restore:

1. Stop `airtrail` so nothing writes to the database.
2. Pick the newest
    `./backups/db-backup/pgsql_airtrail_airtrail-db_*.sql.zst.gpg` and verify
    its SHA1 sidecar.
3. Decrypt with `DB_ENC_PASSPHRASE`, decompress, and pipe the SQL into
    `psql -h airtrail-db -U airtrail -d airtrail`:

    ```sh
    gpg --batch --pinentry-mode loopback --passphrase "<DB_ENC_PASSPHRASE>" \
      -d pgsql_airtrail_airtrail-db_<timestamp>.sql.zst.gpg \
      | zstd -dc \
      | psql -h airtrail-db -U airtrail -d airtrail
    ```

    `psql` must run where `airtrail-db` resolves, on `airtrail-backend`. The
    synthetic test restored into an empty scratch database; restoring over
    existing tables was not tested.

4. Restore into the same or a newer AirTrail version; missing migrations apply
    on start.
5. Restore `./data/uploads` from a ZFS snapshot if the icons or custom uploads
    are needed.
6. Start the stack and check the health endpoint, sign-in and flights.

Upstream documents its own
[backup guidance](https://airtrail.johan.ohly.dk/docs/administration/backup).

---

## TREK Coverage and Restore

TREK runs on svlnas. It has no Compose profile; registry key `trek` declares
its dataset, which the [deployment steps](services/trek.md#post-merge-deployment)
provision. Backups are deployment-triggered.

The owner created the dedicated TREK Pocket ID client on 2026-12-12; live
sign-in checks are optional post-deploy checks. Pocket's backup exception
expires **2026-12-21** and covers **Pocket ID only**. TREK's unsupported `4.9.2`
backup-job risk is separately
[accepted on 2026-11-22 until 2026-12-22](services/trek.md#temporary-backup-risk-exception-2026-11-22),
only within that exact artifact/platform/job/privilege scope, with no automatic renewal.
Owner @DevSecNinja must review by expiry; expiry removes exception clearance
but does not automatically stop backups. Deploying after 2026-12-22 without
a renewed or replacement exception runs the job outside an accepted exception.
The app image change to `5.3.0` also triggers the exception's immediate-review
clause, because the job now backs up a `5.3.0` database.
The [coordinator-supplied image review](services/trek.md#shared-image-review-pocket-coordinator)
is evidence, not that approval. Its November 21 review found that then-latest
`5.0.11` lacks a hot-source transaction; do not treat it as a drop-in upgrade.
Main's [v5 backup harness at `a22c8a3f`](https://github.com/DevSecNinja/truenas-apps/blob/a22c8a3fac0d611c4dd3a5a8f948d2b5a69014c2/scripts/gha-backup-restore-test-v5.sh)
does not prove TREK-specific consistent v5 recovery or supersede the accepted
exact `4.9.2` job. The [adopted release review](services/trek.md#adopted-release-530-2026-12-12)
records TREK `5.3.0`; `5.2.0` migrates the database on first start and `5.2.2`
adds two columns, so a pre-`5.3.0` backup is migrated when restored into `5.3.0`.

| Property        | Implementation                                                                                                                      |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| Job / cadence   | `trek-db-backup`, pinned nfrastack `4.9.2`; deployment-triggered one-shot, no autonomous nightly timer                              |
| Source          | `./data/app:/trek-data:ro`, database `/trek-data/travel.db`                                                                         |
| Output          | `./backups/db-backup`; GPG-encrypted, ZSTD-compressed binary SQLite and SHA1 sidecar                                                |
| Retention       | Wrapper-owned 2880 minutes (48 hours), pruned only after the new pair verifies; v4 `DEFAULT_CLEANUP_TIME` unset                     |
| Verification    | Exactly one new nonempty matching pair, no extra new files; checksum/decrypt/decompress, `quick_check=ok`, `users`/`trips` presence |
| Environment     | Shared timezone plus explicit backup settings/passphrase; no inherited per-app `.env` or application/OIDC secrets                   |
| Not in the dump | Original encryption/JWT keys and `./data/uploads`; preserve a matching storage-layer recovery set                                   |

The [wrapper](services/trek.md#backup) runs every stage within one shared
70-second budget: each stage gets only the remaining time plus a 10-second
KILL grace. The failure-cleanup scan reserves another 30 seconds (20-second
timeout plus 10-second KILL grace), and the worst case of about 110 seconds fits
the default 120-second DCCD backup check (`WAIT_TIMEOUT`). It retains
pipeline `pipefail`, private scratch cleanup, and stage-named errors; table
presence alone is not a row-level recovery drill.
New outputs are the paths absent from a pre-dump inventory of `/backup`, so
mtimes cannot select a retained file. Right after that inventory, the wrapper
deletes any leftover `sqlite3_travel_*` file that is not an encrypted dump or its
SHA1 sidecar (for example plaintext left by an earlier failed cleanup) and fails
before dumping if it cannot; any other unexpected file in `/backup` makes it
refuse to dump. A run never succeeds beside a leftover plaintext dump.
On any failure, including an early dump
or discovery failure, a bounded scan deletes new files that are not an
encrypted dump or its SHA1 sidecar; retained files are never touched and the
original failure status is preserved. Before dumping, the wrapper refuses to run unless the
local clock is newer than every retained timestamped dump name, so a repeated
v4 timestamp (clock or DST rollback) fails closed instead of overwriting a
verified pair.
After verification, the decrypted verification copy and private GnuPG home are
deleted before the success message; a failed deletion, or a failed exit cleanup
after an otherwise successful run, makes the run exit nonzero.
Only after every check passes does a bounded `prune` stage, inside the same
budget, delete strictly named `sqlite3_travel_*` files, never the new pair. A dump
and its SHA1 sidecar expire as a pair: both are deleted only when both are older
than 2880 minutes, and both are kept if either is still inside the window; an
expired file whose partner no longer exists is deleted. A failed verification prunes nothing; a failed retention
scan fails the run without deleting anything. This replaces v4 cleanup, which
pruned before verification; @DevSecNinja must review it during exception review
(no renewal or broadening implied).
The backup sidecar's `/tmp` is an in-memory tmpfs counted against
`BACKUP_MEM_LIMIT` (default `512m`), and both the dump and the uncompressed
verification copy pass through it. Keep `travel.db` under about 200 MiB at the
default limit, or raise `BACKUP_MEM_LIMIT` to at least 2.5 times the database
size plus 100 MiB. Exceeding it fails the run (OOM kill or write error), which
DCCD reports as a failed backup, never as a verified one.
Checksum verification requires one lowercase SHA1 record naming the selected
dump (two spaces for text mode or space plus `*` for binary mode), then hashes
the selected dump directly. It does not trust a manifest path to select another
file. PR #954 tightens checksum verification and adds the shared budget,
inventory-based discovery, failure cleanup, leftover-plaintext removal, pair-wise
expiry, and scratch cleanup before success above; no backup artifact, path,
engine, network, or privileges change, and no new exception is granted. The
exception's recorded `29c7e97` job and wrapper hash remain historical proof, not
runtime validation of the revised wrapper.
Persisted key files remain readable in the source mount: root plus `DAC_OVERRIDE`
can read them, plaintext scratch and passphrase material, and modify outputs.
Read-only source, no network and the short job do not eliminate exposure;
GPG/SHA1 neither protects against a compromised backup container nor establishes output authenticity.

The pre-SSO backup from the first deployment is only an initial baseline.
[Post-merge step 6](services/trek.md#post-merge-deployment) requires a second
`dccd-all` after bootstrap, administrator/policy configuration, and setup, with a
new job `01` receipt and encrypted pair created after setup. Verify representative
administrator/users/trips, original keys, and uploads from that coordinated
recovery point before declaring setup complete.

**Historical `5.1.4` evidence:** the recorded 2026-11-21 Linux AMD64
run upgraded populated `5.1.0` to `5.1.4`, then used the original `4.9.2`
`/init` and unchanged wrapper against read-only live database/WAL/SHM.
The writer completed 417 transactions; the snapshot held coherent revision
`211`. Full recovery of all 554 schema objects, original keys, AES-GCM data,
uploads, pre-upgrade sessions, and direct-app authorization passed again
after restored-app recreation. Each cycle produced one encrypted pair and
the required receipts; under the previous v4 cleanup, 48-hour retention kept
the 47-hour pair and removed the 49-hour pair (not yet rerun with
wrapper-owned retention). See [dated evidence](services/trek.md#november-21-candidate-514)
for ownership, hardening, cleanup, and the historical November 21 test results.
A synthetic `5.1.4` → `5.3.0` run is recorded under the
[December 12 synthetic evidence](services/trek.md#december-12-530-upgrade-synthetic).

The [immutable historical record](https://github.com/DevSecNinja/truenas-apps/blob/e37798bde88184534ec54d171e27f0ab1a25792b/services/trek/README.md)
retains earlier proofs: the October 27 ARM64 timeout produced no encrypted
output; October 28 mocks proved wrapper/signals, not real crypto; actual
wrong-schema/sentinel rejection belongs only to the `5.0.0` run.
Later AMD64 success disproves blanket read-only incompatibility, not those
dated observations. None of these tests was rerun for this documentation.
Keys/uploads stayed unchanged while the writer changed the database.
Changing-upload coordination, actual provider/proxy/SSO, and target-host
recovery remain [post-merge checks](services/trek.md#post-merge-checks). After
deployment, verify child snapshots, replicas, and off-site recovery before
claiming coverage or an RPO.

### TREK Restore Procedure

<!-- dprint-ignore -->
!!! warning "Coordinated recovery only"
    Use this procedure on the deployed `trek` app with a reviewed recovery
    image. Restore the database, original keys, and uploads as one set.

The v4 SQLite `.backup` operation produces a **binary SQLite database**, not
SQL text. Do not feed the decrypted file to a SQL import command. Select a
coordinated recovery point containing the dump, original `ENCRYPTION_KEY`,
persisted encryption/JWT key material under `./data/app`, and matching
`./data/uploads`. A dump alone is insufficient.

Use **Bash on the approved recovery host**, as the deployment user, from
`/mnt/vm-pool/apps`. Keep the selected recovery revision fixed: do not run
`git pull`, `dccd`, its deployment aliases, or `dccd -D` (which still requires
Git synchronization) during recovery. Run each step separately in the same
Bash session; **stop on any failure and do not continue to restart**.

1. Validate the selected dump in private scratch, never over live data.
    `DUMP` is a placeholder for the selected absolute artifact path. The
    backup pair is owned by `3134:3134` with mode `0600`, so `sudo install`
    copies it, with its original basenames, into scratch owned by the
    deployment user; every later check reads only those copies. Supply
    the matching `DB_ENC_PASSPHRASE` at GPG's prompt, not in command history.

    Session variables (`RECOVERY_REVISION`, `SCRATCH`) are set at the top level
    so later steps can use them. Every block runs its checks in a
    `( set -euo pipefail … )` subshell: a failed check ends that block with a
    nonzero status but keeps the session, its variables, and the scratch path
    available for cleanup. Stop at the first failing block.

    ```bash
    umask 077
    cd /mnt/vm-pool/apps
    RECOVERY_REVISION=$(git rev-parse HEAD)
    DUMP=/path/to/selected.sqlite3.zst.gpg
    SCRATCH=$(mktemp -d /tmp/trek-restore.XXXXXX)
    (
        set -euo pipefail
        [[ "${RECOVERY_REVISION}" =~ ^[0-9a-f]{40}$ && -d "${SCRATCH}" ]]
        [[ "${DUMP}" == /* ]]
        sudo test -f "${DUMP}" -a -s "${DUMP}" -a -s "${DUMP}.sha1"
        mkdir -m 700 "${SCRATCH}/gnupg"
        COPY="${SCRATCH}/${DUMP##*/}"
        sudo install -o "$(id -u)" -g "$(id -g)" -m 0600 -- "${DUMP}" "${COPY}"
        sudo install -o "$(id -u)" -g "$(id -g)" -m 0600 -- "${DUMP}.sha1" "${COPY}.sha1"
        checksum="$(<"${COPY}.sha1")"
        expected="${checksum:0:40}"
        [[ "${expected}" =~ ^[a-f0-9]{40}$ &&
            ( "${checksum}" == "${expected}  ${COPY##*/}" ||
                "${checksum}" == "${expected} *${COPY##*/}" ) ]]
        actual="$(sha1sum -- "${COPY}")"
        [[ "${actual%% *}" == "${expected}" ]]
        gpg --homedir "${SCRATCH}/gnupg" \
            --output "${SCRATCH}/travel.db.zst" --decrypt "${COPY}"
        zstd --decompress -o "${SCRATCH}/travel.db" "${SCRATCH}/travel.db.zst"
        test "$(sqlite3 "${SCRATCH}/travel.db" 'PRAGMA integrity_check;')" = ok
        sqlite3 "${SCRATCH}/travel.db" \
            'SELECT count(*) FROM users; SELECT count(*) FROM trips;'
    )
    ```

    Require integrity `ok` and expected user/trip counts; inspect representative
    records privately against the selected recovery point. A sidecar naming an
    older file must fail even if that older file still exists. SHA1 detects
    accidental corruption, not authenticity.
2. Pause scheduled/manual deployment and finish backup work. Stop the writer
    and all other TREK containers, then take and verify a protective snapshot
    of the current dataset, configuration, and original keys:

    ```bash
    cd /mnt/vm-pool/apps
    (
        set -euo pipefail
        sudo docker compose --project-name ix-trek -f services/trek/compose.yaml down
    )
    ```

    Do not restore over a live WAL or copy only the live `travel.db`.
    Preserve the stopped database, WAL/SHM, keys, and uploads together.
3. Restore the matching original `ENCRYPTION_KEY` through
    [safe human review](CONTRIBUTING.md#safe-human-review), without generating
    or rotating encryption/JWT keys or `DB_ENC_PASSPHRASE`. Preserve currently
    issued `OIDC_CLIENT_ID`/`OIDC_CLIENT_SECRET`; do not replace them with the
    historical pre-issuance empty values.

    **Disclose before any secret operation:** the target, commands, existing
    identity source, editor temporary plaintext, `${SCRATCH}/.env`, installation
    into `services/trek/.env`, and cleanup. Use the
    [existing 1Password/SOPS identity setup](CONTRIBUTING.md#recommended-age-key-setup-1password-cli),
    or an already provisioned `SOPS_AGE_KEY_FILE`/standard Age identity when
    1Password is unavailable. The deployment aliases use `${APPS_DIR}/age.key`;
    direct SOPS needs that existing path configured explicitly if selected.
    Do not generate an identity or invent a private vault reference.
    For 1Password, disclose `op` authentication/account checks and any `op signin`;
    authentication changes the CLI session and grants broader access. Disclose
    SOPS-triggered `op read "<reference withheld>"` only as a redacted preview,
    never a standalone command. Never print the key or evaluate the key command.
    Configure only the selected key source, consistently for all commands.

    Use the existing SOPS binary provisioned by `dccd.sh`, not an assumed
    development-only `mise` installation on TrueNAS. The selected revision
    currently caches SOPS at the path below; if unavailable, stop and establish
    the correct already-provisioned executable with the operator. Exporting
    `SOPS_BIN` also makes the repository validator use that same binary.
    Perform the canonical identity preflight, discarding plaintext:

    ```bash
    export SOPS_BIN=/mnt/vm-pool/apps/bin/sops-v3.13.3
    (
        set -euo pipefail
        test -x "${SOPS_BIN}"
        "${SOPS_BIN}" decrypt --input-type dotenv --output-type dotenv \
            services/trek/secret.sops.env >/dev/null
    )
    ```

    Complete the editor workflow and metadata checks, reconciling original
    recovery keys with issued OIDC values. Finalize the selected ciphertext
    and leave it unchanged throughout the next block. Editing ciphertext
    **does not update `.env`**. Materialize it directly, without deployment
    or Git synchronization, as the deployment user (not with `sudo`):

    ```bash
    (
        set -euo pipefail
        umask 077
        test "$(git rev-parse HEAD)" = "${RECOVERY_REVISION:?}"
        test -d "${SCRATCH:?}"
        test "$(stat -c '%a:%u' -- "${SCRATCH}")" = "700:$(id -u)"
        ciphertext_before=$(sha256sum services/trek/secret.sops.env)
        bash scripts/validate-sops-secrets.sh services/trek/secret.sops.env \
            DOMAINNAME ENCRYPTION_KEY DB_ENC_PASSPHRASE OIDC_CLIENT_ID OIDC_CLIENT_SECRET
        test ! -e "${SCRATCH}/.env"
        test ! -L "${SCRATCH}/.env"
        "${SOPS_BIN:?}" decrypt --input-type dotenv --output-type dotenv \
            services/trek/secret.sops.env >"${SCRATCH}/.env"
        test "$(sha256sum services/trek/secret.sops.env)" = "${ciphertext_before}"
        test -s "${SCRATCH}/.env"
        awk -F= '
            /^(DOMAINNAME|ENCRYPTION_KEY|DB_ENC_PASSPHRASE|OIDC_CLIENT_ID|OIDC_CLIENT_SECRET)=/ {
                value = substr($0, index($0, "=") + 1)
                if (value == "") exit 1
                if ($1 == "ENCRYPTION_KEY" &&
                    (length(value) != 64 || value ~ /[^0-9a-fA-F]/)) exit 1
            }
        ' "${SCRATCH}/.env"
        test ! -L services/trek/.env
        install -m 600 -- "${SCRATCH}/.env" services/trek/.env
        test -f services/trek/.env
        test -s services/trek/.env
        test -r services/trek/.env
        test "$(stat -c '%a:%u' -- services/trek/.env)" = "600:$(id -u)"
        cmp -s -- "${SCRATCH}/.env" services/trek/.env
    )
    ```

    The validator decrypts **again** to check required names and unresolved
    sentinels without printing values; disclose that additional read. The
    scratch check rejects empty required values and malformed `ENCRYPTION_KEY`.
    Neither proves that the original key matches the recovery set: confirm
    that privately before proceeding. `cmp -s` verifies installed bytes without
    printing them; metadata/readability checks require mode `0600` and deployment
    user ownership. Stop on failure; resolve ownership with the operator rather
    than broadening permissions. `.env` is gitignored. Never `source`, `eval`,
    print, or use `docker compose config` to inspect plaintext secrets.
4. Stage verified matching `data/app` key material and `data/uploads` under
    `RECOVERY_SET` (an absolute-path placeholder below, outside the live and
    rollback trees). Preserve the entire stopped tree at
    `services/trek/backups/pre-restore/data`, beneath a private `0700` parent.
    `services/**/backups/` is gitignored; never preserve sensitive state beside
    the ignored `data/` or `backups/` directories.

    Review the declared child dataset and actual mount layout first. This
    directory-move procedure requires ordinary data directories on the same
    filesystem as the preservation path. If a data path is a dataset/mountpoint,
    or the move crosses filesystems, stop for an operator-reviewed ZFS/copy
    recovery plan. Do not delete or unmount data to force it through.

    ```bash
    (
        set -euo pipefail
        RECOVERY_SET=/path/to/verified-matching-state
        ROLLBACK=services/trek/backups/pre-restore
        sudo test -d "${RECOVERY_SET}/data/app"
        sudo test -d "${RECOVERY_SET}/data/uploads"
        test -s "${SCRATCH:?}/travel.db"
        sudo test -d services/trek/data
        sudo test ! -L services/trek/data
        sudo test ! -L services/trek/backups
        sudo mkdir -p -- services/trek/backups
        test "$(sudo stat -c %d -- services/trek/data)" = \
            "$(sudo stat -c %d -- services/trek/backups)"
        sudo mkdir -m 700 -- "${ROLLBACK}"
        sudo mv -T -- services/trek/data "${ROLLBACK}/data"
        sudo test -d "${ROLLBACK}/data"
        sudo test ! -e services/trek/data
        sudo cp -a -- "${RECOVERY_SET}/data" services/trek/data
        sudo rm -f -- services/trek/data/app/travel.db-wal \
            services/trek/data/app/travel.db-shm
        sudo cp -- "${SCRATCH}/travel.db" services/trek/data/app/travel.db
        sudo chown -R svc-app-trek:svc-app-trek \
            services/trek/data/app services/trek/data/uploads
        sudo chmod -R u=rwX,g=,o= services/trek/data/app services/trek/data/uploads
        sudo chmod 700 services/trek/data
        test "$(sudo sqlite3 services/trek/data/app/travel.db 'PRAGMA integrity_check;')" = ok
        sudo sqlite3 services/trek/data/app/travel.db \
            'SELECT count(*) FROM users; SELECT count(*) FROM trips;'
    )
    ```

    `mkdir` refuses an existing preservation path, including a symlink; do not
    overwrite or reuse it on retry. A failed move/copy must stop recovery,
    not fall through to deletion or restart. Only the replacement tree's
    WAL/SHM are removed; the rollback tree retains its database, WAL/SHM, keys,
    and uploads together.
5. Only after integrity `ok`, expected records, original keys, uploads, `.env`,
    ownership, and the reviewed recovery image are verified, restart the
    approved stack with the explicitly selected environment file:

    ```bash
    (
        set -euo pipefail
        test "$(git rev-parse HEAD)" = "${RECOVERY_REVISION:?}"
        sudo docker compose --project-name ix-trek --env-file services/trek/.env \
            -f services/trek/compose.yaml up -d --wait trek
    )
    ```

    This starts only `trek-init` and `trek`. Do not start `trek-db-backup` yet:
    a successful run prunes backup pairs older than 48 hours, which could delete
    recovery points before this restore is accepted.

    Verify readiness, existing SSO users and administrator status, authorized
    and denied trip access, and readable uploaded documents. After those checks
    pass, preserve the existing backup pairs, then create a fresh encrypted
    backup before resuming deployment automation, without changing the selected
    recovery revision:

    ```bash
    (
        set -euo pipefail
        test "$(git rev-parse HEAD)" = "${RECOVERY_REVISION:?}"
        sudo mkdir -- services/trek/backups/pre-restore/db-backup
        sudo cp -a -- services/trek/backups/db-backup/. \
            services/trek/backups/pre-restore/db-backup/
        BEFORE="$(sudo find services/trek/backups/db-backup -type f -name 'sqlite3_travel_*' | sort)"
        sudo docker compose --project-name ix-trek --env-file services/trek/.env \
            -f services/trek/compose.yaml up -d --no-deps --force-recreate trek-db-backup
        test "$(sudo timeout 300 docker wait trek-db-backup)" = 0
        LOGS="$(sudo docker logs trek-db-backup 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
        test "$(grep -cE 'Backup 01 routines finish time: .+ with exit code 0([[:space:]]|$)' <<<"${LOGS}")" = 1
        if grep -qE 'routines finish time: .+ with exit code (-|[1-9])|reported errors' <<<"${LOGS}"; then
            exit 1
        fi
        test "$(grep -cF 'TREK encrypted backup verified: SHA1, GPG, ZSTD, SQLite integrity and schema.' <<<"${LOGS}")" = 1
        AFTER="$(sudo find services/trek/backups/db-backup -type f -name 'sqlite3_travel_*' | sort)"
        NEW="$(comm -13 <(printf '%s\n' "${BEFORE}") <(printf '%s\n' "${AFTER}"))"
        test "$(grep -cE '\.sqlite3\.zst\.gpg$' <<<"${NEW}")" = 1
        test "$(grep -cE '\.sqlite3\.zst\.gpg\.sha1$' <<<"${NEW}")" = 1
    )
    ```

    `--force-recreate` gives the job a fresh log, so earlier runs cannot satisfy
    the checks. The block stops unless, within 300 seconds, the job exits `0`,
    logs exactly one successful job `01` completion and no errors, prints the
    wrapper's verification message once, and writes exactly one new encrypted
    dump and SHA1 sidecar. Resume deployment automation only after it passes.

    Remove private decrypted scratch after validation, or after an aborted
    attempt once no longer needed.
    Retain the protective snapshot, `services/trek/backups/pre-restore/data` and
    `services/trek/backups/pre-restore/db-backup` until recovery is accepted.

The 2026-11-21 synthetic full recovery against `5.1.4` succeeded, but did not
exercise production storage recovery or live provider/proxy/SSO. A target-host
coordinated recovery check is a [post-merge check](services/trek.md#post-merge-checks).
Only the [scoped backup exception](services/trek.md#temporary-backup-risk-exception-2026-11-22)
conditionally clears that backup risk until **2026-12-22**, and the `5.3.0`
app image change requires its immediate owner review.

## Restore Open Archiver

**Known security risk: production adoption is not yet approved.** A live
Trivy scan found fixable HIGH/CRITICAL dependencies in the exact published
image. The [dated per-image review](https://github.com/DevSecNinja/truenas-apps/issues/789#issuecomment-5859558979)
now covers all eight image inputs, but every adoption decision remains
**NOT APPROVED**. The synthetic recovery evidence below is not a security assessment or
permission to deploy that image. The implementation can be completed without
accepting production risk: require an upstream-fixed artifact or an explicit,
narrowly reviewed operator exception under the
[adoption policy](ARCHITECTURE.md#adoption-gate-and-remediation-ownership).
Dependency remediation remains upstream; no patched dependency fork will be
maintained here. Production onboarding still requires per-image adoption and
runtime clearance, a reviewed Compose pin of the approved current-source,
published and digest-verified derivative, and the administrator-only Entra
role assignment before Custom App creation. Shared Traefik's attachment and
external declaration remain deferred until the app network exists; add them
through normal reviewed, tracked changes during onboarding.
Follow [First-Run Setup](services/open-archiver.md#first-run-setup); recovery
commands are not a shortcut around those gates.

Open Archiver has no Compose profile and normal selection includes all eight
services. Only TrueNAS-mode dccd checks Custom App enrollment; generic/unscoped
dccd outside that mode and raw Compose, including the backup and repair
invocations below, do not have that guard. While adoption is blocked, runtime
acceptance must be separately approved and isolated with synthetic data.
The Valkey memory changes have not received new runtime validation.

Earlier synthetic PostgreSQL, encrypted archive, and Valkey recovery passed on
rootless Podman AMD64 using only test credentials. The published GHCR digest
was pulled anonymously and the full stack recreated healthy, with init and
migration exiting `0`. Production deployment and storage-layer recovery remain
unverified under [issue #789](https://github.com/DevSecNinja/truenas-apps/issues/789).

### Open Archiver Synthetic Restore Evidence

The following outcomes were verified on **2026-09-27** against the earlier
implementation and the still-pinned published derivative. No production
credentials were used. They predate the app-role gate, non-recursive routine
init/explicit repair mode, Dockerfile/publication workflow revisions, and
backup runner/freshness-checker changes; they do not validate those changes.
Revised image source has not yet been published or runtime tested, and real
Entra configuration/checks remain pending.

Mixed-outcome shell tests and checker mocks are separate regression checks,
not real-container backup or restore evidence. No real-container backup run
or new restore is recorded for the runner/checker changes.

| Check                     | Verified outcome                                                                                                                                                                                                                                                                                                                                                                                         |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Schema and authentication | Migrated the real upstream schema and created the first administrator; second setup returned `403`, unauthenticated access returned `401`                                                                                                                                                                                                                                                                |
| Runtime hardening         | App root-filesystem write failed with `EROFS`; archive hardlink succeeded; database role had `rolsuper=false`, `rolcreatedb=false`, and `rolcreaterole=false`                                                                                                                                                                                                                                            |
| Repeat startup            | Init succeeded multiple times; restarting the original test stack preserved the email and search index                                                                                                                                                                                                                                                                                                   |
| Published runtime         | Anonymously pulled the exact Compose-pinned GHCR digest; full stack recreated healthy, with init and migration exiting `0`                                                                                                                                                                                                                                                                               |
| Archive fixture           | Uploaded a ZIP containing MIME EML with a text attachment; ingestion and indexing completed for exactly one email                                                                                                                                                                                                                                                                                        |
| OCR                       | Actual Tika recognized `ARCHIVE OCR 1420` in a generated PNG through the app's isolated parser network                                                                                                                                                                                                                                                                                                   |
| Quiescence                | Drained queues, stopped the app cleanly with exit `0`, and copied the encrypted archive                                                                                                                                                                                                                                                                                                                  |
| Backup execution          | Reran the mapped-identity sidecar: one PostgreSQL and one Redis-protocol job, each exactly once; sidecar exited `0`                                                                                                                                                                                                                                                                                      |
| Artifacts and permissions | Both GPG+ZSTD dumps passed SHA1 verification; output directory was `3132:3132`, mode `0700`, and fresh dump mode was `0600`                                                                                                                                                                                                                                                                              |
| PostgreSQL recovery       | GPG-decrypted and ZSTD-decompressed the SQL into an entirely fresh PostgreSQL 17 container; restored one user and one archive sentinel row                                                                                                                                                                                                                                                               |
| Archive recovery          | Used `StorageService.get` with the original test storage encryption key against the copied archive and restored database; verified mail and embedded attachment content plus the ciphertext prefix                                                                                                                                                                                                       |
| Valkey recovery           | Decrypted the RDB and restored it into a fresh Valkey 8 instance; confirmed ingestion metadata was present                                                                                                                                                                                                                                                                                               |
| Full reindex              | Emptied Meilisearch documents to `0`, then called `POST reindex-all` with `mode=full`; rebuilt `1` document from preserved archived data while database email count remained `1`                                                                                                                                                                                                                         |
| HTTPS proxy boundary      | Official upstream Traefik `3.7.10` (same version, not the DHI build), router generated from the earlier app labels, and repository middleware chain/rules; only the Forward Auth endpoint used a synthetic responder. Anonymous setup/health returned `401`, allowed-auth health `200`, the protected source API without a local token `401`, and unmatched host `404`; the new role gate was not tested |

Original-stack restart persistence does not prove restart of the restored
stack. These results do not establish actual Entra login, production MFA, real mailbox
integration, UI download acceptance, load capacity, or TrueNAS
snapshot/replication/off-site recovery. They also do not turn the separate
engine dumps into an atomic full-archive backup.

<!-- dprint-ignore -->
!!! warning "Keep matching state and original encryption keys"
    PostgreSQL metadata and encrypted `./data/archive` files must come from a
    matching recovery point. Preserve the original `ENCRYPTION_KEY` and
    `STORAGE_ENCRYPTION_KEY`; generating replacements does not decrypt existing
    credentials or archived messages. Retain `DB_ENC_PASSPHRASE`, SOPS/age
    recovery access, and storage-layer recovery keys independently of the NAS.
    Meilisearch is rebuildable but contains sensitive searchable plaintext.
    Valkey queue/MFA state is sensitive and must not be replayed from an
    unrelated checkpoint.

### Coordinated Open Archiver Checkpoint

Use this before upgrades or a planned recovery test. Nightly online dumps
alone do not perform these steps.

1. Suspend automated redeploys and prevent interactive/API writes. Disable
    mailbox sources and scheduled imports in the application so no new work is
    enqueued. Keep workers running long enough to finish active ingestion and
    indexing; verify queue state and deal explicitly with failed, delayed, or
    retrying work. If a drain cannot be established, do not call the checkpoint
    coordinated.
2. **Drain before stopping the app.** The upstream worker can force-exit after
    five seconds. The local supervisor's 20-second deadline and Compose's
    30-second stop grace do not guarantee drain. Stop only the `open-archiver`
    application container in its existing TrueNAS project after drain, and
    verify all five child processes have exited. Leave PostgreSQL and Valkey
    running for engine-level dumps; prevent all other writers.
3. In the existing project, run the one-shot backup without its healthy-app
    dependency. This raw Compose invocation is for operator troubleshooting,
    checkpoint capture, or restoration only—not the normal deployment path.
    Confirm the project name matches the existing Custom App first:

    ```sh
    cd /mnt/vm-pool/apps/services/open-archiver
    sudo docker compose --project-name ix-open-archiver -f compose.yaml run --rm --no-deps open-archiver-db-backup
    ```

    The service automatically invokes the per-job runner. Require exit status
    zero and exactly one successful completion for each job (`01` and `02`),
    with no nonzero or malformed completion records or known dump/output-move
    error diagnostics.
    A removed one-off container is not the named container inspected by the
    normal dccd freshness check; retain its reviewed, secret-free run evidence.
4. While application writes remain blocked, capture matching quiesced
    `./data/archive` files and dataset snapshots containing the selected dumps.
    Include Valkey state from this checkpoint if queue recovery will be used.
    Record snapshot identifiers, dump filenames/checksums, image revisions,
    key versions, and the decision about pending jobs together. Do not mix
    unrelated live PostgreSQL directories, queue snapshots, and archive copies.
5. Verify both dump artifacts and their SHA1 sidecars, then test GPG decryption
    and ZSTD decompression in a restricted recovery workspace. Use a protected
    credential prompt/channel, not a passphrase in command arguments or logs.
    SHA1 is the configured corruption check, not proof of authenticity.
    Check archive completeness and representative decrypt/download results
    in an isolated recovery test, without restarting production writers.
6. Ensure this matching checkpoint reaches the required snapshot, replication,
    and off-site layers before claiming it protected. Task A reads live files:
    if relying on it for the checkpoint, finish and verify its copy while state
    remains quiesced, or retain a separately protected checkpoint copy.
    Resume the app and sources only after capture and verification, then
    restore normal deployment automation and backup checks.

### Recovery Procedure

1. Suspend redeploys and all writers. Preserve the failed data and current
    secrets in a restricted recovery location; take a protective snapshot if
    possible. Restore into isolated fresh paths/instances first. Do not delete
    the live data tree, overwrite the only backup, or roll back sibling datasets.
2. Select one coordinated checkpoint. Recover the PostgreSQL dump, matching
    archive tree, and optional matching queue state from local snapshots,
    replication, or [encrypted off-site storage](#restore-from-azure-blob).
    Recover the original encryption keys securely without printing them.
    Keep source credentials, decrypted SQL, and plaintext attachments private.
3. Verify available checksums; decrypt the selected artifacts with the matching
    `${DB_ENC_PASSPHRASE}` and decompress with ZSTD. DB01 yields PostgreSQL SQL;
    DB02 yields a Redis-compatible RDB. Use a restricted workspace outside the
    tracked checkout; do not feed an RDB into `psql`.
4. Prepare fresh directory roots with routine init, then start only a fresh
    compatible PostgreSQL instance with the read-only `config/init-database.sql`
    hook and the configured separate administrator credential.
    It must create the nonsuperuser `openarchiver` login and owned
    `openarchiver` database. Confirm its authenticated app-role `SELECT 1`
    health check passes. Restore the SQL with `psql` as that app role,
    enabling `ON_ERROR_STOP`, into the **fresh database before app migrations**
    run. Do not overlay an existing application schema. Check restore errors,
    ownership, and record counts; never pass the admin password to the app.
5. Install the complete matching `./data/archive` tree, preserving encrypted
    files and layout. Retain the failed tree separately and take a protective
    snapshot before changing permissions. After the SQL restore, stop
    PostgreSQL and all other data writers, including the app, Valkey,
    Meilisearch, migrations, and backup jobs. Keep redeploy automation suspended.
    Routine init is non-recursive with
    `OPEN_ARCHIVER_REPAIR_PERMISSIONS=false`; it does not repair restored
    descendants. Confirm the existing Custom App project is
    `ix-open-archiver`, then run the explicit repair from the service directory:

    ```sh
    cd /mnt/vm-pool/apps/services/open-archiver
    sudo docker compose --project-name ix-open-archiver -f compose.yaml run --rm --no-deps -e OPEN_ARCHIVER_REPAIR_PERMISSIONS=true open-archiver-init
    ```

    Require exit status zero and verify ownership/modes before restarting any
    writer. This retains secret validation and recursively repairs only
    archive, scratch, Meilisearch, PostgreSQL, and Valkey trees under `./data`;
    it never touches tracked `./config`. Archive/scratch/search use the
    dedicated app identity, while PostgreSQL and Valkey use their Compose
    identities. Do not persist the repair override for routine deployments.
    Keep sources and the frontend unavailable to writers during recovery.
6. Restore Valkey **only from the same coordinated checkpoint** if replay is
    appropriate. Install DB02's RDB into a fresh Valkey data directory, or
    recover the matching complete Valkey persistence directory. After installing
    either set of persistence files, repeat step 5's explicit repair with all
    writers stopped **before starting Valkey**.
    For RDB-only recovery, start Valkey with AOF temporarily disabled so old AOF
    data cannot override the RDB. Re-enable AOF persistence and verify a new AOF
    is established before returning to the normal `--appendonly yes`
    configuration. In either case,
    review queued jobs against restored database/archive state before workers
    start. Without matching queue state, deliberately reset/reconcile jobs and
    transient MFA sessions, then restart sources under supervision; do not
    blindly replay a newer or unrelated queue.
7. If Meilisearch was lost or does not match the restored state, prepare a fresh
    index and perform a **full application reindex** after the app restarts in
    step 8. It cannot replace the encrypted archive or PostgreSQL backup.
    Scratch files are regeneratable,
    but may contain plaintext and unfinished imports: retain anything needed
    for investigation, then clean up only reviewed paths while workers are
    drained and stopped.
8. Restore using the compatible fixed app revision associated with the
    checkpoint. The initial selected release `v0.6.0` predates the archive
    integrity fix in `2082eba984ca771c23c2a7c60fc9284794e24b9b`; do not downgrade
    to it as a recovery shortcut. Run the separate migration one-shot to
    successful completion before the app. Normal dccd pulls merged changes,
    so confirm the intended image/schema version before resuming deployment.
9. Through `chain-auth@file` and the app-local
    `Role("open-archiver-access")` gate, verify with fresh sessions that an
    unauthenticated request and a signed-in user without the role are denied,
    including `GET /setup` and `POST /api/v1/auth/setup`, while an approved
    assigned user passes the role gate. Verify local login/MFA, that `/setup` is locked,
    mailbox/source settings, archive counts, and representative message and
    attachment downloads. Test OCR search after reindex, inspect queue
    reconciliation, then enable one source for a least-privilege test import.
    Only resume all sources and automation after integrity checks pass.
10. Run the normal `dccd-all` deployment/backup check and verify fresh DB01
    and DB02 artifacts plus independent archive coverage. Record actual
    seed/backup/decrypt/restore evidence before treating recovery as tested.

---

## Restore Warehouse

**Pending first deployment.** [Warehouse](services/warehouse.md) holds one
PostgreSQL database, `warehouse`, dumped by `warehouse-db-backup` as role
`warehouse`. Recovery restores that dump into a fresh data directory, in which
the first-init hook has recreated the foundation roles. The next
`warehouse-load` run restores the loader role and every grant. It adapts the
generic [PostgreSQL procedure](#restore-a-database-dump) to the Warehouse
stack; there is no other app file state to coordinate. The inbox dataset
`/mnt/vm-pool/warehouse-inbox` must exist before step 7.

<!-- dprint-ignore -->
!!! warning "Roles and database grants are not in the dump"
    A single-database `pg_dump` carries no cluster-wide roles and no
    database-level grants such as `GRANT CONNECT ON DATABASE`. The first-init
    hook recreates `warehouse`, `dw_exporter`, and the exporter's `CONNECT`
    grant. Every `warehouse-load` run re-creates the loader and reader roles
    when missing, sets `dw_loader`, and re-applies every grant. The dump
    still contains `GRANT` statements to those roles, so step 5 creates them
    as `NOLOGIN` placeholders; the placeholders only let those statements
    apply. The `dw_mcp` login is restored by the workstation route's
    one-shot `warehouse-db-roles` once that layer exists.

Use Bash on `svlnas` as the deployment user, and run every step in the same
session. Stop at the first failing step. The decrypted SQL is plaintext
personal data; keep it in the private scratch directory only. Supply the
matching `DB_ENC_PASSPHRASE` at GPG's prompt, retrieved through
[safe human review](CONTRIBUTING.md#safe-human-review), never in command
arguments or history.

| Variable  | Example                                                                       | What to set                                                                     |
| --------- | ----------------------------------------------------------------------------- | ------------------------------------------------------------------------------- |
| `DUMP`    | `/mnt/vm-pool/apps/services/warehouse/backups/db-backup/SELECTED.sql.zst.gpg` | Absolute path of the selected `pgsql_warehouse_warehouse-db_*.sql.zst.gpg` dump |
| `SCRATCH` | Set by `mktemp`                                                               | Private scratch directory; leave as generated                                   |

1. List the available dumps, then copy the selected pair into private scratch,
    compare the `.sha1` sidecar, decrypt, and decompress. The pair is owned by
    `3139:3139` with mode `0600`, so `sudo install` copies it to files owned by
    the deployment user; later checks read only those copies.

    ```bash
    sudo ls -l /mnt/vm-pool/apps/services/warehouse/backups/db-backup/
    ```

    ```bash
    umask 077
    DUMP=/mnt/vm-pool/apps/services/warehouse/backups/db-backup/SELECTED.sql.zst.gpg
    SCRATCH=$(mktemp -d /tmp/warehouse-restore.XXXXXX)
    (
        set -euo pipefail
        [[ "${DUMP}" == /* ]]
        sudo test -s "${DUMP}" -a -s "${DUMP}.sha1"
        mkdir -m 700 "${SCRATCH}/gnupg"
        COPY="${SCRATCH}/${DUMP##*/}"
        sudo install -o "$(id -u)" -g "$(id -g)" -m 0600 -- "${DUMP}" "${COPY}"
        sudo install -o "$(id -u)" -g "$(id -g)" -m 0600 -- "${DUMP}.sha1" "${COPY}.sha1"
        checksum="$(<"${COPY}.sha1")"
        expected="${checksum:0:40}"
        [[ "${expected}" =~ ^[a-f0-9]{40}$ &&
            ( "${checksum}" == "${expected}  ${COPY##*/}" ||
                "${checksum}" == "${expected} *${COPY##*/}" ) ]]
        actual="$(sha1sum -- "${COPY}")"
        [[ "${actual%% *}" == "${expected}" ]]
        gpg --homedir "${SCRATCH}/gnupg" \
            --output "${SCRATCH}/warehouse.sql.zst" --decrypt "${COPY}"
        zstd --decompress -o "${SCRATCH}/warehouse.sql" "${SCRATCH}/warehouse.sql.zst"
    )
    ```

    SHA1 detects accidental corruption, not authenticity.
2. Pause scheduled and manual deployments so dccd cannot restart the stack.
    Stop the stack, then take and verify a protective snapshot of the dataset:

    ```bash
    cd /mnt/vm-pool/apps/services/warehouse
    sudo docker compose --project-name ix-warehouse -f compose.yaml down
    ```

    `warehouse-backend` is external and owned by `_bootstrap`, so `down`
    leaves it in place; vmagent stays attached and the later steps reuse it.

3. Move the current data directory aside rather than deleting it:

    ```bash
    sudo mv data/postgres "data/postgres.pre-restore-$(date +%Y%m%d-%H%M%S)"
    ```

4. Start only `warehouse-db`. `warehouse-init` runs first and creates an empty
    `./data/postgres`; the first-init hook then recreates `warehouse`,
    `dw_exporter`, and the exporter's `CONNECT` grant. Repeat the inspect
    command until it prints `healthy`; the health check logs in as `warehouse`,
    which proves the hook ran.

    ```bash
    sudo docker compose --project-name ix-warehouse -f compose.yaml up -d warehouse-db
    sudo docker inspect --format '{{.State.Health.Status}}' warehouse-db
    ```

5. Create the six loader and reader roles as `NOLOGIN` placeholders, as
    `warehouse`. The dump contains `GRANT` statements to `dw_loader`,
    `dw_mcp`, `dw_bi`, `dw_read_typed`, `dw_read_mart`, and
    `dw_read_private`, and the restore in step 6 stops on the first error:

    ```bash
    sudo docker exec -i warehouse-db psql -v ON_ERROR_STOP=1 -U warehouse -d warehouse <<'SQL'
    CREATE ROLE dw_read_mart NOLOGIN;
    CREATE ROLE dw_read_typed NOLOGIN;
    CREATE ROLE dw_read_private NOLOGIN;
    CREATE ROLE dw_loader NOLOGIN;
    CREATE ROLE dw_mcp NOLOGIN;
    CREATE ROLE dw_bi NOLOGIN;
    SQL
    ```

6. Restore the dump as `warehouse`:

    ```bash
    sudo docker exec -i warehouse-db psql -v ON_ERROR_STOP=1 -U warehouse -d warehouse < "${SCRATCH}/warehouse.sql"
    ```

    Any error stops the restore. Do not continue to step 7 after a failure;
    fix the cause and repeat from step 2, which stops `warehouse-db` before a
    new empty data directory is prepared.
7. Confirm that the inbox dataset `/mnt/vm-pool/warehouse-inbox` exists;
    `warehouse-load` fails the start without it. The loader loads every inbox
    file it has not seen, and the restored database has not seen exports added
    after the selected dump. An export copied in later can keep an older
    modification time, so do not filter by date. To keep the selected
    recovery point, first move every export out of the source folders (for
    example into a `hold` folder outside `tripit/`) and copy them back only
    after the verification below. Start the full stack, wait
    for the loader and then the backup to exit, and verify schemas,
    representative row counts, and grants against the selected recovery
    point. Each `docker wait` prints the exit code, which must be `0`:

    ```bash
    sudo docker compose --project-name ix-warehouse -f compose.yaml up -d
    sudo docker wait warehouse-load
    sudo docker logs warehouse-load
    sudo docker wait warehouse-db-backup
    sudo docker exec warehouse-db psql -U warehouse -d warehouse -c '\dn+'
    ```

    The stack runs `warehouse-load` first and starts `warehouse-db-backup`
    only after the loader succeeds. The loader restores the `dw_loader` login
    and password, the group memberships, and the `CONNECT` and `TEMPORARY`
    grants, and rebuilds every view and grant. It leaves `dw_mcp` and `dw_bi`
    as `NOLOGIN`; the workstation route's one-shot restores the `dw_mcp`
    login once that layer exists. Confirm that the log shows one
    `dccd.backup: complete` line. Inbox files loaded after the selected
    recovery point load again if they are still in the inbox; the others are
    skipped by hash.

    If the loader fails, for example on a rejected inbox file, the backup does
    not start. Fix or remove the file and run the `up -d` command again.

    Confirm that `warehouse-db-backup` wrote a new dump and that
    `up{job="postgres_warehouse"}` returns to `1`. Then resume scheduled
    deployments and run `dccd-all` so the backup check confirms job `01`.
8. Delete the scratch directory:

    ```bash
    rm -rf -- "${SCRATCH}"
    ```

    Remove the moved-aside `data/postgres.pre-restore-*` directory only after
    verification, once a snapshot taken after the restore exists.

### Warehouse Synthetic Restore Evidence

On **2026-12-13**, a disposable rootless Podman stack (docker-compose v5.4.0
against the Podman socket) ran the Warehouse Compose file with synthetic
secrets. `warehouse-init` refused a `GENERATE` sentinel, `pg_hba.conf`
rejected the superuser over TCP while SCRAM logins for other roles worked, the
role hook created
the expected roles, the exporter reported `pg_up 1`, and `warehouse-db-backup`
exited `0` with a GPG+ZSTD dump and SHA1 sidecar owned `3139:3139`, mode
`0600`. The dump verified, decrypted, and restored as `warehouse` into a
freshly initialised data directory, reproducing rows, the view, and the table
and schema grants.

The run found that a single-database dump does not carry cluster-wide roles or
database-level `CONNECT` grants; step 5 above covers roles added later. A
TrueNAS host deployment, DCCD `-B` backup confirmation, and the metrics scrape
(then by Alloy, now by vmagent) were not exercised. See the
[full results](services/warehouse.md#synthetic-restore-evidence). On
2026-12-14, the loader end-to-end test confirmed that the next loader run
re-creates dropped loader and reader roles, and that the backup starts only
after the loader finishes; see
[Loader Evidence](services/warehouse.md#loader-evidence).

---

## Restore changedetection.io file state

changedetection.io persists **critical mutable file state**, not SQLite or
another formal database. The entire
`services/changedetection/data/` directory is mounted at `/datastore` and
contains global/watch/tag JSON files, `secret.txt`, history snapshots, and
screenshots. Session/API secrets are generated by the app in this persisted
state; restoring only watch definitions does not restore the complete
instance.

Browser fetching is enabled under an exact-version accepted-risk exception.
Preserve historical screenshots and watch settings; restoring files does not
justify broadening that exception or reverting to old browser definitions.
See [current browser configuration](services/changedetection.md#browser-and-networks).

The directory receives existing **vm-pool 3-layer** coverage: recursive ZFS
snapshots, cross-pool replication, and encrypted off-site Cloud Sync (Task A).
There is no `changedetection-db-backup` sidecar or encrypted database dump
because there is no database engine. The `dccd-all` database freshness check
does not prove that this file state is backed up.

<!-- dprint-ignore -->
!!! warning "A live snapshot is not a multi-file transaction"
    Files can be saved separately while the app is running. A live ZFS
    snapshot preserves a filesystem point in time, not necessarily a mutually
    consistent set of global, watch, tag, and history files. Replication and
    off-site copies do not repair that consistency limitation. Gracefully
    stop the app before a manual consistent snapshot or full-directory export.
    The upstream ZIP backup may have limited history coverage; do not assume
    it can replace a complete datastore restore.

### Safe Recovery Procedure

1. Suspend scheduled dccd deployment and any other automation that could
    restart this app. Record the application image version/digest associated
    with the recovery point; restore with that app version before attempting
    an upgrade. Keep all writers stopped until the file restore is complete.
2. Stop the `changedetection` Custom App through TrueNAS, allowing the
    configured 60-second graceful-stop period. Confirm the application has
    exited and no other instance is writing `/datastore`. If shutdown is
    forced or fails, do not label a subsequent snapshot application-consistent.
3. Preserve the **complete failed `data/` tree**, including hidden files and
    secrets, in a restricted recovery workspace outside the Git checkout.
    Take a protective snapshot where possible. Retain the original recovery
    source and failed tree until recovery is verified; do not delete them.
4. Select a complete recovery point, preferably captured after a graceful
    stop. Browse this child dataset's own
    `/mnt/vm-pool/apps/services/changedetection/.zfs/snapshot/<snapshot-name>/data/`,
    recover the equivalent directory from the local replica, or download it
    through [Restore from Azure Blob](#restore-from-azure-blob). Restore into
    a restricted staging location first, not onto the running app. A live
    snapshot or file-by-file Cloud Sync copy requires additional scrutiny;
    completeness alone does not establish multi-file consistency.
5. Verify the staged tree includes the global/watch/tag JSON, `secret.txt`,
    history snapshots, and screenshots expected for that recovery point.
    Check JSON readability and available backup checksums, but do not treat
    syntactically valid JSON as proof of cross-file consistency. Keep
    credentials, notification URLs, page contents, and screenshots private.
6. With the app still stopped, move the preserved failed tree aside and
    install the complete recovered directory at
    `/mnt/vm-pool/apps/services/changedetection/data/`. Use elevated privileges
    and preserve files, subdirectories, and hidden entries. Do not overlay a
    partial restore onto old files, combine recovery points, or roll back
    sibling datasets.
7. Re-run `changedetection-init` to successful completion in the existing
    TrueNAS app project before starting the application. It restores
    ownership to `svc-app-changedetection` and restrictive `u=rwX,g=,o=`
    permissions. Before using the normal deployment path
    (`dccd-app changedetection`), confirm the merged Compose configuration
    selects the intended compatible image: dccd pulls merged changes, not
    necessarily the version associated with the backup. Verify init completed;
    do not start a second Compose project or bypass init. Stop on
    init/permission errors rather than weakening access.
8. Sign in through SSO and verify settings, watch/tag counts, representative
    historical diffs, and screenshots. Check application logs for missing
    files or parse errors, then test a public JavaScript watch, screenshot, and
    notification. Existing Basic HTTP watch settings are not automatically
    migrated; select the browser fetcher explicitly where wanted, without
    silently rewriting other stored watch settings.
    Account for outbound watch checks/notifications resuming at startup.
    Only then resume deployment automation and confirm all three backup
    layers include the restored directory.

For a manual consistent snapshot/export without a restore, suspend redeploys,
gracefully stop and confirm the writer has exited, then snapshot the child
dataset or copy the entire `data/` tree while it remains stopped. Resume the
normal deployment only after capture finishes.

### Upstream Storage References

The file-state classification is based on changedetection.io `0.60.7`, at
upstream commit `593e9cc48c2b475dacbc3dbdebe2f5136bef8efa`:

- [Store initialization and settings](https://github.com/dgtlmoon/changedetection.io/blob/593e9cc48c2b475dacbc3dbdebe2f5136bef8efa/changedetectionio/store/__init__.py)
- [File-saving datastore](https://github.com/dgtlmoon/changedetection.io/blob/593e9cc48c2b475dacbc3dbdebe2f5136bef8efa/changedetectionio/store/file_saving_datastore.py)
- [Flask application and session-secret handling](https://github.com/dgtlmoon/changedetection.io/blob/593e9cc48c2b475dacbc3dbdebe2f5136bef8efa/changedetectionio/flask_app.py)

A pre-DHI baseline file-state backup/restore passed on Linux amd64 with rootless
Podman `5.8.3`, Compose `5.4.0`, and all three exact image digests pinned for
changedetection.io. An API-created browser watch produced persisted history
and a PNG screenshot. After gracefully stopping the app, the entire datastore
was tar-archived, the original tree retained, and the archive restored into a
fresh directory. Init exited `0`; after force-recreating Chrome and the app,
the same watch, history, screenshot, and HTTP CDP rediscovery were verified.
This evidence covers this app's file-state restore, not a database restore,
TrueNAS production deployment, or recovery through ZFS, replication, or
off-site storage. Synthetic proxy auth routing passed with disposable Traefik
`3.7.10`, the actual app router/middleware labels, and synthetic Forward Auth:
both UI and API returned `401` without authorization and `200` with
authorization. Real Entra/production SSO, TLS termination, and interactive
visual-selector tests remain pending. This historical evidence does not prove
that the current DHI browser works or is patched. Browser execution is now
enabled in Compose under the operator's exact-version risk exception;
completed synthetic DHI checks are recorded separately in
[Browser Runtime Validation](ARCHITECTURE.md#browser-runtime-validation).
They are not a new file-state restore test, a CVE fix, or production TrueNAS
validation.

---

## Persistent State Inventory (Beyond Application-Level Backups)

This section audits **every** `services/*/compose.yaml` in the repository —
not just the apps most likely to have a database — for bind-mounted or named
persistent writable paths, classifies what each one holds, and states the
actual storage-layer coverage it receives. Coverage is **not uniform**: it
depends on which pool and sub-path a service's data lives under, so each
entry below states its specific coverage rather than a blanket claim.

### Classification

- **Database** — an embedded or external data store with its own consistency
    semantics (WAL, transactions). A raw filesystem snapshot mid-write carries
    non-zero corruption risk without engine cooperation (online backup API,
    quiescing, or a transactional dump).
- **Critical mutable file state** — hand-authored or generated files that are
    expensive or impossible to reconstruct (device pairings, credentials,
    configuration written through a UI, uploaded attachments) but are not a
    formal database engine.
- **Regeneratable cache** — safe to lose; rebuilt automatically or holds
    low-value history/log data.
- **External/media data** — large media/library content stored outside a
    service's own `./data` (typically on `archive-pool`).

### Storage-Layer Coverage Reference

The tables below cite one of these coverage levels instead of a generic "ZFS
layers" claim, because coverage genuinely differs by pool and sub-path:

| Coverage label                             | What it means                                                                                                                                                                                                                                                                                                                                                                      |
| ------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **vm-pool 3-layer**                        | The service's data lives under `services/<app>/` on `vm-pool`. Covered by [Layer 1](#layer-1-zfs-periodic-snapshots) (hourly/daily/weekly/monthly snapshots), [Layer 2](#layer-2-local-cross-pool-replication) (daily replication to `archive-pool`), and [Layer 3](#layer-3-off-site-azure-blob-cloud-sync) Task A (`vm-pool` → Azure, daily — excludes only `iso/` and `.zfs/`). |
| **archive-pool (private)**                 | Path is under `archive-pool/private/`. Covered by the archive-pool snapshot tasks (daily/weekly/monthly — **no hourly**), the archive-pool mirror's own hardware redundancy (substitutes for cross-pool replication), and Cloud Sync **Task B** (`archive-private`, daily).                                                                                                        |
| **archive-pool (media)**                   | Path is under `archive-pool/content/media/`. Same snapshot/mirror coverage as above, plus Cloud Sync **Task C** (`archive-media`, daily; tiers to Cold after 7 days).                                                                                                                                                                                                              |
| **archive-pool (downloads — no off-site)** | Path is under `archive-pool/content/downloads/`. Covered **only** by local archive-pool snapshots — this sub-path is explicitly excluded from every Cloud Sync task (Task C only covers `media/`; Task D's exclude list names `content/downloads/` directly). There is **no off-site copy**.                                                                                       |
| **archive-pool (catch-all)**               | Any other archive-pool path not matched above. Covered by archive-pool snapshots plus Cloud Sync **Task D** (`archive-pool`, daily).                                                                                                                                                                                                                                               |
| **None**                                   | No persistent writable state exists for this path (stateless, tmpfs-only, or strictly read-only).                                                                                                                                                                                                                                                                                  |

### Additional Persistent Paths in Covered-Database Apps

The apps in [Covered Databases](#covered-databases) have a `*-db-backup`
sidecar for their primary database, but several also persist additional
state on disk that the sidecar does **not** include in its dump (it only
backs up the named database engine, not arbitrary files on the volume).

| Service        | Persistent path                                                                               | Classification                                                                                                                               | Storage-layer coverage                     | Notes                                                                                                                                                                                                             |
| -------------- | --------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| AirTrail       | `./data/uploads`                                                                              | **Critical mutable file state** (airline icons, re-downloaded from upstream, and any custom uploads; small)                                  | vm-pool 3-layer; host verification pending | **Not** included in `airtrail-db-backup`'s PostgreSQL dump. Protected only by the ZFS storage layers; see [AirTrail backup and restore](#airtrail-backup-and-restore).                                            |
| Bitwarden      | `./data/logs`                                                                                 | Regeneratable cache (application logs)                                                                                                       | vm-pool 3-layer                            | Low value; safe to lose.                                                                                                                                                                                          |
| Dawarich       | `./data/public`, `./data/storage`                                                             | **Critical mutable file state** (Rails Active Storage uploads — imports, generated exports, and, if used, photos)                            | vm-pool 3-layer                            | **Not** included in `dawarich-db-backup`'s PostgreSQL dump — that sidecar only backs up `dawarich-db`. File-level state here is only protected by vm-pool ZFS/replication/off-site.                               |
| Dawarich       | `./data/watched`                                                                              | Regeneratable cache (drop-folder for GPX/import files)                                                                                       | vm-pool 3-layer                            | Transient — files are typically consumed on import.                                                                                                                                                               |
| Dawarich       | `./data/redis`                                                                                | Regeneratable cache (Sidekiq job-queue RDB snapshot)                                                                                         | vm-pool 3-layer                            | `--appendonly no`; periodic `--save`. Losing it only requires re-queuing background jobs.                                                                                                                         |
| Gatus          | `./data/sidecar-config`                                                                       | Not app state — regenerated from git-tracked `./config` plus live Docker label discovery on every deploy                                     | N/A — no unique state to lose              | Mirrors the AdGuard `AdGuardHome.yaml` pattern below.                                                                                                                                                             |
| Home Assistant | `./data/config` (excluding `home-assistant_v2.db`)                                            | **Critical mutable file state** (`.storage/` entity registry & integration configs, `configuration.yaml`, `secrets.yaml`, custom components) | vm-pool 3-layer                            | **Not** included in `home-assistant-db-backup`'s dump — that sidecar only backs up the SQLite recorder database, not the rest of `/config`.                                                                       |
| Immich         | `/mnt/archive-pool/private/photos/immich` (`upload`)                                          | External/private media data (the actual photo/video library)                                                                                 | **archive-pool (private)**                 | Different coverage than `immich-db-backup` or vm-pool: no hourly snapshots, no cross-pool replication (already on the redundant pool), off-site via Task B, not Task A.                                           |
| Immich         | `./data/model-cache`                                                                          | Regeneratable cache (ML models)                                                                                                              | vm-pool 3-layer                            | Re-downloaded from Hugging Face / ModelScope on demand through `immich-ml-proxy`.                                                                                                                                 |
| Karakeep       | `./data/karakeep/assets`                                                                      | **Critical mutable file state** (saved assets)                                                                                               | vm-pool 3-layer                            | **Not** included in `karakeep-db-backup`; restore it from the snapshot, replication, or off-site layer that matches the required recovery point.                                                                  |
| Karakeep       | `./data/meilisearch`                                                                          | Regeneratable cache (full-text search index)                                                                                                 | vm-pool 3-layer                            | **Not** included in `karakeep-db-backup`; the search index can be regenerated.                                                                                                                                    |
| Memos          | — (none beyond the covered database)                                                          | N/A                                                                                                                                          | N/A                                        | Memos 0.30 defaults attachment storage to SQLite blobs, so `memos-db-backup` already covers attachments — see the [Memos README](services/memos.md#database-backup).                                              |
| Open Archiver  | `./data/archive`                                                                              | **Critical mutable file state** (encrypted messages and attachments)                                                                         | vm-pool 3-layer; host verification pending | Not included in database dumps. Restore from the same coordinated checkpoint as PostgreSQL and any queue state. Preserve the original storage key.                                                                |
| Open Archiver  | `./data/meilisearch`                                                                          | Regeneratable cache containing **sensitive searchable plaintext**                                                                            | vm-pool 3-layer; host verification pending | Not dumped by the sidecar; full reindex required after loss. Maintain private access even though rebuildable.                                                                                                     |
| Open Archiver  | `./data/scratch`                                                                              | Regeneratable scratch with possible plaintext/in-flight imports                                                                              | vm-pool 3-layer; host verification pending | Drain work and stop the app before reviewed cleanup; do not treat active imports as disposable.                                                                                                                   |
| Open Archiver  | `./data/valkey`                                                                               | **Database/queue state**, including transient MFA state                                                                                      | vm-pool 3-layer; host verification pending | Also covered by DB02 Redis-protocol backup. AOF and RDB persistence; recover only a matching checkpoint or deliberately reset/reconcile.                                                                          |
| Outline        | `./data/data` (`FILE_STORAGE=local`)                                                          | **Critical mutable file state** (uploaded document attachments/images)                                                                       | vm-pool 3-layer                            | **Not** included in `outline-db-backup`'s PostgreSQL dump — attachments are stored as local files, referenced by URL from the database, not as DB blobs.                                                          |
| TREK           | `./data/app` (key material beside `travel.db`, such as the original JWT/encryption key files) | **Critical mutable file state** (persisted keys)                                                                                             | vm-pool 3-layer; host verification pending | Not included in `trek-db-backup`'s SQLite dump. Restore the original keys with the database from the same [coordinated recovery point](#trek-coverage-and-restore); do not rotate `ENCRYPTION_KEY`.               |
| TREK           | `./data/uploads`                                                                              | **Critical mutable file state** (trip files, attachments, and avatars uploaded to TREK)                                                      | vm-pool 3-layer; host verification pending | Not included in `trek-db-backup`'s SQLite dump. Restore from the same [coordinated recovery point](#trek-coverage-and-restore) as the database.                                                                   |
| Unifi          | `./data/config`                                                                               | **Critical mutable file state** (controller runtime config, SSH host keys, cert store)                                                       | vm-pool 3-layer                            | **Not** included in `unifi-db-backup`'s MongoDB dump.                                                                                                                                                             |
| Unifi          | `./backups/autobackup`                                                                        | Application-native backup (UniFi's own periodic `.unf` export)                                                                               | vm-pool 3-layer                            | A genuine extra protection layer from UniFi itself, but it is **not** independent of the host — it lands on the same vm-pool dataset and is not encrypted or restore-tested by this repo.                         |
| Warehouse      | `/mnt/vm-pool/warehouse-inbox` (dataset `vm-pool/warehouse-inbox`)                            | **Critical mutable file state** (export files) until a backup includes them; redundant afterwards                                            | Unverified; separate `vm-pool` dataset     | Read-only to `warehouse-load`. Once loaded, `meta.raw_record` holds every record (without dropped profile keys). Keep original exports elsewhere until a successful `warehouse-db-backup` job ran after the load. |

### Inventory — Services With No Database Backup Sidecar

Active services' remaining persistent paths are listed below. Retired arr
datasets are tracked separately under [Retained Arr State](#retained-arr-state).

| Service             | Persistent path                                       | Classification                                                                                                                                   | App-consistent backup?                                                                                 | Storage-layer coverage                              | Notes                                                                                                                                                                                                                                                                                   |
| ------------------- | ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------ | --------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `_bootstrap`        | `/mnt/archive-pool/content/media/**`                  | External/media data                                                                                                                              | No                                                                                                     | **archive-pool (media)**                            | Shared media tree created by `content-init`; actual media library.                                                                                                                                                                                                                      |
| `_bootstrap`        | `/mnt/archive-pool/content/downloads/**`              | Regeneratable cache (transient download staging)                                                                                                 | No                                                                                                     | **archive-pool (downloads — no off-site)**          | Re-downloadable; explicitly has no off-site copy — see the coverage reference above.                                                                                                                                                                                                    |
| AdGuard (`adguard`) | `./data/conf/AdGuardHome.yaml`                        | Not app state — overwritten from git-tracked `./config` on every deploy                                                                          | N/A                                                                                                    | N/A — no persistent config to lose                  | `adguard-init` always re-applies the repo's `AdGuardHome.yaml`; any in-UI changes are intentionally not durable.                                                                                                                                                                        |
| AdGuard (`adguard`) | `./data/work`                                         | Regeneratable cache (query log + internal stats DB)                                                                                              | No                                                                                                     | vm-pool 3-layer                                     | Low value; safe to lose.                                                                                                                                                                                                                                                                |
| Alloy               | `./data`                                              | Regeneratable cache (Prometheus/Loki WAL, remote-write queue, `remotecfg` cache)                                                                 | No                                                                                                     | vm-pool 3-layer                                     | Losing it only creates a gap in shipped telemetry history; Alloy resumes scraping/tailing from current state.                                                                                                                                                                           |
| changedetection.io  | `./data` → `/datastore`                               | **Critical mutable file state** (global/watch/tag JSON, `secret.txt`, history snapshots, screenshots)                                            | No automated app-consistent backup; stop before manual capture                                         | vm-pool 3-layer                                     | Not SQLite or another formal database; no DB sidecar/dumps. Restore the complete stopped tree; see [file-state restore](#restore-changedetectionio-file-state).                                                                                                                         |
| Dozzle              | `./data/__default__`                                  | Critical mutable file state (user profile data)                                                                                                  | No                                                                                                     | vm-pool 3-layer                                     | Small, low-value, easily recreated.                                                                                                                                                                                                                                                     |
| ESPHome             | `./data/config`                                       | Critical mutable file state (device YAML configs + compiled firmware artifacts)                                                                  | No                                                                                                     | vm-pool 3-layer                                     | No formal database engine; hand-authored device configs are valuable but not a DB.                                                                                                                                                                                                      |
| Frigate             | `./data/config` (`frigate.db`)                        | **Database**                                                                                                                                     | **No — moderate/high-confidence gap**                                                                  | vm-pool 3-layer                                     | Frigate's default SQLite database (recorded event/object metadata) lives under `/config` per the [Frigate configuration reference](https://docs.frigate.video/configuration/advanced/reference/).                                                                                       |
| Frigate             | `./data/storage`                                      | External/media data (recorded clips/snapshots)                                                                                                   | No                                                                                                     | vm-pool 3-layer                                     | Distinct from `frigate.db` above; large binary media, not part of the database.                                                                                                                                                                                                         |
| Matter Server       | `./data`                                              | Critical mutable file state (JSON fabric/device credential storage)                                                                              | No                                                                                                     | vm-pool 3-layer                                     | Not a relational/document DB engine, but losing it requires re-pairing every Matter/Thread device — high operational cost despite the classification.                                                                                                                                   |
| MeTube              | `./data/state`                                        | Regeneratable cache (download history/state)                                                                                                     | No                                                                                                     | vm-pool 3-layer                                     | Low value; re-downloadable.                                                                                                                                                                                                                                                             |
| Mosquitto           | `./data/data`                                         | Critical mutable file state / regeneratable cache (persistence file for retained messages & sessions)                                            | No                                                                                                     | vm-pool 3-layer                                     | Low value — retained state is typically re-published by connected IoT devices.                                                                                                                                                                                                          |
| OpenClaw            | `./data` (SQLite, global + per-agent)                 | **Database**                                                                                                                                     | Yes: Gateway-scheduled encrypted archive (dccd `backup-check.sh` hook)                                 | vm-pool 3-layer plus encrypted `./backups` archives | Implemented, pending operator rollout; nothing has run on svlnas yet, and snapshot consistency is confirmed at the first archive. Archives hold credentials, and `./data` holds the Copilot token unencrypted at rest; see the [OpenClaw README](services/openclaw.md#database-backup). |
| OpenClaw            | `./data` (remaining files)                            | Critical mutable file state (`openclaw.json`, workspace data)                                                                                    | Yes: included in the Gateway-scheduled archive (workspace included)                                    | vm-pool 3-layer plus encrypted `./backups` archives | Gateway config and workspace data; no database engine. Restore from the archive (see the [OpenClaw README](services/openclaw.md#restore-a-verified-archive-to-staging)) or the snapshot, replication, or off-site layer.                                                                |
| OpenClaw            | `./mcp`                                               | Regeneratable cache (locked Karakeep MCP server install)                                                                                         | No                                                                                                     | vm-pool 3-layer                                     | Reinstalled from the tracked lockfile by `openclaw-mcp-install`; no backup needed. Gitignored; ZFS snapshots of the OpenClaw dataset cover it anyway. See the [OpenClaw README](services/openclaw.md#karakeep-access-read-only).                                                        |
| Plex                | `./data/config` (`com.plexapp.plugins.library.db`)    | **Database**                                                                                                                                     | **No — high-confidence gap**                                                                           | vm-pool 3-layer                                     | Plex's central SQLite library database (watch history, metadata, collections) is well documented by Plex support.                                                                                                                                                                       |
| Plex                | `./backups` (Plex's own "Scheduled Tasks" backup dir) | Application-native backup (Plex's own periodic database-backup task)                                                                             | No                                                                                                     | vm-pool 3-layer                                     | A genuine extra protection layer configured in Plex's own UI (see the [Plex README](services/plex.md)), but it is not independent of the host — same vm-pool dataset, not encrypted or restore-tested here.                                                                             |
| Traefik             | `./data/acme`                                         | Critical mutable file state (ACME/Let's Encrypt certificates and private keys)                                                                   | No                                                                                                     | vm-pool 3-layer                                     | Automatically re-obtainable from Let's Encrypt, but subject to rate limits and a brief downtime window during reissuance — not zero-cost to lose.                                                                                                                                       |
| TREK exporter       | `./data/export`                                       | Derived export (JSON, Markdown, GPX, ICS), regenerable while the trips exist in TREK; `_deleted/` tombstones are **critical mutable file state** | Is itself a backup artifact: labelled one-shot job (`dccd.backup=oneshot`), fail-closed, atomic writes | vm-pool 3-layer                                     | Implemented, first deployment pending. `_deleted/` keeps the last copy of trips deleted in TREK and is never regenerated or purged automatically; see the [TREK exporter](services/trek-export.md#persistent-state).                                                                    |
| TREK exporter       | `./data/state`                                        | Informational state (`manifest.json`, `last-run.json`)                                                                                           | No                                                                                                     | vm-pool 3-layer                                     | Losing it loses nothing: the exporter rebuilds its view from the trip ids in `./data/export`.                                                                                                                                                                                           |
| TubeSync            | `./data/config` (SQLite by default)                   | **Database**                                                                                                                                     | **No — high-confidence gap**                                                                           | vm-pool 3-layer                                     | TubeSync (Django) defaults to a local SQLite database unless a `DATABASE_CONNECTION` override is configured; no such override is present in this stack's compose file. See the [TubeSync project](https://github.com/meeb/tubesync).                                                    |
| Vector              | `./data/vector`                                       | Regeneratable cache (the sink's disk buffer only; no checkpoints)                                                                                | No                                                                                                     | vm-pool 3-layer; host verification pending          | Losing it drops only events still buffered for the sink; Docker keeps the source logs. Lines logged while Vector is stopped are not collected. No database, no backup sidecar. See [Vector](services/vector.md#persistent-state).                                                       |
| Vector              | `./data/vector-journal`                               | Regeneratable cache (`vector-journal`'s journald cursor checkpoint and the sink's disk buffer)                                                   | No                                                                                                     | vm-pool 3-layer; host verification pending          | Losing it drops events still buffered for the sink and the checkpoint, so the next start begins at now and lines logged while `vector-journal` was down are skipped. The host journal still has them. See [Vector](services/vector.md#persistent-state).                                |
| Vector              | `./data/vector-syslog`                                | Regeneratable cache (`vector-syslog`'s sink disk buffer only)                                                                                    | No                                                                                                     | vm-pool 3-layer; host verification pending          | Losing it drops lines still buffered for the sink. The TrueNAS log files in `/var/log` and the audit database keep them. See [Vector](services/vector.md#persistent-state).                                                                                                             |
| Victoria            | `./data/logs`                                         | **Database** (VictoriaLogs storage)                                                                                                              | No: approved exception (owner, 2026-12-20)                                                             | vm-pool 3-layer; host verification pending          | svlnas logs only, written by Vector. Loss is acceptable but not ideal. The engine is crash-safe on an atomic ZFS snapshot. The Azure copy may be torn (live files); the owner accepted this. See the [Victoria backup](services/victoria.md#backup).                                    |
| Victoria            | `./data/metrics`                                      | **Database** (VictoriaMetrics TSDB)                                                                                                              | No: approved exception (owner, 2026-12-20)                                                             | vm-pool 3-layer; host verification pending          | Sole copy of svlnas metrics, written by vmagent (by Alloy until #1612). Owner, 2026-12-20: "Possibly inconsistent metrics backup is acceptable as an exception too". Crash-safe on an atomic ZFS snapshot; restore as above. The Azure copy may be torn (live files).                   |
| vmagent             | `./data/vmagent`                                      | Regeneratable cache (vmagent's remote-write queue)                                                                                               | No                                                                                                     | vm-pool 3-layer; host verification pending          | Holds only samples not yet written to VictoriaMetrics; losing it loses at most that unsent backlog. No database, no backup sidecar. See [vmagent](services/vmagent.md#persistent-state).                                                                                                |
| wmbusmeters         | `./data/logs`, `./data/state`                         | Critical mutable file state / regeneratable cache (meter read-state to prevent duplicate readings)                                               | No                                                                                                     | vm-pool 3-layer                                     | Low value; regenerable from live meter transmissions.                                                                                                                                                                                                                                   |

### Retained Arr State

Bazarr, Lidarr, Prowlarr, qBittorrent, Radarr, SABnzbd, Sonarr, and Spottarr
were retired from the repository on **2026-10-25** because they were unused.
Their datasets and contents remain protected resources, not cleanup candidates.
Paths below are relative to each retained `vm-pool/apps/services/<app>` dataset;
preserve the entire dataset, not just the listed paths.

| Retired app | Retained runtime path | Historical state classification                                       |
| ----------- | --------------------- | --------------------------------------------------------------------- |
| Bazarr      | `./data/config`       | SQLite database                                                       |
| Lidarr      | `./data/config`       | SQLite database                                                       |
| Prowlarr    | `./data/config`       | SQLite database                                                       |
| qBittorrent | `./data/config`       | Session/torrent resume file state; formal database engine unconfirmed |
| Radarr      | `./data/config`       | SQLite database                                                       |
| SABnzbd     | `./data/config`       | SQLite job history and configuration                                  |
| Sonarr      | `./data/config`       | SQLite database                                                       |
| Spottarr    | `./data`              | Database state; engine unconfirmed in the prior audit                 |

None had a repository-managed database backup sidecar. Keep the existing
vm-pool snapshot, replication, and encrypted off-site scope for all eight
datasets. After shutdown, verify a recoverable stopped-state snapshot and
actual backup coverage; Git history is not a backup of runtime data. Retirement
does not retroactively make earlier live snapshots application-consistent or
resolve the prior database-engine uncertainties.

Retain all `archive-pool/content/media/` and `downloads/` data and the current
backup policy: media remains in the archive-media off-site scope, while
downloads retain local snapshot coverage but **no off-site copy** under the
documented exclusions. Keeping downloads does not imply new off-site coverage.
Do not remove datasets from backup tasks or change exclusions as part of
retirement. Preserve TrueNAS configuration backups containing the retained
accounts/groups and their reserved IDs.

**Plex stays active**, including its dataset, library, scheduled-task backups,
and the uncovered SQLite consistency gap described in the active inventory.
See [retained storage and identities](INFRASTRUCTURE.md#retained-arr-datasets)
and the [operator handoff and restoration procedure](RETIRED-SERVICES.md#arr-stack-retirement).

### Excluded — No Persistent Writable State to Audit

These services were reviewed and have no additional persistent writable
state beyond what is already covered above:

- **changedetection browser services** (`changedetection-chrome`, `changedetection-browser-proxy`) — read-only shared launcher/policy under `services/shared/config/browser/`, tmpfs scratch only, and no persistent browser/proxy state or database backup requirement. The app's `./data` file state remains covered separately.
- **Cloudflared** — no volumes at all; a stateless tunnel agent.
- **Draw.io** — `tmpfs`-only; no bind-mounted writable volume.
- **Echo Server** — `tmpfs`-only; no bind-mounted writable volume.
- **Excalidraw** — `tmpfs`-only (static nginx site); no bind-mounted writable volume.
- **Homepage** — only mounts `./config:/app/config:ro` (read-only, git-tracked); no writable persistent volume of its own.
- **Karakeep browser services** (`karakeep-chrome`, `karakeep-browser-proxy`) — the same read-only shared launcher/policy and tmpfs-only scratch, with no persistent browser/proxy state. Karakeep's existing SQLite backup and asset coverage are unchanged.
- **SQLite Web** — only mounts Home Assistant's database read-only (`../home-assistant/data/config:/data:ro`) as a browser UI; it has no writable state of its own, and the underlying database is already covered in [Covered Databases](#covered-databases).
- **Traefik Forward Auth** — `./data/config.yaml` is fully regenerated from the git-tracked `./config` template and `secret.sops.env` by `traefik-forward-auth-init` on every deploy; no unique runtime state survives a redeploy that is not already in `./config` or the secrets file.

<!-- dprint-ignore -->
!!! warning "High-confidence uncovered database gaps"
    Frigate, Plex, and TubeSync each embed a database (SQLite in
    every identified case) on `vm-pool`, with **no** application-consistent
    backup sidecar — only the vm-pool 3-layer coverage (snapshots +
    replication + off-site Cloud Sync) protects them today. This is a
    **known, undocumented-as-an-exception gap**, not an oversight to be
    silently ignored: these databases are plausibly lower-value/more
    rebuildable than the databases in [Covered Databases](#covered-databases)
    (some state can be reconstructed from media, but watch history and event
    metadata may not be recoverable), and that reasoning has not been formally
    reviewed and recorded as a reviewed exception per the
    [new-docker-app skill](https://github.com/DevSecNinja/truenas-apps/blob/main/.github/skills/new-docker-app/SKILL.md).
    Treat each as open until either a backup sidecar is added or the exception
    is explicitly reviewed and documented here.
    Retired arr state is documented separately; retirement does not
    validate its backups or close the historical consistency gaps.

<!-- dprint-ignore -->
!!! note "OpenClaw is a reviewed exception to the sidecar convention"
    OpenClaw keeps SQLite stores under `./data` and is backed up by its own
    Gateway-scheduled, encrypted native archive in `./backups` instead of a
    `*-db-backup` sidecar. It is implemented, pending operator rollout:
    nothing has run on svlnas yet. `dccd.sh -B` runs the app's
    `services/openclaw/backup-check.sh` hook (newest archive under 48h old,
    non-empty, via `backup list`), but the check is not yet proven against
    real `backup list --json` output. Retention is 3 daily archives, not the
    48h sidecar convention. See the
    [OpenClaw README](services/openclaw.md#database-backup) for setup, verify,
    and restore steps.

<!-- dprint-ignore -->
!!! note "Covered-database apps still have unbacked-up file state"
    Dawarich's Active Storage uploads, Home Assistant's `.storage/` config,
    Outline's local attachments, and Unifi's controller config/SSH keys are
    all outside their respective `*-db-backup` sidecar's dump — see
    [Additional Persistent Paths in Covered-Database Apps](#additional-persistent-paths-in-covered-database-apps).
    They currently rely on vm-pool's standard snapshot/replication/off-site
    coverage only, the same as any other file on that pool — this is a
    materially different (weaker for point-in-time consistency, but still
    3-2-1-compliant) guarantee than the application-consistent database
    dumps in [Covered Databases](#covered-databases).

---

## Secrets Inventory

These credentials must be stored securely outside the NAS (password manager) to enable full disaster recovery:

| Secret                                        | Purpose                                                                              | Used by                                                             |
| --------------------------------------------- | ------------------------------------------------------------------------------------ | ------------------------------------------------------------------- |
| Age private key (`age.key`)                   | Decrypts all `secret.sops.env` files                                                 | SOPS / `dccd.sh`                                                    |
| Cloud Sync encryption password + salt         | Decrypts Azure Blob backups                                                          | rclone crypt / TrueNAS Cloud Sync                                   |
| `DB_ENC_PASSPHRASE`                           | Decrypts database dump files                                                         | tiredofit v4 and nfrastack 4.9.2                                    |
| `OPENCLAW_STORAGE_PASSPHRASE`                 | Decrypts OpenClaw backup archives in `./backups`                                     | OpenClaw native backup (pending operator rollout)                   |
| Azure Storage credential                      | Authenticates to Azure Blob                                                          | TrueNAS Cloud Sync tasks                                            |
| ZFS encryption passphrase                     | Unlocks `vm-pool/apps` dataset                                                       | TrueNAS (on boot or manual unlock)                                  |
| Shared home dataset encryption key/passphrase | Unlocks the actual shared `homes` encryption root                                    | TrueNAS; not inherited from the `apps` sibling                      |
| Personal identity and SSH recovery inventory  | Preserves UID/GID, home/share/ACL settings, dataset/user quotas, and access recovery | Secure operator inventory; client private keys backed up separately |
| TrueNAS system config (`.tar` file)           | Restores TrueNAS host configuration                                                  | TrueNAS System → Manage Config                                      |

All secrets are stored in an **online password manager** (cloud-synced), ensuring they remain accessible during a total site loss — even if the NAS, local network, and all on-premises devices are unavailable. The password manager is accessible from any device with internet access (phone, borrowed laptop, etc.), breaking the circular dependency where encrypted backups require keys stored on the same hardware that failed.

---

## Disk Health: Scrub Tasks & SMART Tests

Backups protect against data loss, but proactive disk health monitoring prevents failures from happening silently. TrueNAS provides two complementary mechanisms.

### ZFS Scrub Tasks

A scrub reads every block on a pool, verifies checksums, and repairs any corruption from the redundant copy (mirror/RAIDZ). Without regular scrubs, bit rot can silently corrupt data — and on a non-redundant pool like vm-pool, a scrub at least detects corruption early so you can restore from backup before more damage accumulates.

Create these tasks in TrueNAS → Data Protection → Scrub Tasks:

| Pool           | Schedule                | Threshold (days) | Notes                                                    |
| -------------- | ----------------------- | ---------------- | -------------------------------------------------------- |
| `vm-pool`      | Monthly (1st Sun 02:00) | 35               | No mirror — scrub detects but cannot self-heal           |
| `archive-pool` | Monthly (1st Sun 02:00) | 35               | Mirror — scrub detects and auto-repairs from mirror copy |

TrueNAS creates default scrub tasks for each pool on creation. Verify they exist and are scheduled monthly.

**After a scrub completes**, check the pool status:

```sh
zpool status vm-pool
zpool status archive-pool
```

Look for `errors: No known data errors` and zero values in the `CKSUM` column. Any checksum errors on vm-pool mean data corruption that cannot be self-healed — restore the affected files from a snapshot or replica immediately.

### S.M.A.R.T. Tests

S.M.A.R.T. tests query the drive's internal health diagnostics. A short test takes minutes and catches most impending failures. A long test reads the entire surface and can take hours.

Create these tasks in TrueNAS → Data Protection → S.M.A.R.T. Tests:

| Test type | Schedule                | Disks     |
| --------- | ----------------------- | --------- |
| Short     | Weekly (Sun 02:00)      | All disks |
| Long      | Monthly (1st Sat 01:00) | All disks |

The long test runs at 01:00 on the 1st Saturday so it finishes well before the scrub starts at 02:00 the following morning (1st Sunday). Spinning disk long tests can take 4–8+ hours; the SSD long test is typically under 30 minutes.

**Enable S.M.A.R.T. alerts** in TrueNAS → System → Alert Settings to receive email notifications when a drive reports errors or predictive failure.

After a test completes, review results:

```sh
# View latest test results for a specific disk
smartctl -l selftest /dev/sdX

# View overall health assessment
smartctl -H /dev/sdX
```

---

## Schedule Overview

All times are local to the TrueNAS host.

| Time                                                   | Task                                                   | Type                     |
| ------------------------------------------------------ | ------------------------------------------------------ | ------------------------ |
| 02:00 Sun (weekly)                                     | S.M.A.R.T. short test (all disks)                      | Disk Health              |
| 01:00 1st Sat (monthly)                                | S.M.A.R.T. long test (all disks)                       | Disk Health              |
| 02:00 1st Sun (monthly)                                | ZFS scrub (both pools)                                 | Disk Health              |
| Every hour                                             | vm-pool snapshot                                       | ZFS Periodic Snapshot    |
| Every day                                              | archive-pool snapshot                                  | ZFS Periodic Snapshot    |
| 03:00 daily                                            | vm-pool → archive-pool replication                     | ZFS Replication          |
| 04:00 daily                                            | vm-pool → Azure `vm-pool`                              | Cloud Sync (encrypted)   |
| 05:00 daily                                            | archive-pool/private → Azure `archive-private`         | Cloud Sync (encrypted)   |
| 06:00 daily                                            | archive-pool/content/media → Azure `archive-media`     | Cloud Sync (encrypted)   |
| 07:00 daily                                            | archive-pool (catch-all) → Azure `archive-pool`        | Cloud Sync (encrypted)   |
| Every 15 minutes with the documented `dccd.sh -f` cron | Database dumps (all 9 covered DBs)                     | Database backup sidecars |
| Every 15 minutes with the documented `dccd.sh -f` cron | TREK trip export to `services/trek-export/data/export` | Labelled one-shot job    |
| Every 24h (Gateway-scheduled)                          | OpenClaw encrypted archive to `./backups`              | OpenClaw native backup   |
| 04:00 weekly (Sat)                                     | Automated tiredofit v4 restore cycle (all DB types)    | GitHub Actions           |

Tasks are staggered to avoid overlapping I/O on the NAS. The weekly CI pipeline
(`backup-restore-test.yml`) is independent of the NAS — it spins up ephemeral
Docker containers and validates the full encrypt → decrypt → restore path for
every database engine in use (`pgsql`, `mongo`, `sqlite3`) with tiredofit v4.
The Dawarich nfrastack `4.9.2` runtime dump has separately passed decrypt and
fresh-PostgreSQL restore validation.

---

## Verification Checklist

Run these checks after initial setup and periodically (monthly recommended):

- [ ] Replication task status shows **Success** in TrueNAS → Data Protection
- [ ] `archive-pool/replication/vm-pool` has recent snapshots: `zfs list -t snapshot -r archive-pool/replication`
- [ ] All four Cloud Sync tasks show **Success** in TrueNAS → Data Protection
- [ ] Encrypted blobs are visible in Azure Portal for each container
- [ ] Blob versioning is active on all containers (account-level setting, verify in Portal → Data Protection)
- [ ] Snapshot browse test: `ls /mnt/vm-pool/apps/.zfs/snapshot/` shows recent entries
- [ ] File restore test: copy a file from a snapshot and verify its contents
- [ ] [Personal home coverage](#personal-home-protection): shared `homes` snapshots/replica contain all user directories, hidden files and `Files` exist off-site per user, and isolated restores preserve or correctly reapply owner-only access without shared-dataset rollback
- [ ] tiredofit v4 DB restore test: automated weekly by the `backup-restore-test` CI pipeline — check the [Actions tab](https://github.com/DevSecNinja/truenas-apps/actions/workflows/backup-restore-test.yml) for the latest run status
- [ ] Dawarich nfrastack `4.9.2`: a recent GPG backup, SHA1 sidecar, and successful restore test are recorded
- [ ] Warehouse nfrastack `4.9.2`: a recent GPG backup and SHA1 sidecar exist, and a host restore test is recorded beside the [synthetic evidence](#warehouse-synthetic-restore-evidence)
- [ ] Azure restore test: pull one file via rclone with the crypt passphrase and verify contents
- [ ] All secrets in the [Secrets Inventory](#secrets-inventory) are present and current in your password manager
- [ ] Cloud Sync email notifications fire on simulated failure (disable network briefly, verify alert arrives)
- [ ] ZFS scrub tasks exist for both pools and last run shows no errors: `zpool status`
- [ ] S.M.A.R.T. tests are scheduled and last results show **Passed**: `smartctl -H /dev/sdX`
- [ ] S.M.A.R.T. email alerts are enabled in TrueNAS → System → Alert Settings
- [ ] TrueNAS system config file is exported and stored in password manager (re-export after config changes)
- [ ] Boot environment exists as a pre-upgrade rollback point
- [ ] Version-level immutability is enabled on the Azure Storage Account (cannot be changed after creation)
- [ ] WORM retention policies are set: `vm-pool` (30 days), `archive-private` (90 days), `archive-pool` and `archive-media` (none)
- [ ] Resource lock (`Delete`) exists on the Azure Storage Account: Portal → Locks
- [ ] Container soft delete is enabled on the Azure Storage Account (≥ 7 days)
- [ ] Account key is rotated periodically (Portal → Security + networking → Access keys)
