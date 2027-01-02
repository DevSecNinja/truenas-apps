# Gatus

Gatus is an automated uptime monitoring tool with alerting and a public-facing status page.

## Why

You need to know when services go down — ideally before users notice. Gatus monitors every service in this stack via HTTP health checks through Traefik's internal monitoring entrypoint, sends email alerts on failure, and serves a clean status page. Unlike SaaS monitoring tools, it runs entirely within your network and can check internal services that aren't exposed to the internet.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/gatus/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://status.${DOMAINNAME}` | Status page (no auth — public-facing) |

## Architecture

- **Images**: [twinproduction/gatus](https://github.com/TwiN/gatus), [postgres](https://hub.docker.com/_/postgres), [pgautoupgrade](https://github.com/pgautoupgrade/docker-pgautoupgrade), [tiredofit/db-backup](https://github.com/tiredofit/docker-db-backup), [gatus-sidecar](https://github.com/DevSecNinja/gatus-sidecar) (first-party, built from source, see [Sidecar Build](#sidecar-build)), [linuxserver/socket-proxy](https://github.com/linuxserver/docker-socket-proxy)
- **User/Group**: `3103:3103` (`svc-app-gatus`)
- **Networks**: `gatus-frontend` (Traefik-facing, fixed IPAM subnet `172.30.100.0/29`), `gatus-backend` (internal — Postgres, Redis, socket proxy, sidecar), `gatus-metrics` (internal; [vmagent](vmagent.md)'s scrape path to `/metrics` on `:8080`, stored in VictoriaMetrics as job `gatus`; only Gatus and vmagent join it)
- **Reverse proxy**: Traefik with `chain-no-auth@file` middleware — the status page is intentionally public. `gatus-rtr` passes only `GET` and `HEAD` outside `/metrics` (matched in any letter case, as Gatus routes paths), plus `POST` to `/api/v1/endpoints/<key>/external`, which Gatus checks against that external endpoint's bearer token (DCCD's CD status push). `tests/monitoring/gatus_router.bats` keeps it that way.

### How Monitoring Works

Gatus checks services through Traefik's dedicated monitoring entrypoint (port 8444), which uses `chain-no-auth@file` to bypass forward-auth. An IP allowlist restricts this entrypoint to the `gatus-frontend` subnet only. Each monitor router serves only the exact path the Gatus check requests, so a new check must use a dedicated health path and a matching `Path(...) && Method(GET)` rule. See [Architecture](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint) for the full security model.

The `gatus-sidecar` reads Docker labels (`gatus.*`) from running containers via the socket proxy and auto-generates monitoring endpoints in `data/sidecar-config/gatus-sidecar.yaml`. This means adding monitoring to a new service only requires a `-monitor` router and `gatus.*` labels, with no manual Gatus config changes. Include `gatus.alerts`, otherwise the endpoint never notifies anyone (see [Alerting](#alerting)).

### Alerting

`config/config.yaml` defines two alert providers: `email` (SMTP, `NOTIFICATIONS_EMAIL_*`) and `custom` (a Home Assistant webhook). Both share the same `default-alert` behaviour:

| Setting | Value | Effect |
| - | - | - |
| `failure-threshold` | `5` | An alert fires after 5 consecutive failed checks |
| `success-threshold` | `5` | The alert resolves after 5 consecutive successful checks |
| `send-on-resolved` | `true` | A message is also sent on resolution |
| `minimum-reminder-interval` | Not set | No reminders: a long incident sends one alert at the start and one on resolution |

At the 1-minute interval used by the static endpoints, an outage must last about five minutes before it alerts. Shorter outages show on the status page but send nothing.

| Endpoint source | Alerts |
| - | - |
| `config.yaml` endpoints that merge `endpoint-defaults` or `tcp-udp-defaults` | Email and custom |
| `config.yaml` endpoints without either anchor (the DNS and ICMP checks) | None |
| `docker-compose-cd` external endpoint | Email only |
| `svlnas ECC - uncorrectable errors` | Email and custom, at the first failed check |
| Sidecar-discovered containers | Only with a `gatus.alerts` label, for example `gatus.alerts=[{"type": "email"}, {"type": "custom"}]` |

`svlnas ECC - uncorrectable errors` runs every 5 minutes and queries
`sum(increase(node_edac_uncorrectable_errors_total[15m]))` in VictoriaMetrics
through the `victoria-metrics-query-monitor` router (see
[Victoria](victoria.md#monitoring-query-router)). It fails on any increase
and when the counter is missing. It alerts on an increase, not the absolute
count, because the counter resets at boot and the `ie31200_edac` driver on
the svlnas board can log spurious bursts after a cold boot
([#1643](https://github.com/DevSecNinja/truenas-apps/issues/1643)). A single
error stays in the 15-minute window for three checks, so this endpoint
alerts at the first failed check instead of the default five.

A sidecar endpoint without `gatus.alerts` still appears on the status page but never notifies anyone. For routed services, the coverage check in `tests/monitoring/routers.bats` fails CI when the label is missing; see [Architecture](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint) for the exact rule and the allowlist.

#### Internal-Only Hostnames

Gatus resolves hostnames through Docker's embedded DNS (`127.0.0.11`), which forwards to the UniFi gateway. Names that exist only in the NAS Unbound records (`services/adguard/config/unbound/conf.d/a-records.conf`) fail with `no such host`. Sidecar endpoints avoid this by setting `gatus.url` to Traefik's monitoring IP with a `Host` header. Without a `gatus.url` label, the sidecar falls back to probing `https://<host>` and hits the same lookup failure.

The `traefik-ext - HTTP` and `adguard-ext - HTTP` endpoints need the real hostname for TLS SNI and the certificate-expiry condition. They set a per-endpoint `client.dns-resolver: "udp://${IP_SVLNAS}:53"`, which resolves through NAS AdGuard and Unbound. Both checks are paused with `enabled: false` while svlazext stays deallocated (Q317); delete that line to turn them back on.

- Both checks also fail while NAS AdGuard is down. AdGuard has its own check; when all three are red, start with AdGuard.
- There is no container-wide `dns:` override, so SMTP and webhook delivery never depend on AdGuard.

#### Checking Email Delivery

If an outage reached the threshold but no email arrived, look for alert send errors in the Gatus container logs. On the NAS:

```sh
sudo docker logs --since 72h gatus 2>&1 | grep -iE 'alert|email|smtp' | sed -E 's#/api/webhook/[^" ]+#/api/webhook/REDACTED#g'
```

The `sed` step masks the Home Assistant webhook token, which can appear in custom-alert errors. Don't run `docker inspect gatus`, print `.env`, or share unfiltered logs: they can expose the SMTP credentials and the webhook token.

Vector ships these logs to the local VictoriaLogs. In the VictoriaLogs UI, run the query below. It shows the lines unmasked, so apply the same care before sharing results.

```text
{host="svlnas", container="gatus"} ~"(?i)alert|email|smtp"
```

At `GATUS_LOG_LEVEL=WARN` (see [Logging](#logging)) the log still shows each "Sending initial/reminder ... alert ... has been TRIGGERED" attempt and every send failure, but not resolved notifications. With `INFO` set, no alert lines during an outage usually means the endpoint never reached 5 consecutive failures, or it has no alerts configured.

### Logging

The `gatus` service sets `GATUS_LOG_LEVEL=WARN`. Upstream accepts `DEBUG`, `INFO`, `WARN`, `ERROR` and `FATAL`, with `INFO` as the default. At `INFO` Gatus writes one `[watchdog.executeEndpoint] Monitored ... success=...` line per check run, about 76k lines a day.

- **Dropped**: Gatus's leveled `INFO` output. That covers the per-check lines, including failed checks (`success=false`, about 1,040 in 7 days), the leveled "Sending ... alert because alert for endpoint with key=... has been TRIGGERED" line and the "... has been RESOLVED" line.
- **Kept**: `WARN` and `ERROR` lines, such as "Canceling current execution" on config reloads, "Not sending alert ... because the provider wasn't configured properly", "Failed to send an alert" and storage errors. Also kept is the "Sending initial/reminder ... alert because alert for endpoint=... has been TRIGGERED" line: v5.38.0 writes it with the standard library `log.Printf`, which `GATUS_LOG_LEVEL` does not filter.

Check results remain in the Gatus UI, the PostgreSQL storage and the `/metrics` endpoint (`metrics: true` in `config/config.yaml`), and alerts are still delivered. A vmagent scrape job for `/metrics` is planned separately. To debug, set `GATUS_LOG_LEVEL=INFO` or `DEBUG` temporarily and redeploy.

### Sidecar Build

Upstream publishes no release tags and no container image, so `gatus-sidecar` is built from source. `dccd.sh` runs `docker compose up -d --build` on deploy.

- **Pinned to a commit**: the `build:` context is a git URL ending in `#<full commit SHA>`, not a branch. Upstream pushes never reach the host on their own.
- **Renovate bumps**: a regex custom manager in `renovate.json5` (git-refs datasource) reads the `# renovate: datasource=git-refs depName=... currentValue=main` comment directly above the `build:` line. A package rule enables digest-only updates for it, with automerge disabled and the `merge: manual` label. Each new upstream `main` commit arrives as a PR for owner review.
- **Reviewing a bump PR**: review the upstream diff between the old and new commit. The sidecar runs on the host and reads Docker metadata through the socket proxy, so treat the bump as a code review, not a routine version update. The upstream Dockerfile digest-pins its base images.
- **Rollout**: after the PR merges, `dccd.sh` rebuilds the image on the next deploy.

Keep the Renovate comment directly above `build:` when editing the compose file, otherwise bumps stop arriving.

### Services

| Container | Role |
| - | - |
| `gatus-init` | One-shot init: copies `config/config.yaml` → `data/sidecar-config/` (config mounted `:ro`) and hands the directory and `gatus-sidecar.yaml` to `3103` |
| `gatus` | Uptime monitor and status page |
| `gatus-db-upgrade` | One-shot: pgautoupgrade for automatic Postgres major version upgrades |
| `gatus-db` | PostgreSQL database for historical uptime data |
| `gatus-db-backup` | One-shot nightly backup sidecar (restarted by `dccd.sh`) |
| `gatus-sidecar` | Auto-generates monitoring config from Docker labels via socket proxy (runs as `3103:3103`, after `gatus-init`) |
| `gatus-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access |

### Config Management

The main `config/config.yaml` is git-tracked and copied into `data/sidecar-config/` by `gatus-init` (the config directory is mounted `:ro`). The sidecar writes its auto-generated config alongside it. Gatus reads both files from the same directory.

### Database Backup

`gatus-db-backup` uses `tiredofit/db-backup` in `MODE=MANUAL` with `MANUAL_RUN_FOREVER=FALSE` — it runs one backup and exits. Backups are ZSTD-compressed, SHA1-checksummed, AES-encrypted with `DB_ENC_PASSPHRASE`, and retained for 48 hours.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `GATUS_DB_PASSWORD` — PostgreSQL password
- `DB_ENC_PASSPHRASE` — encryption passphrase for database backups
- `GATUS_CD_TOKEN` — bearer token for the `docker-compose-cd` external endpoint, also read by `scripts/dccd.sh` for the CD report
- `HA_WEBHOOK_TOKEN` — Home Assistant webhook ID for custom alerts
- `IP_SVLNAS`, `IP_SVLEXT`, `IP_SVLAZEXT`, `IP_ROUTER` — host and router addresses; `IP_SVLNAS` is the target of the TCP and UDP endpoint checks in `config/config.yaml`
- `NOTIFICATIONS_EMAIL_*` — SMTP settings for alert emails

## Secret Rotation

Rotate the Gatus secrets in one pass, in the order below. The order keeps Gatus, its database and the external systems in agreement at every step.

### What Each Secret Touches

| Secret                         | Consumers                                                                                                                                                                            | Outside the repo                                                                                         |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------- |
| `GATUS_CD_TOKEN`               | `gatus` external endpoint `docker-compose-cd`, `scripts/dccd.sh` CD report (reads `services/gatus/.env`)                                                                             | Nothing                                                                                                  |
| `GATUS_DB_PASSWORD`            | `gatus`, `gatus-db`, `gatus-db-upgrade`, `gatus-db-backup`                                                                                                                           | The role password inside the existing `gatus-db` data directory                                          |
| `DB_ENC_PASSPHRASE`            | `gatus-db-backup`                                                                                                                                                                    | Nothing, but see [Restoring Older Backups](#restoring-older-backups)                                     |
| `NOTIFICATIONS_EMAIL_PASSWORD` | `gatus` email alerts and `gatus-db-backup`; shared with `bitwarden`, `dawarich`, `home-assistant`, `immich`, `outline` and `unifi`, so all 7 `secret.sops.env` files change together | A new SMTP credential at the mail provider                                                               |
| `HA_WEBHOOK_TOKEN`             | `gatus` custom alert URL `https://home.${DOMAINNAME}/api/webhook/<id>`                                                                                                               | The Webhook trigger on the Home Assistant automation that receives Gatus alerts (UI-managed, not in git) |

### Procedure

The svlnas commands run in zsh as `truenas_admin` with `/mnt/vm-pool/apps/scripts/aliases.sh` sourced. None of them prints a secret or puts one in shell history. Host scripts must not export secrets either; see [Sudo Audit Logging and Secret Hygiene](../INFRASTRUCTURE.md#sudo-audit-logging-and-secret-hygiene).

1. **Pause scheduled DCCD.** In the TrueNAS UI, open **System → Advanced Settings → Cron Jobs** and clear **Enabled** on the `dccd.sh` job. A scheduled run between the merge (step 4) and the role change (step 6) would restart Gatus with a password the database does not accept yet.
2. **Create the new external credentials.** Keep the old ones active until step 9.
    - Mail provider: create a new SMTP credential (app password) for the account in `NOTIFICATIONS_EMAIL_USERNAME`.
    - Home Assistant: generate a webhook ID on the workstation with the command below (it goes to the clipboard, not the screen). Add a second Webhook trigger with that ID to the automation that receives Gatus alerts, with the same options as the existing trigger.

    ```powershell
    [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLower() | Set-Clipboard
    ```

3. **Update the SOPS files** on the workstation, from the repo root:

    ```powershell
    mise install
    Invoke-SopsOp -Mode Unset -File services/gatus/secret.sops.env -Remove GATUS_CD_TOKEN, GATUS_DB_PASSWORD, DB_ENC_PASSPHRASE -ShowDiff
    Invoke-SopsOp -Mode Generate -File services/gatus/secret.sops.env -Variable GATUS_CD_TOKEN=32, GATUS_DB_PASSWORD=32, DB_ENC_PASSPHRASE=36
    Invoke-SopsOp -File services/gatus/secret.sops.env -Variable NOTIFICATIONS_EMAIL_PASSWORD, HA_WEBHOOK_TOKEN
    foreach ($app in 'bitwarden', 'dawarich', 'home-assistant', 'immich', 'outline', 'unifi') {
        Invoke-SopsOp -File "services/$app/secret.sops.env" -Variable NOTIFICATIONS_EMAIL_PASSWORD
    }
    ```

    Generate mode writes lowercase hex: 64 characters for 32 bytes, 72 for 36. In the editors, paste the new SMTP credential into `NOTIFICATIONS_EMAIL_PASSWORD` in all 7 files and the webhook ID into `HA_WEBHOOK_TOKEN`. Clear the clipboard afterwards (`Set-Clipboard -Value ' '`).
4. **Commit and merge** the 7 changed `secret.sops.env` files to `main` once CI passes. Scheduled DCCD stays paused.
5. **Decrypt on svlnas without deploying** with `dccd-decrypt`. It pulls `main` and writes the new `.env` files; running containers keep their old environment.
6. **Change the `gatus-db` role password:**

    ```sh
    cd /mnt/vm-pool/apps/services/gatus
    { printf "SET log_min_error_statement = panic;\nALTER ROLE gatus WITH PASSWORD '"; sed -n 's/^GATUS_DB_PASSWORD=//p' .env | tr -d '\r\n'; printf "';\n"; } | sudo docker exec -i gatus-db psql -X -q -v ON_ERROR_STOP=1 -U gatus -d gatus && echo role-updated
    sed -n 's/^GATUS_DB_PASSWORD=//p' .env | tr -d '\r\n' | sudo docker exec -i gatus-db sh -c 'IFS= read -r PGPASSWORD || [ -n "$PGPASSWORD" ]; export PGPASSWORD; psql -X -h 127.0.0.1 -U gatus -d gatus -tAc "select 1"'
    ```

    Expected output: `role-updated`, then `1` from a password login over TCP with the new value. Postgres ignores `POSTGRES_PASSWORD` once the data directory is initialised, so the role keeps the old password until it is changed by hand. The running container still holds the old value, and recreating it first would break Gatus. The commands read the new value from the decrypted `.env` and send it over stdin, which keeps it out of argv, shell history, output and the sudo audit log. `log_min_error_statement = panic` stops Postgres from logging the statement if it fails.
7. **Deploy right away**, because Gatus opens new database connections with the old password until it is recreated. Run `dccd-app gatus`, then `dccd-all` to redeploy the six other SMTP users and write a fresh `gatus-db-backup` with the new passphrase. Re-enable the `dccd.sh` cron job.
8. **Verify:**
    - The Gatus containers are `Up` (healthy where they have a health check), and the `gatus` and `gatus-db` logs show no `password authentication failed`.
    - **Webhooks → docker-compose-cd** is green in the Gatus UI.
    - A test POST to `https://home.${DOMAINNAME}/api/webhook/<id>` shows a new run in the automation's **Traces**.
    - The containers of the SMTP users log no SMTP authentication failures.
9. **Retire the old credentials.** Delete the old Webhook trigger in Home Assistant and revoke the old SMTP credential. Send one test mail from an app with a test button (for example the Bitwarden admin SMTP test) to confirm the new one.

### Restoring Older Backups

Dumps written before a rotation stay encrypted with the old `DB_ENC_PASSPHRASE`. To restore one, take the old value from the git history of `services/gatus/secret.sops.env` and decrypt that revision with your own SOPS key. Local copies in `backups/db-backup` age out after 48 hours; ZFS snapshot and offsite copies follow the retention in [Backup](../BACKUP.md).

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/gatus` in TrueNAS
2. Create a `svc-app-gatus` group (GID 3103) and user (UID 3103) on the TrueNAS host
3. Add secrets to `secret.sops.env` (at minimum `GATUS_DB_PASSWORD` and email notification settings)
4. Deploy — Gatus auto-discovers monitored services from Docker labels

## Upgrade Notes

PostgreSQL major version upgrades are handled automatically by the `gatus-db-upgrade` (pgautoupgrade) container that runs before the database starts. See [Database Upgrades](../DATABASE-UPGRADES.md) for general guidance.
