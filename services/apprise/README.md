# Apprise

[Apprise API](https://github.com/caronc/apprise-api) is the self-hosted,
one-way alert relay to Telegram. Gatus, Alertmanager and Home Assistant send
their alerts to one endpoint. The Telegram bot token lives only in Apprise,
behind one named config key per sender.

<!-- dprint-ignore -->
!!! warning "Adoption status: blocked candidate (2026-12-30)"
    Do not deploy Apprise until the [Adoption Gate](#adoption-gate) clears.
    The pinned image has three fixable HIGH findings. Two are covered by
    [proposed exceptions](#proposed-exceptions) that the owner has not
    approved, and one is a [false positive](#setuptools-false-positive).
    Real delivery also needs the [Telegram DNS prerequisite](#telegram-dns-prerequisite).

## Why

Owner decisions of 2026-12-30:

- **D291.** Apprise API is the one-way alert relay to Telegram for Gatus,
    Alertmanager and Home Assistant. There is one endpoint, and the bot token
    stays in Apprise behind one named config key per sender.
- **Own app.** Apprise is its own TrueNAS app (`services/apprise`), not part
    of another stack (owner override).
- **Email stays.** Alertmanager keeps email as its direct backup receiver, so
    a broken relay never silences critical alerts.
- **D290.** OpenClaw bots use OpenClaw's own two-way Telegram channel, not
    Apprise. Apprise carries one-way alerts only, through a separate Telegram
    alerts bot that is never an OpenClaw bot.

## Compose Files

- [`services/apprise/compose.yaml`](https://github.com/DevSecNinja/truenas-apps/blob/main/services/apprise/compose.yaml):
    init, config renderer, Apprise and its egress proxy.
- `services/apprise/config/render_config.py`: renders the sender keys and
    logins.
- `services/apprise/config/squid/squid.conf`: Telegram-only egress allowlist.
- `services/apprise/secret.sops.env`: encrypted secrets; see [Secrets](#secrets).
- `services/traefik/compose.yaml`: Traefik joins the external
    `apprise-frontend` network.
- `truenas-apps.json`: registry key `apprise` (account `svc-app-apprise`,
    `admin_group_member: false`).
- `tests/apprise/compose.bats`: offline checks, run by the `apprise-tests`
    pre-commit hook.

## Access

There is no browser UI and no LAN route. The web UI is off
(`APPRISE_API_ONLY=yes`), and an anonymous request to `/` returns `401`. Only
senders reach Apprise, each through its own
[Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) pair.

| Surface | Configuration |
| - | - |
| Web UI | None |
| Ports | None published |
| Senders | One `apprise-api-<consumer>` router each on the `internal-api` entrypoint; see [Access Model](#access-model) |
| Gatus | Router `apprise-monitor` on the internal `monitoring` entrypoint; see [Health and Monitoring](#health-and-monitoring) |
| Homepage | `Apprise` tile (`sh-apprise-light`) in the Infrastructure group |

## Architecture

```mermaid
flowchart TD
    Init["apprise-init: own ./data/config"] -->|completed| Config["apprise-config: empty and render ./data/config"]
    Config -->|completed| App["apprise (healthy)"]
    Proxy["apprise-egress-proxy (healthy)"] --> App
```

### Services

All images are digest-pinned in Compose. Every container sets
`no-new-privileges`, `cap_drop: ALL`, a read-only root filesystem, a memory
limit and `pids_limit: 100`.

| Container | Image | Role and isolation |
| - | - | - |
| `apprise-init` | `docker.io/library/busybox:1.38.0` | Root one-shot, `network_mode: none`; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. Creates `./data/config`, chowns it recursively to `3152:3152` and sets mode `700`. Deletes nothing and never touches `./config` |
| `apprise-config` | `docker.io/caronc/apprise:2.4.0` | One-shot as `3152:3152`, `network_mode: none`, tmpfs `/tmp`. Runs `render_config.py`: validates the secrets, empties `/config`, then renders the sender keys and logins; see [Rendering](#rendering) |
| `apprise` | `docker.io/caronc/apprise:2.4.0` | Apprise API as `3152:3152`, memory `256m`, tmpfs `/tmp`, `/attach` and `/plugin`; `./data/config` mounted read-only. Started as non-root, the entrypoint skips its `useradd`/`usermod`/`chown` path, and supervisord, nginx and gunicorn all run as `3152` (verified) |
| `apprise-egress-proxy` | `docker.io/ubuntu/squid:7.2-26.04_edge` | Squid as `65534:65534`, Telegram-only allowlist; same pin and pattern as the [AirTrail egress proxy](airtrail.md#networks-and-egress). Stateless |

The `apprise` environment locks the API down:

| Setting | Effect |
| - | - |
| `APPRISE_STATEFUL_MODE=simple`, `APPRISE_CONFIG_LOCK=yes` | File-based keys; configs can't be saved, viewed or listed |
| `APPRISE_STATELESS_MODE=disabled` | A sender can't pass its own destination URLs |
| `APPRISE_ALLOW_SERVICES=tgram` | Telegram is the only notification service |
| `APPRISE_API_ONLY=yes`, `APPRISE_ADMIN=no` | No web UI, no admin pages |
| `APPRISE_AUTH_REQUIRED=yes`, no administrator password | Every request needs a sender login, and a login opens only its own key |
| `APPRISE_STORAGE_MODE=memory`, `APPRISE_ATTACH_SIZE=0` | No persistent storage, no attachments |
| `APPRISE_REMINDER_ENABLED=no`, `APPRISE_PRUNE_ENABLED=no` | No background jobs |
| `APPRISE_HTTP_REDIRECTS=no`, `APPRISE_RECURSION_MAX=0` | No redirects, no recursive Apprise calls |
| `APPRISE_WORKER_COUNT=1`, `STRICT_MODE=yes`, `IPV4_ONLY=yes` | One worker, strict parsing, IPv4 only |
| `HTTPS_PROXY`, `HTTP_PROXY` | `http://apprise-egress-proxy:3128`, the only route out |

### Rendering

`apprise-config` runs `config/render_config.py` with Apprise API's own storage
code (`api.utils.ConfigCache` and the Django password hasher). It fails the
deployment, without printing any value, when:

- `TELEGRAM_BOT_TOKEN` does not look like a BotFather token.
- `TELEGRAM_CHAT_IDS` is not 1 to 10 numeric IDs separated by commas
    (negative IDs are allowed for groups).
- A sender password is set but is not 32 to 128 letters and digits, or two
    senders share a password.

After validation it empties `/config`, so a sender whose password was removed
loses its key and login on the next deployment. For each sender with a
password it then writes:

| File | Content |
| - | - |
| `/config/<sender>.cfg` | `alerts=tgram://<token>/<chat ids...>` |
| `/config/.<sender>.lock` | Access `locked`, username `<sender>`, Django PBKDF2 hash of `<username>:<password>` |

An empty password disables that sender. With no password set, it prints
`no sender password is set` and Apprise starts without keys.

### Networks

All networks set `enable_ipv6: false` and have no fixed subnet.

| Network | Type | Members and purpose |
| - | - | - |
| `apprise-frontend` | `internal: true` | `apprise` and Traefik: the monitor router and the senders' `internal-api` routers |
| `apprise-egress` | `internal: true` | `apprise` and `apprise-egress-proxy` only |
| `apprise-proxy-out` | Bridge | `apprise-egress-proxy` only: the proxy's route out |
| None | `network_mode: none` | `apprise-init`, `apprise-config` |

### Volumes

| Host path | Container path | Owner |
| - | - | - |
| `./data` | `/data` in `apprise-init` | Root |
| `./data/config` | `/config` in `apprise-config` (read-write) and `apprise` (read-only) | `3152:3152`, mode `700` |
| `./config/render_config.py` | `/render/render_config.py` in `apprise-config`, read-only | Git |
| `./config/squid/squid.conf` | `/etc/squid/squid.conf` in `apprise-egress-proxy`, read-only | Git |

The stack has one `config.watch=config` label, on `apprise-config`. dccd
hashes all of `./config`, and a change recreates every service that carries
`config.sha256`: `apprise-config` and `apprise-egress-proxy`. See
[Config-Change Container Recreation](../ARCHITECTURE.md#config-change-container-recreation).

## Access Model

```mermaid
flowchart LR
    Sender["Sender"] -->|"api-consumer network"| EP["Traefik :8446 internal-api"]
    EP --> RTR["apprise-api-consumer: ClientIP, POST, exact /notify path"]
    RTR -->|"apprise-frontend"| App["apprise: sender login, locked key"]
    App -->|"apprise-egress"| Proxy["apprise-egress-proxy"]
    Proxy -->|"apprise-proxy-out"| TG["api.telegram.org:443"]
```

| Layer | Control |
| - | - |
| Router | `apprise-api-<consumer>` on the `internal-api` entrypoint, per the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) rules |
| Source pin | `ClientIP` on the consumer's own `api-<consumer>` `/29` |
| Method and path | `POST` on the exact path `/notify/<sender>` |
| Inner gate | Apprise's per-sender login (HTTP Basic) on a `locked` key |
| Tag | The request must carry the tag `alerts` |
| Destinations | Only the chat IDs in `TELEGRAM_CHAT_IDS`; stateless URLs are disabled |

The only other router is `apprise-monitor` on the `monitoring` entrypoint,
for Gatus.

### Verified Behaviour

Verified on 2026-12-30 in a disposable Podman Compose test with synthetic
secrets.

| Request | Result |
| - | - |
| Correct login and tag `alerts` | Reached Telegram: `424`, with Telegram answering `401` for the synthetic token, which proves the egress path |
| Wrong password, no auth, or another sender's key | `401` |
| No tag | `400` |
| Stateless `urls` | `403` |
| `/get` and `/add` (view or change config) | `403` |
| Anonymous `/` | `401` |
| Direct egress without the proxy | Fails, no route |
| Proxy to another host | Refused, logged as `DENIED CONNECT example.com:443` |

The bot token never appeared in any container log. Apprise logs the key name
on failures, for example `using KEY: gatus`. Key names are not secrets.
Rendering removed a sender's files when its password was emptied, and
validation rejected malformed inputs.

The exposure tier is `isolated` by the documented
[derivation rules](../ARCHITECTURE.md#exposure-tiers-and-likelihood): there is
no router on a client entrypoint and no published port, and `monitoring` and
`internal-api` are not client entrypoints. `scripts/image-exposure.sh` was not
run locally.

## Egress

`apprise-egress-proxy` allows only `CONNECT` to `api.telegram.org:443` at a
public address. It logs only refused requests, with method, domain and port,
never a path. The bot token is in the request path inside the TLS tunnel, so
the proxy never sees it.

### Telegram DNS Prerequisite

<!-- dprint-ignore -->
!!! danger "Blocker for real delivery"
    AdGuard blocked the `telegram` blocked service for every client, and the
    LAN resolver answered `0.0.0.0` for `api.telegram.org` (verified
    2026-12-30). Apprise can't deliver until
    [#1861](https://github.com/DevSecNinja/truenas-apps/pull/1861) is merged
    and deployed. Per the owner's decision D299 it removes `telegram` from
    `filtering.blocked_services.ids`.

To verify on `svlnas`, run this. It must not print `0.0.0.0`:

```sh
docker exec apprise-egress-proxy perl -MSocket -e 'print inet_ntoa(inet_aton("api.telegram.org")), "\n"'
```

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. All values are
user-supplied. Passwords use letters and digits only.

| Variable | Source | Purpose |
| - | - | - |
| `DOMAINNAME` | Shared value | `Host` of the monitor router and the Gatus `Host` header |
| `TELEGRAM_BOT_TOKEN` | BotFather | Alerts bot token; only Apprise holds it |
| `TELEGRAM_CHAT_IDS` | Telegram | Comma-separated numeric chat IDs, no spaces. The allowlist of destinations |
| `APPRISE_GATUS_PASSWORD` | Added by the Gatus sender PR | Login for key `gatus`; 32 to 128 letters and digits; the same value is in Gatus's own secret file |
| `APPRISE_ALERTMANAGER_PASSWORD` | Added by the Alertmanager sender PR | Login for key `alertmanager`; same rules |
| `APPRISE_HOME_ASSISTANT_PASSWORD` | Added by the Home Assistant sender PR | Login for key `home-assistant`; same rules |

None of the password variables are in `secret.sops.env` yet. Each sender's PR
adds its password to both secret files.

## Senders

| Sender | Key | Path | Status |
| - | - | - | - |
| Gatus | `gatus` | `/notify/gatus` | Next PR: Telegram through Apprise in addition to its current email and Home Assistant alerts |
| Alertmanager | `alertmanager` | `/notify/alertmanager` | Later, with the alerting stack (#1660 to #1665, #1783). Email stays its direct backup receiver |
| Home Assistant | `home-assistant` | `/notify/home-assistant` | Needs its own design; not part of this PR |

**Gatus.** A new `api-gatus` network, `172.30.100.184/29` (dynamic
`172.30.100.184/30`, Traefik `172.30.100.190`), and router
`apprise-api-gatus`.

**Home Assistant.** Production Home Assistant runs on a VM on VLAN50 and is
reached as `home.${DOMAINNAME}`. Gatus and Alertmanager call its webhooks
outbound from svlnas. The repository documents no path from production Home
Assistant into svlnas services today. Its sender needs:

- An `https` router with an outer gate. Home Assistant can't do Forward
    Auth, so the gate is a header secret matcher.
- `ClientIP` pinned to the Home Assistant VM, and exact `POST` on
    `/notify/home-assistant`.
- Its Apprise login.
- A verified firewall rule for VLAN50 to `svlnas:443`.

## Owner Setup

1. Create the alerts bot in Telegram with **@BotFather**: send `/newbot`,
    give a display name such as `Home Lab Alerts` and a username ending in
    `bot`, then copy the token. Send `/setjoingroups`, pick the bot and choose
    `Disable`, so nobody can add it to a group. This is a separate bot, never
    an OpenClaw bot.
2. Open a chat with the new bot and press **Start**. A bot can only message
    users who started it.
3. Find your chat ID. In Telegram Desktop, open **Settings > Advanced >
    Experimental settings** and enable **Show Peer IDs in Profile**, then
    open your own profile. The number shown is your user ID, which is the
    chat ID of your private chat with the bot. A group ID is negative and
    starts with `-100`.
4. Open a fresh PowerShell terminal in the repository checkout. While the PR
    is open, that is its worktree folder; the PR body gives the exact path.
    The DotfilesHelpers module provides `Invoke-SopsOp`, which opens the
    decrypted file in VS Code through `sops edit` with empty `NAME=` lines
    prefilled for the listed variables:

    ```powershell
    Invoke-SopsOp -File services/apprise/secret.sops.env -Variable DOMAINNAME,TELEGRAM_BOT_TOKEN,TELEGRAM_CHAT_IDS
    ```

    Fill in `DOMAINNAME=`, `TELEGRAM_BOT_TOKEN=` (as BotFather shows it) and
    `TELEGRAM_CHAT_IDS=` (one ID, or several separated by commas without
    spaces), then save and close the tab. Commit the re-encrypted file to the
    PR branch, signed.

## Rollout

<!-- dprint-ignore -->
!!! danger "Gated"
    Do not execute until the [Adoption Gate](#adoption-gate) clears and the
    [Telegram DNS prerequisite](#telegram-dns-prerequisite) is fixed.

Traefik already joins `apprise-frontend` as an external network, which the
`apprise` Custom App creates. Follow the order below. On `svlnas`, the aliases
from `/mnt/vm-pool/apps/scripts/aliases.sh` must already be sourced.

1. Pull and decrypt this app only:

    ```sh
    dccd-app apprise
    ```

    The first run reports that the TrueNAS app config directory for `apprise`
    is missing and skips deployment. This is expected. Do not use `dccd-all`
    for this first sync.
2. Provision the registry-declared account and dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh apprise
    ```

3. In the TrueNAS UI, create a **Custom App named `apprise`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/apprise/compose.yaml
    services: {}
    ```

4. Run the full deployment, so Traefik joins `apprise-frontend`:

    ```sh
    dccd-all
    ```

5. First-run checks:
    - `docker ps -a --filter name=apprise` shows `apprise` and
        `apprise-egress-proxy` healthy, and `apprise-config` exited with `0`.
    - `docker logs apprise-config` prints no `ERROR`. With no sender yet it
        prints `no sender password is set`.
    - Gatus shows the Apprise endpoint green.

A real Telegram test message comes with the Gatus sender PR. See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

## Health and Monitoring

| Check | What it proves |
| - | - |
| `apprise` healthcheck | An anonymous `GET /status` on loopback returns `401`: nginx, gunicorn and Django are up, and auth is still required |
| `apprise-egress-proxy` healthcheck | A request for a host that is not allowlisted is refused with `403` |
| Gatus | `http://172.30.100.6:8444/status` with `Host: apprise.${DOMAINNAME}`; conditions `[STATUS] == 401` and response time below 1000 ms; alerts `email` and `custom`, like the other apps |

The monitor router `apprise-monitor` matches
``Host(`apprise.${DOMAINNAME}`) && Path(`/status`) && Method(`GET`)`` on the
internal `monitoring` entrypoint with `chain-no-auth@file`; see
[Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint).

Logs: refused proxy requests appear in `docker logs apprise-egress-proxy` as
`DENIED <method> <domain>:<port>`. Denied sender calls appear in Traefik's
access log under the sender's router; see
[Internal API observability](../ARCHITECTURE.md#internal-api-observability).

## Backup and Recovery

There is no database and nothing to back up.

| Item | Where the truth lives |
| - | - |
| `./data/config` | Regeneratable: `apprise-config` rewrites it from SOPS on every deployment |
| Bot token, chat IDs, sender passwords | `secret.sops.env` in Git |
| The alerts bot | BotFather, in the owner's Telegram account |

`./data/config` holds the bot token in plain text (mode `700`, owner `3152`).
The vm-pool storage layers copy the dataset like any other; see the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

| Event | Recovery |
| - | - |
| Lost or corrupt `./data/config` | Redeploy |
| Bot token leaked | Revoke it in BotFather (`/revoke`), set the new token with `Invoke-SopsOp` (see [Owner Setup](#owner-setup)), commit and redeploy |
| Sender password leaked | Change it in both secret files and redeploy |
| Rebuild from scratch | Follow the [Rollout](#rollout); see also [Disaster Recovery](../DISASTER-RECOVERY.md) |

## Image Review and Adoption Gate

Reviewed **2026-12-30** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image | Flag | Confidence | Fixable HIGH/CRITICAL | Decision |
| - | - | - | - | - |
| `docker.io/caronc/apprise:2.4.0` | partial | medium | 3 HIGH: 2 Debian, 1 false positive | Blocked candidate; [exceptions proposed](#proposed-exceptions) |
| `docker.io/ubuntu/squid:7.2-26.04_edge` | n/a | n/a | n/a | Reused shared pin; see [AirTrail](airtrail.md#adoption-status-2026-12-16) |
| `docker.io/library/busybox:1.38.0` | n/a | n/a | n/a | Reused shared pin; see [AirTrail](airtrail.md#adoption-status-2026-12-16) |

### DHI Catalog

Checked 2026-12-30. The DHI catalog has no Apprise image:
`https://hub.docker.com/hardened-images/catalog/dhi/apprise` and
`.../dhi/apprise-api` return `404`. The stack uses the upstream image. Upstream
publishes no Alpine variant.

### Artifact

- **Image:**
    `docker.io/caronc/apprise:2.4.0@sha256:f45f635d939ec647b5f99a410020ee8fc17eea122290137072d3b5825af0703f`,
    index pushed 2026-12-06, the latest
    [release](https://github.com/caronc/apprise-api/releases/tag/v2.4.0).
- **Platforms:** `linux/amd64`
    `sha256:079d602826b34b5654fa4f386c08f4a9da775618c01d0dde5d69239df442efa5`,
    `linux/arm64`
    `sha256:474d1c8992f0ce7002002f786c8278487ab5efcf2af8864e1300550c01f11924`.
- **Contents:** base `python:3.14-slim` (Debian 13.8); apprise 2.4.0, Django
    6.1.4, supervisor 4.3.0, gunicorn 27.0.1, pip 26.3. The Dockerfile runs
    `apt-get upgrade` at build time.

### Scan

Trivy 0.77.0, remote image source, `linux/amd64` only (svlnas), 2026-12-30.
Counts are raw entries.

| Layer | CRITICAL | HIGH | MEDIUM | LOW | UNKNOWN |
| - | - | - | - | - | - |
| OS (Debian 13.8) | 0 | 73 | 180 | 184 | 42 |
| Python | 0 | 1 | 1 | 1 | 0 |

Almost every OS HIGH has no fixed version. The fixable HIGH findings:

| CVE | Packages | Fixed in | Treatment |
| - | - | - | - |
| CVE-2026-136270 (glibc) | `libc6`, `libc-bin` 2.41-12+deb13u5 | 2.41-12+deb13u6 | [Proposed exception](#proposed-exceptions) |
| CVE-2026-150246 (shadow) | `login.defs`, `passwd` 1:4.17.4-2+deb13u1 | 1:4.17.5-0+deb13u1 | [Proposed exception](#proposed-exceptions) |
| CVE-2025-47273 (setuptools) | `setuptools` 70.3.0 | 78.1.1 | [False positive](#setuptools-false-positive) |

The `edge` build
(`sha256:522468e231d9150135229fa2e594a02d8c9308d1a15c63da077dd22593578bea`,
2026-12-29, not a release) carries both Debian fixes. Only the setuptools
false positive remains there, so the next upstream release should need no
exception.

### Setuptools False Positive

Not an exception. Trivy reads CVE-2025-47273 from pip's vendored SBOM
(`pip/_vendor/bom.cdx.json`), which describes the vendored `pkg_resources`.
`setuptools` is not installed in the image (`importlib` `find_spec` returns
`None`), and no `package_index.py` exists in the image.

### Upstream Maintenance

**Flag: partial. Confidence: medium.**

| Area | Evidence |
| - | - |
| Dependency tracking | The [Dependabot config](https://github.com/caronc/apprise-api/blob/master/.github/dependabot.yml) covers GitHub Actions only, not pip or the base image |
| Effective delivery | Base and OS packages are refreshed by release rebuilds: releases on 2026-10-03, 2026-10-24, 2026-11-08, 2026-11-22 and 2026-12-06 |
| Security work | Active development with merged hardening, for example PR #403 "Enforce HTTPPolicy" (2026-12-18), #404 "Prevent Locked Configuration Details From Leaking Through Logs" (2026-12-17) and #405 (2026-12-18) |
| Published policies | [`SECURITY.md`](https://github.com/caronc/apprise-api/blob/master/SECURITY.md) supports only the latest release and offers private reporting |
| Gaps | No published EOL policy. The image is rebuilt only on release, so OS fixes wait for the next release (24 days since 2.4.0 at review) |

### Proposed Exceptions

Owner decision **D295** is pending. The owner can approve these exceptions,
or wait for the next upstream release, which should clear both findings.

```text
Status:            PROPOSED - NOT APPROVED
Image:             docker.io/caronc/apprise:2.4.0@sha256:f45f635d939ec647b5f99a410020ee8fc17eea122290137072d3b5825af0703f
                   (linux/amd64 sha256:079d602826b34b5654fa4f386c08f4a9da775618c01d0dde5d69239df442efa5)
Covers:            CVE-2026-136270 in libc6 and libc-bin 2.41-12+deb13u5
Does not cover:    any other finding or digest
Impact:            a crafted OUTPUT_CHARSET passed to a setuid (AT_SECURE) program can escalate privileges
Exposure:          isolated (no client router or published port; reachable only from Traefik through the
                   monitoring entrypoint and the senders' internal-api routers)
Reachability:      not reachable: the processes run as non-root 3152 with no-new-privileges and cap_drop ALL,
                   so setuid binaries can't gain privileges, and an attacker would first need code execution
                   in the container
Exploitation:      Not in CISA KEV; EPSS 0.0025 (2026-12-30)
Likelihood:        low
Risk:              low
Compensating:      non-root, no-new-privileges, cap_drop ALL, read-only root, no shell route in
Proposed expiry:   2027-03-30 or the next upstream release, whichever comes first
Approved by:
Approval date:
Review date:
```

```text
Status:            PROPOSED - NOT APPROVED
Image:             docker.io/caronc/apprise:2.4.0@sha256:f45f635d939ec647b5f99a410020ee8fc17eea122290137072d3b5825af0703f
                   (linux/amd64 sha256:079d602826b34b5654fa4f386c08f4a9da775618c01d0dde5d69239df442efa5)
Covers:            CVE-2026-150246 in login.defs and passwd 1:4.17.4-2+deb13u1
Does not cover:    any other finding or digest
Impact:            a local attacker controlling an argument a privileged process passes to usermod can, with a
                   symlink race, overwrite the password file and gain root
Exposure:          isolated (no client router or published port; reachable only from Traefik through the
                   monitoring entrypoint and the senders' internal-api routers)
Reachability:      not reachable: the entrypoint calls useradd and usermod only when started as root, and the
                   container starts as 3152; no privileged process passes attacker data to usermod
Exploitation:      Not in CISA KEV; EPSS 0.0047 (2026-12-30)
Likelihood:        low
Risk:              low
Compensating:      non-root, no-new-privileges, cap_drop ALL, read-only root, no shell route in
Proposed expiry:   2027-03-30 or the next upstream release, whichever comes first
Approved by:
Approval date:
Review date:
```

### Adoption Gate

Apprise stays a blocked candidate until both hold:

1. **Image.** The owner approves both [proposed exceptions](#proposed-exceptions)
    (D295), or an upstream release without fixable HIGH/CRITICAL findings
    replaces the pin after a fresh review.
2. **Soak.** Waived for the pinned digest; see [Soak Waiver](#soak-waiver).

Real delivery also needs the
[Telegram DNS prerequisite](#telegram-dns-prerequisite).

## Soak Waiver

The owner waived the 14-day soak for Apprise on 2026-12-30: "No need to soak
this, one-time approval for apprise."

- The waiver is bound to the single digest
    `docker.io/caronc/apprise:2.4.0@sha256:f45f635d939ec647b5f99a410020ee8fc17eea122290137072d3b5825af0703f`.
    That digest was pushed 2026-12-06, so it is already 24 days old.
- It covers only the soak, not the vulnerability scan or the DHI or upstream
    choice.
- Every later tag or digest soaks normally. The image is on Docker Hub, so
    Renovate's native `minimumReleaseAge` applies and no ledger entry is
    needed.

## Upgrade Notes

- **Image updates:** Renovate updates the tag and digest. On each update,
    re-scan the exact digest and drop the exceptions the new digest fixes.
- **Access model:** re-run the [access-model checks](#verified-behaviour):
    auth required, locked keys, stateless mode disabled.
- **Storage format:** check the release notes for changes to the config
    storage format. `render_config.py` uses `api.utils.ConfigCache` and
    `api.auth.Authentication`, which are internal Apprise API interfaces.
