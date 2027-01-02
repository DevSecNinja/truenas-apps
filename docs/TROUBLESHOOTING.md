# Troubleshooting

## Docker

Check all compose stack health at once:

```sh
sudo docker ps --format "table {{.Names}}\t{{.Status}}"
```

To list only containers that need attention, run the `dps-bad` helper from
`scripts/aliases.sh`:

```sh
dps-bad
```

To also print the last log lines of each listed container, add `-l` with an
optional line count (default 20):

```sh
dps-bad -l 50
```

It reports containers that are `unhealthy`, `restarting`, `dead`, exited with a
non-zero code (including 137/143 from a manual `docker stop`), or still
`starting` after 5 minutes or more. One-shot init containers that exited 0
(such as `*-init` and `content-init`) are skipped. Output columns are NAME,
PROBLEM, EXIT (exit code or `-`), and STATUS, sorted by name.

When nothing matches, it prints `All containers healthy.` and returns 0. It
returns 1 when anything is listed, so scripts can test it, and 2 on a
usage error or when `docker ps` fails. A shell that loaded the older alias keeps
it until you re-source the helper, as described in
[Deploying Multiple Apps](#deploying-multiple-apps).

## Deploying Multiple Apps

`dccd-app dozzle drawio` force-deploys only those apps in a single DCCD run:
one git pull, one secret decryption, one registry login and one Deployment
Summary. Apps deploy in the normal DCCD order (the same order as a full run),
not in argument order.
Comma-separated names (`dccd-app dozzle,drawio`) and mixed arguments also work.
Whitespace between names is accepted, including in quoted arguments such as
`dccd-app 'dozzle, drawio'`.
App selection matches the directory name exactly; requesting `traefik` does
not also deploy `traefik-forward-auth`.

DCCD checks every requested name right after the git sync, before it decrypts
secrets, logs in to registries or deploys anything. If any name is unknown, the
whole run fails: DCCD logs an error for each unknown app, suggests close
matches, lists the valid apps and exits 1. For example,
`dccd-app doesnotexist doesnotexist2` reports both names and exits 1, and
`dccd-app dozzle dozle` deploys nothing and suggests `dozzle`.
If the sync pulled a commit that retires a service, DCCD still tears that
service down in a rejected run, because the next run would find the checkout up
to date and lose the list of removed services.
In server mode (`-S`), DCCD re-reads `servers.yaml` after the pull, so an app
the incoming commit assigns to the server is accepted. Only `compose.yaml`
counts as an app's Compose file, because that is the only file server mode
deploys; an app not assigned to the server is reported as unknown with that
reason.
App-filtered runs do not report to Gatus, so a typo does not mark the CD
pipeline as broken.

If a deployment fails, the helper prints `ERROR: dccd-app failed (exit N).` and
returns DCCD's failure status. The Deployment Summary lists the failed apps.

Older helpers rely on scalar word splitting, which passes multiple names as
one app in default Zsh. Updating the checked-out file does not replace functions
already loaded in your shell. A shell that loaded the previous helper still
runs one DCCD pass per app until it re-sources the helper. Once the checkout
contains the fix, re-source the helper on TrueNAS before retrying:

```sh
source /mnt/vm-pool/apps/scripts/aliases.sh
dccd-app dozzle drawio
```

On other servers, source `/opt/apps/scripts/aliases.sh` instead. To check what
your current shell actually runs, use `type dccd-app` and `type dccd_app`.

When DCCD pulls updates, the "New commits available" log line includes the
short SHA and subject of up to five incoming commits, newest first, followed by
`+N more` when needed. ASCII and UTF-8 C1 control characters are stripped,
ordinary UTF-8 text is preserved, and each entry is capped at 200 characters,
including the `...` truncation marker.
Commit bodies, notes, and signatures are not included.
If Git cannot list the subjects, DCCD logs a warning and still attempts the pull.

## DNS

Start with `dns-diag` on svlnas. It runs the read-only AdGuard, Unbound and Redis health report in `scripts/dns-diagnostics.sh`, and its output is meant to be pasted into an issue or chat after a quick review. See [AdGuard troubleshooting](services/adguard.md#troubleshooting) for the commands, options and checks.

### Quick Diagnostic Commands

Test AdGuard DNS directly from the NAS:

```sh
dig SVLNAS.<domain> @<router IP>
```

Test full external resolution chain via router:

```sh
dig google.com @<router IP>
```

Test DNSSEC chain:

```sh
dig +dnssec internetsociety.org @<router IP>
```

## Storage

When a pool keeps filling up, run `storage-report` on svlnas. The alias comes
from `/mnt/vm-pool/apps/scripts/aliases.sh`; without the aliases, run
`bash /mnt/vm-pool/apps/scripts/storage-report.sh`. Review the output, then
paste it into the issue or chat. A shell that loaded the older `aliases.sh`
lacks the alias until you re-source it, as described in
[Deploying Multiple Apps](#deploying-multiple-apps).

```sh
storage-report
storage-report --growth
storage-report --since 7
storage-report -p archive-pool -n 25
storage-report --du /mnt/vm-pool/apps/services/immich
```

The report is read-only. It runs only `zpool list`, `zfs list`,
`docker system df` and, with `--du`, `du`, each through `sudo` unless you run
it as root. Cleanup ideas appear as `SUGGESTED` commands that the script never
runs: `zfs destroy -nv` dry runs for snapshots, and the `dclean-*` helpers,
which ask before removing anything.

By default each run also writes a key=value summary to the system journal with
tag `storage-report`, through the same `scripts/lib/log.sh` journal path as
`dccd` (`logger -t storage-report`). Sizes are in bytes and dates in epoch
seconds. The terminal output does not change apart from a closing `Journal:`
line.

| Event | Lines | Fields |
| - | - | - |
| `pool` | One per pool | `size`, `alloc`, `free`, `frag`, `cap`, `health`, and when the pool's root dataset is in scope its `avail` and the pool's total `usedbyrefreservation` |
| `zvol` | Every zvol | `used`, `referenced`, `volsize`, `refreservation`, `usedbyrefreservation`, `usedbydataset`, `usedbysnapshots` |
| `dataset_limits` | Every filesystem with a quota or reservation | `quota`, `refquota`, `reservation`, `refreservation` (0 when unset), `used`, `avail` |
| `dataset` | Top-N datasets by USED | `used`, `avail`, `usedbydataset`, `usedbysnapshots`, `usedbychildren`, `usedbyrefreservation`, `snapshots` |
| `snapshots_by_dataset` | Every dataset with snapshot usage | `usedbysnapshots`, `snapshots`, `oldest`, `newest` |
| `snapshot` | Top-N snapshots by USED | `dataset`, `snapshot`, `used`, `referenced`, `creation` |
| `summary` | One | `scope`, `pools`, `datasets`, `zvols`, `snapshots`, `usedbysnapshots`, `errors`, `docker` (`ok`, `failed`, `missing` or `skipped`) |

`--no-log` turns the journal lines off. Without `logger` or a journal socket, or
when `logger` cannot send a line, the script prints one warning on stderr and
carries on. Errors, and a failed `docker system df`, also go to stderr, so a
cron job that hides standard output still reports them. A Docker failure is not
counted as an error.

Vector's `vector-journal` ships every syslog tag, so the lines reach
VictoriaLogs with `identifier=storage-report` (see [Vector](services/vector.md)).
Example queries in the VictoriaLogs UI:

```text
{host="svlnas", job="journal", identifier="storage-report"}
{host="svlnas", job="journal", identifier="storage-report"} | unpack_logfmt | filter event:=pool | fields _time, pool, alloc, free, cap
{host="svlnas", job="journal", identifier="storage-report"} | unpack_logfmt | filter event:=dataset dataset:="archive-pool/archives" | fields _time, used, usedbysnapshots, snapshots
{host="svlnas", job="journal", identifier="storage-report"} | unpack_logfmt | filter event:=zvol | fields _time, dataset, volsize, refreservation, usedbyrefreservation
{host="svlnas", job="journal", identifier="storage-report"} | unpack_logfmt | filter event:=snapshots_by_dataset | fields _time, dataset, snapshots, usedbysnapshots
```

To record the numbers every night, add a cron job under
**System → Advanced Settings → Cron Jobs**:

- **Command:**
    ```sh
    bash /mnt/vm-pool/apps/scripts/storage-report.sh --growth
    ```
- **Run As User:** `root`. As `truenas_admin` the script's `sudo zpool`,
    `zfs` and `docker` calls need passwordless sudo, because cron cannot answer
    a password prompt.
- **Schedule:** Daily, for example Custom `15 5 * * *` (05:15)
- Keep **Hide Standard Output** selected and unselect **Hide Standard Error**,
    so only warnings and errors are mailed.

As root, the cron job keeps its growth state in
`/root/.local/state/truenas-apps/storage-report.tsv`, separate from the state of
interactive runs as `truenas_admin`; the journal lines in VictoriaLogs hold the
nightly history.

| Section | Shows |
| - | - |
| 1. Pools | Size, allocated, free, fragmentation, capacity and health per pool. `zpool` sizes are raw; `zfs` sizes in later sections are usable space |
| 1b. Reserved but unused | Per pool, `zpool` FREE minus the root dataset's AVAIL, split into unused refreservations and the rest (mostly the slop reserve: 1/32 of the pool, at most 128 GiB on OpenZFS 2.1 and later) |
| 2. Datasets and zvols | Largest by USED, split into data, snapshots, children, refreservation, available space and mount state. Includes unmounted datasets such as replication targets, and zvols |
| 2b. Own usage | Datasets by their own usage with children excluded, so nothing is counted twice |
| 2c. zvols | zvols by unused refreservation, with volsize, refreservation, data, snapshots and referenced size. A replicated zvol keeps its source's refreservation, which blocks pool space nothing writes to |
| 3. Snapshots | Total, snapshot usage per dataset with count and oldest/newest snapshot, and the largest snapshots. 3c flags datasets whose snapshots hold more than `--snap-pct` (default 25%) of the dataset's own usage and at least 1 GiB |
| 4. Docker | `docker system df` |
| 5. Directories | Biggest directories, only with `--du PATH` |
| 6. Growth | Changes since an earlier run, only with `--growth` or `--since` |

Growth that does not show up as file data in the node-exporter filesystem
metrics usually sits in snapshots, replication targets, unmounted datasets or
zvols. A single snapshot's USED counts only blocks unique to that snapshot, so
destroying a range can free more than the sum of the listed values; the
`zfs destroy -nv` dry run shows the real figure. Prefer shortening retention in
the TrueNAS Periodic Snapshot or Replication task over destroying snapshots by
hand.

`--du PATH` runs `du -x`, which stays on one filesystem, so child datasets below
`PATH` are skipped and the report notes how many. Per-app datasets under
`services` already appear in section 2, so point `--du` at a single dataset's
mountpoint, such as `/mnt/vm-pool/apps/services/immich`.

`--growth` saves dataset and pool numbers to
`~/.local/state/truenas-apps/storage-report.tsv`, the only file the script
keeps; its scratch files go to a temporary directory that is removed on exit.
A run whose `zpool` or `zfs` dataset read failed is neither compared nor saved.
The next `--growth` run prints the ALLOC and FREE change per pool and
the own, data and snapshot change per dataset since the previous run, including
new and gone datasets. `--since 7` compares with the newest run at least 7 days
old, which shows what grew since last week. Runs with a different `-p` scope are
kept apart, and runs older than 400 days are pruned.

| Option | Default | Effect |
| - | - | - |
| `-n`, `--top N` | 15 | Rows per table |
| `-t`, `--snap-pct PCT` | 25 | Snapshot share that flags a dataset in section 3c |
| `-p`, `--pool ROOT` | all pools | Only report this pool or dataset subtree |
| `--du PATH` | off | List the biggest directories under `PATH` |
| `--du-depth N` | 2 | Depth of the `--du` listing; `du` still reads the whole tree below `PATH` |
| `--no-docker` | off | Skip the Docker section |
| `-g`, `--growth` | off | Compare with an earlier saved run and save this one |
| `--since DAYS` | 0 | Compare with the newest run at least `DAYS` old; implies `--growth` |
| `--state FILE` | `~/.local/state/truenas-apps/storage-report.tsv` | State file for `--growth` |
| `--no-log` | off | Skip the key=value summary in the system journal |
| `-h`, `--help` | - | Show the help |

The script exits 0 when every section ran, 1 when a `zpool`, `zfs` or `du` read
failed, and 2 on a usage error or when `zfs` and `zpool` are missing. A skipped
journal write is only a warning.

## Reset a Broken App to a Clean State

Use this when an app (for example `openclaw`) is stuck in a bad state and you
want a fresh instance without removing its dataset, Custom App, or service
account. Run on `svlnas` as the deployment user (not root) with the aliases
sourced. See the [App Destroy Helper](INFRASTRUCTURE.md#app-destroy-helper) for
all options and guardrails.

1. Review the plan. This is read-only and takes no lock:

    ```sh
    destroy-app --dry-run openclaw
    ```

2. Wipe the app. The helper asks for the app name, then confirms each item. It
    stops the app, takes a kept safety snapshot, and wipes `./data`:

    ```sh
    destroy-app openclaw
    ```

3. Redeploy a fresh instance:

    ```sh
    dccd-app openclaw
    ```

`./config` is kept. Add `--include-backups` to also wipe local `./backups`.
Remove the safety snapshot once the app is healthy; see
[pre-destroy snapshots](BACKUP.md#pre-destroy-safety-snapshots).

## Permissions

This section covers debugging file-permission errors on TrueNAS datasets. For the full permission model, see [INFRASTRUCTURE.md § UID/GID Allocation](INFRASTRUCTURE.md#uidgid-allocation) and [§ Media Access](INFRASTRUCTURE.md#media-access).

### Which ACL Type Is a Dataset Using?

```sh
zfs get acltype <pool>/<dataset>
```

| Value | Meaning |
| - | - |
| `nfsv4` | NFSv4 ACLs (TrueNAS Scale default for ZFS) |
| `posixacl` | POSIX ACLs |
| `off` | Simple Unix permissions only |

Also check how `chmod` interacts with the ACL:

```sh
zfs get aclmode <pool>/<dataset>
```

### Dataset ACL Summary

| Dataset | ACL type | Rationale |
| - | - | - |
| `vm-pool/apps` | Unix perms | Init containers use `chown`/`chmod` freely; simple model matches the init-container pattern |
| `archive-pool/content` | Unix perms | Single dataset for media + future downloads; single `media` group (GID 3200); setgid + UMASK |
| `/mnt/archive-pool/private/*` | Unix perms | Per-category group isolation (photos, documents) via init-container chown |

### "Permission Denied" on a Media Dataset

Media datasets use plain Unix permissions (`acltype=off`). The full picture is visible with `ls -la` — no hidden ACL entries.

**Diagnose:**

```sh
# Check dataset acltype is off (should show 'off')
zfs get acltype archive-pool/content

# Check ownership and mode
ls -la /mnt/archive-pool/content/media/

# Test access as the specific service UID
sudo -u '#3107' ls /mnt/archive-pool/content/media/youtube/metube   # MeTube write test
sudo -u '#911'  ls /mnt/archive-pool/content/media/movies           # Plex read test
```

**Expected state for each media dataset:**

- Owning group: `media` (GID 3200)
- Directory mode: `2775` (rwxrwsr-x) — setgid ensures new subdirs inherit the group
- File mode: `664` (rw-rw-r--) — created by producers with UMASK=002

**Fix if ownership or mode is wrong:**

```sh
chown -R :3200 /mnt/archive-pool/content
find /mnt/archive-pool/content -type d -exec chmod 2775 {} +
find /mnt/archive-pool/content -type f -exec chmod 664 {} +
```

### New Files Created by MeTube Are Unreadable by Plex

Two things must both be true:

1. **Setgid bit on parent directories:** Each media dataset directory must have the setgid bit set (`chmod g+s`). Verify:

    ```sh
    # Look for 's' in the group execute column (e.g. drwxrwsr-x)
    ls -la /mnt/archive-pool/content/media/youtube/
    ```

    Without the setgid bit, new files and subdirectories inherit MeTube's primary group (`media`, GID 3200) only because MeTube's primary group IS `media`. If the primary group ever changes, inheritance breaks. The setgid bit makes this unconditional.

2. **UMASK=002 in the MeTube container:** MeTube must set `UMASK=002` so created files are group-readable (`664`). Check the compose file:

    ```yaml
    environment:
      - UMASK=002
    ```

    Without `UMASK=002`, the default `022` makes files owner-writable only (`644`), so the `media` group cannot read them.

### Debugging Checklist

When a container cannot read or write a file on a TrueNAS dataset:

1. **Verify the container's UID/GID.** Check `user:` in the compose file, or `PUID`/`PGID` for s6-overlay images. Confirm with `docker exec <container> id`.
2. **Identify the dataset.** Run `zfs list` on TrueNAS and find which dataset the path belongs to.
3. **Check the ACL type.** Run `zfs get acltype <pool>/<dataset>`:
    - If `off` → standard Unix permissions. Use `ls -la` and verify owner/group/other bits.
    - If `nfsv4` → inspect with `nfs4_getfacl <path>` and look for the container's UID or GID.
4. **Check group membership.** Confirm the service account is in the `media` group:

    ```sh
    id svc-app-metube
    id svc-app-plex
    ```

5. **Test access from the host.** Switch to the service account's UID and try the operation:

    ```sh
    sudo -u '#3107' ls /mnt/archive-pool/content/media/youtube/metube
    ```

6. **Check the Compose mount mode.** A volume mounted `:ro` blocks writes at the kernel level regardless of filesystem permissions.
