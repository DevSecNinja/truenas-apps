# Hermes Agent

[Hermes Agent](https://github.com/NousResearch/hermes-agent) is a self-hosted
personal AI agent from Nous Research. It has a browser Webapp, persistent
memory and skills, scheduled jobs, and a terminal tool that runs commands
inside its own container.

**Status, 2026-12-14:** blocked candidate pending owner review
([#1343](https://github.com/DevSecNinja/truenas-apps/issues/1343)). The stack,
registry entry and DNS record are written, but the
[adoption review](#adoption-review) found known fixable HIGH and CRITICAL
findings in the Hermes and backup images, and no exception is approved. Do not
run the [rollout steps](#post-merge-rollout) until the owner clears the
adoption gate. Shared Traefik does not join `hermes-frontend` yet; that
attachment is [deferred to activation](#deferred-traefik-attachment). The provider, messaging and Pocket ID choices below are
provisional owner decisions recorded on 2026-12-14 while the owner was
unavailable; they may change before merge.

## Why

Hermes is added next to [OpenClaw](openclaw.md) as a second agent. It is not a
migration, and OpenClaw stays unchanged. The two stacks share no credentials,
Home Assistant access, storage, Traefik routes, Docker networks or messaging
bots. Hermes has its own Azure AI Foundry deployment and key, its own Pocket ID
client, its own service account and its own dataset.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/hermes/compose.yaml)
- [config/config.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/hermes/config/config.yaml)
- [config/squid/hermes.conf](https://github.com/DevSecNinja/truenas-apps/blob/main/services/hermes/config/squid/hermes.conf)
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/hermes/secret.sops.env)

Related changes outside the stack:

- `services/traefik/compose.yaml`: unchanged. The `hermes-frontend` attachment at the reserved address `172.30.100.78` is [deferred to activation](#deferred-traefik-attachment).
- `services/adguard/config/unbound/conf.d/a-records.conf`: `hermes.${DOMAINNAME}` A record to `${IP_SVLNAS}`.
- `truenas-apps.json`: registry key `hermes` (`svc-app-hermes`, account ID `3140`, `admin_group_member: false`).
- `renovate.json5`: Hermes image updates never automerge.
- `tests/hermes/compose.bats`: offline checks of the network, egress, identity, config and backup invariants. If Traefik joins `hermes-frontend`, the test requires `172.30.100.78` and an external network declaration.

## Access

<!-- dprint-ignore -->
!!! note "Not routed until activation"
    Shared Traefik does not join `hermes-frontend` in this change. Until the
    [deferred attachment](#deferred-traefik-attachment) lands, the Webapp has
    no browser access, Gatus cannot check it through Traefik, and Pocket ID
    sign-in cannot complete because the back-channel address `172.30.100.78`
    has nothing behind it. The table below describes the state after
    activation.

| URL                                                                     | Description                                                                                                                                              |
| ----------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `https://hermes.${DOMAINNAME}`                                          | Hermes Webapp. Traefik Forward Auth (`chain-auth@file`, Entra ID or Pocket ID chooser) is the outer gate; Hermes then requires its own Pocket ID sign-in |
| `http://172.30.100.6:8444/api/status` with `Host: hermes.${DOMAINNAME}` | Gatus health check on the internal `monitoring` entrypoint (`hermes-monitor`, `chain-no-auth@file`, exact path `/api/status` only)                       |

Users sign in twice: first at Forward Auth, then in Hermes through Pocket ID.
Forward Auth keeps the Webapp off the network for anyone without an Entra ID or
Pocket ID session. The Hermes sign-in creates the agent's owner session. This
matches the outer-gate policy proposed in open PR #1280 (Forward Auth as the
gate), and no exception entries are added for it.

- `hermes-rtr` disables Traefik access logs, because the OIDC callback carries
    `code` and `state` in its query string.
- WebSockets (`/api/ws`) pass through Traefik without extra configuration.
- No host ports are published.
- Only the Webapp on port `9120` is used. The deprecated Hermes dashboard on
    port `9119` is not enabled.
- Homepage lists the app in the **Productivity** group as **Hermes** with icon
    `sh-hermes-agent-light`. The default selfh.st `hermes-agent.svg` has no
    fill and renders black on the dark theme; the `-light` variant is white.

<!-- dprint-ignore -->
!!! warning "One owner, shell-level access"
    Hermes is single-owner. Upstream warns that every account its OIDC
    provider admits acts as that owner, with the same chats, memory and
    terminal. Restrict the Pocket ID client to a group that contains only the
    owner, and treat Webapp access like shell access to the container.

## Architecture

```mermaid
flowchart TD
    Init["hermes-init: validate secrets, prepare ./data and ./backups"] -->|completed successfully| App["hermes: gateway and Webapp"]
    Proxy["hermes-proxy: provider-only Squid"] -->|healthy| App
    App -->|healthy| Backup["hermes-db-backup: three SQLite jobs, then exit"]
```

### Services

| Container          | Image                                        | Runs as                                      | Role                                                                                    |
| ------------------ | -------------------------------------------- | -------------------------------------------- | --------------------------------------------------------------------------------------- |
| `hermes`           | `docker.io/nousresearch/hermes-agent:v1.0.4` | `3140:3140`                                  | Gateway and Webapp (`gateway run --no-supervise`)                                       |
| `hermes-db-backup` | `docker.io/nfrastack/db-backup:4.9.2`        | s6 supervisor as root; backup process `3140` | One-shot encrypted backup of three SQLite databases after `hermes` is healthy           |
| `hermes-init`      | `docker.io/library/busybox:1.38.0`           | Root, no network                             | Rejects unresolved secrets; assigns `./data/hermes` and `./backups/db-backup` to `3140` |
| `hermes-proxy`     | `docker.io/ubuntu/squid:7.2-26.04_edge`      | `65534:65534`                                | Egress proxy; HTTPS `CONNECT` to one provider host                                      |

All images are digest-pinned in Compose. No service has a Compose profile.

| Container          | Memory                      | PIDs | Notes                                                                               |
| ------------------ | --------------------------- | ---- | ----------------------------------------------------------------------------------- |
| `hermes`           | `${MEM_LIMIT:-2048m}`       | 100  | 256 MB `/tmp` tmpfs. The synthetic run held 44 to 46 PIDs and about 420 to 560 MiB  |
| `hermes-db-backup` | `${BACKUP_MEM_LIMIT:-512m}` | 100  | `read_only: false` because s6 rewrites system files, as in the other 4.9.2 sidecars |
| `hermes-init`      | `64m`                       | 50   | Keeps only `CHOWN`, `FOWNER` and `DAC_OVERRIDE`                                     |
| `hermes-proxy`     | `${PROXY_MEM_LIMIT:-256m}`  | 100  | Read-only root and `/tmp` tmpfs                                                     |

### Networks

| Network           | Internal | Members                                                            | Purpose                                                                                                          |
| ----------------- | -------- | ------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------- |
| `hermes-egress`   | No       | `hermes-proxy` only                                                | Outbound HTTPS to the provider host                                                                              |
| `hermes-frontend` | Yes      | `hermes`; Traefik at the reserved `172.30.100.78` after activation | Webapp routing and the Pocket ID back-channel. Fixed subnet `172.30.100.72/29`, dynamic range `172.30.100.72/30` |
| `hermes-outbound` | Yes      | `hermes`, `hermes-proxy`                                           | HTTP proxy traffic                                                                                               |

`hermes-init` and `hermes-db-backup` use `network_mode: none`. The dynamic
range keeps Docker from handing out `172.30.100.78`, which is reserved for
Traefik. Because the
Traefik-facing network is internal from the start, it keeps the
`<app>-frontend` name; Immich needed an
[`-ingress` rename](../ARCHITECTURE.md#exception-immich-ingress) only because
its existing network could not be switched to internal in place.

#### Deferred Traefik Attachment

Following the Open Archiver blocked-candidate precedent, shared
`services/traefik/compose.yaml` does not reference `hermes-frontend` in this
change, so Traefik deploys cannot fail on a missing network. The Hermes stack
already defines the network, its Traefik labels, the Unbound record, the
Pocket ID pin and `dashboard.trusted_proxies`, all pointing at the reserved
`172.30.100.78`. Activation adds two tracked entries to the Traefik compose
file through a normal reviewed PR:

- `hermes-frontend:` with `ipv4_address: 172.30.100.78` under the `traefik`
    service's `networks`.
- A top-level `hermes-frontend` network with `name: hermes-frontend` and
    `external: true`.

`tests/hermes/compose.bats` requires exactly that address and an external
declaration whenever Traefik joins the network. The
[rollout](#post-merge-rollout) shows when to add them.

### Volumes

| Host path                    | Container path                                                    | Mode | Purpose                                             |
| ---------------------------- | ----------------------------------------------------------------- | ---- | --------------------------------------------------- |
| `./backups/db-backup`        | `/backup` in `hermes-db-backup`                                   | rw   | Encrypted SQLite backups and SHA1 sidecars          |
| `./config/config.yaml`       | `/opt/data/config.yaml` in `hermes`                               | ro   | Git-managed agent configuration                     |
| `./config/squid/hermes.conf` | `/etc/squid/squid.conf` in `hermes-proxy`                         | ro   | Squid egress policy                                 |
| `./data/hermes`              | `/opt/data` in `hermes` (`HERMES_HOME`); `/hermes-data` in backup | rw   | Agent state: databases, memories, skills, cron jobs |

### Identity

Registry key `hermes` declares `svc-app-hermes` (account ID `3140`,
`admin_group_member: false`). `hermes` runs as that account directly.
`hermes-init` and the backup s6 supervisor start as root. The backup pre-init
creates the image-local `hermesbackup` user and group with UID/GID `3140`,
selected through `DBBACKUP_USER` and `DBBACKUP_GROUP`. `hermes-proxy` runs as
`65534:65534` and needs no account. See
[Hermes Identity](../INFRASTRUCTURE.md#hermes-identity).

## Security Model

### Runtime

- The image's default s6-overlay entrypoint starts as root, remaps its
    `hermes` user, chowns the volume, and rejects an arbitrary `--user`. This
    stack uses upstream's documented alternative
    ([Docker guide, "Overriding entrypoint"](https://github.com/NousResearch/hermes-agent/blob/v1.0.4/apps/docs/content/en/user-guide/docker.md)):
    `entrypoint: /opt/hermes/.venv/bin/hermes` with `gateway run --no-supervise`,
    and `init: true` so docker-init runs as PID 1 and reaps tool subprocesses.
- `hermes` runs as `3140:3140` with `read_only: true`, `cap_drop: ALL`,
    `no-new-privileges`, 100 PIDs and a 256 MB `/tmp` tmpfs. No Docker socket
    is mounted.
- Trade-off: there is no s6 supervision inside the container. Docker's
    restart policy covers gateway exits.

### Git-Managed Configuration

`./config/config.yaml` is mounted read-only over `/opt/data/config.yaml`, and
`HERMES_SKIP_CONFIG_MIGRATION=1` stops Hermes rewriting it at boot. The agent's
tools run as the same UID as the gateway. A writable config would let a
prompt-injected agent loosen its own sign-in, approval or install settings, so
settings change through Git, not the Webapp. `${VAR}` references in the file
resolve from the container environment (a Hermes feature), so no hostname or
credential is committed. The file is reviewed against config schema
`_config_version: 59` (v1.0.4); see
[Configuration](https://github.com/NousResearch/hermes-agent/blob/v1.0.4/apps/docs/content/en/user-guide/configuration.mdx).

| Setting                        | Value                                                      | Effect                                                                                     |
| ------------------------------ | ---------------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| `agent.disabled_toolsets`      | `browser`, `web`                                           | Off until an allowlist decision adds their hosts to `hermes-proxy`                         |
| `approvals.mode`               | `smart`                                                    | Upstream's smart approval mode for tool actions                                            |
| `auth.adopt_external_logins`   | `false`                                                    | Hermes does not adopt logins from other tools                                              |
| `dashboard.oauth.provider`     | `self-hosted`                                              | Pocket ID; issuer, client and scopes come from `HERMES_DASHBOARD_OIDC_*`                   |
| `dashboard.trusted_proxies`    | `172.30.100.78`                                            | Only the address reserved for Traefik may supply `X-Forwarded-Proto` and `X-Forwarded-For` |
| `database.journal_mode`        | `wal`                                                      | WAL on the local ZFS dataset                                                               |
| `plugins.auto_apply`           | `false`                                                    | Plugins are not applied automatically                                                      |
| `security.allow_lazy_installs` | `false`                                                    | No PyPI, npm or GitHub installs at boot or on first use                                    |
| `security.redact_secrets`      | `true`                                                     | Secret redaction in agent output                                                           |
| `telemetry.shared_metrics`     | `enabled: false`, `send: false`                            | No shared metrics                                                                          |
| `terminal.backend`             | `local`                                                    | Commands run inside this hardened container                                                |
| `updates.check`                | `false`                                                    | Renovate tracks releases; the image is immutable                                           |
| `webapp`                       | `0.0.0.0:9120`, `public_url: https://hermes.${DOMAINNAME}` | Reachable only over the internal `hermes-frontend` network                                 |

`hermes` sets `config.watch=config`, and both `hermes` and `hermes-proxy`
carry `config.sha256=${CONFIG_HASH:-}`. Any change under
`services/hermes/config/`, whether `config.yaml` or the Squid allowlist,
recreates both containers on the next deploy through the
[config hash](../ARCHITECTURE.md#config-change-container-recreation).

### Residual Risks

- **Secrets visible to the agent.** The agent's tools run as the gateway's
    UID and can read the gateway's process environment. The synthetic run
    confirmed that `/proc/<gateway pid>/environ` exposes
    `AZURE_FOUNDRY_API_KEY` and the OIDC client secret. Use a dedicated,
    quota-limited Foundry key, and rotate it and the Pocket ID client secret
    if the agent misbehaves.
- **Provider host.** The allowlisted Foundry host is the one remaining
    exfiltration path. Prompts and any data the agent reads go to the owner's
    own Foundry resource.
- **Single owner.** Anyone admitted by the Pocket ID client acts as the owner.
- **Docker DNS.** Name resolution on the internal networks depends on
    Docker's embedded DNS. External names did not resolve in the synthetic
    run; this was not tested on the TrueNAS host.
- **Proxy-unaware tools.** Tool subprocesses that ignore the proxy variables
    have no route out and fail instead of bypassing the proxy.

## Egress Controls

`hermes` joins only internal networks. Its only internet route is
`hermes-proxy`, and its only other outbound path is the Pocket ID back-channel
to Traefik. The Traefik paths below exist only after the
[deferred attachment](#deferred-traefik-attachment).

```mermaid
flowchart LR
    User[Browser] --> Traefik["Traefik: chain-auth"]
    Traefik -->|hermes-frontend| Hermes[hermes]
    Hermes -->|"hermes-frontend, id pinned to .78"| Pocket["Traefik: pocket-id-rtr"]
    Hermes -->|hermes-outbound| Proxy[hermes-proxy]
    Proxy -->|hermes-egress| Foundry[Azure AI Foundry host]
```

| Variable (`hermes`)         | Value                                  |
| --------------------------- | -------------------------------------- |
| `HTTP_PROXY`, `HTTPS_PROXY` | `http://hermes-proxy:3128`             |
| `NO_PROXY`                  | `localhost,127.0.0.1,id.${DOMAINNAME}` |

### Provider Allowlist

- Squid allows only `CONNECT` on port 443 to the single host listed in
    `/tmp/allowed-domains`. It denies private, loopback, link-local and other
    special-use destinations even for that host. Access logging and caching
    are off.
- The proxy entrypoint derives that host from `AZURE_FOUNDRY_BASE_URL`, the
    only variable the proxy receives; the API key never reaches it. The URL
    must start with `https://`, and the host must match
    `<label>.openai.azure.com`, `<label>.services.ai.azure.com` or
    `<label>.cognitiveservices.azure.com`. Any other value stops the proxy,
    and `hermes` does not start because it waits for a healthy proxy. This
    keeps the owner's Azure resource name out of Git.
- Changing the URL changes the proxy's environment, so the next deploy
    recreates the proxy. Changes under `config/` recreate it through the
    [config hash](../ARCHITECTURE.md#config-change-container-recreation).
- The proxy has the same hardening as the other Squid proxies: `65534:65534`,
    read-only root, `/tmp` tmpfs, `cap_drop: ALL`, `no-new-privileges`, 100
    PIDs, `${PROXY_MEM_LIMIT:-256m}`, and a readiness probe that requires a
    `403` for a loopback request.

### Pocket ID Back-Channel

Hermes needs Pocket ID for discovery, token exchange and keys, and the issuer
must stay exactly `https://id.${DOMAINNAME}`. `extra_hosts` pins
`id.${DOMAINNAME}` to `172.30.100.78`, the address reserved for Traefik on the
internal `hermes-frontend`, where the existing `pocket-id-rtr` router answers on
the `https` entrypoint. `NO_PROXY` keeps this traffic off the proxy, and no new
route is added. Until the [deferred attachment](#deferred-traefik-attachment)
lands, nothing listens on that address, so Pocket ID sign-in cannot complete.
The internal-api gateway
([#1278](https://github.com/DevSecNinja/truenas-apps/issues/1278)) cannot be
used, because it would change the issuer URL. OpenClaw's TREK pin
([#1276](https://github.com/DevSecNinja/truenas-apps/issues/1276)) is the
precedent.

### Adding an Allowed Host

Each new host widens the exfiltration path and is an owner decision. Record it
in this README.

1. Edit `config/squid/hermes.conf`. For example, add an
    `acl allowed_domains dstdomain <host>` line after the existing one; Squid
    merges ACL lines with the same name.
2. Update the allowlist expectations in `tests/hermes/compose.bats`.
3. Run `task test:file -- tests/hermes/compose.bats`.
4. If the host serves a disabled toolset, also edit `agent.disabled_toolsets`
    in `config/config.yaml`.
5. Deploy Hermes. The config hash recreates `hermes` and `hermes-proxy`.

### Troubleshooting Egress

- `access_log` is off, so the proxy does not record denials. A denied request
    shows up as a `403` or tunnel error in `docker logs hermes`. To identify a
    host, temporarily set `access_log stdio:/dev/stdout` in
    `config/squid/hermes.conf`, redeploy, retry, and read
    `docker logs hermes-proxy`. Restore `access_log none` afterwards.
- If `hermes-proxy` exits at start, `docker logs hermes-proxy` shows either
    `AZURE_FOUNDRY_BASE_URL must be an https:// URL` or
    `AZURE_FOUNDRY_BASE_URL host is not an Azure AI Foundry endpoint`. Fix the
    value in `secret.sops.env`.

## Secrets

Managed in `secret.sops.env`, encrypted to the default svlnas recipients.
Every value is a sentinel until the owner fills it; agents never decrypt the
file.

| Variable                              | Source        | Used by                  | Purpose                                                                                                                          |
| ------------------------------------- | ------------- | ------------------------ | -------------------------------------------------------------------------------------------------------------------------------- |
| `AZURE_FOUNDRY_API_KEY`               | User-supplied | `hermes`                 | Key for the dedicated Hermes Foundry deployment. Never OpenClaw's key                                                            |
| `AZURE_FOUNDRY_BASE_URL`              | User-supplied | `hermes`, `hermes-proxy` | Endpoint such as `https://<resource>.openai.azure.com/openai/v1`. The proxy derives its single allowed host from it              |
| `AZURE_FOUNDRY_DEPLOYMENT`            | User-supplied | `hermes`                 | Foundry deployment name, used as the default model                                                                               |
| `DB_ENC_PASSPHRASE`                   | Generated, 32 | `hermes-db-backup`       | GPG passphrase for the database backups. Keep a recoverable copy in the password manager; losing it makes the backups unreadable |
| `DOMAINNAME`                          | User-supplied | `hermes`, labels         | Base domain for routing, the Webapp URL and the Pocket ID issuer                                                                 |
| `HERMES_DASHBOARD_OIDC_CLIENT_ID`     | User-supplied | `hermes`                 | Pocket ID client ID                                                                                                              |
| `HERMES_DASHBOARD_OIDC_CLIENT_SECRET` | User-supplied | `hermes`                 | Pocket ID client secret                                                                                                          |

`hermes-init` receives all seven values and fails the deploy if any is empty,
`CHANGE_ME` or `GENERATE`. `hermes` does not receive `DB_ENC_PASSPHRASE`, and
the backup sidecar receives only that passphrase, as
`DEFAULT_ENCRYPT_PASSPHRASE`. The issuer (`https://id.${DOMAINNAME}`) and
scopes (`openid profile email`) are set in Compose, not in the secrets file.

The owner fills the values from PowerShell at the repository root:

```powershell
Invoke-SopsOp -File services/hermes/secret.sops.env -Variable DOMAINNAME,AZURE_FOUNDRY_API_KEY,AZURE_FOUNDRY_BASE_URL,AZURE_FOUNDRY_DEPLOYMENT,HERMES_DASHBOARD_OIDC_CLIENT_ID,HERMES_DASHBOARD_OIDC_CLIENT_SECRET
Invoke-SopsOp -File services/hermes/secret.sops.env -Mode Generate -Variable DB_ENC_PASSPHRASE=32
```

Prefer letters and digits only for dotenv values, which avoids quoting
problems.

## Adoption Review

Recorded 2026-12-14 under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

### Upstream Maintenance

Research by reading upstream at
[`v1.0.4`](https://github.com/NousResearch/hermes-agent/releases/tag/v1.0.4)
(commit `3158e0779add50282a6fa69e16e4eb2a26a9a623`, released 2026-12-14).

| Evidence            | Finding                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Source and licence  | MIT. Published on Docker Hub only; no GHCR publication found                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| Release cadence     | Very active: v1.0.0 on 2026-12-08 through v1.0.4 on 2026-12-14, v0.23.x in November. The v1.0.4 notes cite 146 merged PRs                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| Dependency tracking | Python and Node dependencies exactly pinned through `uv.lock` and `pnpm-lock.yaml`, with recent update commits ([`6423f8c83`](https://github.com/NousResearch/hermes-agent/commit/6423f8c83), 2026-12-12; [`30838778a`](https://github.com/NousResearch/hermes-agent/commit/30838778a), 2026-12-04, a semver bump for GHSA-3qgw-g8j9-rcg4). Dependabot covers GitHub Actions only; Dependabot security updates are enabled                                                                                                                                                                                          |
| Base image          | `debian:trixie`, digest-pinned                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| CI security         | osv-scanner and CodeQL                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Security policy     | `SECURITY.md` with private GHSA and email reporting; no bounty                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| Recent advisories   | [GHSA-rfch-f32v-386j](https://github.com/NousResearch/hermes-agent/security/advisories/GHSA-rfch-f32v-386j) (2026-12-07, medium, plugin enable-gate bypass); [GHSA-p22p-9ph6-gmrh](https://github.com/NousResearch/hermes-agent/security/advisories/GHSA-p22p-9ph6-gmrh) / CVE-2026-130164 (2026-11-19, high, Bot Desktop screen environment injection in the `-desktop` image, not used here); [GHSA-8hwc-9vw4-p6q9](https://github.com/NousResearch/hermes-agent/security/advisories/GHSA-8hwc-9vw4-p6q9) / CVE-2026-144411 (2026-12-02, high, messaging `/goal gate add` host shell; messaging is disabled here) |

Assessment: **well maintained**, medium-high confidence. Caveats: a fast
release cadence, recent high-severity advisories, and an agent whose core
feature is shell execution. The flag describes the upstream process; the
exact artifact still carries the fixable findings below.

`nfrastack/db-backup:4.9.2` is the same unsupported v4 compatibility line used
by Dawarich, Open Archiver, Pocket ID and TREK; Renovate keeps it on `^4`. See
the [v4 compatibility constraint](../BACKUP.md#v4-compatibility-constraint).
The BusyBox init and Squid proxy images use the same digests as existing
stacks and were not rescanned for this record.

### Trivy Findings

Scanned 2026-12-14 with
`trivy image --scanners vuln --severity HIGH,CRITICAL` for `linux/amd64`. The
full JSON is kept outside the repository.

**Hermes v1.0.4** (Debian 13.7, multi-arch index; amd64 is 3.36 GB
uncompressed, about 1.2 GB compressed): 600 HIGH/CRITICAL entries, 6 CRITICAL.
Fixable: 3 CRITICAL, all in `linux-libc-dev` kernel headers (CVE-2026-139281,
CVE-2026-99083, CVE-2026-99362), and 348 unique HIGH.

| Package (fixable HIGH)            | Findings                                                                                         |
| --------------------------------- | ------------------------------------------------------------------------------------------------ |
| `apt`                             | CVE-2026-109518                                                                                  |
| `brace-expansion` (Node)          | 2                                                                                                |
| `dbus`                            | CVE-2026-143951                                                                                  |
| glibc                             | CVE-2026-136270                                                                                  |
| `hermes-agent` (Python package)   | CVE-2026-53869; reachability not yet assessed                                                    |
| krb5 libraries                    | CVE-2026-107364 and others                                                                       |
| `linux-libc-dev`                  | 293. Kernel headers; the container uses the host kernel, so these are very likely not applicable |
| `msgpack` (Python)                | CVE-2026-114613, GHSA-6v7p-g79w-8964                                                             |
| OpenSSL (`libssl3t64`, `openssl`) | CVE-2026-107494, CVE-2026-124709                                                                 |
| `setuptools` (Python)             | CVE-2025-47273                                                                                   |
| `tar` (Node)                      | 44                                                                                               |
| `undici` (Node)                   | 4                                                                                                |
| `urllib3` (Python)                | CVE-2026-97687, CVE-2026-97689                                                                   |
| zlib                              | CVE-2026-85091                                                                                   |
| zstd                              | CVE-2026-124851                                                                                  |

**nfrastack/db-backup 4.9.2** (Alpine 3.24.1): 8 unique fixable CRITICAL and
169 unique fixable HIGH. The CRITICAL findings are brotli (CVE-2026-111497),
perl (CVE-2026-13221, CVE-2026-42496, CVE-2026-8376) and the bundled `influx`
and `influxd` Go binaries (CVE-2024-24790, CVE-2025-68121, CVE-2019-20933,
CVE-2026-33186). The Pocket ID and TREK backup exceptions are app-scoped and
do not cover Hermes. `tiredofit/db-backup:4.1.100` was tested first and
rejected: 18 fixable CRITICAL, Alpine 3.21.3, and Renovate marks it retired.

### Synthetic Runtime Evidence

Recorded 2026-12-14 on disposable rootless Podman with synthetic secrets and a
stub OpenAI-compatible endpoint instead of Azure. Real Azure, Pocket ID
sign-in, Traefik and Forward Auth, and TrueNAS provisioning were **not**
tested. Runtime success does not clear the adoption gate.

- The stack came up healthy. `hermes` ran as UID `3140` with a read-only root
    (writes to `/opt/hermes` and `/etc` refused), `CapEff` 0, `NoNewPrivs` 1,
    no Docker socket, and docker-init as PID 1.
- `/api/status` returned `200` with `auth_required: true` and
    `auth_providers: ["self-hosted"]`. `/api/sessions`, `/api/config` and
    `/api/env` returned `401` without a session, and `/` redirected to
    `/auth/login?provider=self-hosted`.
- `CONNECT` to `example.com` and to the look-alike
    `my-res.openai.azure.com.attacker.example` returned `403`. Plain HTTP and
    a private `10.x` destination were refused. Direct egress without the proxy
    failed, and external DNS did not resolve on the internal networks. The
    allowlisted Foundry-format host was reachable through the proxy.
- Two stub conversations completed through `hermes chat -q`, and the stub
    received the API key. The key, prompt text and model reply did not appear
    in `docker logs hermes`.
- Sessions persisted across `--force-recreate` of `hermes`.
- The backup ran three jobs, each with exit code 0 and one completion record.
    See [Database Backup](#database-backup) for the restore result.

### Decision

**Blocked candidate pending owner review.** Known fixable relevant HIGH and
CRITICAL findings exist in both the Hermes and the backup image. No
`.trivyignore.yaml` entries or exceptions were added; only the owner approves
those. The weekly image-security job (CRITICAL, fixable) would flag the Hermes
`linux-libc-dev` and the backup image CRITICAL findings. Remediation stays
upstream: a newer Hermes image rebuilt on a patched Debian, and a newer v4
backup image or a validated migration. To clear the gate the owner either
approves a narrowly scoped, dated exception that meets the
[adoption gate policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership),
or waits for upstream artifacts that pass review.

## First-Run Setup

### Owner Prerequisites

1. **Pocket ID:** create an OIDC client named **Hermes** with callback
    `https://hermes.${DOMAINNAME}/auth/callback`. Make it a confidential
    client with a secret (Hermes always uses PKCE as well), and restrict it to
    a group that contains only the owner. See
    [Webapp authentication](https://github.com/NousResearch/hermes-agent/blob/v1.0.4/apps/docs/content/en/user-guide/features/webapp-auth.md).
2. **Azure AI Foundry:** create a dedicated deployment and API key for Hermes,
    separate from OpenClaw's, and set a spend or quota limit.
3. **Secrets:** fill `secret.sops.env` as described in [Secrets](#secrets).

### Post-Merge Rollout

<!-- dprint-ignore -->
!!! danger "Do not execute until the adoption gate is cleared"
    These steps are recorded for the handoff only. Run them after the owner
    clears the [adoption gate](#decision) and the prerequisites above are
    done. None of them has been performed.

Shared Traefik's `hermes-frontend` entries stay deferred until step 4, so no
deploy fails on a missing network. Coordinate scheduled full DCCD redeploys
during onboarding so they cannot apply the new Traefik dependency before the
Custom App has created `hermes-frontend`. Do not connect networks manually or
create untracked Compose overrides.

Run these on `svlnas` with the aliases from
`/mnt/vm-pool/apps/scripts/aliases.sh` sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

1. Pull and decrypt, limited to Hermes:

    ```sh
    dccd-app hermes
    ```

    dccd reports that the TrueNAS app config directory for `hermes` is missing
    and skips deployment. This is expected.

2. Provision the `svc-app-hermes` account and the
    `vm-pool/apps/services/hermes` dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh hermes
    ```

3. In the TrueNAS UI, create a Custom App named `hermes` with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/hermes/compose.yaml
    services: {}
    ```

    Confirm that `hermes-init` completed, `hermes-proxy` and `hermes` are
    healthy, and the `hermes-frontend` network exists. The Webapp is not
    routed yet.

4. Add the [Traefik attachment](#deferred-traefik-attachment) to tracked
    `services/traefik/compose.yaml` through a normal reviewed PR, then merge
    it.

5. Run the canonical final deployment so Traefik joins `hermes-frontend` at
    `172.30.100.78`:

    ```sh
    dccd-all
    ```

### First-Run Checks

- Open `https://hermes.${DOMAINNAME}`, pass Forward Auth, sign in with
    Pocket ID, start a chat, and confirm a reply from the Foundry deployment.
- Confirm the Gatus entry for Hermes is healthy.
- Confirm that `dccd-all` reports a successful `hermes-db-backup` run with
    jobs `01`, `02` and `03`.
- Optional: `docker exec hermes hermes webapp --status`.

## Model Provider Configuration

The provisional provider is Azure AI Foundry with a dedicated deployment and
API key, separate from OpenClaw's Copilot and Azure configuration. In
`config/config.yaml`:

| Key              | Value                         | Notes                                                          |
| ---------------- | ----------------------------- | -------------------------------------------------------------- |
| `model.api_mode` | `chat_completions`            | GPT-5.x deployments upgrade to the Responses API automatically |
| `model.base_url` | `${AZURE_FOUNDRY_BASE_URL}`   | From `secret.sops.env`                                         |
| `model.default`  | `${AZURE_FOUNDRY_DEPLOYMENT}` | From `secret.sops.env`                                         |
| `model.provider` | `azure-foundry`               | API key authentication                                         |

See upstream's
[Azure AI Foundry guide](https://github.com/NousResearch/hermes-agent/blob/v1.0.4/apps/docs/content/en/guides/azure-foundry.md).
Switching provider means changing `config/config.yaml`, the secrets, the proxy
entrypoint (it accepts only Foundry hosts), and `tests/hermes/compose.bats`.

| Alternative considered     | Hosts                                                       | Notes                                                                     |
| -------------------------- | ----------------------------------------------------------- | ------------------------------------------------------------------------- |
| Anthropic or OpenAI direct | Provider API host                                           | Considered, not chosen                                                    |
| GitHub Copilot             | n/a                                                         | Rejected: unsupported community plugin that needs lazy installs           |
| Nous Portal OAuth          | `portal.nousresearch.com`, `inference-api.nousresearch.com` | Its token lives in `auth.json` under `HERMES_HOME`, readable by the agent |
| OpenRouter                 | `openrouter.ai`                                             | Considered, not chosen                                                    |

## Upgrades and Rollback

Renovate opens a separate pull request for every Hermes release and never
automerges it. For each update:

1. Repeat the [adoption review](#adoption-review) for the new digest; the
    adoption gate applies to every image update.
2. Read the release notes.
3. Diff upstream's `cli-config.yaml.example` for `_config_version` and key
    changes, and update `config/config.yaml`. Hermes does not migrate the
    read-only file itself (`HERMES_SKIP_CONFIG_MIGRATION=1`).
4. Before deploying, confirm a recent successful `hermes-db-backup` run from a
    deploy before the upgrade, or take a manual ZFS snapshot of the dataset.
    The backup in the upgrade deploy runs after the new version has started.

`hermes` uses update order `stop-first`, because upstream forbids two gateways
on one `state.db`. Upstream may migrate the `state.db` schema forward on first
start.

To roll back, revert the image pin (and `config/config.yaml` if it changed)
and redeploy. If the older version cannot read the migrated database, restore
the pre-upgrade backup with [Hermes Agent Restore](../BACKUP.md#hermes-agent-restore).

## Database Backup

`hermes-db-backup` runs on every DCCD deploy after `hermes` is healthy, then
exits.

- Image `nfrastack/db-backup:4.9.2` in `MODE=MANUAL`. The runner calls
    `backup01-now now`, `backup02-now now` and `backup03-now now` in turn;
    the plain `backup-now` ran only the last job in testing.
- Jobs: `01` `state.db` (sessions, messages, full-text index), `02`
    `kanban.db`, `03` `projects.db`. The SQLite Online Backup API takes a
    consistent copy of each WAL-mode database while Hermes runs. The three
    copies are taken in sequence, not as one atomic set.
- GPG encryption with `DB_ENC_PASSPHRASE`, ZSTD compression, SHA1 sidecars,
    `DEFAULT_CLEANUP_TIME=2880` (48 hours), output in `./backups/db-backup`.
- `network_mode: none`. The label `dccd.backup-jobs=01,02,03` makes
    `dccd.sh -B` (the `dccd-all` default) require exactly one successful
    completion per job.
- The source mount `./data/hermes` is writable only because reading a closed
    WAL-mode database creates its `-shm` index; a closed WAL database failed
    on a read-only mount in testing. The backup process runs as `3140`,
    Hermes' own UID.
- `cron/executions.db` is not backed up. It holds cron run history only (job
    definitions are files), and this image allows at most three `DBnn` jobs
    without its advanced mode.

The synthetic run produced
`sqlite3_{state,kanban,projects}_<timestamp>.sqlite3.zst.gpg` with `.sha1`
sidecars, mode `0600`, owned by `3140`. SHA1 verification, GPG decryption,
ZSTD decompression and `PRAGMA integrity_check` passed for all three.
Restoring into a scratch Hermes and running `hermes sessions list --all`
showed both seeded sessions identical to the live instance.

Restore steps are in [Hermes Agent Restore](../BACKUP.md#hermes-agent-restore).
Upstream's native `hermes backup` zip is unencrypted and includes `auth.json`;
use it only for a manual migration, never as a scheduled backup.

## Persistent State Classification

All paths are under `./data/hermes` (`HERMES_HOME`). `./config` is Git.

| Path                                                           | Classification              | Protection                                               |
| -------------------------------------------------------------- | --------------------------- | -------------------------------------------------------- |
| `audio_cache/`, `cache/`, `image_cache/`, `installs/`, `logs/` | Regeneratable cache         | None needed                                              |
| `.disk_reserve`, lock, PID and socket files                    | Regeneratable               | None needed                                              |
| `auth.json`, `pairing/`, `webapp/` (if present)                | Critical mutable file state | ZFS snapshots, replication and Cloud Sync of the dataset |
| `cron/` job files                                              | Critical mutable file state | ZFS snapshots, replication and Cloud Sync of the dataset |
| `cron/executions.db`                                           | Regeneratable history       | ZFS layers only; run history                             |
| `hooks/`, `plugins/`                                           | Critical mutable file state | ZFS snapshots, replication and Cloud Sync of the dataset |
| `kanban.db`                                                    | Database (WAL)              | `hermes-db-backup` job `02` plus ZFS layers              |
| `memories/`, `skills/`, `SOUL.md`                              | Critical mutable file state | ZFS snapshots, replication and Cloud Sync of the dataset |
| `projects.db`                                                  | Database (WAL)              | `hermes-db-backup` job `03` plus ZFS layers              |
| `state.db`                                                     | Database (WAL)              | `hermes-db-backup` job `01` plus ZFS layers              |

See the [persistent state inventory](../BACKUP.md#additional-persistent-paths-in-covered-database-apps).

## Removal

Follow the `retire-docker-app` skill (`.github/skills/retire-docker-app/SKILL.md`):

1. Before merging the retirement PR, on `svlnas`:

    ```sh
    destroy-app --dry-run --purge hermes
    destroy-app --purge --accept-data-loss hermes
    ```

2. Record UID/GID `3140` as retained in the retirement PR and never reuse it.
3. Remove the Traefik network and static address (if the attachment was
    activated), the Unbound record, the registry entry, the Renovate rule,
    `tests/hermes/`, and the docs entries.
4. Revoke the Hermes Foundry API key and delete the Hermes Pocket ID client.

## Not Built / Future Options

- **Messaging platforms:** none are configured. Each would need its own bot
    and an allowlist entry; never reuse OpenClaw's bots.
- **Browser and web toolsets:** need Chromium and shared memory plus broad
    egress through the public-only
    [browser proxy pattern](../ARCHITECTURE.md#browser-egress-policy-public-websites-only),
    or a search backend host on the allowlist.
- **API server:** off.
- **Docker terminal backend:** needs a Docker socket; rejected.
- **MCP access to other home-lab services:** would go through the internal-api
    gateway.
- **Home Assistant access:** explicitly out of scope.
