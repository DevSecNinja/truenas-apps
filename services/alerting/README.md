# Alerting

[Prometheus Alertmanager](https://github.com/prometheus/alertmanager) groups,
silences, inhibits and routes alerts for svlnas. It sends them by email and
to a Home Assistant webhook. Tracked in
[#1652](https://github.com/DevSecNinja/truenas-apps/issues/1652); this change
closes [#1659](https://github.com/DevSecNinja/truenas-apps/issues/1659).

## Why

- **Gatus keeps its role.** [Gatus](gatus.md) stays the "is it up, is it
    flowing" layer and the status page.
- **Rules move to vmalert.** Alert rules over the metrics in
    [Victoria](victoria.md) move to vmalert, which sends the alerts to
    Alertmanager. Alertmanager owns grouping, silences, inhibition and
    routing.
- **Nothing fires yet.** This change adds Alertmanager only. There are no
    rules, so no alert reaches it until vmalert lands in
    [#1655](https://github.com/DevSecNinja/truenas-apps/issues/1655).

<!-- dprint-ignore -->
!!! note "Follow-up changes"
    These follow in later pull requests, tracked in
    [#1652](https://github.com/DevSecNinja/truenas-apps/issues/1652):

    - vmalert, which evaluates the rules and sends to Alertmanager
      ([#1655](https://github.com/DevSecNinja/truenas-apps/issues/1655))
    - the vmalert UI proxy
      ([#1653](https://github.com/DevSecNinja/truenas-apps/issues/1653))
    - the Gatus bridge
      ([#1658](https://github.com/DevSecNinja/truenas-apps/issues/1658))
    - the alert rules
      ([#1654](https://github.com/DevSecNinja/truenas-apps/issues/1654))

## Compose Files

- `services/alerting/compose.yaml`: init and Alertmanager.
- `services/alerting/config/alertmanager.yml`: the routing template, mounted
    read-only into `alerting-init`, which renders it; see
    [Config Rendering](#config-rendering).
- `services/alerting/secret.sops.env`: encrypted; see [Secrets](#secrets).
- `services/traefik/compose.yaml`: Traefik joins `alerting-frontend`.
- `services/adguard/config/unbound/conf.d/a-records.conf`: A record for
    `alertmanager.${DOMAINNAME}` pointing to `${IP_SVLNAS}`.
- `truenas-apps.json`: registry key `alerting` (account `svc-app-alerting`,
    UID/GID 3150, `admin_group_member: false`).
- `tests/truenas-prep-app/integration/app_registry.bats`: expects the
    `alerting` registry entry.

## Access

| Surface | Configuration |
| - | - |
| UI | `https://alertmanager.${DOMAINNAME}`; Forward Auth (`chain-auth@file`) on the `https` entrypoint, with Entra ID or Pocket ID through the portal |
| Ports | None published; Traefik reaches Alertmanager over `alerting-frontend` |
| DNS | A record `alertmanager.${DOMAINNAME}` to `${IP_SVLNAS}` |
| Homepage | `Alertmanager` tile (`alertmanager.svg`) in the Infrastructure group |
| Gatus | ``Host(`alertmanager.${DOMAINNAME}`) && Path(`/-/healthy`) && Method(`GET`)`` through router `alertmanager-monitor` on the `monitoring` entrypoint |

Gatus alerts on the monitor by email and through the custom provider; see
[Gatus alerting](gatus.md#alerting).

Alertmanager has no native OIDC. It supports only basic auth and TLS on its
web server. Forward Auth is the outer gate for the UI and the API, which
satisfies the outer-gate rule (see
[Exposure Tiers and Likelihood](../ARCHITECTURE.md#exposure-tiers-and-likelihood)),
and no exception is needed.

## Architecture

```mermaid
flowchart LR
    Init["alerting-init: check secrets, render config"] -->|completed successfully| AM["alertmanager :9093"]
    User["Browser"] --> FA["Traefik https: chain-auth"]
    FA -->|"alerting-frontend"| AM
    Gatus["Gatus"] -->|"Traefik monitoring: GET /-/healthy"| AM
    VMAlert["vmalert (planned)"] -.->|"alerting-backend"| AM
    AM -->|"alerting-egress"| SMTP["SMTP relay"]
    AM -->|"alerting-egress"| HA["Home Assistant webhook via Traefik"]
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container | Image | Role |
| - | - | - |
| `alerting-init` | `docker.io/library/busybox:1.38.0` | One-shot, `network_mode: none`, only `CHOWN`. Fails when a required secret is empty, `GENERATE` or `CHANGE_ME`, renders the template to `./data/config/alertmanager.yml` (`root:3150`, `0440`, directory `0750`) and creates `./data/alertmanager` as `3150:3150`, mode `0700`. Never touches `./config` |
| `alertmanager` | `dhi.io/alertmanager:0.35.1-debian13` | Docker Hardened Image (multi-arch index, amd64 and arm64); runs as `3150:3150`; serves `:9093`. Clustering is off: `--cluster.listen-address=` is empty, so there is no gossip port `9094` |

Every container sets `no-new-privileges`, `cap_drop: ALL`, a read-only root
filesystem, a memory limit and `pids_limit: 100`. Alertmanager adds a `/tmp`
tmpfs.

The hardened image has no shell. The health check runs
`amtool --alertmanager.url=http://127.0.0.1:9093 silence query --quiet`,
which fails when the API does not answer. The `config.sha256` label recreates
Alertmanager when `./config` changes; see
[Config-Change Container Recreation](../ARCHITECTURE.md#config-change-container-recreation). A secret
change recreates `alerting-init`, which re-renders
`./data/config/alertmanager.yml`; `restart: true` on Alertmanager's
dependency then restarts Alertmanager so it reads the new file.

| Container | Memory limit |
| - | - |
| `alerting-init` | `64m` |
| `alertmanager` | `${ALERTMANAGER_MEM_LIMIT:-128m}` |

### Config Rendering

Alertmanager does not expand environment variables in its config file.
`alerting-init` therefore renders the Git-tracked template:

1. It checks that `DOMAINNAME`, the six `NOTIFICATIONS_EMAIL_*` values and
    `HA_ALERTMANAGER_WEBHOOK_ID` are set, and are not `GENERATE` or
    `CHANGE_ME`.
2. It replaces every `${NAME}` placeholder with the value from the
    environment. Each placeholder sits inside a single-quoted YAML scalar,
    and the renderer doubles any single quote in a value. An unknown
    placeholder fails the render.
3. It writes a temporary file, sets `root:3150` and `0440`, and moves it over
    `./data/config/alertmanager.yml`.

Values are read from the environment, never passed on the command line. The
rendered file is readable only by root and group `3150`. Alertmanager's status
API and UI show secret fields as `<secret>`.

### Networks

| Network | Members | Access |
| - | - | - |
| `alerting-frontend` | `alertmanager`, Traefik | Internal IPv4-only bridge owned by this stack; the UI router and the monitor router |
| `alerting-backend` | `alertmanager` | Internal IPv4-only bridge owned by this stack; vmalert's notifier path from #1655. No Traefik |
| `alerting-egress` | `alertmanager` | IPv4-only bridge with an internet route, owned by this stack; the SMTP relay and the Home Assistant webhook |
| None | `alerting-init` | `network_mode: none` |

Alertmanager is the only container in the stack with an internet route. It
never joins `victoria-backend`: anything on that network can call
VictoriaMetrics' unauthenticated write and delete API.

No network pins a subnet. Nothing depends on the addresses (no `ClientIP`
rule, `ipAllowList` or static address), so no `172.30.100.x` block is
allocated. This was checked on 2026-12-22 against `main` and the open pull
requests #1619, #1624, #1633, #1634, #1649 and #1650. All three networks are
new, so Traefik joining `alerting-frontend` needs no DCCD pause (see
[Changing an Existing Docker Network](../CONTRIBUTING.md#changing-an-existing-docker-network)).
See the
[Alerting network and access model](../ARCHITECTURE.md#alerting-network-and-access-model).

### Volumes

| Host path | Container path | Mode | Owner |
| - | - | - | - |
| `./config` | `/template` in `alerting-init` | Read-only | Git |
| `./data` | `/data` in `alerting-init` | Read-write | Root |
| `./data/config` | `/etc/alertmanager` in `alertmanager` | Read-only | `root:3150`, `0750`; file `0440` |
| `./data/alertmanager` | `/alertmanager` in `alertmanager` | Read-write | `3150:3150`, `0700` |

## Routing

`config/alertmanager.yml` groups alerts by `alertname` and `host`, with
`group_wait: 30s` and `group_interval: 5m`. The child routes are checked in
order; the first match wins.

| Match | Receiver | Repeat interval |
| - | - | - |
| `alertname="Watchdog"` | `blackhole` | n/a |
| `severity="critical"` | `email-and-home-assistant` | 4h |
| Anything else | `email` | 24h |

| Receiver | Delivers to |
| - | - |
| `blackhole` | Nothing. A later change in #1652 sends the always-firing `Watchdog` alert to a Gatus heartbeat |
| `email` | `${NOTIFICATIONS_EMAIL_TO}`, with resolved notifications |
| `email-and-home-assistant` | The same email, plus `https://home.${DOMAINNAME}/api/webhook/<id>` with resolved notifications and at most 10 alerts per message |

One inhibit rule applies: a `critical` alert mutes the `warning` alert with
the same `alertname` and `host`.

- **Email** uses the same SMTP relay and addresses as Gatus. STARTTLS is
    required (`smtp_require_tls: true`).
- **Home Assistant** gets its own webhook ID, `HA_ALERTMANAGER_WEBHOOK_ID`.
    The Alertmanager JSON payload differs from the Gatus `custom` body, so
    the automation is separate from the Gatus one.
- **Issue [#1410](https://github.com/DevSecNinja/truenas-apps/issues/1410)**
    (backup sidecars cannot reach SMTP) does not affect Alertmanager, which
    has its own egress network.

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. All values are
user-supplied; none is generated. They are currently the encrypted placeholder `CHANGE_ME`, and
`alerting-init` fails until the owner sets them.

| Variable | Source | Purpose |
| - | - | - |
| `DOMAINNAME` | User-supplied (shared value) | Router rules, Homepage link, Gatus `Host` header and the webhook host name |
| `GATUS_ALERTMANAGER_TOKEN` | User-supplied (shared value) | Bearer token for the Gatus `alertmanager-watchdog` heartbeat, the same value as in `services/gatus/secret.sops.env`; used from [#1658](https://github.com/DevSecNinja/truenas-apps/issues/1658) |
| `HA_ALERTMANAGER_WEBHOOK_ID` | User-supplied (new) | Webhook ID of the Home Assistant automation for critical alerts |
| `NOTIFICATIONS_EMAIL_FROM` | User-supplied (shared value) | Sender address |
| `NOTIFICATIONS_EMAIL_HOST` | User-supplied (shared value) | SMTP relay host |
| `NOTIFICATIONS_EMAIL_PASSWORD` | User-supplied (shared value) | SMTP password |
| `NOTIFICATIONS_EMAIL_PORT` | User-supplied (shared value) | SMTP relay port (STARTTLS) |
| `NOTIFICATIONS_EMAIL_TO` | User-supplied (shared value) | Recipient address |
| `NOTIFICATIONS_EMAIL_USERNAME` | User-supplied (shared value) | SMTP user name |

The `NOTIFICATIONS_EMAIL_*` values are the same as in
`services/gatus/secret.sops.env`. The owner creates
`HA_ALERTMANAGER_WEBHOOK_ID` in Home Assistant; see
[First-Run Setup](#first-run-setup). Treat it as a secret: anyone who knows
it can trigger the automation. Set the values from a worktree on a Windows
workstation with the PowerShell DotfilesHelpers module, then commit the
encrypted file signed:

```powershell
mise install
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable DOMAINNAME
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_FROM
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_TO
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_HOST
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_PORT
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_USERNAME
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable NOTIFICATIONS_EMAIL_PASSWORD
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable HA_ALERTMANAGER_WEBHOOK_ID
Invoke-SopsOp -File services/alerting/secret.sops.env -Variable GATUS_ALERTMANAGER_TOKEN
```

Never commit a value in plaintext.

## Persistent State

| Host path | Container path | Classification | Coverage |
| - | - | - | - |
| `./data/alertmanager` | `/alertmanager` in `alertmanager` | **Critical mutable file state** (silences, notification log) | vm-pool 3-layer; host verification pending |
| `./data/config` | `/etc/alertmanager` in `alertmanager` | Regeneratable (rendered on every deploy) | vm-pool 3-layer; host verification pending |

`./data/alertmanager` is small. Losing it loses the silences, and some
notifications are sent again. `./data/config` is rebuilt from the template
and the secrets on every deploy; it holds the SMTP password and the webhook
ID in plaintext, readable only by root and group `3150`. There is no
database. `./config` is Git-tracked and mounted read-only. The stack has no
`./backups`. The dataset is the child dataset that
`truenas-prep-app.sh alerting` provisions; see the
[Alerting dataset](../INFRASTRUCTURE.md#alerting-dataset).

## Backup

ZFS snapshots of the app dataset only; there is no backup sidecar. The owner
decided on 2026-12-22, "alerting all yes", accepting the design
recommendation "ZFS snapshots only, no backup sidecar". The decision is also
recorded in the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

To restore, stop the app and roll the child dataset back to a snapshot; see
[Layer 1](../BACKUP.md#layer-1-zfs-periodic-snapshots). Storage-layer
coverage of the child dataset is not yet verified on the host.

## Upstream Dependency Maintenance

Reviewed **2026-12-22** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image | Flag | Confidence | HIGH/CRITICAL | Decision |
| - | - | - | - | - |
| `dhi.io/alertmanager:0.35.1-debian13` | well maintained | high | Trivy: OS packages 0 of any severity; Go binary 0 | Approved; the merge waits for the [soak](#soak) to end on 2027-01-02 |
| `docker.io/library/busybox:1.38.0` | n/a | n/a | n/a | Reused; shared pin, see [BusyBox Init](#busybox-init) |

No finding needs an exception, so there is no `.trivyignore.yaml` entry for
this stack.

### Alertmanager Image

- **Artifact:**
    `dhi.io/alertmanager:0.35.1-debian13@sha256:ceb24e5fb13139674ee60d649c34aa57d43351bbba7e3abbb8cba9e1a7406a0a`,
    a multi-arch index for `linux/amd64` and `linux/arm64`. DHI rebuilt it on
    2026-12-19 (`com.docker.dhi.created` `2026-12-19T17:28:09Z`).
- **Source:** a
    [Docker Hardened Image](https://hub.docker.com/hardened-images/catalog)
    of Alertmanager on Debian 13. DHI rebuilds it on upstream releases and
    Debian security updates.
- **Release cadence:**
    [Alertmanager](https://github.com/prometheus/alertmanager/releases)
    0.35.0 on 2026-11-09 and 0.35.1 on 2026-11-24.
- **Published policies:** the project has a
    [SECURITY.md](https://github.com/prometheus/alertmanager/blob/main/SECURITY.md).
- **Dependency tracking:** the repository has a `dependabot.yml`, and
    Dependabot pull requests were merged on 2026-12-11, for example upstream
    #5836 (the `golang-org-x` group).
- **Trivy:** Trivy 0.77.0 on the exact amd64 artifact found Debian 13.8 OS
    packages and **0 vulnerabilities of any severity**. The image scan does
    not inventory the Go binary in this DHI image.
- **Go binary:** extracted from the image and scanned separately with Trivy
    as `gobinary`: **0 HIGH/CRITICAL**. It is built with go1.26.12, the
    latest Go 1.26 patch.
- **Gaps:** only the amd64 artifact was scanned. svlnas is amd64.
- **Flag:** **well maintained**, confidence **high**.

### BusyBox Init

`alerting-init` uses the same pinned `docker.io/library/busybox:1.38.0`
digest as the other busybox init containers in this repository, for example
[vmagent](vmagent.md#busybox-init). No new review was done for this change.

### Soak

The Alertmanager digest was built on 2026-12-19, so the 14-day soak ends on
**2027-01-02**. There is no waiver. The pull request stays a draft until the
soak ends.

## Runtime Evidence

Tested in Podman with synthetic secrets on 2026-12-22:

- `alerting-init` renders the config and is idempotent on a second run.
- A missing variable fails with
    `alerting requires a populated NOTIFICATIONS_EMAIL_FROM`.
- A password containing `'`, `/`, `&`, `|` and `\` round-trips unchanged.
- `amtool check-config` reports SUCCESS: global, route, 1 inhibit rule and
    3 receivers.
- `amtool config routes test` sends `critical` to
    `email-and-home-assistant`, `warning` to `email` and `Watchdog` to
    `blackhole`.
- The health check command exits 0, and `/-/healthy` returns 200.
- The cluster status is disabled.
- Alertmanager runs as `3150:3150`.
- A silence survives a restart.
- The status API shows secret fields as `<secret>`.

## First-Run Setup

### Before Merge

1. Set the secrets with SOPS; see [Secrets](#secrets).
2. In Home Assistant, create an automation with a **Webhook** trigger whose
    ID matches `HA_ALERTMANAGER_WEBHOOK_ID`. The request reaches Home
    Assistant from the svlnas host through Traefik, so the trigger needs no
    change to its local-only setting.

### Rollout After Merge

On `svlnas`, the aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`. Do not use a raw `git pull` or a raw
`dccd.sh`.

1. Pull the merged changes and decrypt secrets for this app only:

    ```sh
    dccd-app alerting
    ```

    dccd reports that the TrueNAS app config directory for `alerting` is
    missing and skips the app. This is expected. Do not run `dccd-all` first:
    Traefik already references `alerting-frontend`, which the Custom App
    creates.
2. Provision the registry-declared account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh alerting
    ```

3. In the TrueNAS UI, create a **Custom App named `alerting`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/alerting/compose.yaml
    services: {}
    ```

4. Run the final deployment:

    ```sh
    dccd-all
    ```

    The new Custom App created `alerting-frontend`. `dccd-all` redeploys
    Traefik so it joins that network.
5. Verify:
    - Sign in through Forward Auth at `https://alertmanager.${DOMAINNAME}`.
        The **Status** page shows the loaded config, with secret fields
        shown as `<secret>`.
    - Gatus shows the Alertmanager monitor healthy.
    - Optionally, send a test warning and confirm that the email arrives:

        ```sh
        sudo docker exec alertmanager amtool --alertmanager.url=http://127.0.0.1:9093 alert add Test severity=warning host=svlnas
        ```

    - Then send a critical one and confirm that the email and the Home
        Assistant automation both fire:

        ```sh
        sudo docker exec alertmanager amtool --alertmanager.url=http://127.0.0.1:9093 alert add Test severity=critical host=svlnas
        ```

        The critical alert mutes the warning with the same name and host.

See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and the [Alerting dataset](../INFRASTRUCTURE.md#alerting-dataset).

## Upgrade Notes

- **Image updates:** the DHI image is pinned by digest. Renovate tracks
    `dhi.io` images through the Docker-gated route, so each update waits for
    the 14-day `pr-cooldown` check (see
    [Enforcing the soak without a trusted timestamp](../CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp)).
    Every new tag or digest needs a fresh exact-artifact review. Trivy does
    not inventory the Go binary in this image; extract and scan it as well.
- **Template:** keep every placeholder inside a single-quoted scalar. A new
    placeholder needs its variable in `secret.sops.env` and in the
    `alerting-init` check list.
- **Single instance:** clustering is off. A second instance would need the
    gossip port and a network between the peers.
- **Networks:** after the first deploy, the three networks exist. Changing
    one needs the DCCD pause in
    [Changing an Existing Docker Network](../CONTRIBUTING.md#changing-an-existing-docker-network).
