# Deploy Verifier

The deploy verifier is the Renovate agent's check of what DCCD last deployed
(tracking issue [#1800](https://github.com/DevSecNinja/truenas-apps/issues/1800),
security review RAS-06). A one-shot reader compares DCCD's `deploy-state.json`
with the previous snapshot, counts error lines in VictoriaLogs and reads Gatus
endpoint statuses, then writes a local report of enums, reason codes, counts
and image references.

**Status:** implemented; adoption pending the owner's review of the image risk
report (see [Upstream Dependency Maintenance](#upstream-dependency-maintenance)),
so the rollout is not cleared yet. This change adds only the
reader. Later pull requests make DCCD start it after every run and add the
publisher, which turns the report into GitHub commit statuses through the
verifier GitHub App and a Gatus push.

## Why

Renovate merges updates and DCCD deploys them, but nothing tied the outcome of
a deploy back to the merge that caused it. The verifier checks each deployed
app from host-local facts first. Signals an outsider can influence (error
counts, Gatus checks) can only make a result softer, never trigger a revert on
their own.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/deploy-verifier/compose.yaml): `deploy-verifier-init` and `deploy-verifier-reader`.
- `services/deploy-verifier/config/verify.py`: the reader, Python standard library only.
- `services/_bootstrap/compose.yaml`: owns the internal `api-deploy-verifier` network.
- `services/victoria/compose.yaml` and `services/gatus/compose.yaml`: the reader's Internal API gateway routers.
- `scripts/dccd.sh`: `write_deploy_state` writes `deploy-state.json`.

## Access

There is no web UI, DNS record, Traefik router, Homepage tile or Gatus
endpoint. Read the result on the host with `sudo`, because the files are
private to `svc-app-deploy-verifier`.

| What | Where |
| - | - |
| Summary line | `docker logs deploy-verifier-reader` |
| Report | `services/deploy-verifier/data/report/result.json` |
| Previous snapshot | `services/deploy-verifier/data/state/previous.json` |

## Architecture

```mermaid
flowchart LR
    DCCD["dccd.sh: deploy-state.json"] -->|"read-only mount"| R["deploy-verifier-reader"]
    R -->|"api-deploy-verifier"| T["Traefik :8446 internal-api"]
    T --> VL["VictoriaLogs: stats_query"]
    T --> G["Gatus: endpoint statuses"]
    R --> REP["./data/report/result.json"]
```

### Services

| Service | Image | Role and isolation |
| - | - | - |
| `deploy-verifier-init` | `docker.io/library/busybox:1.38.0` | Root one-shot; `network_mode: none`; read-only root; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. Creates `./data`, `./data/state` and `./data/report`, chowns them to `3148:3148`, mode `0700`; never touches `./config` |
| `deploy-verifier-reader` | `dhi.io/python:3.14-debian13` | One-shot as `3148:3148` (`svc-app-deploy-verifier`); read-only root; `cap_drop: ALL`; `no-new-privileges`; `/tmp` tmpfs `noexec,nosuid`, 16 MB; `128m` memory, 100 PIDs |

### Network and Access Model

The reader's only network is the internal
[`api-deploy-verifier`](../ARCHITECTURE.md#internal-api-gateway) bridge, owned
by `_bootstrap`. It has no internet route, holds no keys and reaches only
Traefik's `internal-api` entrypoint, where routers admit its subnet:

| Router | Request | Used |
| - | - | - |
| `victoria-logs-api-deploy-verifier` | `GET /select/logsql/stats_query` | Error-line counts |
| `gatus-api-deploy-verifier` | `GET /api/v1/endpoints/statuses` | Endpoint results |
| `victoria-metrics-api-deploy-verifier` | `GET /api/v1/query` | Reserved for later checks; not called yet |

VictoriaLogs and VictoriaMetrics have no app authentication. The compensating
controls are in the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway)
section. The reader asks VictoriaLogs only for a count (`stats count()`), never
for log lines.

### Volumes and Storage

| Mount | Container path | Purpose |
| - | - | - |
| `./config` | `/app` (read-only) | `verify.py` |
| `../../.dccd` (`${BASE_DIR}/.dccd`) | `/dccd` (read-only) | DCCD's `deploy-state.json`. The directory is mounted, not the file, because DCCD replaces the file atomically. A long-syntax bind with `create_host_path: false`: Docker never creates `.dccd`, because a root-owned directory would stop DCCD (running as the deployment user) from writing the state. Until DCCD has written its first state, the reader's deploy fails. A `DCCD_DEPLOY_STATE_FILE` outside `.dccd/` is not seen |
| `./data/state` | `/state` | `previous.json`: the `current` and `baseline` snapshots for the restart comparison |
| `./data/report` | `/report` | `result.json`: the report |

| Path | Classification | Coverage |
| - | - | - |
| `./data/state/previous.json` | Regeneratable cache: two snapshots, `current` (the newest verified deploy state) and `baseline` (the one it was compared with). Re-running the reader on the same deploy state reuses that baseline, so a retry cannot turn a rising restart count into a pass. A missing, invalid or older deploy state never replaces `current`, and an unusable cached file is treated as absent. Losing it only makes the next run compare restart counts against zero | vm-pool 3-layer |
| `./data/report/result.json` | Regeneratable cache: rewritten on every run | vm-pool 3-layer |

There is no database and no backup sidecar. See
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).
The UID/GID is in [App Service Accounts](../INFRASTRUCTURE.md#app-service-accounts).

## Checks and Outcomes

The reader checks every app the DCCD run deployed. Containers belong to an app
when their Compose project is `<app>` or `ix-<app>` with any leading
underscore stripped, as in `dccd.sh` (`deploy_truenas_app`): `_bootstrap`
matches `ix-bootstrap`. Docker container names start with `/`; the reader
strips it before matching Gatus endpoint names and the previous snapshot.

| Check | Rule | Reason code | Outcome |
| - | - | - | - |
| Deploy result | DCCD reported the app as `failed` | `deploy-failed` | fail |
| Containers present | No container for the app | `missing` | fail |
| Health | A running container is fine with health `healthy` or `none`. Any other container counts, running with health `unhealthy` or stopped, unless it is a completed one-shot: status `exited`, exit code `0` and restart policy `no` | `unhealthy` | fail |
| Restarts | Restart count rose since the baseline snapshot in `previous.json` (any restart of a recreated container) | `restarts-rising` | fail |
| Health | Running with health `starting` | `health-starting` | inconclusive |
| Error lines | Lines with the words error, fatal or panic (case-insensitive, fixed LogsQL template) since the run started, above max(20, 5 × the hourly 24 h baseline scaled to the window) | `errors-5x` | soft-fail |
| Gatus | An endpoint named like one of the app's containers failed any of its last 3 results | `gatus-red` | soft-fail |
| Signals | VictoriaLogs or Gatus unreachable, or an answer in another shape: from VictoriaLogs anything but a successful vector, or a sample without a value; from Gatus anything but a list of endpoints with a name and boolean results. Never counted as zero errors or zero checks | `logs-unreachable`, `gatus-unreachable` | inconclusive |

The app's outcome is the worst of its reasons. The overall outcome is the worst
app outcome, with these run-level cases:

| Outcome | Meaning |
| - | - |
| pass | Every check passed |
| fail | A host-local check failed, or the DCCD run failed (`deploy-run-failed`). Only a fail may ever justify an automatic revert |
| soft-fail | Host-local checks passed, but an internet-influenceable signal failed. Never a revert on its own |
| inconclusive | A signal was unavailable, or the deploy state is `state-missing`, `state-stale` (finished over 2 hours ago) or `state-invalid` |
| noop | DCCD ran but deployed nothing (heartbeat) |

`state-invalid` covers a deploy state with a wrong `schema`, a missing or
non-integer `started_at` or `finished_at`, a `finished_at` more than 5 minutes
in the future, `apps` missing or not an object, an app value other than
`deployed` or `failed`, an app key outside the safe name pattern, a `result`
other than `success`, `failure` or `noop`, or `containers` that is not a list.
A missing or invalid deploy state never replaces the `current` snapshot in
`previous.json`.

The container's log prints one summary line, for example
`deploy-verifier: pass (example=pass); reasons: none`.

<!-- dprint-ignore -->
!!! note "Which run is checked today"
    Until DCCD starts the reader after every run, it runs only when DCCD
    (re)deploys this app. DCCD writes `deploy-state.json` when its run ends,
    so the reader then sees the state of the previous DCCD run, or reports
    `state-stale` when that run finished over 2 hours earlier.

## Report Format

`result.json` holds only enums, reason codes, counts and image references: no
log text, container IDs, hostnames or addresses.

| Field | Content |
| - | - |
| `schema` | `1` |
| `generated_at` | Epoch seconds |
| `commit`, `previous_commit` | Full commit SHAs from the deploy state, or `null` |
| `deploy_result` | DCCD's `success`, `failure` or `noop`, or `null` |
| `outcome` | `pass`, `fail`, `soft-fail`, `inconclusive` or `noop` |
| `reasons` | Run-level reason codes |
| `apps.<app>` | `outcome`, `reasons`, `containers`, `recreated`, `unhealthy`, `restarts_rose`, `errors` and `error_threshold` (`null` when VictoriaLogs was unreachable), `gatus_endpoints`, `gatus_red`, `images` |

Example with made-up values:

```json
{
  "apps": {
    "example": {
      "containers": 2,
      "error_threshold": 20,
      "errors": 0,
      "gatus_endpoints": 1,
      "gatus_red": 0,
      "images": [
        "docker.io/example/app:1.2.3@sha256:0000000000000000000000000000000000000000000000000000000000000000"
      ],
      "outcome": "pass",
      "reasons": [],
      "recreated": 1,
      "restarts_rose": 0,
      "unhealthy": 0
    }
  },
  "commit": "1111111111111111111111111111111111111111",
  "deploy_result": "success",
  "generated_at": 1767000000,
  "outcome": "pass",
  "previous_commit": "2222222222222222222222222222222222222222",
  "reasons": [],
  "schema": 1
}
```

`tests/deploy-verifier/verify.bats` runs the reader against stub VictoriaLogs
and Gatus servers and checks the outcomes, the allowed requests and that the
report carries no log text, container IDs or addresses.

## Secrets

None. There is no `secret.sops.env`. The reader holds no keys; the later
publisher holds the verifier GitHub App key and the Gatus push token.

## Upstream Dependency Maintenance

Per [Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image | Evidence | Decision |
| - | - | - |
| `dhi.io/python:3.14-debian13@sha256:ae5650b3446e4af6b9e812cf3dd87d057c3c9a58b496a789a6faf452d60ba5a9` | The digest `trek-export` currently runs. The [TREK exporter review](trek-export.md#upstream-dependency-maintenance) documents an older digest (`sha256:380cda…`, 2026-12-13), so it does not cover this one. The weekly Image Security workflow scanned this exact digest on 2026-12-28 ([run 52378830309](https://github.com/DevSecNinja/truenas-apps/actions/runs/52378830309)): the blocking gate (no fixable CRITICAL) passed. The HIGH/CRITICAL risk report is in that run's job summary and has not been reviewed for this app yet | **Pending** the owner's review of that risk report |
| `docker.io/library/busybox:1.38.0@sha256:fd8d9aa63ba2f0982b5304e1ee8d3b90a210bc1ffb5314d980eb6962f1a9715d` | Same pinned digest as the other init containers in this repository | Reused |

The reader uses the Python standard library only, so there are no third-party
packages to track. Only `svlnas` (amd64) runs this stack.

## First-Run Setup

<!-- dprint-ignore -->
!!! danger "Do not execute yet"
    This rollout waits for the owner's review of the image risk report in
    [Upstream Dependency Maintenance](#upstream-dependency-maintenance). Do
    not run these steps until that adoption gate is cleared.

Prerequisites:

- The Internal API gateway pairs from pull request #1811 are deployed, so
    `api-deploy-verifier` and the reader's routers exist. If not, run on
    `svlnas` first:

    ```sh
    dccd-app _bootstrap
    dccd-all
    ```

- Pull request #1810 is merged and DCCD has run at least once since, so
    `${BASE_DIR}/.dccd/deploy-state.json` exists. Docker does not create
    `.dccd`, so the reader's deploy fails until DCCD has written its first
    state.

Then, on `svlnas` with the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh`
sourced:

1. Pull the merged changes, limited to the new app:

    ```sh
    dccd-app deploy-verifier
    ```

    Because the TrueNAS Custom App does not exist yet, dccd reports that its
    TrueNAS app config directory is missing and skips deployment. This is
    expected. Do not run `dccd-all` first.

2. Provision the `svc-app-deploy-verifier` account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh deploy-verifier
    ```

3. In the TrueNAS UI, create a Custom App named `deploy-verifier` with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/deploy-verifier/compose.yaml
    services: {}
    ```

4. Run the canonical final deployment:

    ```sh
    dccd-all
    ```

5. Verify the first run:

    ```sh
    docker logs deploy-verifier-reader
    sudo ls -l /mnt/vm-pool/apps/services/deploy-verifier/data/report/result.json
    ```

    The log shows one `deploy-verifier: <outcome>` line, and `result.json`
    exists.

See the [brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

## Upgrade Notes

- **Images:** a renovate.json5 rule labels every image update for this stack
    `merge: manual` and turns automerge off. The verifier decides whether a
    deploy passed, so a compromised image could vouch for itself (RAS-06).
    Review the exact artifact before merging.
- **Python:** a new Python minor version is a manual tag change; the reader
    uses only the standard library.
