# Copilot Environment Host

`copilot-host` runs the GitHub Copilot CLI on `svlnas` as a custom
environment host, using a minimal [image built in this repository](#image).
New sessions in the Copilot app can select it from the **Environments** list
as `truenas-copilot` and run in the container's `/workspace`.

<!-- dprint-ignore -->
!!! warning "Candidate: activation blocked"
    Activation is blocked on:

    - A Compose pin of the first published, attested repo-built image. Only
        `main` can publish it, so Compose still pins the official
        `ghcr.io/github/copilot-cli` image until a follow-up PR after
        [PR #1238](https://github.com/DevSecNinja/truenas-apps/pull/1238)
        merges (see [Pinning and Verifying a Digest](#pinning-and-verifying-a-digest)).
    - The owner-chosen VLAN 70 `EGRESS_IP` and `EGRESS_MAC`
        (see [Address Allocation](#address-allocation)).
    - VLAN 70 firewall rules that deny LAN and management destinations
        (see [Network Placement and Isolation](#network-placement-and-isolation)).

    Do not provision the dataset, sign in or create the Custom App before the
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

Runtime contents of the repo-built [image](#image):

| Component                                          | In image | Reason                                                                                                       |
| -------------------------------------------------- | -------- | ------------------------------------------------------------------------------------------------------------ |
| `copilot` standalone binary                        | Yes      | The CLI. Node 24 and ripgrep are bundled inside it                                                           |
| `bash`                                             | Yes      | Agent shell commands and hooks use the first `bash` found (`COPILOT_BASH_PATH`); the CLI also runs `bash -l` |
| BusyBox                                            | Yes      | `sh` and core utilities. The `su`, `login` and `passwd` applet links are removed                             |
| `git`                                              | Yes      | Repository state. Its libcurl, TLS and auth libraries are most of the 44 packages                            |
| glibc, `libstdc++`, `libgcc`, CA bundle            | Yes      | Linked by the CLI binary; TLS trust                                                                          |
| `gh`                                               | No       | Optional probe only; the CLI has built-in GitHub integration. Add it only if a workload needs it             |
| `node`/`npm`, ripgrep                              | No       | Already bundled in the CLI binary                                                                            |
| `apk`, `apt`, `dpkg`                               | No       | `apk` runs only in the build stage                                                                           |
| `curl`, `jq`, `python3`, `perl`, compilers, `make` | No       | Not needed by the CLI                                                                                        |
| Docker, SOPS, age                                  | No       | Out of scope for the host                                                                                    |

Do not mount host binaries, credentials or the Docker socket to compensate
for missing tools.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/copilot-host/compose.yaml)
- [config/host.sh](https://github.com/DevSecNinja/truenas-apps/blob/main/services/copilot-host/config/host.sh)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/copilot-host/secret.sops.env)
- [image/Dockerfile](https://github.com/DevSecNinja/truenas-apps/blob/main/services/copilot-host/image/Dockerfile)
- [.github/workflows/copilot-host-image.yml](https://github.com/DevSecNinja/truenas-apps/blob/main/.github/workflows/copilot-host-image.yml)
- [tests/copilot-host/image-smoke.sh](https://github.com/DevSecNinja/truenas-apps/blob/main/tests/copilot-host/image-smoke.sh) (image smoke test; no login or registration)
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
| `copilot-host`      | Compose pins `ghcr.io/github/copilot-cli:1.0.125` by digest until the [repo-built image](#image) is pinned. Runs `config/host.sh serve` as `3135:3135`, replacing the image entrypoint               |
| `copilot-host-init` | `docker.io/library/busybox:1.38.0` (existing fleet pin). Validates `EGRESS_IP` and `EGRESS_MAC`, then non-recursively sets owner `3135:3135` and mode `0700` on `./data/home` and `./data/workspace` |

Compose sets the user and entrypoint for either image. On the official image
this overrides UID `10001` and the `/usr/local/bin/copilot-server` entrypoint
(an SDK TCP server on port `4321`) on a Debian 13 base. The repo-built image
already defaults to `3135:3135`, has `copilot` as its entrypoint and contains
no `copilot-server`. BusyBox provides the `/bin/sh` that runs `host.sh`.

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

## Image

[`image/Dockerfile`](https://github.com/DevSecNinja/truenas-apps/blob/main/services/copilot-host/image/Dockerfile)
builds a minimal, non-root image for the host, published as
`ghcr.io/devsecninja/truenas-apps/copilot-host`. The goal is the smallest
image an agent host can run on.

### Build Stages

| Stage     | Base                                                     | Result                                                   |
| --------- | -------------------------------------------------------- | -------------------------------------------------------- |
| `cli`     | `ghcr.io/github/copilot-cli:1.0.125`, pinned by digest   | Source of the `copilot` binary and its `LICENSE.md` only |
| `rootfs`  | `cgr.dev/chainguard/wolfi-base:latest`, pinned by digest | Build only. Installs the package set into `/rootfs`      |
| (runtime) | `scratch`                                                | `/rootfs`, `/usr/local/bin/copilot` and the CLI license  |

The `rootfs` stage:

- Runs `apk add --no-scripts --initdb --root /rootfs` for exactly
    `wolfi-baselayout`, `glibc`, `ld-linux`, `libgcc`, `libstdc++`,
    `ca-certificates-bundle`, `busybox`, `bash` and `git` (44 packages after
    dependency resolution).
- Removes the apk keys and cache. `apk` itself never reaches the runtime.
- Creates BusyBox applet links only where no real binary exists, then removes
    the `su`, `login` and `passwd` links.
- Adds user and group `copilot` (`3135:3135`, home `/home/copilot`), creates
    `/home/copilot` and `/workspace` (mode `0700`, owner `3135`) and `/tmp`
    (mode `1777`).

The runtime sets `USER 3135:3135`, `HOME=/home/copilot`,
`COPILOT_AUTO_UPDATE=false`,
`SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt`, `WORKDIR /workspace`,
`ENTRYPOINT copilot` and `CMD --version`. Compose replaces the entrypoint
with `host.sh`.

### CLI Source

Evidence checked 2026-12-12:

| Option                                     | Provenance                                                                 | Result                                                            |
| ------------------------------------------ | -------------------------------------------------------------------------- | ----------------------------------------------------------------- |
| Official image (chosen)                    | Verified build-provenance attestation (`publish-container.yml`)            | Strongest available; Renovate already tracks its tag and digest   |
| Release tarball `copilot-linux-x64.tar.gz` | `SHA256SUMS` only; no attestation (API returns 404); release not immutable | Same binary, weaker provenance                                    |
| npm `@github/copilot@1.0.125`              | Registry signatures, no npm provenance attestation                         | Same binary plus a Node loader (`npm-loader.js`) and npm metadata |

- The official
    [container README](https://github.com/github/copilot-cli/blob/main/container/README.md)
    and Dockerfile install the release's checksum-verified standalone binary.
    It is a single executable with Node 24 bundled, so no Node runtime is
    needed. Ripgrep is bundled too.
- The `copilot` binary in the `1.0.125` image is byte-identical (same
    SHA-256) to the one in the
    [`v1.0.125`](https://github.com/github/copilot-cli/releases/tag/v1.0.125)
    `copilot-linux-x64.tar.gz` asset.
- CI verifies the source image's attestation (signer workflow
    `github/copilot-cli/.github/workflows/publish-container.yml`) before
    every build. One Renovate-managed reference controls the CLI version.

### Base Image

The CLI binary links glibc, `libstdc++` and `libgcc_s`, so the base must be
glibc, not musl.

| Candidate                    | Assessment                                                                                       |
| ---------------------------- | ------------------------------------------------------------------------------------------------ |
| Wolfi `wolfi-base` (chosen)  | glibc; public packages and Apache-2.0 tooling; Trivy scans it natively; packages rebuilt quickly |
| Docker Hardened Images (DHI) | Pulls need authenticated Docker Hub access (`dhi.io` returned 401 anonymously); not scanned      |
| DHI Node base                | Adds a Node runtime the bundled CLI does not need                                                |
| DHI or official Debian base  | Debian's package set and update cadence; the official image's fixable findings sit in that layer |

Chainguard's free tier offers only the `latest` tag of `wolfi-base`, so the
Dockerfile pins it by digest and Renovate tracks digest changes. Confidence
in the base choice is **medium**: no DHI base was scanned.

### Package Policy

- Wolfi packages resolve to the newest versions at build time, deliberately,
    so rebuilds pick up fixes.
- The deployable unit is the published image digest. The BuildKit SBOM and
    the apk database in the image record the exact package versions.
- There are no per-package pins: Renovate has no Wolfi package datasource.

<!-- dprint-ignore -->
??? note "Wolfi packages in the 2026-12-12 build (44)"
    `bash`, `busybox`, `ca-certificates-bundle`, `cyrus-sasl-heimdal-libs`,
    `gdbm`, `git`, `glibc-2.44`, `glibc-2.44-iconv-common`,
    `glibc-2.44-locale-posix`, `heimdal-libs`, `keyutils-libs`, `krb5-conf`,
    `krb5-libs`, `ld-linux-2.44`, `libbrotlicommon1`, `libbrotlidec1`,
    `libbrotlienc1`, `libcom_err`, `libcrypt1-2.44`, `libcurl-openssl4`,
    `libexpat1`, `libgcc`, `libidn2`, `libldap-2.7`, `libnghttp2-14`,
    `libpcre2-8-0`, `libpsl`, `libstdc++`, `libunistring`, `libverto`,
    `libxcrypt`, `lmdb`, `ncurses`, `ncurses-terminfo-base`, `nghttp3`,
    `ngtcp2`, `openssl-4.0-libcrypto`, `openssl-4.0-libssl`,
    `openssl-provider-legacy-allowed`, `readline`, `sqlite-libs`,
    `wolfi-baselayout`, `wolfi-openssl-cbom`, `zlib`.

### Verification

[`tests/copilot-host/image-smoke.sh`](https://github.com/DevSecNinja/truenas-apps/blob/main/tests/copilot-host/image-smoke.sh)
runs an image as `3135:3135` with a read-only root, no capabilities and no
network. It uses Docker by default; set `CONTAINER_RUNTIME=podman` for
Podman. No login or registration takes place. It checks:

- `copilot --version` reports the expected CLI version.
- `--environment-host` is rejected as renamed.
- `host.sh serve` with a marker but no login fails with "Not authenticated",
    so the host flags parse.
- `host.sh serve` without the bootstrap marker exits non-zero.
- The identity is `3135:3135`, the root filesystem is not writable, and no
    package manager, `gh`, Node, npm, Python, Perl, compiler or `make` exists.
- `bash -l` works, and `git init`, `commit` and `clone` work.

Set `IMAGE` to the image reference to test, then run from the repository root:

```sh
bash tests/copilot-host/image-smoke.sh "${IMAGE}" 1.0.125
```

### CI and Publication

[`copilot-host-image.yml`](https://github.com/DevSecNinja/truenas-apps/blob/main/.github/workflows/copilot-host-image.yml)
follows the [Open Archiver](open-archiver.md) image pattern, plus a Trivy gate
and signed provenance.

- **`image` job:** runs on PRs and pushes that touch the image, config, tests
    or workflow (PRs also on `compose.yaml`), weekly on Monday 05:17 UTC and
    on manual dispatch. It verifies the CLI source attestation, builds
    `linux/amd64`, runs `image-smoke.sh` and fails on fixable HIGH or
    CRITICAL findings (Trivy `--ignore-unfixed`, repository
    `.trivyignore.yaml`).
- **`publish` job:** runs only on pushes and manual dispatch on `main`. It
    pushes `ghcr.io/devsecninja/truenas-apps/copilot-host:<commit sha>` with
    BuildKit provenance (`mode=max`) and SBOM, runs the same Trivy gate and
    smoke test against the pushed digest, then signs build provenance with
    `actions/attest` (pushed to the registry) and writes the reference to pin
    in the job summary.

BuildKit's provenance and SBOM are unsigned; the `actions/attest` attestation
proves that this workflow built the digest. The `publish` job rebuilds the
image and Wolfi packages resolve at build time, so it gates the exact pushed
digest again: a digest that fails the scan or smoke test is never attested.
Publication never changes the Compose pin.

### Pinning and Verifying a Digest

The first repo-built digest can only be published after
[PR #1238](https://github.com/DevSecNinja/truenas-apps/pull/1238) merges:
`workflow_dispatch` also requires the workflow on the default branch. Open
Archiver used the same bootstrap path. For each digest to pin:

1. Copy the reference from the `publish` job summary and set `DIGEST` to its
    `sha256:` part.
2. Verify the signed build provenance:

    ```sh
    gh attestation verify "oci://ghcr.io/devsecninja/truenas-apps/copilot-host@${DIGEST}" \
        --repo DevSecNinja/truenas-apps \
        --signer-workflow DevSecNinja/truenas-apps/.github/workflows/copilot-host-image.yml
    ```

3. Scan the exact digest for fixable HIGH and CRITICAL findings and run the
    [smoke test](#verification) against it.
4. In a reviewed PR, set the `copilot-host` `image:` in `compose.yaml` to
    `ghcr.io/devsecninja/truenas-apps/copilot-host:<sha>@sha256:<digest>`.

### Rebuild Cadence

| Trigger                              | Effect                                                               |
| ------------------------------------ | -------------------------------------------------------------------- |
| New `ghcr.io/github/copilot-cli` tag | Manual-review Renovate PR; after merge, a new candidate is published |
| New `wolfi-base` digest              | Renovate PR auto-merged after CI; a new candidate is published       |
| Weekly schedule (Monday 05:17 UTC)   | Build, smoke test and Trivy gate only; nothing is published          |
| Manual dispatch on `main`            | Rebuild and publish a new candidate                                  |

Every candidate still needs the [pinning steps](#pinning-and-verifying-a-digest)
before it is deployed. See [Upgrade Notes](#upgrade-notes) for the Renovate
rules.

### Upstream Remediation Exception

The repository owns the image layer for `copilot-host`: base selection,
package set and rebuild cadence. This is a deliberate exception to
[remediation belongs upstream](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership).
It still patches or forks no dependency. The CLI binary is upstream's
unmodified, attested artifact, and the OS packages come unmodified from
Wolfi.

- **Reason:** the official image's Debian base carried fixable HIGH findings
    and extra tooling. The owner chose to own a minimal composition.
- **Cost:** the repository must keep the base digest, the CLI version and the
    weekly scans current.
- **Exit:** revisit if upstream ships an equally minimal, clean image.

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
    These steps apply only after the repo-built image is pinned in Compose and
    verified, and the owner approves activation. They are not deploy-now
    instructions.

Run the svlnas commands with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced.

**Step 0: pin the repo-built image.** After
[PR #1238](https://github.com/DevSecNinja/truenas-apps/pull/1238) merges, the
`publish` job produces the first attested digest. A follow-up PR pins
`ghcr.io/devsecninja/truenas-apps/copilot-host:<sha>@sha256:<digest>` in
Compose after its attestation is verified (see
[Pinning and Verifying a Digest](#pinning-and-verifying-a-digest)). Until
that pin lands, Compose still references the official image and activation
stays blocked.

1. **Clear the image gate.** Rescan the exact pinned digest (no fixable HIGH
    or CRITICAL findings), run the [smoke test](#verification) against it,
    confirm the health check's `grep -E` runs in it, and repeat the host-flag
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
    reach the svlnas LAN IP or the TrueNAS UI. The repo-built image has no
    `curl` or `openssl` command; use `bash` `/dev/tcp` redirections for
    connection tests.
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

- Renovate opens every `ghcr.io/github/copilot-cli` update (the Dockerfile
    `cli` stage, and the Compose pin until the switch) as its own PR with
    `automerge: false` and the `merge: manual` label. Docker versioning treats
    `-N` prerelease suffixes as a different compatibility, so only stable tags
    such as `1.0.126` are proposed. The CLI ships near-daily; review usually
    batches to the newest stable release.
- `ghcr.io` provides no release timestamps, so the shared Docker-gated
    `pr-cooldown` check applies (see
    [Enforcing the soak without a trusted timestamp](../CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp)).
    With near-daily CLI releases, a PR may keep restarting its cooldown.
- Renovate auto-merges `cgr.dev/chainguard/wolfi-base` digest bumps in
    `image/Dockerfile` after CI (smoke test and Trivy gate) passes, with no
    cooldown because `cgr.dev` has no release timestamps. Merging only
    publishes a new candidate; deployment still needs a reviewed Compose pin.
- The weekly scheduled build and scan (Monday 05:17 UTC) catches new fixable
    findings in freshly resolved Wolfi packages between updates. A manual
    dispatch on `main` republishes.
- Before pinning any new digest, follow
    [Pinning and Verifying a Digest](#pinning-and-verifying-a-digest), recheck
    the host flags and the readiness line, and record the result in the
    [image adoption review](#image-adoption-review-2026-12-12).
- The image workflow fails on fixable HIGH or CRITICAL findings; the
    repository-wide weekly image scan fails only on fixable CRITICAL findings.
    Neither passing run is adoption clearance.
- `COPILOT_AUTO_UPDATE=false` (set in the image and in Compose) keeps the CLI
    at the built version.
- Possible follow-up (not done): add `ghcr.io/github/copilot-cli` to
    `DevSecNinja/image-release-ledger` (first-seen datasource).

## Image Adoption Review 2026-12-12

Decision: **switch** the runtime from the official image to the
[repo-built image](#image), and **hold** activation until its first published
digest is pinned in Compose, attestation-verified and rescanned. Only the
official image's `copilot` binary and license reach the runtime image, so its
Debian findings no longer apply to this candidate. No adoption-gate exception
under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance)
is requested or approved; the
[image-layer ownership exception](#upstream-remediation-exception) is separate.

| Artifact              | Exact reference                                                                                              | Platform evidence                                                                                                                                                                                                     | Maintenance / confidence | Decision                           |
| --------------------- | ------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ | ---------------------------------- |
| Copilot CLI `1.0.125` | `ghcr.io/github/copilot-cli` index `sha256:86952952c43e7971d3be7af9fae1356b50b6bb506b740af2737e53704274145f` | amd64 `sha256:fa8d2a6fdb095abe4500ec2de054e45f4a18c9729cbf2d4798ce5b52b047a089`; arm64 `sha256:737933d98da549e5e8e2913fa13c665bc6a14466b8a6445d1cb9cb9fa61559e3`; revision `ec33a3025ed18084949a1efb16dd63517bec88be` | Partial / medium         | CLI source stage only              |
| Wolfi base            | `cgr.dev/chainguard/wolfi-base` `sha256:bfabb3bc945076de490603cd5bd0592c5cc1ae32b5f98450816754a08bd0ab3b`    | Build stage only (`latest` tag); packages resolve at build time                                                                                                                                                       | Not flagged / medium     | Build-only base                    |
| Repo-built host       | `ghcr.io/devsecninja/truenas-apps/copilot-host`; no digest published yet                                     | `linux/amd64` only; signed build provenance on publish                                                                                                                                                                | Repo-owned               | Candidate: pin and rescan pending  |
| BusyBox `1.38.0` init | `docker.io/library/busybox` `sha256:fd8d9aa63ba2f0982b5304e1ee8d3b90a210bc1ffb5314d980eb6962f1a9715d`        | Existing fleet pin; the scanner does not recognize an OS package target                                                                                                                                               | Unknown / low            | Reused fleet pin; coverage unknown |

### Scan Comparison

Podman, `linux/amd64`, **2026-12-12**, Trivy vulnerability scanner with the
database updated at 2026-12-12 13:08 UTC. The official image was scanned by
digest with Trivy `0.76.0`; the repo-built image was a local build of this
Dockerfile.

| Image                                         | Size      | OS packages  | Trivy findings                               |
| --------------------------------------------- | --------- | ------------ | -------------------------------------------- |
| Official `ghcr.io/github/copilot-cli:1.0.125` | 326.8 MiB | 80 Debian 13 | 0 CRITICAL, 49 HIGH (13 IDs), 2 fixable HIGH |
| Repo-built `copilot-host` (Wolfi)             | 300.1 MiB | 44 Wolfi     | None of any severity                         |

The CLI binary (about 249 MB) dominates both sizes. Neither scan covers the
Node runtime bundled inside it: Trivy detected no language targets.

The official image reported 207 findings in total:

| Severity | Findings         |
| -------- | ---------------- |
| CRITICAL | 0                |
| HIGH     | 49 across 13 IDs |
| MEDIUM   | 69               |
| LOW      | 73               |
| UNKNOWN  | 16               |

Both fixable HIGH IDs are in Debian base OS packages. The other 11 HIGH IDs
are unfixed upstream (`affected` or `fix_deferred`).

### Maintenance Evidence

| Evidence                                                                | Date           | Link                                                                                                    |
| ----------------------------------------------------------------------- | -------------- | ------------------------------------------------------------------------------------------------------- |
| Canonical image, mutable tags, pin by digest, provenance attestation    | Current `main` | [container/README.md](https://github.com/github/copilot-cli/blob/main/container/README.md)              |
| Container installs the checksum-verified standalone release binary      | Current `main` | [container/README.md](https://github.com/github/copilot-cli/blob/main/container/README.md)              |
| Dependabot bumps the digest-pinned `debian:trixie-slim` base (PR #5680) | 2026-12-04     | [commit cacfc26](https://github.com/github/copilot-cli/commit/cacfc26a2e3196a4ac29c713859a020c8b9de518) |
| `v1.0.125` release image still ships both fixable HIGH findings         | 2026-12-11     | [release v1.0.125](https://github.com/github/copilot-cli/releases/tag/v1.0.125)                         |
| Release assets have `SHA256SUMS` but no attestation; not immutable      | 2026-12-12     | [release v1.0.125](https://github.com/github/copilot-cli/releases/tag/v1.0.125)                         |

Upstream publishes an image for every CLI release with a build provenance
attestation, verifiable with:

```sh
gh attestation verify oci://ghcr.io/github/copilot-cli:1.0.125 --repo github/copilot-cli \
    --signer-workflow github/copilot-cli/.github/workflows/publish-container.yml
```

The upstream Dockerfile does not run `apt-get upgrade`, so Debian fixes reach
the image only when the base digest is bumped and a release is rebuilt. This
supports **partial** maintenance with **medium** confidence for the official
image.

On 2026-12-12, `gh attestation verify` succeeded for the pinned index digest:
signer workflow `publish-container.yml@refs/tags/v1.0.125`, source ref
`refs/tags/v1.0.125`, run
[48838591443](https://github.com/github/copilot-cli/actions/runs/48838591443).
CI repeats this check before every repo-built image build.

Gaps:

- The Node runtime bundled in the CLI is not scanned in either image.
- No repo-built digest is published yet. The scan above covers a local build;
    the `publish` job gates the exact pushed digest again before attesting it.
- Wolfi has no formal maintenance flag here, and no DHI base was scanned.
- Only `linux/amd64` was scanned and built (svlnas is amd64).
- BusyBox init coverage is unknown.

### Runtime Verification 2026-12-12

Podman, `linux/amd64`, `--network none`, read-only root, UID `3135`. No login
or registration took place.

Official `1.0.125` image (the current Compose pin):

| Check                                                                                                  | Result                                                                                                                           |
| ------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------- |
| `copilot --environment-host t`                                                                         | "error: --environment-host was renamed to --host-environment."                                                                   |
| `copilot --host-environment truenas-copilot --host-directory /workspace --host-allow-session-creation` | Accepted by the parser. Without a login, exit `1` within about 4 s: "Request host.start failed with message: Not authenticated." |
| Readiness line                                                                                         | The CLI bundle prints `Environment ID: <id>` only after `host.start` returned an ID                                              |
| `host.sh serve` without the marker                                                                     | Exit `78` immediately, no login request; stale readiness output cleared                                                          |
| `host.sh bootstrap` without a TTY                                                                      | Exit `1`                                                                                                                         |
| First run                                                                                              | About 363 MB unpacked into `~/.cache/copilot/pkg`; CLI writes `~/.copilot/{config.json,settings.json,logs}`                      |
| Init validation (BusyBox)                                                                              | Empty, `CHANGE_ME`, uppercase MAC and trailing-garbage inputs exit `1`; valid input yields `3135:3135` `0700`                    |

Repo-built image (local build), also with no capabilities. The
[smoke test](#verification) automates most of these checks:

| Check                                               | Result                                                           |
| --------------------------------------------------- | ---------------------------------------------------------------- |
| `copilot --version`                                 | `1.0.125`                                                        |
| `copilot --environment-host`                        | Rejected as renamed                                              |
| `host.sh serve` with the marker, no login           | Host flags accepted; fails in about 1 s with "Not authenticated" |
| `host.sh serve` without the marker                  | Exit `78`                                                        |
| Shell                                               | `bash` arrays and `bash -l` work                                 |
| Git                                                 | `git init`, `commit` and `clone` work                            |
| Root filesystem                                     | Not writable                                                     |
| Package managers and extra runtimes                 | None present                                                     |
| With network: `git ls-remote` to a GitHub HTTPS URL | Succeeds through the CA bundle                                   |

Not verified: a real login and registration, deployment on svlnas, the
VLAN 70 firewall and DNS behavior, the health check's `grep -E` in the
repo-built image, any published repo-built digest, and arm64.
