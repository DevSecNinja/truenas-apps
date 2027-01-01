# Storage

This runbook keeps pool space on svlnas under control: finding where space
goes, freeing space that reservations hold back, keeping re-pullable Docker data
out of snapshots, capping Time Machine and retiring VMs without leaving copies
behind. The commands contain no comment lines, so they paste into the svlnas
`zsh` shell. Every destroy command sits in its own block after a dry run: run
the dry run, review its output, and only then run the destroy. Replace
upper-case placeholders such as `PATH/TO/ZVOL` before running a command.

## Reading the Storage Report

`storage-report` prints where pool space goes; see the Storage section of
[Troubleshooting](TROUBLESHOOTING.md) for its options and the nightly cron job.
Two sections answer "why is free space lower than the data I can see":

- **1b. Reserved but unused** compares `zpool list` FREE with the AVAIL of the
    pool's root dataset. The difference (GAP) is free pool space that no dataset
    can use. REFRESV is the part held by refreservations that no data uses yet
    (`usedbyrefreservation`), mostly on zvols. OTHER is mostly the pool's slop
    reserve (1/32 of the pool, at most 128 GiB on OpenZFS 2.1 and later), plus
    unused `reservation=` holds and, on RAIDZ, parity.
- **2c. zvols by unused refreservation** lists each zvol's VOLSIZE, its
    REFRESV, the UNUSED part of that reservation, its data, snapshots and
    referenced size. A large UNUSED value on a replica under
    `archive-pool/replication` is space that [Replica zvols Without
    Reservations](#replica-zvols-without-reservations) gives back.

Each run also logs key=value lines to the journal with tag `storage-report`,
which Vector ships to VictoriaLogs. Useful queries in the VictoriaLogs UI:

```text
{host="svlnas", job="journal", identifier="storage-report"} | unpack_logfmt | filter event:=pool | fields _time, pool, free, avail, usedbyrefreservation
{host="svlnas", job="journal", identifier="storage-report"} | unpack_logfmt | filter event:=zvol | fields _time, dataset, volsize, refreservation, usedbyrefreservation
{host="svlnas", job="journal", identifier="storage-report"} | unpack_logfmt | filter event:=snapshots_by_dataset | fields _time, dataset, snapshots, usedbysnapshots
{host="svlnas", job="journal", identifier="storage-report"} | unpack_logfmt | filter event:=dataset_limits | fields _time, dataset, quota, refquota, used
```

## Replica zvols Without Reservations

### Why the Space Is Reserved

A zvol created in TrueNAS is thick provisioned: ZFS sets its `refreservation`
to the full volume size, so the VM can always write its whole disk. The
[cross-pool replication task](BACKUP.md#layer-2-local-cross-pool-replication)
runs with **Include Dataset Properties** enabled, so each replica under
`archive-pool/replication/vm-pool` receives the same `refreservation`. Nothing
writes to a read-only replica, so on archive-pool that reservation only blocks
space. On 31 December 2026 the replicated zvols held 723 GiB that no data used;
one replica alone reserved 279 GiB for 8 GiB of data.

### Remove the Reservations

1. Stop new receives from bringing the reservation back. Go to **Data
    Protection → Replication Tasks**, edit `vm-pool → archive-pool`, and in the
    **Source** section of the advanced form set **Properties Exclude** to
    `refreservation`. The field shows while **Include Dataset Properties** is
    enabled. TrueNAS then receives with `zfs recv -x refreservation`, so a
    replica keeps its local value on every later run.
2. List the replica zvols and their current reservation:

    ```sh
    sudo zfs list -t volume -r -o name,volsize,refreservation,usedbyrefreservation archive-pool/replication
    ```

3. Drop the reservation on every replica zvol:

    ```sh
    sudo zfs list -H -o name -t volume -r archive-pool/replication | xargs -n1 sudo zfs set refreservation=none
    ```

4. Check that archive-pool's available space grew by the old
    `usedbyrefreservation` total:

    ```sh
    sudo zfs list -o name,avail archive-pool
    ```

This deletes no data and changes nothing on vm-pool: the running VMs keep their
own reservations. The change is reversible with
`sudo zfs set refreservation=auto PATH/TO/ZVOL`, which restores the thick
reservation for that zvol. The trade-off is that a full archive-pool now makes
a replica zvol's receive fail instead of leaving the space unused; the
replication task reports that failure.

If you restore a VM disk from a replica, the restored zvol arrives without a
reservation. Make it thick again on vm-pool:

```sh
sudo zfs set refreservation=auto vm-pool/PATH/TO/ZVOL
```

## Snapshot Exclusions for Docker Data

`vm-pool/ix-apps/docker` holds Docker's images, container layers and build
cache. The recursive vm-pool snapshot tasks snapshot it every hour, and every
image pull or prune leaves its old layers pinned in snapshots for up to three
months. Excluding it is safe for images and named volumes:

- Every image is digest-pinned in a tracked `compose.yaml`, so DCCD pulls it
    again after a rebuild.
- No stack keeps data in a named volume. No `services/*/compose.yaml` declares
    a top-level `volumes:` key; app data lives in bind mounts under
    `/mnt/vm-pool/apps/services`, which stay in the snapshots.

Anonymous volumes are the exception: an image's `VOLUME` path gets one that no
compose file declares, and it lives in the excluded dataset. Before you exclude
the dataset, list the Docker volumes of every container:

```sh
sudo docker ps -aq | xargs -r sudo docker inspect --format '{{.Name}}{{range .Mounts}}{{if eq .Type "volume"}} {{.Name}}={{.Destination}}{{end}}{{end}}'
```

A line with a 64-hex volume name is an anonymous volume. Check its contents and
back up anything that holds data before you continue. On 17 December 2026 only
`immich-server` and `immich-schema-check` had one, an empty `/data`; see the
volume safety check in [Architecture](ARCHITECTURE.md).

### Exclude the Dataset

1. Go to **Data Protection → Periodic Snapshot Tasks** and edit each of the four
    vm-pool tasks. In **Exclude**, type the dataset name
    `vm-pool/ix-apps/docker` and save. Type it rather than picking it in the
    path browser, which offers the mount path `/mnt/.ix-apps`; TrueNAS rejects
    a path with "Excluded dataset should be a child or other descendant of the
    selected dataset".
2. The replication task needs the same exclusion. Edit `vm-pool → archive-pool`
    and add `vm-pool/ix-apps/docker` to **Exclude Child Datasets** in the
    **Source** section. Without it TrueNAS refuses to save the task: a
    recursive replication task bound to a periodic snapshot task must exclude
    what that task excludes.
3. Update the tasks in [Backup Strategy](BACKUP.md#layer-1-zfs-periodic-snapshots)
    if their settings ever change again.

### Clean Up What Is Left

The exclusion stops new snapshots and replicas of the dataset. Existing ones
stay until you remove them. Review the snapshots on vm-pool, then dry-run and
destroy the range from the oldest to the newest:

```sh
sudo zfs list -t snapshot -d 1 -o name,used,creation -s creation vm-pool/ix-apps/docker
sudo zfs destroy -nv vm-pool/ix-apps/docker@OLDEST%NEWEST
```

When the dry run lists exactly the snapshots you expect, destroy them:

```sh
sudo zfs destroy -v vm-pool/ix-apps/docker@OLDEST%NEWEST
```

The replica of the dataset on archive-pool is no longer updated. Check it and
dry-run the destroy:

```sh
sudo zfs list -r -o name,used archive-pool/replication/vm-pool/ix-apps/docker
sudo zfs destroy -nv -r archive-pool/replication/vm-pool/ix-apps/docker
```

When the dry run lists only that replica and its snapshots, destroy it:

```sh
sudo zfs destroy -r archive-pool/replication/vm-pool/ix-apps/docker
```

## Time Machine Quota

Two settings limit Time Machine on TrueNAS, and only one of them is a hard
limit:

| Setting | Where | Effect |
| - | - | - |
| Dataset quota (hard limit) | **Datasets**, select the Time Machine dataset, then **Edit** in its **Space Management** card, which opens **Capacity Settings** | ZFS refuses writes beyond it. Use **Quota for this dataset** (`refquota`) rather than **Quota for this dataset and all children** (`quota`), so the archive-pool snapshots of the dataset do not count against the limit |
| Time Machine Quota | **Shares → Windows (SMB) Shares**, edit the Time Machine share, **Advanced Options → Other Options → Time Machine Quota** (bytes, 0 = none) | Caps the disk size macOS sees for each sparsebundle, so Time Machine thins old backups before it reaches the hard limit |

Set the share's Time Machine Quota a little below the dataset's `refquota`.
Recent macOS versions can also cap a backup destination on the Mac itself; that
is a client-side preference, not a limit TrueNAS enforces. To check the current
values from the shell:

```sh
sudo zfs get -r -t filesystem quota,refquota,used archive-pool/TimeMachine
```

## Retiring a VM

Remove a VM through the TrueNAS UI first, then remove its replicas.

1. Delete the VM and its disks on vm-pool.
    - A VM on the **Virtual Machines** screen: stop it, open it and click
        **Delete**. Select **Delete Virtual Machine Data** to remove its zvols
        too.
    - A legacy Incus VM, shown on the **Containers** screen since TrueNAS
        25.04.2 and stored under `vm-pool/.ix-virt`: select it and use **Delete**
        in **General Info**. Then remove leftover volumes under
        **Configuration → Manage Volumes**.

    Never run `zfs destroy` under `vm-pool/.ix-virt`. Incus keeps its own record
    of those datasets, and removing them behind its back leaves that record
    inconsistent.
2. Remove the replicas on archive-pool. The replication task keeps datasets
    whose source no longer exists, so they stay until you destroy them. List
    the replicas, dry-run the destroy, and only then run it:

    ```sh
    sudo zfs list -r -o name,used,refreservation archive-pool/replication/vm-pool
    sudo zfs destroy -nv -r archive-pool/replication/vm-pool/PATH/TO/OLD-VM
    ```

    When the dry run lists only the old VM's replicas, destroy them:

    ```sh
    sudo zfs destroy -r archive-pool/replication/vm-pool/PATH/TO/OLD-VM
    ```

    For example, `PATH/TO/OLD-VM` is `VirtualMachines/SVLMEDIA` for a VM whose
    zvol was `vm-pool/VirtualMachines/SVLMEDIA`.
3. Run `storage-report` again and check that sections 1b and 2c no longer list
    the old VM.
