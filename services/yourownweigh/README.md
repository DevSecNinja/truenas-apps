# YourOwnWeigh

[YourOwnWeigh](https://github.com/yourownweigh/YourOwnWeigh) (YOW) replaces the
Withings cloud for a Withings Body+ scale. After a firmware flash, the scale
sends its readings over Wi-Fi to YOW on svlnas instead of to Withings.

<!-- dprint-ignore -->
!!! danger "Blocked candidate: do not deploy"
    The pinned image ships `ws` 8.22.0 with a fixable HIGH finding
    (CVE-2026-140009). Do not deploy, provision or flash until the
    [Adoption Gate](#adoption-gate-2026-12-30) clears. Scoping:
    [#1868](https://github.com/DevSecNinja/truenas-apps/issues/1868). The owner
    has not answered the scoping questions yet. This stack follows the
    issue's defaults on the agent's recommendation and awaits review.

## Why

- The owner's Withings Body+ (WBS05, stock firmware 1651) syncs over Wi-Fi to
    a server at home instead of to Withings.
- The Home Assistant Withings integration needs a public Home Assistant.
    svlnas has no WAN exposure and no Nabu Casa, so that integration is not an
    option.
- After flashing, the Withings app no longer receives Body+ data. YOW does not
    forward readings to Withings.
- History can be imported per person from the Withings **Download my data**
    ZIP, from the first release after 0.6.1.

## Compose Files

- `services/yourownweigh/compose.yaml`: init, app and backup.
- `services/yourownweigh/secret.sops.env`: encrypted secrets.
- `services/traefik/compose.yaml`: `traefik-init` also creates
    `acme-ec256.json`. Traefik does not join `yourownweigh-frontend` yet; the
    [activation change](#activation-change) adds it.
- `services/traefik/config/traefik.yml`: certificate resolver
    `dns-cloudflare-ec256`.
- `services/traefik/config/rules/tls-options.yml`: TLS option
    `yourownweigh-scale`.
- `services/adguard/config/unbound/conf.d/a-records.conf`: `wbs.${DOMAINNAME}`
    and `yow.${DOMAINNAME}` A records to `${IP_SVLNAS}`.
- `truenas-apps.json`: registry key `yourownweigh` (account
    `svc-app-yourownweigh`, `admin_group_member: false`).
- `tests/yourownweigh/compose.bats`: offline checks of the routers, TLS
    settings and backup job.

## Access

| Route | Router | Entrypoint | Authentication | Purpose |
| - | - | - | - | - |
| `https://yow.${DOMAINNAME}` | `yourownweigh-rtr` | `https` | `chain-auth@file` (Forward Auth), then YOW's own login with Pocket ID OIDC | Dashboard and Sync API |
| `POST` on 12 scale paths of `https://wbs.${DOMAINNAME}` | `yourownweigh-scale-rtr` | `https` | None at Traefik (`chain-no-auth@file`); one client IP; YOW's per-device secret | The scale. See [Scale Route Exception](#scale-route-exception) |
| `/api/bridge/exchange` and `/api/bridge/socket` on `yow.${DOMAINNAME}` | `yourownweigh-bridge-rtr` | `https` | None at Traefik (`chain-no-auth@file`); one client IP; YOW invitation and pairing | Temporary, for flashing. See [Bridge Route Exception](#bridge-route-exception) |
| `GET /health` on `yow.${DOMAINNAME}` | `yourownweigh-monitor` | `monitoring` (not published) | `chain-no-auth@file`, exact path and method | Gatus |

## Architecture

Startup order:

```mermaid
flowchart TD
    Init["yourownweigh-init: validate, own ./data and ./backups/db-backup"] -->|completed| App["yourownweigh (healthy)"]
    App -->|healthy| Backup["yourownweigh-db-backup: one-shot"]
```

### Containers

All images are digest-pinned in Compose.

| Container | Image | Identity and isolation |
| - | - | - |
| `yourownweigh-init` | `docker.io/library/busybox:1.38.0` | Root one-shot, `network_mode: none`, read-only root; only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. Rejects an empty, `GENERATE` or `CHANGE_ME` `DOMAINNAME` or `DB_ENC_PASSPHRASE` and a client IP that is not one dotted IPv4 address (octets 0 to 255, no leading zeros). Then creates and chowns `./data` and `./backups/db-backup` to `3155:3155`, mode `u=rwX,g=,o=`. Never touches `./config` (there is none) |
| `yourownweigh` | `ghcr.io/yourownweigh/yourownweigh:0.6.1` | `user: 3155:3155`, read-only root, `cap_drop: ALL`, tmpfs `/tmp` (`noexec`, 16 MB), `HOME=/tmp`, memory `${MEM_LIMIT:-256m}`, PIDs `100`. Listens on `:8080` (dashboard, Sync API, bridge) and `:8081` (scale-only listener). Health check: `node` fetches `http://127.0.0.1:8080/health` |
| `yourownweigh-db-backup` | `docker.io/tiredofit/db-backup:4.1.100` | One-shot after `yourownweigh` is healthy, `network_mode: none`. s6 starts as root with a writable root, keeps `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETGID`, `SETUID`, `SETPCAP`, then drops the backup process to `3155:3155`. See [Database Backup](#database-backup) |

Every container sets `no-new-privileges=true`.

### Access Model

**Dashboard (`yow.${DOMAINNAME}`).** Router `yourownweigh-rtr` applies
`chain-auth@file` (Forward Auth). YOW then asks for its own login, with Pocket
ID OIDC configured in **YOW Admin → OIDC Sign-In**:

| Setting | Value |
| - | - |
| Issuer | `https://id.${DOMAINNAME}`, reached through Traefik's alias on `yourownweigh-frontend` (added by the [activation change](#activation-change)) |
| Redirect URI | `https://yow.${DOMAINNAME}/login/oidc/callback` |
| Password sign-in | Off for every account except one admin |
| Fallback | That admin keeps a password, stored in Bitwarden |

<!-- dprint-ignore -->
!!! warning "Needs a newer release than 0.6.1"
    Browser accounts with roles and per-account scope
    ([yourownweigh/YourOwnWeigh#74](https://github.com/yourownweigh/YourOwnWeigh/pull/74))
    and OIDC sign-in
    ([yourownweigh/YourOwnWeigh#76](https://github.com/yourownweigh/YourOwnWeigh/pull/76),
    `a3570fae`, 2026-12-22) are on upstream `main`, not in the pinned 0.6.1.
    0.6.1 has a single admin password and a shared household Sync API login
    (`reader`). This access model needs a release that ships both, verified in
    that image; see [Gate Result](#gate-result).

**Scale (`wbs.${DOMAINNAME}`).** Router `yourownweigh-scale-rtr` sends the scale
to YOW's scale-only listener on `:8081` (`YOW_SCALE_PORT`, `YOW_SCALE_HOST`,
`YOW_SCALE_PROXY_HOST`). The router matches only:

- Host `wbs.${DOMAINNAME}`.
- `ClientIP` equal to `${YOW_SCALE_CLIENT_IP}/32`.
- Method `POST`.
- The 12 scale paths: `/once`, `/session`, `/measure`, `/cgi-bin/once`,
    `/cgi-bin/session`, `/cgi-bin/measure`, `/v2/screen`, `/v2/summary`,
    `/v2/weather`, `/v2/event`, `/v2/measure` and `/v2/feature`.

The listener enforces the same limits itself. It accepts only `POST` on those
paths and only the `wbs.${DOMAINNAME}` Host header. It never serves the
dashboard, the Sync API, bootstrap or bridge routes.

**Bridge (temporary).** Router `yourownweigh-bridge-rtr` serves only
`/api/bridge/exchange` and `/api/bridge/socket` on `yow.${DOMAINNAME}`, and only
to `${YOW_BRIDGE_CLIENT_IP}/32`, the owner's laptop. YOW's one-time
10-minute invitation and 7-day pairing still apply. A follow-up PR removes the
router after flashing.

**Monitoring.** Router `yourownweigh-monitor` serves exact `GET /health` on the
`monitoring` entrypoint (see
[Gatus Internal Monitoring Entrypoint](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint)).
Gatus sends `Host: yow.${DOMAINNAME}` and expects status `200`, `[BODY].ok == true`
and a response under 1000 ms, with email and custom alerts.

**Client IP pins.** Both pinned routers default to `192.0.2.1/32` (TEST-NET-1),
which matches no client. They stay closed until `YOW_SCALE_CLIENT_IP` or
`YOW_BRIDGE_CLIENT_IP` is set in `secret.sops.env`. `yourownweigh-init` rejects
a non-empty value that is not one dotted IPv4 address with octets from 0 to 255
and no leading zeros, because Traefik drops a router whose `ClientIP` it cannot
parse. The router appends `/32` itself.

**Homepage.** Group **IoT**, name **YourOwnWeigh**, upstream's logo pinned to
commit `f649954860d315624e365972dfddabf306aa28fd`, description "Local Withings
scale sync".

### Network

```mermaid
flowchart LR
    Scale["Body+ (IoT network)"] -->|"HTTPS :443, wbs host"| Traefik
    Browser["Browser (LAN or VPN)"] -->|"HTTPS :443, yow host"| Traefik
    Laptop["Owner laptop: bridge"] -->|"HTTPS :443, bridge paths"| Traefik
    Traefik -->|"yourownweigh-frontend: :8081 and :8080"| YOW["yourownweigh"]
    YOW -->|"OIDC via alias id.${DOMAINNAME}"| Traefik
    Traefik --> PID["Pocket ID"]
```

| Network | Type | Members and purpose |
| - | - | - |
| `yourownweigh-frontend` | `internal: true` | `yourownweigh` only while the app is a blocked candidate. The [activation change](#activation-change) adds Traefik with alias `id.${DOMAINNAME}`, so YOW reaches the Pocket ID issuer for OIDC through Traefik. No internet route; daily sync needs none |

The scale needs these settings outside this repository:

| Setting | Requirement |
| - | - |
| Wi-Fi | A visible 2.4 GHz network with WPA2. Not WPA3-only and not enterprise |
| Address | A fixed DHCP lease on the IoT network. This address goes into `YOW_SCALE_CLIENT_IP` |
| DNS | AdGuard, which answers `wbs.${DOMAINNAME}` and `yow.${DOMAINNAME}` with `${IP_SVLNAS}` |
| Firewall | A UniFi rule that allows only the scale to `svlnas:443`. No internet for the scale |

### TLS for the Scale

The Body+ firmware limits the TLS setup:

- It supports HTTPS and HTTP on ports 443 and 80 only.
- The server hostname is at most 48 characters. `wbs.${DOMAINNAME}` has 17.
- Its TLS stack (shared with the WBS06) encrypts but does not verify the server
    certificate. TLS protects against passive capture on the IoT network, not
    against an active attacker there.
- It accepts handshake records of at most 4096 bytes. Traefik's RSA-4096
    wildcard certificate would fail with `record_overflow`.

The scale router therefore uses its own certificate and TLS option:

| Setting | Value |
| - | - |
| Resolver | `dns-cloudflare-ec256`: ECDSA P-256, separate storage file `/acme/acme-ec256.json`, used only by this router. See [Traefik](traefik.md#certificate-resolvers) |
| Certificate | `tls.domains[0].main=wbs.${DOMAINNAME}`. The name appears in Certificate Transparency logs, accepted in [#1868](https://github.com/DevSecNinja/truenas-apps/issues/1868) Q5 |
| TLS option | `yourownweigh-scale`: TLS 1.2 or later with ECDHE-ECDSA AEAD suites, curves `X25519MLKEM768`, `X25519` and `P-256`, `sniStrict` |

Fallback if the handshake still fails, for example because the scale sends no
SNI: LAN-only plain HTTP on port 80 for the scale host only. That needs a lower
priority for the `http` entrypoint redirect. It is **not** implemented here;
it would be a follow-up PR.

### Persistent State

All paths live in the `vm-pool/apps/services/yourownweigh` dataset, which
`truenas-prep-app.sh yourownweigh` creates (not provisioned yet).

| Host path | Container path | Classification | Protection |
| - | - | - | - |
| `./data/yow.sqlite3` | `/data/yow.sqlite3` | Database: SQLite, default rollback journal, `PRAGMA synchronous=FULL` | `yourownweigh-db-backup` and ZFS layers |
| `./data/bootstrap-token.txt` | `/data/bootstrap-token.txt` | Critical mutable file state: first-admin token, mode `0600`, valid until the first admin exists | ZFS layers |
| `./data/bridge-pairing.json` | `/data/bridge-pairing.json` | Critical mutable file state: bridge pairing hashes only, no device secrets | ZFS layers |
| `./backups/db-backup` | `/backup-data/db-backup` | Encrypted database backups | ZFS layers |

**YOW Admin → Export Database** writes an extra manual export: versioned JSON
that includes the device secrets. Treat it as private.

See the
[Persistent State Inventory](../BACKUP.md#additional-persistent-paths-in-covered-database-apps).

## Secrets

The committed `secret.sops.env` holds all four keys with empty values.

| Variable | Source | Purpose |
| - | - | - |
| `DOMAINNAME` | Shared value, user-supplied | Hostnames, `YOW_PUBLIC_ORIGIN`, `YOW_SCALE_PROXY_HOST` and the Traefik rules |
| `DB_ENC_PASSPHRASE` | Random, generated once (for example 36 random bytes as hex) | GPG passphrase for `yourownweigh-db-backup` |
| `YOW_SCALE_CLIENT_IP` | User-supplied, optional, one IPv4 address | The scale's fixed DHCP address; opens `yourownweigh-scale-rtr` |
| `YOW_BRIDGE_CLIENT_IP` | User-supplied, optional, one IPv4 address | The owner's laptop address; opens `yourownweigh-bridge-rtr` |

Fill them on Windows from the repository root. `Invoke-SopsOp` comes from the
dotfiles `DotfilesHelpers` module and prompts for each value:

```powershell
Invoke-SopsOp -File services/yourownweigh/secret.sops.env -Variable DOMAINNAME,DB_ENC_PASSPHRASE,YOW_SCALE_CLIENT_IP,YOW_BRIDGE_CLIENT_IP
```

There is no `YOW_BOOTSTRAP_TOKEN`. On first start YOW writes a token to
`./data/bootstrap-token.txt` (mode `0600`) and prints it in the container log
until the first admin exists. The log goes to VictoriaLogs and Grafana Cloud,
so create the admin right after the first deploy. That invalidates the token.

<!-- dprint-ignore -->
!!! danger "`DB_ENC_PASSPHRASE` is a data dependency"
    Losing or rotating it makes existing backups unreadable.

## Adoption Gate (2026-12-30)

The [adoption policy](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership)
applies. Result: **blocked**.

### Image

| Property | Value |
| - | - |
| Image | `ghcr.io/yourownweigh/yourownweigh:0.6.1@sha256:43b2ff0093864f38fa1eea947aac68b611db0cf96c6cf7f62d3d548257b1b2c6` (index) |
| Platform | `linux/amd64` `sha256:f457c4b4130ff63678de210ac9886034be10b2f6a975084b47bcdafcc0f1c0ee` |
| Built | 2026-12-23 |
| Base | `node:24-slim`, Debian 12.15 |

There is no DHI image for YOW. A local build on a DHI Node base would be a
downstream fork, and local builds are by exception
([#1597](https://github.com/DevSecNinja/truenas-apps/issues/1597)). This stack
uses the upstream image.

### Upstream Maintenance

**Verdict: partial. Confidence: medium.**

| Area | Evidence |
| - | - |
| Maintainers | Two named maintainers: Tom Anthony and Alex (KindOfNerdy) |
| Releases | v0.5.0 (2026-12-13), v0.6.0 (2026-12-20), v0.6.1 (2026-12-21) ([releases](https://github.com/yourownweigh/YourOwnWeigh/releases)) |
| Delivery | CI runs tests; release images are built only after CI passes |
| Responsiveness | Fast Body+ fixes: [yourownweigh/YourOwnWeigh#45](https://github.com/yourownweigh/YourOwnWeigh/issues/45), [#82](https://github.com/yourownweigh/YourOwnWeigh/issues/82), [#33](https://github.com/yourownweigh/YourOwnWeigh/issues/33) |
| Project age | Created 2026-10-29 |
| Dependency automation | No Renovate or Dependabot. `package-lock.json` is unchanged since the initial commit: `ws` is still 8.22.0 on `main` and in the 2026-12-30 edge image `sha256:acf1d140995f86a254d2c40bec04cf3f123d94c239049618f5bdc97af45f664f` |
| Base image | `node:24-slim`, not pinned; it refreshes only when server code changes |
| Supply chain | GitHub Actions not pinned to commit SHAs |
| Policies | No security policy. The README says "I cannot make any guarantees" |

### Image Scan

Trivy `0.77.0` (mise), HIGH and CRITICAL, on the `linux/amd64` digest above.

| Finding | Package and path | Fixed in | Gate |
| - | - | - | - |
| CVE-2026-140009 (HIGH) | `ws` 8.22.0, `app/node_modules/ws` | 8.23.0 | **Blocking**. See [Blocking Finding](#blocking-finding-ws) |
| CVE-2026-140118 and 21 more (HIGH) | `tar` 7.5.22, `usr/local/lib/node_modules/npm/node_modules/tar` | 8.0.0, 7.5.24, 8.0.2 | [Proposed exception](#proposed-exception-npm-bundled-packages) |
| CVE-2026-127109 (HIGH) | `promzard` 3.0.1, `usr/local/lib/node_modules/npm/node_modules/promzard` | None listed | [Proposed exception](#proposed-exception-npm-bundled-packages) |
| CVE-2023-45853 (CRITICAL) and HIGH findings | Debian 12 base: `zlib1g`; `dpkg`, `gzip`, `libacl1`, `libc`, `libsystemd0`/`libudev1`, `ncurses`, `perl-base` | None | Not fixable; does not block. Recheck on each image update |

### Blocking Finding: ws

| Field | Assessment |
| - | - |
| Impact | Denial of service through unbounded buffering of Pong responses |
| Reachability | The `ws` server handles frames only after YOW authorizes the upgrade: a paired bridge token or an admin session, checked before `handleUpgrade` in `server/ts/bridge_node.ts`. The bridge route is limited to the laptop IP and is temporary. The dashboard sits behind Forward Auth |
| Exploitation | Not in CISA KEV; EPSS 0.00994 (2026-12-30) |
| Remediation | Upstream. A PR that bumps `ws` to 8.23.0 is drafted for the owner to approve before it is posted |

Limited reachability does not clear the gate. The candidate stays blocked
until an upstream release with the fix has passed a 14-day digest soak.

### Proposed Exception: npm Bundled Packages

`npm` comes with the `node:24-slim` base. YOW never runs it.

```text
Status:            PROPOSED - NOT APPROVED
Image:             ghcr.io/yourownweigh/yourownweigh:0.6.1@sha256:43b2ff0093864f38fa1eea947aac68b611db0cf96c6cf7f62d3d548257b1b2c6
                   (linux/amd64 sha256:f457c4b4130ff63678de210ac9886034be10b2f6a975084b47bcdafcc0f1c0ee)
Covers:            tar 7.5.22 at usr/local/lib/node_modules/npm/node_modules/tar
                   (CVE-2026-140118 and 21 more HIGH; fixed in 8.0.0, 7.5.24, 8.0.2)
                   promzard 3.0.1 at usr/local/lib/node_modules/npm/node_modules/promzard
                   (CVE-2026-127109 HIGH; no fixed version listed)
Does not cover:    ws 8.22.0 at app/node_modules/ws (CVE-2026-140009), which still blocks;
                   the Debian base findings; any other digest
Impact:            tar: archive handling flaws when npm packs or extracts a package;
                   promzard: code injection through context property names when npm runs it
Exposure:          private: svlnas (no WAN, no public DNS); yourownweigh-rtr behind Forward Auth,
                   the scale and bridge routers pinned to one /32 client IP each
Reachability:      not reachable: the container runs node --experimental-strip-types
                   server/ts/local.ts and never invokes npm; YOW has no shell exec paths
Exploitation:      not in CISA KEV; EPSS at most 0.00877 (tar) and 0.00428 (promzard) (2026-12-30)
Likelihood:        low: private tier, not in KEV, EPSS below the threshold, npm never runs
Risk:              low
Compensating:      read-only root, non-root 3155:3155, cap_drop ALL, no-new-privileges, noexec /tmp,
                   internal network without internet
Exit criteria:     an upstream image whose npm includes a fixed tar, or an upstream runtime image
                   without npm
Proposed expiry:   2027-03-31
Approved by:
Approval date:
Review date:
```

### Soak

The 0.6.1 digest's 14-day soak ends on 2027-01-06. A release with the `ws` fix
starts its own 14 days and needs a fresh scan.

### Gate Result

The gate clears only when all of these hold:

- An upstream release ships `ws` 8.23.0 or later, passes a fresh scan and
    completes its 14-day soak.
- That release also ships browser accounts with per-account scope and OIDC
    sign-in (upstream #74 and #76, on `main` but not in 0.6.1), verified in the
    released image. The [Access Model](#access-model) and the Home Assistant
    account depend on them.
- The owner approves the [npm exception](#proposed-exception-npm-bundled-packages),
    or the new image no longer needs it.
- The owner approves the [Scale Route Exception](#scale-route-exception) and
    the [Bridge Route Exception](#bridge-route-exception).

## Exceptions

These two routers have no outer gate. Both blocks follow the
[Exception Risk Statements](../ARCHITECTURE.md#exception-risk-statements)
template and stay proposed until the owner approves them.

### Scale Route Exception

```text
Status:            PROPOSED - NOT APPROVED
Image:             ghcr.io/yourownweigh/yourownweigh:0.6.1@sha256:43b2ff0093864f38fa1eea947aac68b611db0cf96c6cf7f62d3d548257b1b2c6
                   (linux/amd64 sha256:f457c4b4130ff63678de210ac9886034be10b2f6a975084b47bcdafcc0f1c0ee)
Covers:            router yourownweigh-scale-rtr on wbs.${DOMAINNAME} without an outer gate
                   (no Forward Auth, header secret or mTLS)
Does not cover:    yourownweigh-rtr, yourownweigh-bridge-rtr; image findings (see Adoption Gate)
Impact:            an attacker who can send traffic from the scale's IP on the LAN could POST forged
                   scale sessions or readings, or probe YOW's scale protocol handlers; scale sessions
                   authenticate with the per-device secret, hashed with a server nonce
Exposure:          private: svlnas (no WAN, no public DNS); router pinned to one /32 client IP,
                   POST only, 12 exact paths, the scale-only listener on :8081
Reachability:      only from the scale's IP, which can be spoofed only from the same L2 segment
Exploitation:      N/A, design exception without a CVE: no CISA KEV entry, no EPSS score (2026-12-30)
Likelihood:        low
Risk:              low
Compensating:      the listener itself accepts only POST on the scale paths with the wbs Host header;
                   TLS with an ECDSA certificate and a strict TLS option; UniFi allows only the scale
                   to svlnas:443; the scale has no internet; YOW runs non-root with a read-only root
Proposed expiry:   none for the design; review when the HTTP fallback or a second scale is added,
                   and at each YOW minor release
Approved by:
Approval date:
Review date:
```

### Bridge Route Exception

```text
Status:            PROPOSED - NOT APPROVED
Image:             ghcr.io/yourownweigh/yourownweigh:0.6.1@sha256:43b2ff0093864f38fa1eea947aac68b611db0cf96c6cf7f62d3d548257b1b2c6
                   (linux/amd64 sha256:f457c4b4130ff63678de210ac9886034be10b2f6a975084b47bcdafcc0f1c0ee)
Covers:            router yourownweigh-bridge-rtr on yow.${DOMAINNAME} without an outer gate, for
                   /api/bridge/exchange and /api/bridge/socket only
Does not cover:    every other path on yow.${DOMAINNAME} (Forward Auth); the scale router;
                   ws CVE-2026-140009 on the bridge socket, which still blocks (see Adoption Gate)
Impact:            someone who can send traffic from the laptop's IP could reach the bridge exchange
                   and socket without Forward Auth; with a valid invitation or pairing they would act
                   as the owner's bridge
Exposure:          private: svlnas (no WAN, no public DNS); router pinned to one /32 client IP
                   (the owner's laptop), two exact paths
Reachability:      YOW refuses the exchange without a one-time invitation (valid 10 minutes) and the
                   WebSocket upgrade without a paired bridge token (pairing valid 7 days) or an admin session
Exploitation:      N/A, design exception without a CVE: no CISA KEV entry, no EPSS score (2026-12-30)
Likelihood:        low
Risk:              low
Compensating:      closed (TEST-NET-1) while YOW_BRIDGE_CLIENT_IP is empty; used only while flashing
Proposed expiry:   the follow-up PR that removes the router after flashing
Approved by:
Approval date:
Review date:
```

## Database Backup

| Property | Configuration |
| - | - |
| Image | `docker.io/tiredofit/db-backup:4.1.100`, digest-pinned; the same artifact as Memos, Karakeep and Home Assistant |
| Execution | `backup-now`, `MODE=MANUAL`, `MANUAL_RUN_FOREVER=FALSE`: one run per deployment after `yourownweigh` is healthy |
| Source | `/yow-data/yow.sqlite3` (`./data` mounted read-only), through the SQLite Online Backup API while YOW keeps running |
| Compression / checksum | ZSTD / SHA1 |
| Encryption | GPG with `${DB_ENC_PASSPHRASE}` |
| Retention | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours) |
| Output | `./backups/db-backup` |
| Isolation | `network_mode: none`; the backup process runs as `3155:3155`; `SHOW_OUTPUT=TRUE` |

YOW keeps SQLite's default rollback journal (no WAL), so a read-only source
mount is enough for the Online Backup API. The `*-db-backup` container name lets
the default `dccd.sh -B` check verify that the job exited `0` within the last
48 hours; see
[Application-Level Database Backups](../BACKUP.md#application-level-database-backups).

### Restore

The engine-generic SQLite steps are in
[Restore a Database Dump](../BACKUP.md#restore-a-database-dump). For YOW, run
these steps on svlnas. Pause the scheduled DCCD job first, so it does not start
YOW mid-restore.

| Variable | Example | What to set |
| - | - | - |
| `APP_DIR` | `/mnt/vm-pool/apps/services/yourownweigh` | The app directory |
| `BACKUP` | `<file name>` | The newest `.gpg` file from the listing |
| `SCRATCH` | Set by `mktemp -d` | Scratch directory outside the checkout, mode `0700` |

1. Stop YOW and list the backups:

    ```sh
    APP_DIR=/mnt/vm-pool/apps/services/yourownweigh
    sudo docker stop yourownweigh
    sudo ls -lt "${APP_DIR}/backups/db-backup"
    ```

2. Copy the backup and its SHA1 file to scratch and verify the checksum. It
    must print `OK`:

    ```sh
    BACKUP='<file name>'
    umask 077
    SCRATCH="$(mktemp -d)"
    sudo cp "${APP_DIR}/backups/db-backup/${BACKUP}" "${APP_DIR}/backups/db-backup/${BACKUP}.sha1" "${SCRATCH}/"
    sudo chown -R "$(id -u):$(id -g)" "${SCRATCH}"
    cd "${SCRATCH}"
    sha1sum -c "${BACKUP}.sha1"
    ```

3. Decrypt, decompress and check integrity. `gpg` prompts for
    `DB_ENC_PASSPHRASE`, so it never appears on the command line. The check
    must print `ok`:

    ```sh
    gpg --pinentry-mode loopback --output yow.sqlite3.zst --decrypt "${BACKUP}"
    zstd -d yow.sqlite3.zst -o yow.sqlite3
    sqlite3 yow.sqlite3 "PRAGMA integrity_check;"
    ```

4. Move the live database aside and list the directory:

    ```sh
    sudo mv "${APP_DIR}/data/yow.sqlite3" "${APP_DIR}/data/yow.sqlite3.pre-restore"
    sudo ls -la "${APP_DIR}/data"
    ```

    If the listing shows `yow.sqlite3-journal`, move it to
    `yow.sqlite3-journal.pre-restore` too. It belongs to the old database, and
    SQLite would roll it back into the restored file.

5. Install the restored database as `3155:3155`, mode `0600`, and start YOW:

    ```sh
    sudo install -o 3155 -g 3155 -m 0600 "${SCRATCH}/yow.sqlite3" "${APP_DIR}/data/yow.sqlite3"
    sudo docker start yourownweigh
    ```

6. Check that Gatus reports `/health` as up and that **Readings** shows the
    expected data. Then remove the scratch directory and the `.pre-restore`
    files, and resume the DCCD job:

    ```sh
    cd
    rm -rf "${SCRATCH}"
    ```

### Synthetic Restore Evidence

Run on 2026-12-30 in a disposable rootless Podman machine with Compose
v5.5.1, synthetic values only (`DOMAINNAME=example.invalid`, a throwaway
`DB_ENC_PASSPHRASE`), and the pinned `0.6.1` and `tiredofit/db-backup` digests
from this compose file. No production data, secrets or keys were used.

| Step | Result |
| - | - |
| `docker compose config --quiet` | Passed. With empty client IPs both pinned routers render ``ClientIP(`192.0.2.1/32`)`` |
| `yourownweigh-init` with `YOW_SCALE_CLIENT_IP=10.0.0.1/32` | Refused: `YOW_SCALE_CLIENT_IP must be one IPv4 address without a prefix length` |
| App start | Healthy as `uid=3155 gid=3155`; `GET /health` returned `200 {"ok":true,"database":"ready"}`; `PRAGMA journal_mode` is `delete` |
| Scale-only listener `:8081` | `POST /once` with Host `wbs.example.invalid`: `200` with a nonce. `GET /once`, `POST /api/users`, `GET /health` on that host: `404`. `POST /once` with Host `yow.example.invalid`: `403 Unrecognized Host header` |
| Seed | Inserted a synthetic marker row into `settings` |
| Backup | `yourownweigh-db-backup` exited `0` and wrote `sqlite3_yow_20261230-231205.sqlite3.zst.gpg` (3,438 bytes), its `.sha1` file and a `latest-sqlite3_yow` symlink, all owned `3155:3155`, mode `0600` |
| Verify | `sha1sum -c` on the `.sha1` file: `OK` |
| Decrypt and decompress | `gpg` with the passphrase, then `zstd -d`; `PRAGMA integrity_check` printed `ok` and the marker matched |
| Restore | A scratch YOW instance (`--read-only`, `--network none`, `3155:3155`) started on the restored file, `/health` returned `200`, and the marker matched |

This proves the backup and restore path for YOW's schema, not a production
restore, a real scale's readings, or deployment on svlnas.

## Rollout (Owner Steps)

<!-- dprint-ignore -->
!!! danger "Do not execute until the adoption gate clears"
    None of the steps below may run while the
    [Adoption Gate](#adoption-gate-2026-12-30) is blocked.

### Activation Change

A blocked candidate adds no network dependency to shared Traefik
([Networking: Per-Service Isolation](../ARCHITECTURE.md#networking-per-service-isolation)).
Once the gate clears, a separately reviewed PR adds `yourownweigh-frontend` to
the `traefik` service in `services/traefik/compose.yaml`, with alias
`id.${DOMAINNAME}`, and declares it there as an external network. Until then
the routers in this stack have no path from Traefik. Merge that PR only
together with the rollout below: from that point, every Traefik redeploy needs
the network, which only this stack creates.

### Before Merge

1. Fill `secret.sops.env` as in [Secrets](#secrets). Set
    `YOW_SCALE_CLIENT_IP` to the scale's fixed lease and `YOW_BRIDGE_CLIENT_IP`
    to the laptop's address.
2. Prepare the scale network: the fixed DHCP lease, the UniFi rule and the
    Wi-Fi from [Network](#network).
3. Create a Pocket ID client for YOW with the redirect URI
    `https://yow.${DOMAINNAME}/login/oidc/callback`.

### Deploy

Run these on svlnas with the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh`
sourced. They follow the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout).

1. Pull and decrypt, limited to YOW. dccd reports the missing TrueNAS app
    config and skips; that is expected:

    ```sh
    dccd-app yourownweigh
    ```

2. Provision the `svc-app-yourownweigh` account, group and dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh yourownweigh
    ```

3. In the TrueNAS UI, create a Custom App named **`yourownweigh`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/yourownweigh/compose.yaml
    services: {}
    ```

4. Deploy all apps so Traefik joins `yourownweigh-frontend`:

    ```sh
    dccd-all
    ```

### First Run

1. Read the bootstrap token:

    ```sh
    sudo cat /mnt/vm-pool/apps/services/yourownweigh/data/bootstrap-token.txt
    ```

2. Open `https://yow.${DOMAINNAME}` (Forward Auth) and create the admin with
    the token right away. Store the admin password in Bitwarden.
3. In **YOW Admin → OIDC Sign-In**, configure the Pocket ID client and turn off
    password sign-in for other accounts. See [Access Model](#access-model).
    This needs the release named in [Gate Result](#gate-result); 0.6.1 has no
    OIDC sign-in.
4. Create your YOW user with height, sex and birth date. Body+ assigns readings
    to YOW local users.
5. Import your history: download the ZIP from Withings **Download my data**
    and import it for your YOW user. The ZIP import
    ([yourownweigh/YourOwnWeigh#75](https://github.com/yourownweigh/YourOwnWeigh/pull/75))
    is also newer than 0.6.1.
6. Flash the scale as below.

### Flash the Scale

Run on the owner's Windows laptop in PowerShell. The bridge is third-party code
from upstream, pinned to the release tag. Its version must match the server;
the **Firmware Bridge** page shows the exact command.

```powershell
winget install --id astral-sh.uv -e
uvx --from "https://github.com/yourownweigh/YourOwnWeigh/archive/refs/tags/v0.6.1.zip#subdirectory=bridge" yow-bridge
```

1. In YOW, choose **Generate Connection Invitation** and paste it into the
    bridge.
2. Put the scale in setup mode with its button.
3. Choose **Scan BLE**, then **Connect**. Check that it shows WBS05 and
    firmware 1651.
4. Choose **Import Device To Server**.
5. Choose **Generate Firmware** and check that it shows WBS05 1651 → v100.
    Choose **Send Update To Device** and type `FLASH`. Keep the bridge running.
6. Take the batteries out and put them back. A smiley (not "Hello") means the
    scale runs YOW firmware.
7. Reconnect and choose **Configure**: host `wbs.${DOMAINNAME}`, protocol
    `https`, your Wi-Fi and timezone. Choose **Complete Setup**.
8. In YOW, open **Scales → Edit Settings → Users On This Scale** and add your
    user.
9. Weigh in. Check **Readings** after 20 to 40 seconds.
10. Stop the bridge with Ctrl-C. The follow-up PR removes the bridge router.

The Windows bridge supports BLE only. If the scale is not connectable over BLE
([yourownweigh/YourOwnWeigh#45](https://github.com/yourownweigh/YourOwnWeigh/issues/45)),
boot a Linux live USB with BlueZ for Bluetooth Classic. WSL has no Bluetooth.
Do not factory reset the scale.

### Back Out to Stock Firmware

The back-out also runs through the bridge, so the bridge route must be open.

1. Download the stock firmware
    `http://cdnfw.withings.net/wbs05/wbs05_1651_LJ24pf.bin`.
2. Upload it on the **Firmware Bridge** page. It shows as **Known Stock
    Firmware**.
3. Choose **Send Update To Device** and type `FLASH`.
4. Take the batteries out and put them back. Check that the scale shows
    "Hello".
5. Set the scale up again in the Withings app.

The scale has two firmware slots. The updater writes to the slot with the lower
version, so stock 1651 stays in the other slot. Confirm this with upstream
before flashing. A bad write that kills Bluetooth needs UART recovery with
upstream's `tools/`.

## Home Assistant (Planned)

Not part of this PR. A follow-up adds a REST sensor in
`DevSecNinja/home-assistant-config`:

- Through an [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway)
    pair `yourownweigh-api-home-assistant`, limited to
    `GET /api/users/<me>/readings?limit=1`.
- With a dedicated YOW user account linked only to the owner.
- With its Sync token in Home Assistant's `secrets.yaml`.

## Upgrade Notes

- Every new digest needs a fresh gate scan and a 14-day soak; a Renovate bump
    alone does not clear the gate.
- Update the bridge tag in the `uvx` command to match the server version.
- Review the [Scale Route Exception](#scale-route-exception) at each YOW minor
    release.
- Check the [upstream releases](https://github.com/yourownweigh/YourOwnWeigh/releases)
    before upgrading.
