# Retired Services

Services removed from this repository. The "Last Active Commit" column identifies
the old configuration for inspection or selective restoration, not a reason to
roll back the whole repository.

<!-- dprint-ignore -->
!!! tip "Host cleanup timing"
    The [App Destroy Helper](INFRASTRUCTURE.md#app-destroy-helper) refuses apps
    that are no longer in `truenas-apps.json` and needs `services/<app>/compose.yaml`
    to classify database backups. Both disappear with the retirement PR, so
    run the purge **before** that PR is merged and deployed: first
    `destroy-app --dry-run --purge <app>`, then
    `destroy-app --purge --accept-data-loss <app>`. This removes the leftover
    dataset, TrueNAS Custom App, and `svc-app-<app>` account. If the PR is
    already merged, clean up manually instead of weakening the helper's
    unknown-app guard. Verify current backups first, because a purge also
    destroys local `./backups`. The Arr stack below deliberately retains its
    datasets and identities, so do not purge those apps.

| Service | Retired Date | Reason | Last Active Commit | Issue/PR |
| - | - | - | - | - |
| alloy | 2026-12-28 | Grafana Cloud retired by owner decision; svlnas telemetry moved to Vector, vmagent and the local Victoria stack; svlazext offline. See [Grafana Alloy](#grafana-alloy) | [`bb46b4d`](https://github.com/DevSecNinja/truenas-apps/commit/bb46b4d776abc2ea311ceffde6ac4e9019e719ae) | [#1765](https://github.com/DevSecNinja/truenas-apps/issues/1765) |
| bazarr | 2026-10-25 | Unused; datasets and identities retained | [`f73f9a4`](https://github.com/DevSecNinja/truenas-apps/commit/f73f9a451a9efb9f501f1019fc22c8e088302cb5) | — |
| hadiscover | 2026-05-17 | Upstream hadiscover app no longer requires a backend API | [`6efe7d3`](https://github.com/DevSecNinja/truenas-apps/commit/6efe7d3) | — |
| lidarr | 2026-10-25 | Unused; datasets and identities retained | [`f73f9a4`](https://github.com/DevSecNinja/truenas-apps/commit/f73f9a451a9efb9f501f1019fc22c8e088302cb5) | — |
| open-archiver | 2026-12-29 | Owner decision: upstream does not keep its dependencies current (fixable CRITICALs and a CISA KEV vite finding pinned by the upstream lockfile); blocked candidate, never deployed. UID/GID 3132 retained | [`96a53a8`](https://github.com/DevSecNinja/truenas-apps/commit/96a53a892344bd196bcf0eb0371b7dfe478ec500) | [#789](https://github.com/DevSecNinja/truenas-apps/issues/789) |
| openspeedtest | 2026-04-11 | Upstream unmaintained; image >365 days stale | [`d9e67be`](https://github.com/DevSecNinja/truenas-apps/commit/d9e67be) | [#149](https://github.com/DevSecNinja/truenas-apps/issues/149) |
| prowlarr | 2026-10-25 | Unused; datasets and identities retained | [`f73f9a4`](https://github.com/DevSecNinja/truenas-apps/commit/f73f9a451a9efb9f501f1019fc22c8e088302cb5) | — |
| qbittorrent | 2026-10-25 | Unused; datasets and identities retained | [`f73f9a4`](https://github.com/DevSecNinja/truenas-apps/commit/f73f9a451a9efb9f501f1019fc22c8e088302cb5) | — |
| radarr | 2026-10-25 | Unused; datasets and identities retained | [`f73f9a4`](https://github.com/DevSecNinja/truenas-apps/commit/f73f9a451a9efb9f501f1019fc22c8e088302cb5) | — |
| sabnzbd | 2026-10-25 | Unused; datasets and identities retained | [`f73f9a4`](https://github.com/DevSecNinja/truenas-apps/commit/f73f9a451a9efb9f501f1019fc22c8e088302cb5) | — |
| sonarr | 2026-10-25 | Unused; datasets and identities retained | [`f73f9a4`](https://github.com/DevSecNinja/truenas-apps/commit/f73f9a451a9efb9f501f1019fc22c8e088302cb5) | — |
| spottarr | 2026-10-25 | Unused; datasets and identities retained | [`f73f9a4`](https://github.com/DevSecNinja/truenas-apps/commit/f73f9a451a9efb9f501f1019fc22c8e088302cb5) | — |

## Grafana Alloy

Grafana Alloy shipped host metrics, Traefik metrics, container logs and the
host journal to Grafana Cloud. The owner retired Grafana Cloud; its dashboards
and rules were not exported.

| Item | State |
| - | - |
| svlnas logs | Moved to [Vector](services/vector.md) and the local VictoriaLogs ([#1606](https://github.com/DevSecNinja/truenas-apps/issues/1606), [#1610](https://github.com/DevSecNinja/truenas-apps/issues/1610)) |
| svlnas metrics | Moved to [vmagent](services/vmagent.md) and node_exporter with the local VictoriaMetrics ([#1622](https://github.com/DevSecNinja/truenas-apps/issues/1622)) |
| svlnas Alloy app | Removal documented in [#1766](https://github.com/DevSecNinja/truenas-apps/issues/1766) (`destroy-app --purge --allow-protected alloy`). The helper no longer knows `alloy` after this retirement, so any leftover cleanup is manual |
| svlazext telemetry | None while the VM is offline; [#1768](https://github.com/DevSecNinja/truenas-apps/issues/1768) tracks its own Victoria stack with Vector and vmagent |
| svlazext Alloy containers | Not removed by DCCD: its orphan cleanup runs only for the pull that deletes `services/alloy/`, and is skipped when that pull also updates `dccd.sh`. When the VM returns, run `docker compose -p alloy down` there before anything else, and revoke the Grafana Cloud access token so a restarted container cannot ship data |
| GitHub repository statistics exporter | Dropped, no replacement |
| UID/GID 3125 (`svc-app-alloy`) | Retained; never reuse it (see [account reservation](INFRASTRUCTURE.md#retained-alloy-account-reservation)) |
| `alloy-frontend` subnet `172.30.100.8/29` | Reused by `changedetection-frontend`; `metrics-ipallowlist` admits only `vmagent-frontend` |
| `alloy.logs=false` label | Kept under its historical name; Vector drops these containers and `tests/vector/config.bats` enforces the label |

To inspect the old configuration, open `services/alloy/` at the last active
commit on a new branch from current main. Do not roll back the repository.

## Open Archiver

Open Archiver was a blocked candidate: no containers ran on svlnas and no
TrueNAS rollout occurred. The owner retired it on 2026-12-29: "Lets get rid of
open-archiver. I don't trust the project if they don't keep their deps
up-to-date."

| Item | State |
| - | - |
| Stack (`services/open-archiver/`) | Removed, including its README and MkDocs page |
| Derivative image build | `.github/workflows/open-archiver-image.yml` removed |
| Runtime check | `scripts/gha-open-archiver-runtime-check.sh` removed |
| Tests | `tests/open-archiver/` removed; the shared compatibility test moved to `tests/compatibility/compatibility.test.mjs` |
| Host cleanup | Needed only if `truenas-prep-app.sh open-archiver` was ever run, which the docs never recorded. In that case remove the `vm-pool/apps/services/open-archiver` dataset and the `svc-app-open-archiver` user and group by hand |
| UID/GID 3132 (`svc-app-open-archiver`) | Retained; never reuse it (see [account reservation](INFRASTRUCTURE.md#retained-open-archiver-account-reservation)) |

To inspect the old configuration, open `services/open-archiver/` at the last
active commit on a new branch from current main.

## Arr Stack Retirement

**Scope:** retire exactly Bazarr, Lidarr, Prowlarr, qBittorrent, Radarr, SABnzbd,
Sonarr, and Spottarr together because they are unused. **Plex remains active.**
The date above records repository retirement, not a completed production teardown.

| Resource | Retirement policy |
| - | - |
| Eight app stacks and their live integrations | Remove from deployment, routing, discovery, monitoring, and active provisioning |
| Shared `_bootstrap` | Retain `content-init`, `arr-egress-init`, its SOPS/DDNS/egress configuration, and all nine networks: `api-dawarich`, `api-openclaw`, `api-trek`, `api-trek-export`, `arr-egress`, `arr-stack-backend`, `dawarich-backend`, `iot-backend`, `openclaw-home-assistant` |
| `vm-pool/apps/services/<app>` for each retired app | Retain the dataset, all runtime data, configuration, and backups |
| `archive-pool/content` | Retain all `media/` and `downloads/` data and the single-filesystem layout |
| Plex | Keep its stack, dataset, media access, routing, and monitoring |
| Accounts, groups, and ownership IDs | Retain existing identities and memberships; never reallocate them |
| Existing Docker volumes | Retain; no volume cleanup is part of this retirement |

See [retained datasets](INFRASTRUCTURE.md#retained-arr-datasets),
[account reservations](INFRASTRUCTURE.md#retained-arr-account-reservations),
and [backup coverage](BACKUP.md#retained-arr-state).

### Operator Handoff

Coordinate scheduled DCCD runs and manual deployments so nothing restarts the
retired apps between shutdown and the retirement merge/pull. These are operator
steps on TrueNAS, not actions already performed by this documentation change.

1. **Before merge/pull**, while the old Compose files still exist, source the
    deployment aliases and stop only the eight retired stacks:

    ```bash
    source /mnt/vm-pool/apps/scripts/aliases.sh
    dccd-down bazarr lidarr prowlarr qbittorrent radarr sabnzbd sonarr spottarr
    ```

    `dccd-down` invokes `dccd.sh -R` for each app. On TrueNAS the projects are
    named `ix-<app>`. With Compose present it uses `down --remove-orphans`,
    **without `--volumes`**; if Compose is missing it falls back to project-label
    cleanup. Network-removal errors can be tolerated by the script, so its
    completion message alone does not prove shutdown succeeded.
2. Verify all eight projects have no running containers and Plex still works.
    Preserve the stopped app datasets and verify a recoverable snapshot/backup
    of their state before any later restoration work.
3. **After merge**, run the normal full rollout to pull the retirement and
    refresh remaining services, including Traefik, Homepage, and Gatus:

    ```bash
    dccd-all
    ```

4. Verify Plex health, web access, library visibility, and playback; confirm
    all eight retired projects remain stopped and no retired routes, dashboard
    entries, or monitoring checks remain. Confirm the datasets, media/download
    files, accounts, groups, and ownership are unchanged.
5. Remove **only the eight retired TrueNAS Custom App registrations**, after
    their containers are stopped. Do not select any storage/volume deletion
    option or remove datasets, accounts, or groups. Leave Plex and shared
    infrastructure registrations intact. Resume coordinated automation after
    verification.

<!-- dprint-ignore -->
!!! warning "No storage cleanup"
    Do not destroy datasets, delete media/download files, remove accounts or
    groups, or reassign reserved IDs. Do not run blanket Docker prune or volume
    cleanup commands. Empty retained dataset mount directories are intentional,
    not abandoned storage to remove.
    Do not remove `_bootstrap`, its SOPS/DDNS/egress configuration, or its
    shared networks/connectivity. `arr-egress-init` still validates egress
    and creates networks needed by active Dawarich, IoT, and OpenClaw services;
    `content-init` still prepares the shared media tree. See the
    [retained bootstrap requirements](ARCHITECTURE.md#retired-arr-stack).

### Automatic Cleanup Alternative

If the pre-merge shutdown is missed, the first normal post-merge DCCD pull can
perform teardown: `dccd.sh` records the Compose paths before pulling, then
`cleanup_orphaned_projects` calls `remove_compose_project` for deleted Compose
files. This is an in-memory path inventory, **not a ZFS snapshot**.
TrueNAS project names use `ix-<app>`.

Label-based cleanup stops containers and removes them with `docker rm -f`
**without `-v`**, then attempts removal of project-labeled networks. It does
not delete datasets, volumes, accounts, or groups. A network can remain while
the old Traefik container is still attached; the full rollout removes those
obsolete attachments. Do not use blanket pruning to resolve a leftover
network, and do not treat network cleanup success as proof of app shutdown.
The retained bootstrap networks are not orphaned retired-app networks and must
not be removed as part of this cleanup.

This detection depends on DCCD seeing the old Compose paths before its pull.
A separate Git-only pull may bypass it; use the targeted `dccd-down` fallback
and the same verification steps if files are already gone. Retained directories
without Compose files are skipped during normal deployment. The alternative
does not replace the operator's checks or removal of stopped Custom App
registrations.

### Restore Without Rolling Back the Repository

Use last active commit `f73f9a451a9efb9f501f1019fc22c8e088302cb5`
as a reference on a **new branch from current main**, not as the production
checkout or a whole-repository reset/revert.

1. Inspect that commit's `services/<app>/` directory and service README.
    Selectively restore the desired app's tracked files from that commit into
    the new branch. Git restores configuration, not the retained runtime data.
2. Verify the retained bootstrap networks/egress validation, then selectively
    reintroduce removed dependencies: Traefik networks and middleware, DNS records,
    dashboard/monitoring integration, and any provisioning entries. Do not
    overwrite current shared files with their historical versions.
3. Restore service documentation, its MkDocs symlink/navigation entry, and
    active inventories in the same reviewed change. Reuse the reserved
    identities; Prowlarr and Spottarr were the only retired apps enrolled in
    `truenas-apps.json`. Other retired apps require their original manual
    account model, not new helper enrollment or replacement IDs.
4. Check current image support, security updates, data-schema compatibility,
    and API/Usenet/indexer credentials before enabling anything. Retain the
    SOPS-encrypted files and required age keys; decrypt only on the deployment
    host through the normal workflow, never into Git.
5. Verify the existing datasets are mounted at their original paths, preserve
    ownership and group memberships, and take a protective snapshot before
    startup can migrate state. Restore from backups only if needed; do not
    overwrite retained data merely to match the old Git revision.
6. Recreate only the desired Custom Apps with their reviewed Compose includes,
    provision shared network dependencies before dependent stacks/Traefik,
    and validate app functionality and Plex access after rollout.
