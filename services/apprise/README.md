# Apprise

[Apprise API](https://github.com/caronc/apprise-api) is the self-hosted,
one-way alert relay to Slack. Gatus and Alertmanager send their alerts to one
endpoint, and Apprise posts them to the `#alerts` channel. Home Assistant
sends its non-urgent notifications through the same relay to `#home`. The
Slack bot token lives only in Apprise, behind one named config key per sender.

<!-- dprint-ignore -->
!!! warning "Adoption status: blocked candidate (2026-12-30)"
    Do not deploy Apprise until the [Adoption Gate](#adoption-gate) clears.
    The pinned image has three fixable HIGH findings. Two are covered by
    [proposed exceptions](#proposed-exceptions) that the owner has not
    approved, and one is a [false positive](#setuptools-false-positive).

## Why

Owner decisions of 2026-12-30:

- **D291.** Apprise API is the one-way alert relay for Gatus, Alertmanager
    and Home Assistant, to Slack per D300. There is one endpoint, and the bot
    token stays in Apprise behind one named config key per sender.
- **D300.** "Lets go with Slack." Slack replaced Telegram as the relay's
    target. Apprise uses its own Slack app, `Home Lab alerts`, defined by
    `services/apprise/slack-app-manifest.json`. Every one-way alert sender
    posts to one `#alerts` channel, and the message title names the sender,
    for example `Home Lab: Gatus`. One channel means less to maintain
    (coordinator decision under D300).
- **D302.** "D302 yes". Home Assistant sends its non-urgent notifications,
    such as failed backups, available updates, low batteries and offline
    devices, to a `#home` Slack channel through Apprise, using Home
    Assistant's built-in Apprise integration. Time-critical notifications stay
    on Home Assistant's push notifications. The owner creates `#home` and
    invites the bot there too.
- **Own app.** Apprise is its own TrueNAS app (`services/apprise`), not part
    of another stack (owner override).
- **Email stays.** Alertmanager keeps email as its direct backup receiver, so
    a broken relay never silences critical alerts.
- **D290.** OpenClaw agents use their own two-way Slack app, with one channel
    per bot, never the Apprise app. Apprise carries one-way alerts only.

## Compose Files

- `services/apprise/compose.yaml`: init, config renderer, Apprise and its
    egress proxy.
- `services/apprise/config/render_config.py`: renders the sender keys and
    logins.
- `services/apprise/config/squid/squid.conf`: Slack-only egress allowlist.
- `services/apprise/slack-app-manifest.json`: the `Home Lab alerts` Slack app;
    see [Slack App](#slack-app).
- `services/apprise/secret.sops.env`: encrypted secrets; see [Secrets](#secrets).
- `services/traefik/compose.yaml`: Traefik joins the external
    `apprise-frontend` and `api-gatus` networks.
- `services/_bootstrap/compose.yaml`: creates `api-gatus`.
- `services/gatus/config/config.yaml`: Gatus's `n8n` alert provider; see
    [Senders](#senders).
- `services/adguard/config/unbound/conf.d/a-records.conf`: the internal
    `apprise.${DOMAINNAME}` record for Home Assistant's route.
- `truenas-apps.json`: registry key `apprise` (account `svc-app-apprise`,
    `admin_group_member: false`).
- `tests/apprise/compose.bats`: offline checks, run by the `apprise-tests`
    pre-commit hook.

## Access

There is no browser UI. The web UI is off (`APPRISE_API_ONLY=yes`), and an
anonymous request to `/` returns `401`. Only senders reach Apprise. Container
senders use their own
[Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) pair. Home
Assistant runs on a VM, so it uses the only LAN route: one router on the
`https` entrypoint, gated by the Home Assistant VM's address and a header
secret.

| Surface | Configuration |
| - | - |
| Web UI | None |
| Ports | None published |
| Senders | One `apprise-api-<consumer>` router per container sender on the `internal-api` entrypoint; `apprise-api-gatus` is live. See [Access Model](#access-model) and [Senders](#senders) |
| Home Assistant | Router `apprise-home-rtr` on the `https` entrypoint at `apprise.${DOMAINNAME}`, gated by `ClientIP` on the Home Assistant VM and a header secret; see [Access Model](#access-model) |
| DNS | `apprise.${DOMAINNAME}` resolves internally to `${IP_SVLNAS}` (AdGuard's Unbound `a-records.conf`) |
| Gatus | Router `apprise-monitor` on the internal `monitoring` entrypoint; see [Health and Monitoring](#health-and-monitoring) |
| Homepage | `Apprise` tile (`sh-apprise-light`) in the Infrastructure group, description "Alert relay to Slack" |

## Architecture

```mermaid
flowchart TD
    Init["apprise-init: own ./data/config"] -->|completed| Config["apprise-config: render ./data/config"]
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
| `apprise-config` | `docker.io/caronc/apprise:2.4.0` | One-shot as `3152:3152`, `network_mode: none`, tmpfs `/tmp`. Runs `render_config.py`: validates the secrets, then renders the sender keys and logins in place; see [Rendering](#rendering) |
| `apprise` | `docker.io/caronc/apprise:2.4.0` | Apprise API as `3152:3152`, memory `256m`, tmpfs `/tmp`, `/attach` and `/plugin`; `./data/config` mounted read-only. Started as non-root, the entrypoint skips its `useradd`/`usermod`/`chown` path, and supervisord, nginx and gunicorn all run as `3152` (verified) |
| `apprise-egress-proxy` | `docker.io/ubuntu/squid:7.2-26.04_edge` | Squid as `65534:65534`, Slack-only allowlist; same pin and pattern as the [AirTrail egress proxy](airtrail.md#networks-and-egress). Stateless |

The `apprise` environment locks the API down:

| Setting | Effect |
| - | - |
| `APPRISE_STATEFUL_MODE=simple`, `APPRISE_CONFIG_LOCK=yes` | File-based keys; configs can't be saved, viewed or listed |
| `APPRISE_STATELESS_MODE=disabled` | A sender can't pass its own destination URLs |
| `APPRISE_ALLOW_SERVICES=slack` | Slack is the only notification service |
| `APPRISE_API_ONLY=yes`, `APPRISE_ADMIN=no` | No web UI, no admin pages |
| `APPRISE_AUTH_REQUIRED=yes`, no administrator password | Every request needs a sender login, and a login opens only its own key |
| `APPRISE_STORAGE_MODE=memory`, `APPRISE_ATTACH_SIZE=0` | No persistent storage, no attachments |
| `APPRISE_REMINDER_ENABLED=no`, `APPRISE_PRUNE_ENABLED=no` | No background jobs |
| `APPRISE_HTTP_REDIRECTS=no` | No redirects |
| `APPRISE_RECURSION_MAX=1` | Home Assistant's Apprise client sends `X-Apprise-Recursion-Count: 1`; a higher count is refused with `406`. Safe because Apprise can only call Slack, never itself |
| `APPRISE_WORKER_COUNT=1`, `STRICT_MODE=yes`, `IPV4_ONLY=yes` | One worker, strict parsing, IPv4 only |
| `HTTPS_PROXY`, `HTTP_PROXY` | `http://apprise-egress-proxy:3128`, the only route out |

### Rendering

`apprise-config` runs `config/render_config.py` with Apprise API's own storage
code (`api.utils.ConfigCache` and the Django password hasher). It fails the
deployment, without printing any value, when:

- `SLACK_BOT_TOKEN` is not a Slack bot token (`xoxb-...`). Any other token
    type is rejected, for example a user token (`xoxp-...`).
- `SLACK_CHANNEL_ID` is not a channel ID: `C` (public) or `G` (private),
    then 8 to 12 capital letters and digits. A channel name such as `#alerts`
    is rejected, because channels can be renamed.
- A sender password is set but is not 32 to 128 letters and digits, or two
    senders share a password.
- A sender password is set but that sender's channel ID is missing or
    malformed, for example `SLACK_HOME_CHANNEL_ID` for `home`.
- `APPRISE_HOME_PASSWORD` is set and `APPRISE_HOME_GATE_TOKEN` is not 48 to
    128 letters and digits, or equals a sender password.
- `APPRISE_HOME_PASSWORD` is set and `HOME_ASSISTANT_IP` is not a private IPv4
    address.

The last two values belong to Home Assistant's Traefik route, not to Apprise.
Checking them here makes a missing value fail the deploy instead of leaving
the route broken.

| Key | Password | Channel ID | Channel |
| - | - | - | - |
| `gatus` | `APPRISE_GATUS_PASSWORD` | `SLACK_CHANNEL_ID` | `#alerts` |
| `alertmanager` | `APPRISE_ALERTMANAGER_PASSWORD` | `SLACK_CHANNEL_ID` | `#alerts` |
| `home` | `APPRISE_HOME_PASSWORD` | `SLACK_HOME_CHANNEL_ID` | `#home` |

After validation it writes, for each sender with a password, the files below.
Apprise API writes each one to a temporary name and renames it into place, so
the running `apprise` keeps reading complete keys and logins while a redeploy
re-renders them. A sender whose password was removed then loses its login and
key (`.<sender>.lock`, `<sender>.cfg`) on that deployment.

| File | Content |
| - | - |
| `/config/<sender>.cfg` | `alerts=slack://<bot token>/+<channel id>` with the sender's own channel ID; `+` marks a channel ID in Apprise's Slack plugin |
| `/config/.<sender>.lock` | Access `locked`, username `<sender>`, Django PBKDF2 hash of `<username>:<password>` |

An empty password disables that sender. With no password set, it prints
`no sender password is set` and Apprise starts without keys. With a sender
set, it prints only key names, for example
`apprise-config: rendered keys gatus, home (tag alerts)`.

### Networks

All networks set `enable_ipv6: false` and have no fixed subnet.

| Network | Type | Members and purpose |
| - | - | - |
| `apprise-frontend` | `internal: true` | `apprise` and Traefik: the monitor router, the senders' `internal-api` routers and `apprise-home-rtr` |
| `apprise-egress` | `internal: true` | `apprise` and `apprise-egress-proxy` only |
| `apprise-proxy-out` | Bridge | `apprise-egress-proxy` only: the proxy's route out |
| None | `network_mode: none` | `apprise-init`, `apprise-config` |

Traefik reaches `apprise` over `apprise-frontend` for every router. Senders
never join `apprise-frontend`: Gatus reaches Traefik over its own `api-gatus`
network, which `_bootstrap` creates, and Home Assistant reaches Traefik's
`https` entrypoint over the LAN. Traefik forwards the call to Apprise.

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

Container senders reach Apprise through the Internal API gateway:

```mermaid
flowchart LR
    Sender["Sender"] -->|"api-consumer network"| EP["Traefik :8446 internal-api"]
    EP --> RTR["apprise-api-consumer: ClientIP, POST, exact /notify path"]
    RTR -->|"apprise-frontend"| App["apprise: sender login, locked key"]
    App -->|"apprise-egress"| Proxy["apprise-egress-proxy"]
    Proxy -->|"apprise-proxy-out"| Slack["slack.com:443"]
```

Production Home Assistant runs on VMs on VLAN50, not as a container on
svlnas, so an `api-<consumer>` network can't reach it. The repository
documents no other inbound HTTP path from it to svlnas: it uses svlnas only
through published ports (MQTT 1883, Matter 5580), and Gatus and Alertmanager
call it outbound at `home.${DOMAINNAME}`. Home Assistant gets one LAN router
on Traefik's `https` entrypoint instead. It can't do Forward Auth, so the
outer gate is a header secret:

```mermaid
flowchart LR
    HA["Home Assistant VM, VLAN50"] -->|"LAN"| EP["Traefik :443 https"]
    EP --> RTR["apprise-home-rtr: ClientIP, header secret, POST /notify, key home"]
    RTR -->|"apprise-frontend, gate header removed"| App["apprise: home login, locked key"]
    App -->|"egress proxy"| Slack["slack.com:443"]
```

| Layer | Control |
| - | - |
| Router | `apprise-api-<consumer>` on the `internal-api` entrypoint, per the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) rules |
| Source pin | `ClientIP` on the consumer's own `api-<consumer>` `/29` |
| Method and path | `POST` on the exact path `/notify/<sender>` |
| Home Assistant router | `apprise-home-rtr` on the `https` entrypoint: ``Host(`apprise.${DOMAINNAME}`)``, `POST` on the exact path `/notify`, access logs and metrics on |
| Home Assistant source pin | `ClientIP` on `${HOME_ASSISTANT_IP}/32`, the Home Assistant VM. Without the value it falls back to `0.0.0.0/32`, which matches no caller |
| Header secret | `X-Apprise-Gate` must equal `APPRISE_HOME_GATE_TOKEN`. A `HeaderRegexp` guard requires 48 to 128 letters and digits, so a missing secret never matches. This is the router's outer gate under the [outer-gate rule](../ARCHITECTURE.md#exposure-tiers-and-likelihood) |
| Key header | `X-Apprise-Config-ID` must be `home`, so the route opens no other key |
| Header strip | `apprise-home-strip` removes `X-Apprise-Gate` before the request reaches Apprise, after `chain-internal-api-apprise@file` (strict encoded characters, identity headers stripped, rate limit) |
| Inner gate | Apprise's per-sender login (HTTP Basic) on a `locked` key |
| Tag | The request must carry the tag `alerts` |
| Destinations | Only the sender's own channel: `SLACK_CHANNEL_ID` for `gatus` and `alertmanager`, `SLACK_HOME_CHANNEL_ID` for `home`. Stateless URLs are disabled |
| Bot scope | `chat:write` only: the token can post to channels the bot was invited to and can't read anything |

Without both `HOME_ASSISTANT_IP` and `APPRISE_HOME_GATE_TOKEN`, the Home
Assistant route stays closed. The gate token is part of the router label, so
like other header secrets it is readable through `docker inspect`; see
[Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint).
The `ClientIP` pin and the `home` login are not in any label.

The only other router is `apprise-monitor` on the `monitoring` entrypoint,
for Gatus.

### Verified Behaviour

Verified on 2026-12-30 in a disposable Podman Compose test with synthetic
secrets. The test built the token at runtime.

| Request | Result |
| - | - |
| Correct login and tag `alerts` | Reached Slack through the proxy: Slack answered for the synthetic token and Apprise returned `424` (`Failed to send to Slack`), which proves the egress path |
| Wrong password, no auth, or another sender's key | `401` |
| No tag | `400` |
| Stateless `urls` | `403` |
| `/get` and `/add` (view or change config) | `403` |
| Anonymous `/` | `401` |
| Direct egress without the proxy | Fails, no route |
| Proxy to another host | Refused, logged as `DENIED CONNECT example.com:443` |

The bot token never appeared in any container log. Rendering logged only key
names and the tag. Apprise logs the key name on failures, for example
`using KEY: gatus`. Key names are not secrets. Rendering removed a sender's
files when its password was emptied, and validation rejected malformed inputs
without printing their values.

The Gatus path was verified end to end on 2026-12-30 in a second disposable
Podman test: Traefik v3.7.21 with the `apprise-api-gatus` rule copied
verbatim, Gatus v5.38.0, the Apprise stack with the Slack target and synthetic
secrets.

| Request | Result |
| - | - |
| Gatus `n8n` alert for a synthetic failing endpoint | Traefik routed it from `172.30.100.187` through `apprise-api-gatus` to Apprise, which reached Slack through the proxy. Slack rejected the synthetic token, and Gatus logged the `424` (`Failed to send to Slack`) |
| Another key's path, `GET`, or `/status` through the gateway | `404` from Traefik |
| A caller outside `api-gatus` | `404` from Traefik |
| Correct path without the login | `401` from Apprise |

`APPRISE_GATUS_PASSWORD` never appeared in any log.

The Home Assistant path was verified on 2026-12-30 in another disposable
Podman test: Traefik v3.7.21 with the `apprise-home-rtr` rule exactly as
Compose interpolates it, the Apprise stack, and a stand-in Home Assistant
container at the pinned address running the Apprise CLI with
`apprise://home:<password>@apprise.<domain>/home?tags=alerts&+X-Apprise-Gate=<token>`.
The CLI from the Apprise 2.4.0 image sends the same API v2 request as the
apprise 2.1.0 bundled with Home Assistant.

| Request | Result |
| - | - |
| Correct request | Routed by `apprise-home-rtr` to key `home`, which reached Slack through the proxy; Apprise returned `424` for the synthetic Slack token |
| No gate header, or a wrong gate | `404` from Traefik |
| Another key (`gatus`) in `X-Apprise-Config-ID` | `404` from Traefik |
| A caller from another address | `404` from Traefik |
| Wrong password | `401` from Apprise |
| `X-Apprise-Recursion-Count: 1` from the client | Accepted |

Neither `APPRISE_HOME_PASSWORD` nor `APPRISE_HOME_GATE_TOKEN` appeared in any
log.

The exposure tier is `private` by the documented
[derivation rules](../ARCHITECTURE.md#exposure-tiers-and-likelihood):
`apprise-home-rtr` is a router on the `https` client entrypoint on svlnas,
whose reach is private, and its header secret is an outer gate. `monitoring`
and `internal-api` are not client entrypoints, and no port is published. The
tier was `isolated` until the Home Assistant sender added that router.
`scripts/image-exposure.sh` was not run locally.

## Egress

`apprise-egress-proxy` allows only `CONNECT` to `slack.com:443` at a public
address. It logs only refused requests, with method, domain and port, never a
path. Apprise posts to `https://slack.com/api/chat.postMessage` with the token
in an `Authorization: Bearer` header inside the TLS tunnel, so the proxy never
sees the token.

### Egress Verification

`slack.com` resolves normally; the proxy reached it on 2026-12-30. To check on
`svlnas`, run this. It must print a public address:

```sh
docker exec apprise-egress-proxy perl -MSocket -e 'print inet_ntoa(inet_aton("slack.com")), "\n"'
```

## Slack App

`services/apprise/slack-app-manifest.json` defines the `Home Lab alerts` app,
used by Apprise only.

| Setting | Value |
| - | - |
| Bot scopes | `chat:write` only. No read scopes and no `chat:write.public`: the bot is invited to `#alerts` instead |
| Socket mode, events, interactivity | None |
| Org deploy, token rotation | Off |
| Token | Bot User OAuth Token (`xoxb-...`); it can post and can't read anything |

OpenClaw gets its own two-way Slack app and never uses this one.

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. All values are
user-supplied. Passwords and the gate token use letters and digits only.

| Variable | Source | Purpose |
| - | - | - |
| `DOMAINNAME` | Shared value | `Host` of the monitor router and `apprise-home-rtr`, and the Gatus `Host` header |
| `SLACK_BOT_TOKEN` | Slack app, **Install App** page | Bot User OAuth Token (`xoxb-...`); only Apprise holds it. The renderer rejects any other token type |
| `SLACK_CHANNEL_ID` | Slack channel details | ID of `#alerts` (`C...`, or `G...` for a private channel), not its name. Destination of `gatus` and `alertmanager` |
| `SLACK_HOME_CHANNEL_ID` | Slack channel details | ID of `#home`, not its name. Destination of `home`; required when `APPRISE_HOME_PASSWORD` is set |
| `APPRISE_GATUS_PASSWORD` | Owner-generated | Login for key `gatus`; 32 to 128 letters and digits; the same value must be in `services/gatus/secret.sops.env` |
| `APPRISE_ALERTMANAGER_PASSWORD` | Added by the Alertmanager sender PR | Login for key `alertmanager`; same rules |
| `APPRISE_HOME_PASSWORD` | Owner-generated | Login for key `home`; same rules. Home Assistant holds the same value in its `secrets.yaml` |
| `APPRISE_HOME_GATE_TOKEN` | Owner-generated | Header secret of `apprise-home-rtr`, sent by Home Assistant as `X-Apprise-Gate`; 48 to 128 letters and digits, different from every password |
| `HOME_ASSISTANT_IP` | Owner-supplied | Private IPv4 address of the Home Assistant VM; the `ClientIP` pin of `apprise-home-rtr` |

The Gatus sender uses `APPRISE_GATUS_PASSWORD`. The owner adds it to both
secret files; see [Owner Setup](#owner-setup). Until then, Apprise renders no
`gatus` key and Gatus's `n8n` alerts fail, while its email and Home Assistant
alerts are unaffected. The Alertmanager sender's PR adds its password to both
secret files the same way. Home Assistant's configuration lives outside this
repository, so its password and gate token go in `secret.sops.env` and in
Home Assistant's own `secrets.yaml`; see
[Home Assistant Configuration](#home-assistant-configuration).

## Senders

| Sender | Key | Path | Channel | Status |
| - | - | - | - | - |
| Gatus | `gatus` | `/notify/gatus` | `#alerts` | Live: Gatus's `n8n` alert provider posts to Slack through Apprise, in addition to its email and Home Assistant alerts |
| Alertmanager | `alertmanager` | `/notify/alertmanager` | `#alerts` | Later, with the alerting stack (#1660 to #1665, #1783). Email stays its direct backup receiver |
| Home Assistant | `home` | `/notify` with `X-Apprise-Config-ID: home` | `#home` | Designed (D302): non-urgent notifications over `apprise-home-rtr`. The Home Assistant side is applied in `DevSecNinja/home-assistant-config` |

**Gatus.** Gatus allows only one `custom` alert provider, which the Home
Assistant webhook uses, so it sends to Apprise through its `n8n` provider, a
plain JSON webhook `POST`. Email and the Home Assistant webhook don't depend on
Apprise, so a broken relay never silences Gatus alerts. The alert lists and
thresholds are in [Gatus: Alerting](gatus.md#alerting).

| Part | Value |
| - | - |
| Gatus `webhook-url` | `http://gatus:${APPRISE_GATUS_PASSWORD}@apprise.internal-api:8446/notify/gatus?tag=alerts&:message=body` |
| Login | URL userinfo, which Go's HTTP client sends as a Basic `Authorization` header, never in the request line. Traefik's access log drops the query string and the `Authorization` header |
| Mapping | `:message=body` maps the n8n `message` field to the Apprise body; the title is `Home Lab: Gatus`; `tag=alerts` is the required tag |
| Network | `api-gatus` from `_bootstrap`: internal, IPv4 only, `172.30.100.184/29`, dynamic `172.30.100.184/30`. Traefik joins at `172.30.100.190` with alias `apprise.internal-api` |
| Router | `apprise-api-gatus` on `internal-api`: ``Host(`apprise.internal-api`) && ClientIP(`172.30.100.184/29`) && Method(`POST`) && Path(`/notify/gatus`)``, access logs and metrics on |
| Chain | `chain-internal-api-apprise@file`: strict encoded characters, identity headers stripped, rate limit. No Host rewrite, because Apprise ignores `Host` |
| Apprise | Still requires the `gatus` login on its locked key and the `alerts` tag |

**Home Assistant.** Production Home Assistant runs on VMs on VLAN50 and is
reached as `home.${DOMAINNAME}`. Under D302 it sends non-urgent
notifications, such as failed backups, available updates, low batteries and
offline devices, to `#home`. Time-critical notifications stay on Home
Assistant's push notifications. The route and its gates are in
[Access Model](#access-model).

| Part | Value |
| - | - |
| Client | Home Assistant's built-in Apprise integration, which bundles apprise 2.1.0. Its `apprises://` client sends `POST /notify` (API v2) with the key in `X-Apprise-Config-ID`, Basic auth from the URL userinfo, and `+X-Apprise-Gate=<token>` as a custom header |
| Name | `apprise.${DOMAINNAME}`, an internal A record for `${IP_SVLNAS}` |
| Router | `apprise-home-rtr` on `https`, with the rule below; access logs and metrics on |
| Chain | `chain-internal-api-apprise@file`, then `apprise-home-strip`, which removes `X-Apprise-Gate` |
| Apprise | Still requires the `home` login on its locked key and the `alerts` tag. `APPRISE_RECURSION_MAX=1` accepts the client's `X-Apprise-Recursion-Count: 1` |
| Firewall | The Home Assistant VM on VLAN50 must reach svlnas on TCP 443. This repository can't enforce the router firewall; see [Owner Setup](#owner-setup) |

The router rule after Compose interpolation, with variable names in place of
the values:

```text
Host(`apprise.${DOMAINNAME}`) && ClientIP(`${HOME_ASSISTANT_IP}/32`) && Method(`POST`) && Path(`/notify`) && Header(`X-Apprise-Config-ID`, `home`) && Header(`X-Apprise-Gate`, `${APPRISE_HOME_GATE_TOKEN}`) && HeaderRegexp(`X-Apprise-Gate`, `^[A-Za-z0-9]{48,128}$`)
```

### Home Assistant Configuration

The owner applies this in `DevSecNinja/home-assistant-config`, not in this
repository. In `configuration.yaml`:

```yaml
notify:
  - name: slack_home
    platform: apprise
    url: !secret apprise_home_url
```

In `secrets.yaml`, with the values from `services/apprise/secret.sops.env`:

```yaml
apprise_home_url: "apprises://home:<APPRISE_HOME_PASSWORD>@apprise.<your domain>/home?tags=alerts&+X-Apprise-Gate=<APPRISE_HOME_GATE_TOKEN>"
```

Automations call `notify.slack_home` for non-urgent events. Time-critical
notifications keep using Home Assistant's push notifications.

## Owner Setup

1. At <https://api.slack.com/apps> choose **Create New App > From a
    manifest**, pick the workspace, paste the contents of
    `services/apprise/slack-app-manifest.json` on the **JSON** tab, review and
    **Create**.
2. Open **Install App > Install to Workspace** and allow. Copy the **Bot User
    OAuth Token** (starts with `xoxb-`).
3. Create the `#alerts` channel if it doesn't exist, then invite the bot in
    that channel: `/invite @Home Lab alerts`.
4. Get the channel ID: open the channel, click its name, and copy the
    **Channel ID** at the bottom of the **About** tab (starts with `C`).
5. Open a fresh PowerShell terminal in the repository checkout. While the PR
    is open, that is its worktree folder; the PR body gives the exact path.
    The DotfilesHelpers module provides `Invoke-SopsOp`, which opens the
    decrypted file in VS Code through `sops edit` with empty `NAME=` lines
    prefilled for the listed variables:

    ```powershell
    Invoke-SopsOp -File services/apprise/secret.sops.env -Variable DOMAINNAME,SLACK_BOT_TOKEN,SLACK_CHANNEL_ID
    ```

    Fill in `DOMAINNAME=`, `SLACK_BOT_TOKEN=` (the `xoxb-` token) and
    `SLACK_CHANNEL_ID=` (the channel ID, not the name), then save and close
    the tab. The agent commits the re-encrypted file.
6. For the Gatus sender, generate one random password of 32 to 128 letters
    and digits, without symbols. Add the same value to both secret files:

    ```powershell
    Invoke-SopsOp -File services/apprise/secret.sops.env -Variable APPRISE_GATUS_PASSWORD
    Invoke-SopsOp -File services/gatus/secret.sops.env -Variable APPRISE_GATUS_PASSWORD
    ```

    Fill in `APPRISE_GATUS_PASSWORD=` in each, then save and close the tab.
    The agent commits both re-encrypted files.
7. For the Home Assistant sender (D302), create the `#home` channel, invite
    the bot there with `/invite @Home Lab alerts`, and copy its channel ID as
    in step 4.
8. In PowerShell 7 in the repository checkout, generate the `home` password
    (letters and digits only) to the clipboard, then open the secret file:

    ```powershell
    [System.Security.Cryptography.RandomNumberGenerator]::GetString('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789', 48) | Set-Clipboard
    Invoke-SopsOp -File services/apprise/secret.sops.env -Variable SLACK_HOME_CHANNEL_ID,APPRISE_HOME_PASSWORD,APPRISE_HOME_GATE_TOKEN,HOME_ASSISTANT_IP
    ```

    | Variable | What to fill in |
    | - | - |
    | `SLACK_HOME_CHANNEL_ID=` | The `#home` channel ID from step 7 |
    | `APPRISE_HOME_PASSWORD=` | Paste the clipboard |
    | `APPRISE_HOME_GATE_TOKEN=` | Run the first command again with a length of `64`, in a second PowerShell window if the first one is waiting for the editor, and paste the clipboard |
    | `HOME_ASSISTANT_IP=` | The private IPv4 address of the Home Assistant VM |

    Keep the password and the gate token for Home Assistant's `secrets.yaml`
    (see [Home Assistant Configuration](#home-assistant-configuration)), then
    save and close the tab. Clear the clipboard with
    `Set-Clipboard -Value ' '`. The agent commits the re-encrypted file.
9. On the router or UniFi firewall, verify that the Home Assistant VM on
    VLAN50 can reach svlnas on TCP 443. This repository can't enforce it.

If the token leaks, follow [Backup and Recovery](#backup-and-recovery).

## Rollout

<!-- dprint-ignore -->
!!! danger "Gated"
    Do not execute until the [Adoption Gate](#adoption-gate) clears.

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
    - `docker logs apprise-config` prints no `ERROR`. Without a sender
        password it prints `no sender password is set`.
    - Gatus shows the Apprise endpoint green.
    - The [egress verification](#egress-verification) prints a public
        address.

See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

### Gatus Sender Rollout

The Gatus sender needs `APPRISE_GATUS_PASSWORD` in both secret files (see
[Owner Setup](#owner-setup)) and the `api-gatus` network before Traefik and
Gatus redeploy. Traefik fails to start if an external network does not exist
yet. If the app rollout above has not run yet, run step 1 here before its
`dccd-all` step.

1. Create `api-gatus`:

    ```sh
    dccd-app _bootstrap
    ```

2. Deploy everything else:

    ```sh
    dccd-all
    ```

    The changed `gatus.alerts` labels recreate the affected containers on
    this run.
3. Checks:
    - `docker logs apprise-config` lists `gatus` in its `rendered keys`
        line, for example `apprise-config: rendered keys gatus (tag alerts)`.
    - `docker network inspect api-gatus` lists `gatus` and `traefik`.
    - On the next alert, the message reaches `#alerts`. If it doesn't, follow
        [Gatus: Checking Apprise Relay Delivery](gatus.md#checking-apprise-relay-delivery).

### Home Assistant Sender Rollout

The Home Assistant sender needs Owner Setup steps 7 to 9. If the app rollout
above has not run yet, run it first.

1. Deploy the DNS record and the Apprise change. Either run a normal
    deployment:

    ```sh
    dccd-all
    ```

    Or deploy only the two apps, AdGuard first for the
    `apprise.${DOMAINNAME}` record:

    ```sh
    dccd-app adguard
    dccd-app apprise
    ```

2. Checks:
    - `docker logs apprise-config` lists `home` among the rendered keys and
        prints no `ERROR`.
    - From the Home Assistant VM, `apprise.${DOMAINNAME}` resolves to
        `${IP_SVLNAS}`.
3. Apply the [Home Assistant Configuration](#home-assistant-configuration) in
    `DevSecNinja/home-assistant-config` and call `notify.slack_home` once.
    The message reaches `#home`, and Traefik's access log records the call
    under `apprise-home-rtr` with the Home Assistant VM's address as the
    client.

## Health and Monitoring

| Check | What it proves |
| - | - |
| `apprise` healthcheck | An anonymous `GET /status` on loopback returns `401`: nginx, gunicorn and Django are up, and auth is still required |
| `apprise-egress-proxy` healthcheck | A request for a host that is not allowlisted is refused with `403` |
| Gatus | `http://172.30.100.6:8444/status` with `Host: apprise.${DOMAINNAME}`; conditions `[STATUS] == 401` and response time below 1000 ms; alerts `email`, `custom` and `n8n`, like the other apps. While Apprise is down, its own alert reaches only email and Home Assistant |

The monitor router `apprise-monitor` matches
``Host(`apprise.${DOMAINNAME}`) && Path(`/status`) && Method(`GET`)`` on the
internal `monitoring` entrypoint with `chain-no-auth@file`; see
[Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint).

Logs: refused proxy requests appear in `docker logs apprise-egress-proxy` as
`DENIED <method> <domain>:<port>`. Denied sender calls appear in Traefik's
access log under the sender's router; see
[Internal API observability](../ARCHITECTURE.md#internal-api-observability).
Home Assistant's calls appear in the same access log under `apprise-home-rtr`,
including `401` responses for a wrong password. A request that fails the
`ClientIP`, header or key matchers matches no router and gets `404` from
Traefik, so it is not logged under `apprise-home-rtr`. Traefik's access log
drops the `Authorization` header, so the password stays out of it.

## Backup and Recovery

There is no database and nothing to back up.

| Item | Where the truth lives |
| - | - |
| `./data/config` | Regeneratable: `apprise-config` rewrites it from SOPS on every deployment |
| Bot token, channel IDs, sender passwords, gate token | `secret.sops.env` in Git |
| The Slack app | Its manifest, `slack-app-manifest.json`, in Git; the installed app in the owner's Slack workspace |

`./data/config` holds the bot token in plain text (mode `700`, owner `3152`).
The vm-pool storage layers copy the dataset like any other; see the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

| Event | Recovery |
| - | - |
| Lost or corrupt `./data/config` | Redeploy |
| Bot token leaked | Rotate it on the app's **OAuth & Permissions** page (reinstall, or revoke and reinstall), update `SLACK_BOT_TOKEN` with `Invoke-SopsOp` (see [Owner Setup](#owner-setup)) and redeploy |
| Sender password leaked | Change it in both secret files and redeploy |
| `home` password or gate token leaked | Generate a new value (see [Owner Setup](#owner-setup)), update `secret.sops.env` and Home Assistant's `secrets.yaml`, and redeploy |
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

The exposure changed from `isolated` to `private` with the Home Assistant
sender, before D295 was decided. Likelihood and risk stay `low`, because the
vulnerable code paths are still not reachable.

```text
Status:            PROPOSED - NOT APPROVED
Image:             docker.io/caronc/apprise:2.4.0@sha256:f45f635d939ec647b5f99a410020ee8fc17eea122290137072d3b5825af0703f
                   (linux/amd64 sha256:079d602826b34b5654fa4f386c08f4a9da775618c01d0dde5d69239df442efa5)
Covers:            CVE-2026-136270 in libc6 and libc-bin 2.41-12+deb13u5
Does not cover:    any other finding or digest
Impact:            a crafted OUTPUT_CHARSET passed to a setuid (AT_SECURE) program can escalate privileges
Exposure:          private (svlnas, reach private; no published port; routers: apprise-monitor on monitoring,
                   the internal-api pair apprise-api-gatus for Gatus, and apprise-home-rtr on https, gated by
                   ClientIP pinned to the Home Assistant VM plus a header secret, then the home login)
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
Exposure:          private (svlnas, reach private; no published port; routers: apprise-monitor on monitoring,
                   the internal-api pair apprise-api-gatus for Gatus, and apprise-home-rtr on https, gated by
                   ClientIP pinned to the Home Assistant VM plus a header secret, then the home login)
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
- **Home Assistant client:** when Home Assistant updates its bundled
    apprise, check that it still sends API v2 (`POST /notify` with
    `X-Apprise-Config-ID`), the only form `apprise-home-rtr` matches, and a
    recursion count no higher than `APPRISE_RECURSION_MAX`.
- **Storage format:** check the release notes for changes to the config
    storage format. `render_config.py` uses `api.utils.ConfigCache` and
    `api.auth.Authentication`, which are internal Apprise API interfaces.
