# Apprise

[Apprise API](https://github.com/caronc/apprise-api) is the self-hosted,
one-way alert relay to Slack. Senders post to one endpoint. Apprise posts
actionable alerts to `#alerts` and changedetection's page changes to `#watch`.
The Slack bot token lives only in Apprise, behind one named config key per
sender.

<!-- dprint-ignore -->
!!! note "Adoption status: gate cleared (2026-12-31)"
    The pinned image has three fixable HIGH findings. Two are covered by the
    [approved exceptions](#approved-exceptions) (owner decision D295,
    2026-12-31), and one is a [false positive](#setuptools-false-positive).
    The soak is [waived](#soak-waiver) for this digest.

## Why

Owner decisions of 2026-12-30:

- **D291.** Apprise API is the one-way alert relay, to Slack per D300. It
    was planned for Gatus, Alertmanager and Home Assistant; D308 below takes
    Home Assistant out. There is one endpoint, and the bot token stays in
    Apprise behind one named config key per sender.
- **D300.** "Lets go with Slack." Slack replaced Telegram as the relay's
    target. Apprise uses its own Slack app, `Home Lab alerts`, defined by
    `services/apprise/slack-app-manifest.json`. Every one-way sender posts to
    one `#alerts` channel, and the message title names the sender, for example
    `Home Lab: Gatus`. One channel means less to maintain (coordinator
    decision under D300). D340 below adds `#watch` for page changes.
- **Own app.** Apprise is its own TrueNAS app (`services/apprise`), not part
    of another stack (owner override).
- **Email stays.** Alertmanager keeps email as its direct backup receiver, so
    a broken relay never silences critical alerts.
- **D290.** OpenClaw agents use their own two-way Slack app, with one channel
    per bot, never the Apprise app. Apprise carries one-way alerts only.
- **D308.** "D308 yes." Home Assistant posts to Slack through its native Slack
    integration, with its own Slack app, so it is not an Apprise sender.
- **D340 (2027-01-01).** App alerts move off email to Slack through this
    relay. changedetection is the second sender. Its page changes are
    information and go to a separate `#watch` channel; `#alerts` stays for
    actionable alerts. Email stays only for account mails and as the critical
    fallback.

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
    `apprise-frontend`, `api-gatus` and `api-changedetection` networks.
- `services/_bootstrap/compose.yaml`: creates `api-gatus` and
    `api-changedetection`.
- `services/gatus/config/config.yaml`: Gatus's `n8n` alert provider; see
    [Senders](#senders).
- `services/changedetection/compose.yaml`: changedetection joins
    `api-changedetection`. Its notification URL lives in its datastore; see
    [Senders](#senders).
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
| Senders | One `apprise-api-<consumer>` router per sender on the `internal-api` entrypoint; `apprise-api-gatus` and `apprise-api-changedetection` are live. See [Access Model](#access-model) and [Senders](#senders) |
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
| `APPRISE_HTTP_REDIRECTS=no`, `APPRISE_RECURSION_MAX=1` | No redirects. One recursion hop, because changedetection's bundled Apprise client sends `X-Apprise-Recursion-Count: 1`, which `0` refuses with `406`. Apprise delivers only to Slack, so no request can loop back into an Apprise server |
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
- `SLACK_WATCH_CHANNEL_ID` is not a channel ID while
    `APPRISE_CHANGEDETECTION_PASSWORD` is set. A sender's own channel ID is
    checked only when its password is set, and the error names both
    variables.
- A sender password is set but is not 32 to 128 letters and digits, or two
    senders share a password.

After validation it writes, for each sender with a password, the files below.
Apprise API writes each one to a temporary name and renames it into place, so
the running `apprise` keeps reading complete keys and logins while a redeploy
re-renders them. A sender whose password was removed then loses its login and
key (`.<sender>.lock`, `<sender>.cfg`) on that deployment.

| File | Content |
| - | - |
| `/config/<sender>.cfg` | `alerts=slack://<bot token>/+<channel id>`, with the sender's own channel: `SLACK_CHANNEL_ID` (`#alerts`), or `SLACK_WATCH_CHANNEL_ID` (`#watch`) for `changedetection`. `+` marks a channel ID in Apprise's Slack plugin |
| `/config/.<sender>.lock` | Access `locked`, username `<sender>`, Django PBKDF2 hash of `<username>:<password>` |

An empty password disables that sender. With no password set, it prints
`no sender password is set` and Apprise starts without keys. With a sender
set, it prints only key names, for example
`apprise-config: rendered keys gatus, changedetection (tag alerts)`.

### Networks

All networks set `enable_ipv6: false` and have no fixed subnet.

| Network | Type | Members and purpose |
| - | - | - |
| `apprise-frontend` | `internal: true` | `apprise` and Traefik: the monitor router and the senders' `internal-api` routers |
| `apprise-egress` | `internal: true` | `apprise` and `apprise-egress-proxy` only |
| `apprise-proxy-out` | Bridge | `apprise-egress-proxy` only: the proxy's route out |
| None | `network_mode: none` | `apprise-init`, `apprise-config` |

Traefik reaches `apprise` over `apprise-frontend` for every router. Senders
never join `apprise-frontend`: each sender reaches Traefik over its own
`api-<consumer>` network, which `_bootstrap` creates, and Traefik forwards the
call to Apprise. See [Senders](#senders).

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
    Proxy -->|"apprise-proxy-out"| Slack["slack.com:443"]
```

| Layer | Control |
| - | - |
| Router | `apprise-api-<consumer>` on the `internal-api` entrypoint, per the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway) rules |
| Source pin | `ClientIP` on the consumer's own `api-<consumer>` `/29` |
| Method and path | `POST` on the exact path `/notify/<sender>` |
| Inner gate | Apprise's per-sender login (HTTP Basic) on a `locked` key |
| Tag | The request must carry the tag `alerts` |
| Destinations | Only the key's own channel: `#alerts` (`SLACK_CHANNEL_ID`), or `#watch` (`SLACK_WATCH_CHANNEL_ID`) for `changedetection`; stateless URLs are disabled |
| Bot scope | `chat:write` only: the token can post to channels the bot was invited to and can't read anything |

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

The bot token never appeared in any container log. Rendering logged
`apprise-config: rendered keys gatus (one Slack channel, tag alerts)`. Apprise
logs the key name on failures, for example `using KEY: gatus`. Key names are
not secrets. Rendering removed a sender's files when its password was emptied,
and validation rejected malformed inputs without printing their values.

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

The changedetection path was verified end to end on 2027-01-01 in a third
disposable Podman test: Traefik v3.7.21 with both router rules copied verbatim
from the labels, the Apprise stack with synthetic secrets, and the pinned
changedetection 0.71.4 image running its own apprise 2.3.0 client as `3131`
on `api-changedetection`. Rendering produced the keys `gatus, changedetection`;
`changedetection.cfg` targeted the `#watch` channel ID and `gatus.cfg` the
`#alerts` one.

| Request | Result |
| - | - |
| changedetection test notification, `apprise://` URL with `version=1` | Traefik routed it from `172.30.100.226` through `apprise-api-changedetection` to Apprise, which reached Slack through the proxy. Slack rejected the synthetic token, and the client saw the `424` |
| Default API v2 form (`/notify`, key in a header) | `404` from Traefik |
| A caller on `api-gatus` to `/notify/changedetection` | `404` from Traefik (`ClientIP` pin) |
| The `gatus` login on the `changedetection` key | `401` from Apprise |
| changedetection to `/notify/gatus` | `404` from Traefik |
| Control: the same request with `APPRISE_RECURSION_MAX=0` | `406` from Apprise, `Recursion limit reached (1 > 0)` |

The rows above drove the bundled client directly. A second run, the same day,
went through the application itself: the running changedetection app, a watch
created through its API, and a `POST` to `/notification/send-test/<uuid>`,
the route behind **Send test notification**.

| App setting | Result |
| - | - |
| Without `ALLOW_IANA_PRIVATE_HOSTS` | Refused by changedetection: `172.30.100.230 is private`; nothing reached Traefik |
| `ALLOW_IANA_PRIVATE_HOSTS=apprise.internal-api` (the compose value) | Traefik routed it from `172.30.100.227` through `apprise-api-changedetection` to Apprise, which reached Slack through the proxy; Slack rejected the synthetic token |

No password or token appeared in any log.

The exposure tier is `isolated` by the documented
[derivation rules](../ARCHITECTURE.md#exposure-tiers-and-likelihood): there is
no router on a client entrypoint and no published port, and `monitoring` and
`internal-api` are not client entrypoints. `scripts/image-exposure.sh` was not
run locally.

## Egress

`apprise-egress-proxy` allows only `CONNECT` to `slack.com:443` at a public
address. The domain ACL uses `dstdomain -n`, so Squid matches only the
requested hostname and never a reverse-DNS name: an IP-literal `CONNECT` whose
PTR record claims `slack.com` is refused. It logs only refused requests, with method, domain and port, never a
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
| Bot scopes | `chat:write` only. No read scopes and no `chat:write.public`: the bot is invited to `#alerts` and `#watch` instead |
| Socket mode, events, interactivity | None |
| Org deploy, token rotation | Off |
| Token | Bot User OAuth Token (`xoxb-...`); it can post and can't read anything |

OpenClaw gets its own two-way Slack app and never uses this one.

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. All values are
user-supplied. Passwords use letters and digits only.

| Variable | Source | Purpose |
| - | - | - |
| `DOMAINNAME` | Shared value | `Host` of the monitor router and the Gatus `Host` header |
| `SLACK_BOT_TOKEN` | Slack app, **Install App** page | Bot User OAuth Token (`xoxb-...`); only Apprise holds it. The renderer rejects any other token type |
| `SLACK_CHANNEL_ID` | Slack channel details | ID of `#alerts` (`C...`, or `G...` for a private channel), not its name. Destination of the actionable alert keys; always required |
| `SLACK_WATCH_CHANNEL_ID` | Slack channel details | ID of `#watch`, not its name. Destination of the `changedetection` key; required while `APPRISE_CHANGEDETECTION_PASSWORD` is set |
| `APPRISE_GATUS_PASSWORD` | Owner-generated | Login for key `gatus`; 32 to 128 letters and digits; the same value must be in `services/gatus/secret.sops.env` |
| `APPRISE_ALERTMANAGER_PASSWORD` | Added by the Alertmanager sender PR | Login for key `alertmanager`; same rules |
| `APPRISE_CHANGEDETECTION_PASSWORD` | Owner-generated | Login for key `changedetection`; same rules as the other sender passwords: 32 to 128 letters and digits, distinct from every other sender's. The owner also enters it in changedetection's UI, so it lives in changedetection's datastore too, not in changedetection's own secret file; see [Senders](#senders) |

The Gatus sender uses `APPRISE_GATUS_PASSWORD`. The owner adds it to both
secret files; see [Owner Setup](#owner-setup). Until then, Apprise renders no
`gatus` key and Gatus's `n8n` alerts fail, while its email and Home Assistant
alerts are unaffected. Each later sender's PR adds its password to both secret
files the same way. changedetection is the exception: it can't read its
password from the environment, so the owner enters it once in the
changedetection UI instead of a second secret file.

## Senders

| Sender | Key | Path | Status |
| - | - | - | - |
| Gatus | `gatus` | `/notify/gatus` | Live: Gatus's `n8n` alert provider posts to Slack through Apprise, in addition to its email and Home Assistant alerts |
| changedetection | `changedetection` | `/notify/changedetection` | Live: page-change notifications post to `#watch` instead of email (D340) |
| Alertmanager | `alertmanager` | `/notify/alertmanager` | Later, with the alerting stack (#1660 to #1665, #1783). Email stays its direct backup receiver |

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

**changedetection.** changedetection.io 0.71.4 bundles the apprise 2.3.0
client library and sends with the `apprise://` scheme. It stores notification
URLs in its datastore through the UI (**Settings > Notifications**,
**Notification URL List**) and can't read an environment variable in a URL.
The login for the `changedetection` key therefore lives in changedetection's
`./data` as well as in `secret.sops.env`. `./data` is covered by
changedetection's existing snapshots and backups; see
[changedetection.io: Persistent State and Backup](changedetection.md#persistent-state-and-backup).
The password only lets a caller on `api-changedetection` post to `#watch`
through the relay.

| Part | Value |
| - | - |
| Notification URL | `apprise://changedetection:<password>@apprise.internal-api:8446/changedetection?tags=alerts&version=1`, with `APPRISE_CHANGEDETECTION_PASSWORD` as `<password>` |
| API version | `version=1` is required. The apprise 2.3.0 client defaults to API v2, which posts to `/notify` with the key in an `X-Apprise-Config-ID` header. The router pins `/notify/changedetection`, so a v2 call gets a `404` from Traefik |
| Login | URL userinfo, sent as a Basic `Authorization` header. `apprise://` is plain HTTP, like Gatus's webhook, because `internal-api` is an HTTP entrypoint on internal networks |
| Recursion | The client sends `X-Apprise-Recursion-Count: 1`, which needs `APPRISE_RECURSION_MAX=1`; see [Services](#services) |
| Private destination | changedetection refuses private and reserved addresses, and `apprise.internal-api` resolves to `172.30.100.230`. Its compose sets `ALLOW_IANA_PRIVATE_HOSTS=apprise.internal-api`, which lets only that hostname through (never to a link-local address); without it every notification is refused |
| Network | `api-changedetection` from `_bootstrap`: internal, IPv4 only, `172.30.100.224/29`, dynamic `172.30.100.224/30`. Traefik joins at `172.30.100.230` with alias `apprise.internal-api` |
| Router | `apprise-api-changedetection` on `internal-api`: ``Host(`apprise.internal-api`) && ClientIP(`172.30.100.224/29`) && Method(`POST`) && Path(`/notify/changedetection`)``, access logs and metrics on |
| Chain | `chain-internal-api-apprise@file`, as for Gatus |
| Apprise | Still requires the `changedetection` login on its locked key and the `alerts` tag. The key posts only to `#watch` |

Home Assistant is not a sender: it posts to Slack through its own native
integration (D308).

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
7. For the changedetection sender, create the `#watch` channel in Slack and
    invite the bot in that channel: `/invite @Home Lab alerts`. Copy its
    **Channel ID** from the channel details as in step 4.
8. Generate another random password of 32 to 128 letters and digits, distinct
    from every other sender's. Add it and the `#watch` channel ID to the
    Apprise secret file only:

    ```powershell
    Invoke-SopsOp -File services/apprise/secret.sops.env -Variable SLACK_WATCH_CHANNEL_ID,APPRISE_CHANGEDETECTION_PASSWORD
    ```

    Fill in `SLACK_WATCH_CHANNEL_ID=` and
    `APPRISE_CHANGEDETECTION_PASSWORD=`, then save and close the tab. The
    agent commits the re-encrypted file.
9. After the [changedetection sender rollout](#changedetection-sender-rollout),
    enter the notification URL in changedetection's UI, send a test
    notification and then click **Save** (the test doesn't save the form); see
    [changedetection.io: First-Run Setup](changedetection.md#first-run-setup).

If the token leaks, follow [Backup and Recovery](#backup-and-recovery).

## Rollout

The [Adoption Gate](#adoption-gate) cleared on 2026-12-31. Enter the Slack
secrets first (see [Owner Setup](#owner-setup)).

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
    - `docker logs apprise-config` lists `gatus` in its
        `apprise-config: rendered keys` line.
    - `docker network inspect api-gatus` lists `gatus` and `traefik`.
    - On the next alert, the message reaches `#alerts`. If it doesn't, follow
        [Gatus: Checking Apprise Relay Delivery](gatus.md#checking-apprise-relay-delivery).

### changedetection Sender Rollout

The changedetection sender needs `SLACK_WATCH_CHANNEL_ID` and
`APPRISE_CHANGEDETECTION_PASSWORD` in `secret.sops.env` (see
[Owner Setup](#owner-setup)) and the `api-changedetection` network before
Traefik and changedetection redeploy. Traefik fails to start if an external
network does not exist yet.

1. Create `api-changedetection`:

    ```sh
    dccd-app _bootstrap
    ```

2. Deploy everything else:

    ```sh
    dccd-all
    ```

3. Enter the notification URL in changedetection (Owner Setup step 9).
4. Checks:
    - `docker logs apprise-config` prints
        `apprise-config: rendered keys gatus, changedetection (tag alerts)`.
    - `docker network inspect api-changedetection` lists `changedetection`
        and `traefik`.
    - A test notification from changedetection arrives in `#watch`.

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

## Backup and Recovery

There is no database and nothing to back up.

| Item | Where the truth lives |
| - | - |
| `./data/config` | Regeneratable: `apprise-config` rewrites it from SOPS on every deployment |
| Bot token, channel IDs, sender passwords | `secret.sops.env` in Git; the `changedetection` login also in changedetection's datastore |
| The Slack app | Its manifest, `slack-app-manifest.json`, in Git; the installed app in the owner's Slack workspace |

`./data/config` holds the bot token in plain text (mode `700`, owner `3152`).
The vm-pool storage layers copy the dataset like any other; see the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

| Event | Recovery |
| - | - |
| Lost or corrupt `./data/config` | Redeploy |
| Bot token leaked | Rotate it on the app's **OAuth & Permissions** page (reinstall, or revoke and reinstall), update `SLACK_BOT_TOKEN` with `Invoke-SopsOp` (see [Owner Setup](#owner-setup)) and redeploy |
| Sender password leaked | Change it in both secret files and redeploy. For `changedetection`, update `secret.sops.env`, redeploy, then update the URL in changedetection's UI |
| Rebuild from scratch | Follow the [Rollout](#rollout); see also [Disaster Recovery](../DISASTER-RECOVERY.md) |

## Image Review and Adoption Gate

Reviewed **2026-12-30** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

| Image | Flag | Confidence | Fixable HIGH/CRITICAL | Decision |
| - | - | - | - | - |
| `docker.io/caronc/apprise:2.4.0` | partial | medium | 3 HIGH: 2 Debian, 1 false positive | Approved 2026-12-31 with [two exceptions](#approved-exceptions) (D295) |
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
| CVE-2026-136270 (glibc) | `libc6`, `libc-bin` 2.41-12+deb13u5 | 2.41-12+deb13u6 | [Approved exception](#approved-exceptions) |
| CVE-2026-150246 (shadow) | `login.defs`, `passwd` 1:4.17.4-2+deb13u1 | 1:4.17.5-0+deb13u1 | [Approved exception](#approved-exceptions) |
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

### Approved Exceptions

The owner approved both exceptions on 2026-12-31 (decision D295): "D295
apprise image exceptio approved". They cover only the pinned digest and the
listed package versions, and they end on 2027-03-30 or with the next upstream
release, whichever comes first. `.trivyignore.yaml` carries the matching
entries, scoped by purl and by `paths` to this digest's OS scan target, so they
never cover another image.

```text
Status:            APPROVED BY OWNER 2026-12-31 (decision D295)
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
Expiry:            2027-03-30 or the next upstream release, whichever comes first
Approved by:       owner (chat decision D295, "D295 apprise image exceptio approved", recorded by agent)
Approval date:     2026-12-31
Review date:       2027-03-30 or the next upstream release, whichever comes first
```

```text
Status:            APPROVED BY OWNER 2026-12-31 (decision D295)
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
Expiry:            2027-03-30 or the next upstream release, whichever comes first
Approved by:       owner (chat decision D295, "D295 apprise image exceptio approved", recorded by agent)
Approval date:     2026-12-31
Review date:       2027-03-30 or the next upstream release, whichever comes first
```

### Adoption Gate

The gate cleared on 2026-12-31:

1. **Image.** The owner approved both [exceptions](#approved-exceptions)
    (D295). A later digest needs a fresh review; drop each exception once an
    upstream release fixes it.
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
- **Storage format:** check the release notes for changes to the config
    storage format. `render_config.py` uses `api.utils.ConfigCache` and
    `api.auth.Authentication`, which are internal Apprise API interfaces.
