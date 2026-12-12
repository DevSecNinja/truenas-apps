# Copilot Environment Host

`copilot-host` runs the official GitHub Copilot CLI image on `svlnas` as a
custom environment host. New sessions in the Copilot app can select it from
the **Environments** list as `truenas-copilot` and run in the container's
`/workspace`.

<!-- dprint-ignore -->
!!! warning "Candidate: activation blocked"
    The pinned image has known fixable HIGH findings (see the
    [image adoption review](#image-adoption-review-2026-12-12)). Under the
    [adoption gate](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership)
    they block activation until an upstream rebuild clears them or an explicit,
    narrow, reviewed exception is approved. No exception is approved. Do not
    provision the dataset, sign in or create the Custom App before the
    [gated rollout](#gated-rollout) prerequisites are met. Design acceptance in
    [issue #1212](https://github.com/DevSecNinja/truenas-apps/issues/1212) is
    not approval to deploy, sign in, waive security policy or change fleet
    permissions.

## Why

[Issue #1212](https://github.com/DevSecNinja/truenas-apps/issues/1212)
proposes a managed TrueNAS environment for new Copilot app sessions, deployed
as a normal truenas-apps Custom App with the repository's identity, hardening
and backup conventions.

What it is:

- A Custom App that registers the container as environment `truenas-copilot`
    with `/workspace` as its session directory.
- A host for **new** sessions only. Existing laptop sessions are not migrated.
- A proposed host with a minimal toolset, not a full repo-steward environment.

What it is not:

- A change to fleet repository rules. The API-only/no-fleet-clone and
    guarded-write rules for fleet repos are unchanged.
- A web service. It has no published ports, Traefik route, Docker socket or
    host shares.

| Tooling in the image                                             | Absent from the image                                                 |
| ---------------------------------------------------------------- | --------------------------------------------------------------------- |
| `sh`, `bash`, `grep`, coreutils, `timeout`, `openssl`, `copilot` | `git`, `gh`, `curl`, `jq`, `node`/`npm`, `python3`, Docker, SOPS, age |

Do not mount host binaries, credentials or the Docker socket to compensate
for missing tools.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/copilot-host/compose.yaml)
- [config/host.sh](https://github.com/DevSecNinja/truenas-apps/blob/main/services/copilot-host/config/host.sh)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/copilot-host/secret.sops.env)
- [tests/copilot-host/host.bats](https://github.com/DevSecNinja/truenas-apps/blob/main/tests/copilot-host/host.bats) (host script tests with a mocked CLI; no login, network or registration)

## Access

There is no web UI or URL. Sessions start from the Copilot app, signed in
with the same GitHub account that completed the [owner bootstrap](#gated-rollout).

| Property          | Configuration                                              |
| ----------------- | ---------------------------------------------------------- |
| Environment name  | `truenas-copilot`                                          |
| Session directory | `/workspace` (`./data/workspace`)                          |
| Session creation  | Allowed (`--host-allow-session-creation`)                  |
| Published ports   | None. Never publish the image's SDK TCP server port `4321` |
| Traefik           | No labels, no route                                        |
| Monitoring        | Container health check only; no Gatus integration          |

## Architecture

### Services

| Container           | Role                                                                                                                                                                                                 |
| ------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `copilot-host`      | `ghcr.io/github/copilot-cli:1.0.125`, pinned by digest. Runs `config/host.sh serve` as `3135:3135` and replaces the image's `copilot-server` entrypoint                                              |
| `copilot-host-init` | `docker.io/library/busybox:1.38.0` (existing fleet pin). Validates `EGRESS_IP` and `EGRESS_MAC`, then non-recursively sets owner `3135:3135` and mode `0700` on `./data/home` and `./data/workspace` |

The image's default user (UID `10001`) and entrypoint
(`/usr/local/bin/copilot-server`, an SDK TCP server on port `4321`) are both
overridden. The base is Debian 13 (trixie).

### Startup and Readiness

```mermaid
flowchart TD
    Init["copilot-host-init: validate EGRESS_IP/EGRESS_MAC"] -->|"exit 0"| Own["chmod 0700, chown 3135:3135 on ./data/home, ./data/workspace"]
    Own --> Serve["copilot-host: host.sh serve"]
    Serve -->|"no bootstrap marker"| Stop["exit 78, no login request"]
    Serve -->|"marker present"| Start["copilot --host-environment truenas-copilot"]
    Start -->|"host.start returns an ID"| Ready["Environment ID line: healthy"]
```

`host.sh` has two modes:

| Mode                        | Behavior                                                                                                                                                                                                                    |
| --------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `serve` (Compose default)   | Clears `/tmp/copilot-host.startup`. Exits `78` if `~/.copilot-host-bootstrapped` is missing or empty and never requests a login. Otherwise runs the host command with stdin from `/dev/null` and stdout to the startup file |
| `bootstrap` (owner one-off) | Refuses without a TTY (exit `1`). Removes the marker, runs `copilot login --device-code`, then an interactive `copilot` warm-up. Writes the marker only after both succeed                                                  |

Any other argument prints usage and exits `64`.

The health check greps `/tmp/copilot-host.startup` for
`^Environment ID: [^[:space:]]`. The CLI prints that line only after
`host.start` returned an environment ID; otherwise it fails with
"Environment host did not return an environment ID." The bootstrap marker is
a local record that the owner bootstrap ran. It is **not** a registration
receipt, and readiness never relies on it.

Compose declares `deploy.restart_policy` with `condition: on-failure`,
`max_attempts: 3` and `window: 120s`, so an unbootstrapped or
unauthenticated start is not retried indefinitely.

<!-- dprint-ignore -->
!!! note "The upstream guide shows a stale flag"
    GitHub's
    [custom environment guide](https://docs.github.com/en/copilot/how-tos/copilot-on-github/customize-copilot/customize-cloud-agent/create-a-custom-environment)
    still uses `--environment-host`. CLI `1.0.125` rejects it with
    "error: --environment-host was renamed to --host-environment."
    Recheck the flag names on every image update.

### Hardening and Identity

- **Identity:** `svc-app-copilot-host`, UID/GID `3135`, no shared groups,
    `admin_group_member=false`. See
    [App Service Accounts](../INFRASTRUCTURE.md#app-service-accounts).
- **Host container:** read-only root, `/tmp` tmpfs (`256m`, `nosuid`,
    `nodev`), `cap_drop: ALL`, `no-new-privileges`, `init: true`,
    `mem_limit: ${MEM_LIMIT:-2g}`, `pids_limit: 100`.
- **Host environment:** only the shared `tz.env` plus `HOME=/home/copilot`,
    `TMPDIR=/tmp` and `COPILOT_AUTO_UPDATE=false`. The app `.env` is not loaded
    into the host container.
- **Init container:** `network_mode: none`, read-only root, `no-new-privileges`,
    only `CHOWN` and `FOWNER`, `64m`, 100 PIDs. It never touches `./config`.
- **Not present:** published ports, Traefik labels, Docker socket, host shares
    and bridge networks.

### Volumes

| Host path          | Container path      | Mode       | Purpose                                                               |
| ------------------ | ------------------- | ---------- | --------------------------------------------------------------------- |
| `./config`         | `/opt/copilot-host` | Read-only  | Tracked `host.sh` entrypoint                                          |
| `./data/home`      | `/home/copilot`     | Read-write | CLI login, config, settings, logs, package cache and bootstrap marker |
| `./data/workspace` | `/workspace`        | Read-write | Session working directory                                             |

## Network Placement and Isolation

The container sits on the **VPN VLAN**: the isolated VLAN 70 internet-egress
path previously used by the [retired arr stack](../RETIRED-SERVICES.md#arr-stack-retirement).
The path is reused, not reinvented:

- `services/_bootstrap/compose.yaml` still creates the shared `arr-egress`
    macvlan network. Its parent interface, subnet and gateway come from the
    `_bootstrap` SOPS variables `EGRESS_PARENT_INTERFACE`, `EGRESS_SUBNET` and
    `EGRESS_GATEWAY`.
- On each full deployment, `arr-egress-init` compares the container's
    `api4.ipify.org` egress IP with the home DDNS IP and fails if they match.
- `copilot-host` attaches **only** to `arr-egress` (`external: true`) with a
    static `ipv4_address: ${EGRESS_IP}` and `mac_address: ${EGRESS_MAC}`.
    This is the pattern the retired arr apps used (for example
    `git show cf94138f^:services/sonarr/compose.yaml`).
- Its default route is the VLAN 70 egress gateway. It has no bridge network,
    so it shares no network with other containers or Traefik.

```mermaid
flowchart LR
    Host[copilot-host] -->|arr-egress macvlan| GW[VLAN 70 egress gateway]
    GW --> FW{VLAN 70 firewall}
    FW -->|"allow DNS, HTTPS"| GitHub[GitHub and internet]
    FW -.->|"must deny"| LAN[LAN, management, other VLANs]
    Host -.-x|"macvlan: no child to parent traffic"| NAS[svlnas via VLAN 70 parent]
```

| Boundary                                                                            | Enforced by                                                                                                       | Status                                 |
| ----------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- | -------------------------------------- |
| svlnas through the VLAN 70 parent interface                                         | Linux macvlan bridge mode does not deliver child to parent traffic; no host-side macvlan shim exists in this repo | Repository                             |
| Other containers and Traefik                                                        | No bridge network, no Traefik labels                                                                              | Repository                             |
| Inbound connections through the host                                                | No published ports                                                                                                | Repository                             |
| LAN and management addresses (svlnas LAN IP, TrueNAS UI, SSH, SMB/NFS, other VLANs) | VLAN 70 router/firewall inter-VLAN rules                                                                          | Not verifiable from the repo; required |
| Outbound internet                                                                   | VLAN 70 firewall: allow DNS and HTTPS to the internet (GitHub)                                                    | Not verified                           |
| DNS                                                                                 | Docker's embedded resolver forwards to svlnas's upstream resolvers from the container namespace                   | Not verified for this container        |

<!-- dprint-ignore -->
!!! warning "Firewall rules are a prerequisite"
    Traffic to LAN and management addresses leaves through the VLAN 70
    gateway and is blocked only if inter-VLAN firewall rules deny it. Issue
    #1212 requires outbound restriction: allow DNS and HTTPS to the internet
    (GitHub), deny RFC1918, LAN and management destinations. `arr-egress-init`
    proves that the public egress IP differs from home; it does not prove
    that LAN is blocked.

If svlnas uses a LAN resolver, DNS works only when the firewall allows that
flow from VLAN 70. This has not been verified for this container.
`arr-egress-init`'s successful `nslookup` on full deployments is indirect
evidence that the network has working DNS.

**Naming trade-off:** the shared network keeps its historical `arr-` name
although its consumer is no longer an arr app. Renaming it would touch
`_bootstrap`, its SOPS configuration and the RETIRED-SERVICES and
ARCHITECTURE references, so it is intentionally out of scope here. A rename
can be a separate change.

### Address Allocation

The subnet and all existing VLAN 70 addresses are SOPS-encrypted and were not
readable when this app was added, so no address is preselected. The owner
picks both values:

- `EGRESS_IP`: inside `EGRESS_SUBNET`, outside the router's DHCP pool, not
    `EGRESS_INIT_IP` (in `services/_bootstrap/secret.sops.env`) and not any
    retired arr `EGRESS_IP`. The retired values for Bazarr, Lidarr, Prowlarr,
    qBittorrent, Radarr, SABnzbd, Sonarr and Spottarr are in their
    `secret.sops.env` at commit `cf94138f^`; keep them reserved, like the
    [retired UIDs](../INFRASTRUCTURE.md#retained-arr-account-reservations).
- `EGRESS_MAC`: a unique, lowercase, locally administered unicast MAC
    (`02:xx:xx:xx:xx:xx`), not used by `arr-egress-init` or a retired arr app.

`copilot-host-init` fails closed when either value is empty, `CHANGE_ME`,
malformed or an uppercase MAC, so Docker never picks a dynamic VLAN 70
address that could collide with another device. Never write the chosen
values into documentation.

## Secrets

| Variable     | Classification                                    | Handling                                                                                |
| ------------ | ------------------------------------------------- | --------------------------------------------------------------------------------------- |
| `EGRESS_IP`  | User-supplied network configuration, kept in SOPS | Empty placeholder. Owner fills it; used for Compose interpolation and validated by init |
| `EGRESS_MAC` | User-supplied network configuration, kept in SOPS | Empty placeholder. Owner fills it; used for Compose interpolation and validated by init |

There are no generated secrets. The GitHub credential is not in SOPS: the
owner bootstrap stores it under `./data/home` (see
[Persistent State and Backup](#persistent-state-and-backup)).

Fill both values with the documented SOPS workflow (`Open-SopsEncryptedFile`
or `sops edit`; see [Safe human review](../CONTRIBUTING.md#safe-human-review)
and the [sops-secrets skill](https://github.com/DevSecNinja/truenas-apps/blob/main/.github/skills/sops-secrets/SKILL.md)),
then validate:

```sh
bash scripts/validate-sops-secrets.sh services/copilot-host/secret.sops.env EGRESS_IP EGRESS_MAC
```

## Persistent State and Backup

| Host path          | Container path  | Classification and contents                                                                                                                                                                                      |
| ------------------ | --------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `./data/home`      | `/home/copilot` | **Critical mutable file state**: GitHub login, `~/.copilot/config.json`, `settings.json`, logs and the bootstrap marker. **Regeneratable cache**: about 363 MB unpacked into `~/.cache/copilot/pkg` on first run |
| `./data/workspace` | `/workspace`    | Agent-written working files from sessions                                                                                                                                                                        |

There is no database, no database backup sidecar and no portable
application-consistent export. The dataset `vm-pool/apps/services/copilot-host`
relies on the vm-pool snapshot, replication and off-site layers. Stop the
Custom App before a manual capture or restore.

<!-- dprint-ignore -->
!!! warning "Treat `./data/home` as a credential"
    Per `copilot login --help`, without a system credential store Copilot asks
    before storing the token in a plain-text config file under `~/.copilot/`.
    Treat `./data/home`, its snapshots, replicas and backups as credentials.
    Keep the dataset private: no SMB/NFS share and no broad ACLs. Never share
    raw auth logs.

## Gated Rollout

<!-- dprint-ignore -->
!!! danger "Do not start without image clearance and owner approval"
    These steps apply only after the image gate is cleared and the owner
    approves activation. They are not deploy-now instructions.

Run the svlnas commands with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced.

1. **Clear the image gate.** Obtain an upstream rebuild (or an explicit
    approved exception), rescan the exact artifact, and repeat the host-flag
    and readiness checks from the
    [runtime verification](#runtime-verification-2026-12-12) on that exact
    version.
2. **Owner preparation.**
    - Fill `EGRESS_IP` and `EGRESS_MAC` through SOPS (see [Secrets](#secrets)).
    - Confirm the VLAN 70 firewall denies LAN and management destinations and
        allows DNS and HTTPS out.
    - Confirm UID and GID `3135` are free on svlnas.
    - Confirm the dataset stays private (no SMB/NFS share, no broad ACLs) and
        its backups are private.
3. Pull the changes and decrypt the app's SOPS file:

    ```sh
    dccd-app copilot-host
    ```

    The first run reports that the TrueNAS app config directory is missing and
    skips deployment. This is expected.
4. Provision the registry-declared account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh copilot-host
    ```

5. **Owner bootstrap.** Run this one-off against the same project, service and
    mounts TrueNAS will use. `compose run` also runs `copilot-host-init` first
    because of `depends_on`.

    ```sh
    cd /mnt/vm-pool/apps/services/copilot-host
    sudo docker compose -p ix-copilot-host -f compose.yaml run --rm copilot-host bootstrap
    ```

    Approve the GitHub device login in your own browser, wait for the account
    settings to load, then type `/exit`. Never run this while the Custom App is
    running: both would use the same static IP and MAC.
6. In the TrueNAS UI, create a Custom App named `copilot-host`:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/copilot-host/compose.yaml
    services: {}
    ```

7. Run the canonical final deployment:

    ```sh
    dccd-all
    ```

8. Complete the [first-run verification](#first-run-verification).

### First-Run Verification

1. Confirm registration:

    ```sh
    sudo docker exec copilot-host cat /tmp/copilot-host.startup
    ```

    The output must contain an `Environment ID:` line.
2. On svlnas, create a nonce:

    ```sh
    sudo docker exec copilot-host sh -ec 'umask 077; cat /proc/sys/kernel/random/uuid > /workspace/.host-proof; cat /workspace/.host-proof'
    ```

3. In the Copilot app, signed in with the same account, open
    **Environments**, select `truenas-copilot` and start a **new** session in
    `/workspace`. Without giving it the nonce, ask it to run
    `id -u; pwd; cat /workspace/.host-proof`. Expect UID `3135` and the exact
    nonce.
4. Remove the nonce:

    ```sh
    sudo docker exec copilot-host rm /workspace/.host-proof
    ```

5. From inside the container, verify that LAN is blocked: a session cannot
    reach the svlnas LAN IP or the TrueNAS UI. The image has no `curl`; use
    the available `timeout`, `bash` or `openssl` for connection tests.
6. Redeploy and repeat the nonce proof without logging in again.

### Reauthentication

Stop the Custom App, rerun the [owner bootstrap](#gated-rollout) one-off
(step 5) against the existing `./data/home`, then redeploy.

### Restore

- Stop the Custom App before capture or restore.
- Preserve ownership (`3135:3135`) and modes.
- Never run two restored copies with the same identity (GitHub login, static
    IP and MAC).
- Treat snapshots and replication of this dataset as credentials.

## Upgrade Notes

- Renovate opens every `ghcr.io/github/copilot-cli` update as its own PR with
    `automerge: false` and the `merge: manual` label. Docker versioning treats
    `-N` prerelease suffixes as a different compatibility, so only stable tags
    such as `1.0.126` are proposed.
- `ghcr.io` provides no release timestamps, so the shared Docker-gated
    `pr-cooldown` check applies (see
    [Enforcing the soak without a trusted timestamp](../CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp)).
    With near-daily CLI releases, a PR may keep restarting its cooldown.
- For every update, scan the exact artifact, recheck the host flags and the
    readiness line, and record the result in the
    [image adoption review](#image-adoption-review-2026-12-12).
- The weekly CI image scan fails only on fixable CRITICAL findings. A passing
    CI run is not adoption clearance.
- `COPILOT_AUTO_UPDATE=false` keeps the CLI at the pinned image version.
- Possible follow-up (not done): add the image to
    `DevSecNinja/image-release-ledger` (first-seen datasource).

## Image Adoption Review 2026-12-12

Decision: **hold**. Known fixable HIGH findings block activation under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance)
unless an explicit, narrow, reviewed exception is approved. None is.
Prefer an upstream rebuild, then rescan.

| Artifact              | Exact reference                                                                                              | Platform evidence                                                                                                                                                                                                     | Maintenance / confidence | Decision                           |
| --------------------- | ------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ | ---------------------------------- |
| Copilot CLI `1.0.125` | `ghcr.io/github/copilot-cli` index `sha256:86952952c43e7971d3be7af9fae1356b50b6bb506b740af2737e53704274145f` | amd64 `sha256:fa8d2a6fdb095abe4500ec2de054e45f4a18c9729cbf2d4798ce5b52b047a089`; arm64 `sha256:737933d98da549e5e8e2913fa13c665bc6a14466b8a6445d1cb9cb9fa61559e3`; revision `ec33a3025ed18084949a1efb16dd63517bec88be` | Partial / medium         | Blocked: fixable HIGH              |
| BusyBox `1.38.0` init | `docker.io/library/busybox` `sha256:fd8d9aa63ba2f0982b5304e1ee8d3b90a210bc1ffb5314d980eb6962f1a9715d`        | Existing fleet pin; the scanner does not recognize an OS package target                                                                                                                                               | Unknown / low            | Reused fleet pin; coverage unknown |

### Copilot CLI Scan

Trivy `0.76.0`, scanned **2026-12-12** by digest, `linux/amd64`,
vulnerability scanner. It inventoried 80 Debian 13.8 packages and reported
207 findings:

| Severity | Findings         |
| -------- | ---------------- |
| CRITICAL | 0                |
| HIGH     | 49 across 13 IDs |
| MEDIUM   | 69               |
| LOW      | 73               |
| UNKNOWN  | 16               |

| Fixable HIGH    | Package             | Installed         | Fixed                  |
| --------------- | ------------------- | ----------------- | ---------------------- |
| CVE-2026-124851 | `libzstd1`          | `1.5.7+dfsg-1`    | `1.5.7+dfsg-1+deb13u1` |
| CVE-2026-136270 | `libc6`, `libc-bin` | `2.41-12+deb13u5` | `2.41-12+deb13u6`      |

The other 11 HIGH IDs are unfixed upstream (`affected` or `fix_deferred`).
Trivy detected no language targets: the bundled CLI runtime (a
single-executable Node 24 bundle) is **not covered** by this scan.

### Maintenance Evidence

| Evidence                                                                | Date           | Link                                                                                                    |
| ----------------------------------------------------------------------- | -------------- | ------------------------------------------------------------------------------------------------------- |
| Canonical image, mutable tags, pin by digest, provenance attestation    | Current `main` | [container/README.md](https://github.com/github/copilot-cli/blob/main/container/README.md)              |
| Dependabot bumps the digest-pinned `debian:trixie-slim` base (PR #5680) | 2026-12-04     | [commit cacfc26](https://github.com/github/copilot-cli/commit/cacfc26a2e3196a4ac29c713859a020c8b9de518) |
| `v1.0.125` release still ships the vulnerable glibc and zstd            | 2026-12-11     | [release v1.0.125](https://github.com/github/copilot-cli/releases/tag/v1.0.125)                         |

Upstream publishes an image for every CLI release with a build provenance
attestation, verifiable with:

```sh
gh attestation verify oci://ghcr.io/github/copilot-cli:1.0.125 --repo github/copilot-cli
```

The Dockerfile does not run `apt-get upgrade`, so Debian fixes reach the image
only when the base digest is bumped and a release is rebuilt. This supports
**partial** maintenance with **medium** confidence.

On 2026-12-12, `gh attestation verify` succeeded for the pinned index digest:
signer workflow `publish-container.yml@refs/tags/v1.0.125`, source ref
`refs/tags/v1.0.125`, run
[48838591443](https://github.com/github/copilot-cli/actions/runs/48838591443).
The Trivy vulnerability database was updated at 2026-12-12 13:08 UTC.

Gaps: the Node runtime bundle is not scanned, the arm64 manifest was not
scanned (svlnas is amd64), and BusyBox coverage is unknown.

### Runtime Verification 2026-12-12

Podman, `linux/amd64`, `--network none`, read-only root, UID `3135`, against
the pinned `1.0.125` image. No login or registration took place.

| Check                                                                                                  | Result                                                                                                                           |
| ------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------- |
| `copilot --environment-host t`                                                                         | "error: --environment-host was renamed to --host-environment."                                                                   |
| `copilot --host-environment truenas-copilot --host-directory /workspace --host-allow-session-creation` | Accepted by the parser. Without a login, exit `1` within about 4 s: "Request host.start failed with message: Not authenticated." |
| Readiness line                                                                                         | The CLI bundle prints `Environment ID: <id>` only after `host.start` returned an ID                                              |
| `host.sh serve` without the marker                                                                     | Exit `78` immediately, no login request; stale readiness output cleared                                                          |
| `host.sh bootstrap` without a TTY                                                                      | Exit `1`                                                                                                                         |
| First run                                                                                              | About 363 MB unpacked into `~/.cache/copilot/pkg`; CLI writes `~/.copilot/{config.json,settings.json,logs}`                      |
| Init validation (BusyBox)                                                                              | Empty, `CHANGE_ME`, uppercase MAC and trailing-garbage inputs exit `1`; valid input yields `3135:3135` `0700`                    |

Not verified: a real login and registration, deployment on svlnas, the
VLAN 70 firewall and DNS behavior, and the arm64 image.
