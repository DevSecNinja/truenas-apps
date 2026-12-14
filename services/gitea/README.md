# Gitea

Gitea keeps private, read-only pull mirrors of the GitHub repositories owned by
`DevSecNinja` on TrueNAS. A one-shot discovery job adds new repositories,
pauses mirrors whose upstream disappears, and reports stale mirrors; Gitea's
own scheduler fetches each mirror every hour.

## Status

Implemented under [issue #1007](https://github.com/DevSecNinja/truenas-apps/issues/1007).
**Blocked candidate; not deployed and not approved for activation.**

<!-- dprint-ignore -->
!!! danger "Do not deploy yet"
    The stack is blocked until every [activation gate](#activation-gates) is
    met: the shared AGE backup recipient
    ([#1083](https://github.com/DevSecNinja/truenas-apps/issues/1083)), the
    SOPS secrets, and a separate reviewed activation PR. The owner cleared the
    [Gitea image review](#adoption-review-2026-12-12) on 2026-12-12. The
    [rollout steps](#rollout-after-activation) are recorded
    for later use only. Nothing here has run on the TrueNAS host.

## Why

- Keep a local copy of every owned repository, including private repositories,
    forks and archived repositories, if GitHub access is lost.
- Discover new repositories automatically instead of maintaining a list.
- Keep the copy private: Forward Auth (a header secret on the git router),
    Gitea sign-in, and per-service egress allowlists, with no SSH and no
    published host ports.

A live mirror is not a historical backup. Upstream force-pushes and deletions
reach the mirror at the next fetch; see [Mirroring Limits](#mirroring-limits).

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/gitea/compose.yaml)
- [config/mirror-sync/mirror_sync.py](https://github.com/DevSecNinja/truenas-apps/blob/main/services/gitea/config/mirror-sync/mirror_sync.py)
- [config/squid/gitea.conf](https://github.com/DevSecNinja/truenas-apps/blob/main/services/gitea/config/squid/gitea.conf)
- [config/squid/mirror-sync.conf](https://github.com/DevSecNinja/truenas-apps/blob/main/services/gitea/config/squid/mirror-sync.conf)
- [config/db-backup.yml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/gitea/config/db-backup.yml)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/gitea/secret.sops.env)

Tests: `tests/gitea/mirror-sync.bats` (40 cases against fake GitHub, Gitea and
Gatus APIs in `tests/gitea/helpers/fake_apis.py`) and
`tests/gitea/compose-policy.bats` (static Compose invariants). Both run in the
test workflow and the Lefthook bats hook.

## Access

All routes are inert until the activation PR attaches Traefik to
`gitea-frontend`.

| Route                                                                                          | Router                         | Authentication                                                                                                                            | Purpose                   |
| ---------------------------------------------------------------------------------------------- | ------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- |
| `https://git.${DOMAINNAME}`                                                                    | `gitea-rtr`                    | `chain-auth@file` (Traefik Forward Auth), then Gitea sign-in                                                                              | Web UI and API            |
| `GET`/`HEAD` `/<owner>/<repo>[.git]/info/refs`; `POST` `/<owner>/<repo>[.git]/git-upload-pack` | `gitea-git-rtr` (priority 100) | Header secret `X-Gitea-Proxy-Token` (`GITEA_GIT_PROXY_TOKEN`), stripped before Gitea; then a Gitea personal access token on every request | Read-only clone and fetch |
| `/api/healthz` on the `monitoring` entrypoint                                                  | `gitea-monitor`                | `chain-no-auth@file`, internal monitoring entrypoint only                                                                                 | Gatus health check        |

Git clients cannot complete a Forward Auth browser login, so the git router
uses a header secret as its outer gate, following the outer-gate policy
proposed in [PR #1280](https://github.com/DevSecNinja/truenas-apps/pull/1280).
A request matches only when it carries `X-Gitea-Proxy-Token` with the value of
`GITEA_GIT_PROXY_TOKEN` and is a read (ref discovery or fetch), matched by
method and path. Requests without the header or with a wrong value, pushes
(`git-receive-pack`), every LFS path and `/api` do not match and fall through
to `gitea-rtr` behind Forward Auth. The `gitea-git-strip` middleware removes
the header before the request reaches Gitea.

The header alone grants nothing. `REQUIRE_SIGNIN_VIEW` makes Gitea reject
anonymous requests, and `ENABLE_BASIC_AUTHENTICATION=false` rejects account
passwords over HTTP, so clone with a Gitea personal access token as the HTTP
password. A local test on 28.4.0 confirmed: anonymous and password requests
get `401`, a token clone works. SSH is disabled.

A local Traefik v3.6 check on 2026-12-13 (Podman, the exact Compose labels, a
stub backend) confirmed the routing. With the correct header, `GET`/`HEAD` on
`info/refs` and `POST` on `git-upload-pack` reached the backend with the header
removed. A missing or wrong header, `git-receive-pack`, `/api`, the LFS batch
path and `PUT` fell through to the Forward Auth router. The PR #1280 checker
classifies `gitea-git-rtr` as header-secret gated.

Homepage lists Gitea under **Productivity**.

### Git Client Setup

Scope the header to the Gitea URL, so git never sends it to other hosts:

```sh
git config --global http.https://git.<domain>/.extraHeader "X-Gitea-Proxy-Token: <value>"
```

Then clone with your Gitea username and a Gitea personal access token as the
password, stored through the OS credential helper:

```sh
git clone https://git.<domain>/devsecninja/<repo>.git
```

<!-- dprint-ignore -->
!!! warning "The header value is a credential"
    Git stores the value in plaintext in the client's global git config
    (`~/.gitconfig`). Do not commit or share dotfiles that contain it. The
    value is not enough on its own: Gitea still requires the personal access
    token.

To read the value on the owner's Windows workstation, open the decrypted file
in Edit mode, copy the value, and close the editor without changes:

```powershell
Invoke-SopsOp -File services/gitea/secret.sops.env -Variable GITEA_GIT_PROXY_TOKEN
```

### Rotate the Git Proxy Token

1. Remove the old value:

    ```powershell
    Invoke-SopsOp -Mode Unset -File services/gitea/secret.sops.env -Remove GITEA_GIT_PROXY_TOKEN
    ```

2. Generate a new value. Generate mode adds the `GENERATE` sentinel for a
    missing variable and fills it; it preserves existing values, which is why
    step 1 removes the old one first.

    ```powershell
    Invoke-SopsOp -Mode Generate -File services/gitea/secret.sops.env -Variable GITEA_GIT_PROXY_TOKEN=32
    ```

3. Commit the encrypted file through a PR and deploy with `dccd-all` after
    merge. The `gitea` container is recreated with the new router rule.
4. Update `http.https://git.<domain>/.extraHeader` on every client.

The old value stops working as soon as the deployment takes effect.

## Architecture

### Services

All images except the DHI Python image are digest-pinned in Compose.
`dhi.io/python` is tag-only; Renovate pins its digest under the
[DHI rule](../ARCHITECTURE.md#image-selection-docker-hardened-images).
Renovate proposes new tags for every Gitea image with manual review, but a
same-tag rebuild opens no PR, including for the rolling
`dhi.io/python:3.14-debian13` tag, because the shared preset disables
digest-only updates. Whether to re-enable them repo-wide is tracked in
[#1270](https://github.com/DevSecNinja/truenas-apps/issues/1270).

| Container                 | Image                                   | Role                                                                                                 |
| ------------------------- | --------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| `gitea`                   | `docker.io/gitea/gitea:28.4.0-rootless` | Web UI, API, pull mirrors, SQLite (WAL) database                                                     |
| `gitea-bootstrap`         | Same Gitea image                        | One-shot CLI, no network: creates the local `mirror-bot` account and its scoped API token if missing |
| `gitea-db-backup`         | `docker.io/nfrastack/db-backup:5.1.2`   | One-shot AGE-encrypted SQLite dump, no network; db-backup v5 pilot                                   |
| `gitea-init`              | `docker.io/library/busybox:1.38.0`      | Validates required secrets, prepares `./data` roots; never touches `./config`                        |
| `gitea-mirror-sync`       | `dhi.io/python:3.14-debian13`           | One-shot discovery and reconcile job                                                                 |
| `gitea-mirror-sync-proxy` | `docker.io/ubuntu/squid:7.2-26.04_edge` | Egress allowlist for the job                                                                         |
| `gitea-proxy`             | `docker.io/ubuntu/squid:7.2-26.04_edge` | Egress allowlist for Gitea                                                                           |

```mermaid
flowchart TD
    Init["gitea-init completes"] --> Gitea["gitea healthy"]
    Proxy["gitea-proxy healthy"] --> Gitea
    Gitea --> Bootstrap["gitea-bootstrap completes"]
    Bootstrap --> Sync["gitea-mirror-sync runs once"]
    SyncProxy["gitea-mirror-sync-proxy healthy"] --> Sync
    Gitea --> Backup["gitea-db-backup runs once"]
```

Gitea applies the `GITEA__*` environment to `./data/etc/app.ini` on every
start; the secrets it generated on first start persist in that file. Disabled
features: Actions, packages, SSH, self-registration, OIDC auto-registration,
OpenID, mail notifications, the repository indexer, metrics and Swagger.
`FORCE_PRIVATE` makes every repository private.

### Networks and Egress

Gitea and the job sit only on internal networks. Each reaches the internet
through its own Squid proxy, which permits HTTPS `CONNECT` on port 443 to a
fixed allowlist and denies private and special-use destinations. This follows
the [Immich egress pattern](../ARCHITECTURE.md#immich-network-and-egress-model).

| Network                      | Internal | Members                           | Purpose                                                  |
| ---------------------------- | -------- | --------------------------------- | -------------------------------------------------------- |
| `gitea-backend`              | Yes      | `gitea`, `gitea-mirror-sync`      | Job to Gitea API                                         |
| `gitea-egress`               | No       | `gitea-proxy`                     | Outbound to the Gitea allowlist                          |
| `gitea-frontend`             | Yes      | `gitea`; Traefik after activation | HTTPS routing and Pocket ID OIDC through a Traefik alias |
| `gitea-mirror-sync-egress`   | No       | `gitea-mirror-sync-proxy`         | Outbound to the job allowlist                            |
| `gitea-mirror-sync-outbound` | Yes      | Job and `gitea-mirror-sync-proxy` | Job proxy traffic                                        |
| `gitea-outbound`             | Yes      | `gitea`, `gitea-proxy`            | Gitea proxy traffic                                      |

`gitea-init`, `gitea-bootstrap` and `gitea-db-backup` use `network_mode: none`.

The stack owns `gitea-frontend`, and the activation PR declares it external
in shared Traefik, as Pocket ID and Open Archiver do. That is why the
[rollout](#rollout-after-activation) creates the Custom App before Traefik
starts depending on the network.

| Proxy                     | Allowlist        | Used for                                          |
| ------------------------- | ---------------- | ------------------------------------------------- |
| `gitea-mirror-sync-proxy` | `api.github.com` | Token identity check and owned-repository listing |
| `gitea-proxy`             | `github.com`     | Git smart-HTTP fetches                            |

Git LFS is not mirrored yet; see [Mirroring Limits](#mirroring-limits).
Enabling it needs a reviewed change that adds the verified LFS download host
here and a monitored LFS completeness check. Proxy access logging is disabled.

```mermaid
flowchart LR
    User --> Traefik
    Traefik -->|gitea-frontend| Gitea
    Gitea -->|gitea-outbound| GP["gitea-proxy"]
    GP --> GH["github.com"]
    Sync["gitea-mirror-sync"] -->|gitea-backend| Gitea
    Sync -->|gitea-mirror-sync-outbound| SP["gitea-mirror-sync-proxy"]
    SP --> API["api.github.com"]
    Gitea -.->|OIDC after activation| PID["Pocket ID via Traefik"]
```

### Authentication Model

- **Outer layer:** `chain-auth@file` (Traefik Forward Auth) on the UI and API
    router; the `X-Gitea-Proxy-Token` header secret on the git router.
- **Gitea sign-in:** Pocket ID OIDC, restricted to one Pocket ID group, plus a
    local break-glass administrator. OIDC auto-registration is off and
    `ACCOUNT_LINKING=login`: the first OIDC sign-in links to an existing local
    account after entering its local credentials. Self-registration is off.
- **Git clients:** the header secret, then personal access tokens, over the
    git router only.
- **`mirror-bot`:** local, non-admin account with a random password that is
    never stored. Its API token has `write:repository`, `write:organization`
    and `read:user` scopes and lives in `./data/mirror-sync/gitea-token`.

Pocket ID is reached at `id.${DOMAINNAME}` without the proxy (`NO_PROXY`). The
activation PR adds a Traefik network alias for that name on `gitea-frontend`,
the same pattern as [PR #1145](https://github.com/DevSecNinja/truenas-apps/pull/1145)
for Immich.

## Mirror Discovery Job

`gitea-mirror-sync` runs `config/mirror-sync/mirror_sync.py` (Python standard
library only). It manages the set of mirrors; Gitea's `update_mirrors` cron
checks every 10 minutes and fetches each mirror every hour. Output is logfmt
and never contains tokens.

### Scope

- `GET /user/repos?affiliation=owner&visibility=all`, paginated, for
    `GITHUB_OWNER=DevSecNinja`.
- Includes private repositories, forks and archived repositories.
- Excludes organization repositories. Fine-grained tokens cannot span
    organizations.
- Optional `GITEA_MIRROR_EXCLUDE`: comma-separated repository names, set in
    `secret.sops.env`.
- Target: Gitea organization `DevSecNinja`, created private if missing.

New mirrors are private pull mirrors with a 1-hour interval, the wiki when
GitHub reports one, and LFS disabled. Issues, pull requests, releases, labels
and milestones are not migrated. Gitea stores the GitHub login and token with
each mirror remote, so `./data` and every backup of it contain the token.

### Schedule

The job runs once per full `dccd.sh` deployment of the app. The documented
TrueNAS cron forces a deployment every 15 minutes; confirm the real host cron.
The job is idempotent and self-contained.

Compose scheduled jobs are not used. Per
[issue #1227](https://github.com/DevSecNinja/truenas-apps/issues/1227), they
need Compose 5.8+ and Engine 29.10+ with the experimental jobs extension and a
daemon restart, TrueNAS support is unverified, dccd skips jobs-only projects,
and scheduled runs neither start dependencies nor fail a deployment. The job
can move to a `jobs:` entry if #1227 is approved.

### Lifecycle Handling

Mirrors are matched by the immutable GitHub repository ID, stored as the Gitea
topic `github-id-<id>`, so reruns never create duplicates.

| Upstream change                         | Topics                                                    | Mirror action                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| --------------------------------------- | --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| New owned repository                    | `github-id-<id>`                                          | Created; at most 10 per run, the rest deferred to the next run                                                                                                                                                                                                                                                                                                                                                                                         |
| Archived                                | `upstream-archived`                                       | Informational; keeps syncing                                                                                                                                                                                                                                                                                                                                                                                                                           |
| Deleted, access revoked, or transferred | `upstream-missing`                                        | Paused (interval `0`), never deleted; resumes and loses the topic if it reappears                                                                                                                                                                                                                                                                                                                                                                      |
| Listed in `GITEA_MIRROR_EXCLUDE`        | `mirror-excluded`                                         | Paused; resumes when removed from the list                                                                                                                                                                                                                                                                                                                                                                                                             |
| Renamed                                 | `upstream-renamed`, `github-renamed-<id>` on the old copy | Old mirror frozen; a new mirror is created under the new name. If the new name is taken by another repository, the old mirror is paused and keeps its `github-id-<id>` topic, and the job fails until the collision is resolved; a later run then retries                                                                                                                                                                                              |
| Renamed back to an earlier name         | `github-id-<id>` restored on the frozen copy              | The frozen copy of the same repository ID and URL resumes; the other copy is frozen                                                                                                                                                                                                                                                                                                                                                                    |
| Old name reused by another repository   | None                                                      | Not adopted onto the frozen copy; the job fails with a name collision for manual resolution                                                                                                                                                                                                                                                                                                                                                            |
| Earlier migration failed                | None                                                      | Gitea can leave a repository without a mirror row. Within twice `GITEA_MIGRATE_TIMEOUT` (1 hour) of its creation it may still be cloning, so the job defers it; after that the job fails closed and never deletes it ([manual cleanup](#manual-operations)). This also applies when the repository is no longer upstream or in scope: an incomplete leftover older than twice `GITEA_MIGRATE_TIMEOUT` fails the run and is never deleted automatically |
| Unmanaged mirror of the same upstream   | None                                                      | Made private and paused, never adopted automatically; the job fails until the operator verifies it ([Manual Operations](#manual-operations))                                                                                                                                                                                                                                                                                                           |
| Any other mirror without a recorded ID  | None                                                      | Made private and paused on every run, whatever its name; the job fails until the operator verifies it ([Manual Operations](#manual-operations))                                                                                                                                                                                                                                                                                                        |

The old copy of a renamed repository is frozen because its remote still points
at the old URL, which GitHub redirects only until that name is reused.

### Safety Guards

- The token's GitHub login must equal `GITHUB_OWNER`.
- Clone URLs must be `https://github.com/DevSecNinja/<name>` with a plain
    repository name.
- **Mass pause:** the job refuses to pause more than 3 mirrors when that is
    more than half of the active ones, or any mirror when the listing is
    empty. Set `GITEA_MIRROR_ALLOW_MASS_PAUSE=1` for one run to override.
- **New mirror cap:** `GITEA_MIRROR_MAX_NEW_PER_RUN=10` migration attempts per
    run. Failed attempts count too, because a failed migration can leave a
    repository behind.
- **Privacy:** `FORCE_PRIVATE` covers only new repositories, so on every run
    the job makes every managed mirror, active or frozen, private before it
    changes anything else. It also makes a paused unmanaged mirror private.
    The privacy pass runs before the mass-pause guard, so a refused mass pause
    never stops a mirror from being made private.
- **Untracked mirrors:** after the privacy pass, every mirror without a
    `github-id-<id>` topic is made private, paused (interval `0`) and
    reported as "mirror without a recorded GitHub ID", whatever its name.
    Frozen renamed copies, incomplete migrations and mirrors waiting on a
    recorded pending ID are excluded. This covers lost job state followed by
    an upstream rename; the job fails until the operator
    [verifies the mirror](#manual-operations).
- **Identity before migration:** before each migration the job records
    `<name> -> GitHub ID` under `pending_ids` in `./data/mirror-sync/state.json`
    and clears it once the `github-id-<id>` topic is written. If that write
    failed, the next run writes the recorded ID back before any rename
    handling (log `recovered mirror identity`). If the write back fails again,
    the mirror is paused (interval `0`), and the repository with that ID and
    any repository using that name are deferred with an error until the ID is
    recorded; the normal update then resumes the mirror. While a migration
    recorded under a pending ID may still be running, the job defers the same
    GitHub repository under any other name (for example after an upstream
    rename) with an error, so no second mirror can end up sharing its ID. An
    untracked mirror cannot stay active after an upstream rename, so normal
    operation never needs adoption. Records for repositories that no longer
    exist are dropped; an incomplete migration keeps its
    [fail-closed handling](#manual-operations).
- **Token rotation:** the job stores a SHA-256 fingerprint in
    `./data/mirror-sync/state.json`, next to the pending IDs. When it changes,
    or the file is missing or unreadable (for example after a restore), the
    job updates the credentials of every managed mirror before recording the
    fingerprint. While any pending ID exists, the new fingerprint is not
    recorded, because a timed-out migration may finish later with the old
    token; later runs keep refreshing credentials until every pending ID is
    resolved.

### Failure and Staleness Signals

The job exits non-zero on GitHub `401`, GitHub rate limiting, migration
errors, credential update failures, name collisions, duplicate ID topics, and
stale mirrors. It logs a warning when GitHub reports that the token expires
within 30 days.

A mirror is stale when its `mirror_last_sync_at` is older than 3× the interval
plus 1 hour (4 hours by default; `GITEA_MIRROR_STALE_FACTOR` and
`GITEA_MIRROR_STALE_GRACE`). In Gitea 28.4.0, `mirror_updated` advances even
after a failed fetch; `mirror_last_sync_at` advances only on success.

| When the job fails                        | Where it shows                                            |
| ----------------------------------------- | --------------------------------------------------------- |
| Before its first health check (about 2 s) | `docker compose up --wait` fails, so the deployment fails |
| After its first health check              | Container logs only; Gatus once the heartbeat is wired    |

`MIN_RUNTIME_SECONDS=6` keeps a fast success running past the first health
check so `up --wait` accepts it. A successful deployment does not prove the
job succeeded; check `docker logs gitea-mirror-sync` until the Gatus external
endpoint (`Webhooks_gitea-mirror-sync`) is wired during activation. The
`dccd.sh -B` backup check does not cover this job.

### Manual Operations

<!-- dprint-ignore -->
!!! warning "Gated"
    These commands apply only after activation. They follow the repository's
    one-off `compose run` pattern but have not run on the TrueNAS host.

Run from the service directory on `svlnas`:

```sh
cd /mnt/vm-pool/apps/services/gitea
```

| Task                             | Command or action                                                                                  |
| -------------------------------- | -------------------------------------------------------------------------------------------------- |
| Run the job now                  | `sudo docker compose --project-name ix-gitea -f compose.yaml run --rm --no-deps gitea-mirror-sync` |
| Force a credential refresh       | Same command with `-e GITEA_MIRROR_FORCE_CREDENTIAL_UPDATE=1` before the service name              |
| Allow a reviewed mass pause once | Same command with `-e GITEA_MIRROR_ALLOW_MASS_PAUSE=1` before the service name                     |
| Reissue the bot token            | `sudo rm data/mirror-sync/gitea-token`, then `dccd-app gitea`                                      |
| Sync one mirror now              | Repository **Settings > Synchronize Now**, or `POST /api/v1/repos/DevSecNinja/<repo>/mirror-sync`  |
| Delete a retired mirror          | Manual only, in repository **Settings**; the job never deletes                                     |
| Clear an incomplete migration    | See below; the job fails until it is resolved                                                      |
| Verify a paused unmanaged mirror | See below; the job fails until it is resolved                                                      |

Reissuing the bot token does not revoke the previous one; revoke it in Gitea
once the new token works. Before deleting a paused `upstream-missing` mirror,
confirm no other copy is needed: it may be the only remaining one.

Runs are serialized by a lock file in `./data/mirror-sync`; a manual run that
starts while the deployment-started job is running logs a warning and exits
`0` without changes.

**Incomplete migration.** A failed mirror migration can leave a repository
flagged as a mirror without a mirror row (the API reports an empty
`mirror_interval`). It may still hold cloned history, so the job never deletes
it and fails with "an incomplete migration is left behind". To resolve it:

1. Make sure no migration is still running: check **Site Administration >
    Monitoring** for a migration task, and wait if the repository was created
    recently. Then check the job and Gitea logs for the original migration
    error and fix the cause (token or allowlist).
2. Inspect the leftover without changing it, for example
    `sudo docker exec gitea git -C /var/lib/gitea/git/repositories/devsecninja/<repo>.git count-objects -v`.
    Its content is a partial copy of the GitHub repository, so nothing is lost
    by deleting it while GitHub still has the repository.
3. Delete the repository in its **Settings**, then run the job again; it
    creates a fresh mirror.

**Verify a paused unmanaged mirror.** The job never adopts an unmanaged
mirror. It makes the following mirrors private, pauses them and reports an
error until the operator resolves them:

- A mirror without a `github-id-<id>` topic that uses a wanted repository's
    name and points at the same upstream URL may belong to an earlier
    repository that used the same name: "an unmanaged mirror already uses
    this name".
- Any other mirror without a `github-id-<id>` topic, whatever its name:
    "mirror without a recorded GitHub ID".

To resolve it, identify the GitHub repository its remote URL points at, then:

1. Compare the mirror's history with the GitHub repository, for example the
    earliest commit:
    `sudo docker exec gitea git -C /var/lib/gitea/git/repositories/devsecninja/<repo>.git rev-list --max-parents=0 --all`.
2. If it is the same repository, add the topic `github-id-<id>` with the
    GitHub repository ID in Gitea (repository topics in the UI, or the
    topics API). Then run the job once with a forced credential refresh (the
    **Force a credential refresh** row above), so the mirror resumes with the
    current token.
3. If it belongs to an earlier repository, rename it in Gitea (for example
    with a suffix), or delete it only after confirming that ZFS snapshots
    hold its history. The job can then create a fresh mirror under the name.

## GitHub Token Setup

Create a fine-grained personal access token in GitHub under **Settings >
Developer settings > Personal access tokens > Fine-grained tokens**:

| Setting           | Value                                                       |
| ----------------- | ----------------------------------------------------------- |
| Resource owner    | `DevSecNinja`                                               |
| Expiration        | Up to 366 days; record the date for rotation                |
| Repository access | **All repositories**, so new repositories are included      |
| Permissions       | Repository **Contents: Read-only**, **Metadata: Read-only** |

Store it as `GITHUB_MIRROR_TOKEN`. After rotation, the next job run updates
every managed mirror's credentials automatically.

## Secrets

`secret.sops.env` is decrypted to the ignored `.env` by dccd. The committed
template contains sentinels; `gitea-init` refuses to start while any required
value is empty, `GENERATE` or `CHANGE_ME`. It also requires `GITEA_GIT_PROXY_TOKEN` to be 32 to
256 letters or digits, because the value is embedded in the Traefik router
rule.

| Variable                | Source                                          | Purpose                                                  |
| ----------------------- | ----------------------------------------------- | -------------------------------------------------------- |
| `DOMAINNAME`            | Owner, `CHANGE_ME` sentinel                     | `git.${DOMAINNAME}` and the Pocket ID host               |
| `GITEA_GIT_PROXY_TOKEN` | Generated, 32 random bytes, `GENERATE` sentinel | Header secret for the git router (`X-Gitea-Proxy-Token`) |
| `GITEA_MIRROR_EXCLUDE`  | Optional                                        | Comma-separated repository names to pause                |
| `GITEA_SECRET_KEY`      | Generated, 32 random bytes, `GENERATE` sentinel | Gitea `SECRET_KEY` for encrypting stored secrets         |
| `GITHUB_MIRROR_TOKEN`   | Owner, `CHANGE_ME` sentinel                     | Fine-grained GitHub token                                |

Fill them with the SOPS workflow:

```sh
bash scripts/generate-sops-secrets.sh services/gitea/secret.sops.env GITEA_SECRET_KEY=32 GITEA_GIT_PROXY_TOKEN=32
mise exec -- sops edit services/gitea/secret.sops.env
```

On the owner's Windows workstation, the dotfiles helper generates the git
proxy token with the Age key from 1Password:

```powershell
Invoke-SopsOp -Mode Generate -File services/gitea/secret.sops.env -Variable GITEA_GIT_PROXY_TOKEN=32
```

Gitea generates `INTERNAL_TOKEN` and the JWT secrets into `./data/etc/app.ini`
on first start. Keep `GITEA_SECRET_KEY` and `app.ini` with every recovery
point.

Pulling `dhi.io/python` requires Docker Hub authentication. `dccd.sh` logs in
to `dhi.io` automatically when DHI credentials are present on the host, as for
the existing DHI images. Never commit registry credentials.

## Mirroring Limits

Gitea 28.4.0 forces issues, pull requests, labels, milestones, comments and
releases off for mirrors (verified in the code). A mirror does **not**
capture:

- **Git LFS objects.** LFS is disabled (`LFS_START_SERVER=false`, `lfs: false`
    on migration), so a mirror holds LFS pointer files only. Gitea 28.4.0 logs
    LFS download errors without failing the sync, so `mirror_last_sync_at`
    cannot prove LFS completeness. Enabling LFS needs the verified download
    host in the proxy allowlist and a monitored completeness check first.
- Issues, pull requests and reviews, or discussions
- Release notes and assets (releases appear only as tags)
- Actions artifacts and settings, or other GitHub metadata

That scope remains with [issue #855](https://github.com/DevSecNinja/truenas-apps/issues/855).
[Issue #226](https://github.com/DevSecNinja/truenas-apps/issues/226) is
superseded by this design and was closed by the owner.

Pull mirrors prune. Upstream force-pushes, branch and tag deletions and history
rewrites reach the mirror at the next fetch (within 1 hour). Recovering
overwritten history depends on ZFS snapshot retention, not on Gitea.

## Persistent State

Everything lives in the app dataset `vm-pool/apps/services/gitea` and has
vm-pool 3-layer coverage. Treat `./data` and all backups as containing the
GitHub token.

| Path                                                              | Classification              | Recovery                                                                                                          |
| ----------------------------------------------------------------- | --------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup`                                             | AGE-encrypted SQLite dumps  | 48-hour local retention; also in ZFS snapshots, replica and Azure                                                 |
| `./data/etc/app.ini`                                              | Critical mutable file state | Holds generated `INTERNAL_TOKEN` and JWT secrets; restore from a ZFS snapshot                                     |
| `./data/gitea/data/gitea.db`                                      | Database                    | `gitea-db-backup` dump plus ZFS snapshots                                                                         |
| `./data/gitea/git/repositories`                                   | Critical mutable file state | Local copy of upstream; history only through ZFS snapshots                                                        |
| `./data/gitea/tmp`; sessions and queues under `./data/gitea/data` | Regeneratable               | Safe to lose while stopped                                                                                        |
| `./data/mirror-sync`                                              | Regenerable token and state | Delete `gitea-token` and `state.json` after a database restore so the token is reissued and credentials refreshed |

## Database Backup

| Property   | Configuration                                                                                                              |
| ---------- | -------------------------------------------------------------------------------------------------------------------------- |
| Image      | `docker.io/nfrastack/db-backup:5.1.2`, digest-pinned; Renovate allows 5.x only for this file                               |
| Config     | `config/db-backup.yml`: job `db01`, SQLite source mounted read-only, zstd, SHA1, `within: 2880m` retention                 |
| Encryption | AGE to `DB_BACKUP_AGE_RECIPIENT` from `services/shared/env/db-backup.env` (added by #1083); refuses to run without it      |
| Identity   | Image-local `giteabackup` (`3136:3136`), created by `CONTAINER_INIT_PRE_COMMAND`                                           |
| Isolation  | `network_mode: none`; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`, `SETUID`, `SETGID`, `KILL` added; writable root for the init |
| Execution  | `MODE=MANUAL`, one dump per deployment after Gitea is healthy                                                              |
| Check      | `dccd.backup-jobs=01`: the fail-closed v5 checks in `dccd.sh -B` (one `db01` completion, AGE header and recipients)        |

Gitea is the db-backup v5 pilot, replacing the on-hold Gatus pilot
([#80](https://github.com/DevSecNinja/truenas-apps/issues/80)). See
[Gitea v5 Pilot](../BACKUP.md#gitea-v5-pilot) and
[Restore Gitea](../BACKUP.md#restore-gitea) for the recovery procedure.

**Writable root exception.** `gitea-db-backup` is the only container without
`read_only: true`. Its supervisor init creates the image-local `giteabackup`
account and rewrites system files at start, the same reason recorded for the
Pocket ID and Open Archiver backup sidecars. The exception is limited to this
one-shot sidecar: it has no network, mounts the database read-only and writes
only to `./backups/db-backup`. It is part of the pilot's activation review;
revisit it if a later v5 release can run read-only.

## Adoption Review 2026-12-12

Trivy 0.76.0, database updated 2026-12-12 13:08 UTC, `linux/amd64`. Counts are
raw HIGH/CRITICAL entries, not deduplicated findings.

| Image                                   | Exact artifact                                                                                                                                                                 | Scan                                       | Maintenance flag                  | Decision                                                                    |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------ | --------------------------------- | --------------------------------------------------------------------------- |
| `docker.io/gitea/gitea:28.4.0-rootless` | Index `sha256:15ab7fadb44981a2b781f40c712cad07066197f395100ea1c6326e14e5bb073a` (amd64 manifest `0a28ed70…`, arm64 `49d23f30…`, also riscv64); Alpine 3.24.4, built 2026-11-15 | 19 HIGH, 0 CRITICAL; fixable entries below | **partial**, medium confidence    | **Cleared by the owner 2026-12-12** for this exact digest and configuration |
| `dhi.io/python:3.14-debian13`           | amd64 manifest `sha256:380cda12…`, arm64 `a11c48db…`; Python 3.14.11, OpenSSL 3.5.10, Debian 13.8, built 2026-12-12; tag-only pin                                              | 16 HIGH, none fixable                      | **well maintained** (DHI), medium | Does not block                                                              |
| `docker.io/nfrastack/db-backup:5.1.2`   | `sha256:e168f1cdbee194465b694e38311ad87a993d00e739e9f59c06ae25ea92111bfa`; Alpine 3.24.4, published 2026-12-07                                                                 | 0 HIGH/CRITICAL                            | Not recorded                      | Does not block                                                              |
| `docker.io/library/busybox:1.38.0`      | Same pin as the Pocket ID init                                                                                                                                                 | Reused review                              | Reused                            | Reused                                                                      |
| `docker.io/ubuntu/squid:7.2-26.04_edge` | Same pin as the Immich proxies                                                                                                                                                 | Reused review                              | Reused                            | Reused                                                                      |

Gitea image findings and applicability:

| Package and finding                                                       | Why it does not apply here                                                                                         |
| ------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| BusyBox, `busybox-binsh`, `ssl_client`: CVE-2026-140044                   | BusyBox httpd OpenRC service; no httpd or OpenRC runs                                                              |
| `libcrypto3`, `libssl3`: CVE-2026-107494, CVE-2026-124709                 | OpenSSL QUIC DoS; git and curl egress uses a Squid `CONNECT` tunnel over TCP, no QUIC                              |
| `libxml2`: CVE-2026-11979, -86138, -86139, -86140, -86142, -86143, -86144 | Pulled in by gettext for `envsubst` on trusted template input; `xmlcatalog` is not used                            |
| `sqlite-libs`: CVE-2026-119373, -119374, -119379                          | FTS5 and session extension, pulled in by gnupg `keyboxd`; Gitea embeds its own SQLite and no signing is configured |
| Go `klauspost/compress`: CVE-2026-116591                                  | zstd decoder panic DoS, fixed in 1.20.2; Gitea decodes zstd only in features not exposed here, packages disabled   |
| Go `blakesmith/ar`: GHSA-8r27-mm5g-38ww (no fix)                          | Package registry only; packages are disabled                                                                       |

Upstream Gitea uses Renovate (OSV vulnerability alerts, 5-day minimum release
age), releases about every two weeks, and supports only the latest major in
`SECURITY.md`. Stable tags are not rebuilt between releases, so Alpine fixes
arrive with the next release (28.4.0 added `apk upgrade` at build time).

**Decision (owner, 2026-12-12): cleared.** The analysis above finds no fixable
finding applicable to this configuration, and the owner accepted it under the
[adoption gate](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership) for
this exact digest and the configuration in `compose.yaml` (packages disabled,
egress only through `gitea-proxy`, no signing). The clearance does not carry
over to a new digest or a configuration change: re-scan and re-review every
image update.

The DHI Python findings (expat, ncurses, SQLite FTS5/session, util-linux mount
helpers through `libuuid`) have no fix; the job uses only `json`, `urllib` and
`hashlib`. db-backup 5.1.2 uses the same configuration shape as the 5.1.0 run
proven by `scripts/gha-backup-restore-test-v5.sh`
([#1054](https://github.com/DevSecNinja/truenas-apps/issues/1054),
[#1080](https://github.com/DevSecNinja/truenas-apps/issues/1080)) and passed
the synthetic backup/restore test below. Re-run that test before accepting a
later v5 update.

## Synthetic Test Evidence 2026-12-12

Local rootless Podman 5.8.6 with Docker Compose v5.5.1, amd64. A test-only
override added a synthetic upstream Gitea acting as the GitHub git host, a fake
GitHub REST API, and local-network migration allowances for that upstream only.
This is not host or deployment evidence.

| Area             | Result                                                                                                                                                                                           |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Hardened runtime | Gitea ran as `3136:3136`, read-only root, all capabilities dropped; data directories `3136:3136` mode `0700`; `up --wait` passed                                                                 |
| Bootstrap        | `mirror-bot` and scoped token created; rerun was a no-op                                                                                                                                         |
| Initial import   | Public and private repositories mirrored as private pull mirrors with ID topics; refs matched upstream                                                                                           |
| Incremental sync | New commit, branch and tag propagated                                                                                                                                                            |
| Discovery        | New archived repository added with `upstream-archived`; rerun created none                                                                                                                       |
| Missing upstream | Mirror paused and kept; resumed when the repository reappeared                                                                                                                                   |
| Token rotation   | Job updated credentials on 3 mirrors; later commits synced                                                                                                                                       |
| Staleness        | Failing mirror reported stale and the job exited `1`; restoring credentials recovered it                                                                                                         |
| Backup           | One `db01` start and completion; one `.sql.zst.age` plus JSON sidecar, both `3136:3136` mode `0600`; refused without a recipient. Run with 5.1.0 first, then repeated on the pinned 5.1.2 digest |
| Restore          | Decrypted dump loaded into SQLite (`integrity_check` ok); restored Gitea showed repositories, topics and a sentinel; `git fsck` clean; post-restore sync worked. Repeated with the 5.1.2 dump    |
| Egress           | Direct egress failed; `github.com` allowed, other hosts denied; a real public GitHub mirror worked through the proxy; job proxy allowed only `api.github.com`                                    |

Not covered: Git LFS (disabled), wiki sync, Traefik routing in this stack,
Forward Auth and OIDC, TrueNAS provisioning, `dccd.sh -B` against this
sidecar, and arm64. The git router rule was checked separately on 2026-12-13
with a stub backend (see [Access](#access)); that check did not cover Forward
Auth or OIDC.

## Activation Gates

All gates must be met before any rollout:

1. **Backup recipient ([#1083](https://github.com/DevSecNinja/truenas-apps/issues/1083)):**
    the owner generates the AGE key (private key in 1Password), and a small PR
    adds the public recipient as `DB_BACKUP_AGE_RECIPIENT` in
    `services/shared/env/db-backup.env`.
2. **Image review:** cleared by the owner on 2026-12-12 for the pinned
    [Gitea digest](#adoption-review-2026-12-12). A new digest needs a new
    scan and review before rollout.
3. **Secrets:** `GITEA_SECRET_KEY` and `GITEA_GIT_PROXY_TOKEN` generated;
    `DOMAINNAME` and `GITHUB_MIRROR_TOKEN` filled (see [Secrets](#secrets)).
4. **Reviewed activation PR:**
    - Attach `gitea-frontend` to `services/traefik/compose.yaml` (service
        network and external declaration).
    - Add a Traefik network alias for `id.${DOMAINNAME}` on `gitea-frontend`;
        merge after [PR #1145](https://github.com/DevSecNinja/truenas-apps/pull/1145).
    - Add the DNS record `git.${DOMAINNAME}` to `${IP_SVLNAS}` in
        `services/adguard/config/unbound/conf.d/a-records.conf`.
    - Add a Gatus external endpoint for the job heartbeat and wire
        `GATUS_URL` and `GATUS_MIRROR_TOKEN`; the job then also needs a route
        to Gatus.
    - Update `tests/gitea/compose-policy.bats`, which asserts that shared
        Traefik is not attached to the candidate.
5. **Pocket ID client:** create an OIDC client for Gitea in Pocket ID,
    restricted to one group, with callback URL
    `https://git.${DOMAINNAME}/user/oauth2/pocket-id/callback` (the path
    follows the source name used in rollout step 6). Register it once in
    Gitea during first-run setup.

UID `3136` was verified free on `main` and open PRs on 2026-12-12 (`3134` is
claimed by [PR #1142](https://github.com/DevSecNinja/truenas-apps/pull/1142)
and [PR #954](https://github.com/DevSecNinja/truenas-apps/pull/954), `3135` by
the in-progress Copilot host app). Recheck before provisioning.

## Rollout After Activation

<!-- dprint-ignore -->
!!! danger "Not yet authorized"
    Do not run these steps until every [activation gate](#activation-gates)
    is met and the activation PR is merged.

On `svlnas`, with aliases sourced from `/mnt/vm-pool/apps/scripts/aliases.sh`.
Once the activation PR is merged, Traefik requires the external
`gitea-frontend` network, which only the Custom App creates. Coordinate
scheduled dccd runs from step 1 until step 3 is done, as for the
[Pocket ID handoff](pocket-id.md#controlled-post-merge-operator-handoff).

1. Pull and decrypt with the app-scoped alias. The missing Custom App causes
    an expected deployment skip on this pass.

    ```sh
    dccd-app gitea
    ```

2. Provision the registry account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh gitea
    ```

3. Create a **TrueNAS Custom App named `gitea`**:

    ```yaml
    include:
        - /mnt/vm-pool/apps/services/gitea/compose.yaml
    services: {}
    ```

4. Run the full deployment and backup check:

    ```sh
    dccd-all
    ```

    Confirm init and bootstrap exit `0`, Gitea is healthy, the job logs a
    summary without errors, and the backup produced one `.age` artifact.

5. Create the local break-glass administrator interactively. Gitea prints the
    generated password once; replace it with a strong password at first
    sign-in and store it in 1Password.

    ```sh
    sudo docker exec -it gitea gitea admin user create --admin --username <admin> --email <email> --random-password
    ```

6. Register the Pocket ID OIDC source once in the web UI, so the client secret
    never appears in process arguments or shell history. Sign in as the local
    administrator, open **Site Administration > Identity & Access >
    Authentication Sources > Add Authentication Source**, and set:
    authentication type **OAuth2**, name `pocket-id`, provider
    **OpenID Connect**, the client ID and secret from Pocket ID (paste the
    secret from 1Password), and the auto-discovery URL
    `https://id.<domain>/.well-known/openid-configuration`.

7. Sign in through Forward Auth and Pocket ID, link the OIDC account to the
    local administrator, and verify that repositories are private and
    anonymous git requests are rejected. Then configure the git header
    ([Git Client Setup](#git-client-setup)) and verify that a
    token-authenticated clone works.
8. Verify child-dataset snapshots, replication and Azure coverage, and run the
    [restore drill](../BACKUP.md#restore-gitea) before relying on the mirrors.

## Upgrade Notes

- Every Gitea image update needs a manual exact-artifact review; Renovate
    does not automerge any image in this stack.
- Gitea migrates the database schema on start. Take a backup and confirm a
    recent ZFS snapshot first; an image rollback does not undo migrations.
- Re-run `tests/gitea/mirror-sync.bats` when the Gitea API version changes,
    and re-check that `mirror_last_sync_at` still advances only on success.
- Re-run the v5 CI restore test before accepting a db-backup update.
