# Troubleshooting

## Docker

Check all compose stack health at once:

```sh
sudo docker ps --format "table {{.Names}}\t{{.Status}}"
```

## Deploying Multiple Apps

`dccd-app dozzle drawio` force-deploys only those apps, in argument order.
Comma-separated names (`dccd-app dozzle,drawio`) and mixed arguments also work.
Whitespace between names is accepted, including in quoted arguments such as
`dccd-app 'dozzle, drawio'`.
If an app fails, the helper reports its name, returns that failure status, and
does not attempt later apps.
Targeted DCCD runs return a failure status when Compose deployment errors are
recorded, so the helper can stop before deploying the next app.
App selection matches the directory name exactly; requesting `traefik` does
not also deploy `traefik-forward-auth`.

Older helpers rely on scalar word splitting, which passes multiple names as
one app in default Zsh. Updating the checked-out file does not replace functions
already loaded in your shell. Once the checkout contains the fix, re-source the
helper before retrying. Bash and Zsh use `scripts/aliases.sh`; Fish uses its
native implementation, `scripts/aliases.fish`.

For Bash or Zsh on TrueNAS:

```sh
source /mnt/vm-pool/apps/scripts/aliases.sh
dccd-app dozzle drawio
```

On other servers, source `/opt/apps/scripts/aliases.sh` instead. For Fish on
TrueNAS, source `/mnt/vm-pool/apps/scripts/aliases.fish`; on other servers,
source `/opt/apps/scripts/aliases.fish`. Fish's usual persistent configuration
file is `~/.config/fish/config.fish`; add the appropriate `source` line there
to load the helpers in new Fish sessions.

To re-source the Fish helper in the current session:

```fish
source /mnt/vm-pool/apps/scripts/aliases.fish
dccd-app dozzle drawio
```

Use the corresponding `/opt/apps/scripts/aliases.fish` path on other servers.
To check what Bash or Zsh currently runs, use `type dccd-app` and `type dccd_app`;
in Fish, use `type -a dccd-app`.

When DCCD pulls updates, the "New commits available" log line includes the
short SHA and subject of up to five incoming commits, newest first, followed by
`+N more` when needed. ASCII and UTF-8 C1 control characters are stripped,
ordinary UTF-8 text is preserved, and each entry is capped at 200 characters,
including the `...` truncation marker.
Commit bodies, notes, and signatures are not included.
If Git cannot list the subjects, DCCD logs a warning and still attempts the pull.

## DNS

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

| Value      | Meaning                                    |
| ---------- | ------------------------------------------ |
| `nfsv4`    | NFSv4 ACLs (TrueNAS Scale default for ZFS) |
| `posixacl` | POSIX ACLs                                 |
| `off`      | Simple Unix permissions only               |

Also check how `chmod` interacts with the ACL:

```sh
zfs get aclmode <pool>/<dataset>
```

### Dataset ACL Summary

| Dataset                       | ACL type   | Rationale                                                                                    |
| ----------------------------- | ---------- | -------------------------------------------------------------------------------------------- |
| `vm-pool/apps`                | Unix perms | Init containers use `chown`/`chmod` freely; simple model matches the init-container pattern  |
| `archive-pool/content`        | Unix perms | Single dataset for media + future downloads; single `media` group (GID 3200); setgid + UMASK |
| `/mnt/archive-pool/private/*` | Unix perms | Per-category group isolation (photos, documents) via init-container chown                    |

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
