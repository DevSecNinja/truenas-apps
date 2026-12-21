# Host Status

Host Status is a read-only HTTP endpoint that reports the health of `svlazext`, the non-TrueNAS Azure VM. The `svlnas` Gatus polls it (pull model), so nothing on the NAS needs to be reachable from the VM.

## Why

`svlazext` is a plain Debian host outside TrueNAS, so it has no TrueNAS alerts and no Gatus instance of its own. Host Status closes that gap without Prometheus or Grafana:

- Container health, listing problem containers only
- Pending and security package upgrades
- Reboot-required flag
- `unattended-upgrades` and `apt update` timestamps

## Compose File

- `services/host-status/compose.yaml`
- CGI script: `services/host-status/config/www/cgi-bin/status`
- Producer script: `scripts/host-status-producer.sh`
- Allowlist resolver: `scripts/host-status-allowlist.sh`

## Access

| URL                                               | Description                                         |
| ------------------------------------------------- | --------------------------------------------------- |
| `https://status-ext.${DOMAINNAME}/cgi-bin/status` | JSON status, `GET`/`HEAD` only, allowlisted IP only |

## Architecture

```mermaid
flowchart LR
    cron["Root cron (every minute)"] --> producer["host-status-producer.sh"]
    producer -->|"atomic write"| file["./data/status.json"]
    file --> cgi["host-status (busybox httpd + CGI)"]
    cgi --> traefik["Traefik on svlazext"]
    traefik -->|"ipallowlist"| gatus["Gatus on svlnas"]
```

- **Image**: `docker.io/library/busybox` (`httpd` in the foreground on port 8080, no extra packages)
- **User/Group**: `3147:3147` (`svc-app-host-status`)
- **Networks**: `host-status-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik on svlazext at `status-ext.${DOMAINNAME}`, router restricted to `GET` and `HEAD`
- **Middlewares**: `chain-no-auth@file` first (shared headers and rate limit; main requires it first), `host-status-allow@file` (`ipAllowList` generated from the `STATUS_ALLOWED_HOSTNAME` secret, see [Dynamic home IP allowlist](#dynamic-home-ip-allowlist)) and `host-status-strip` (removes `X-Status-Token` before the backend). Gatus cannot complete an OAuth flow, so the outer gate is a header secret: the router only matches requests with `X-Status-Token` equal to `${STATUS_TOKEN}`. Requests without it get `404`. The allowlist and GET/HEAD restriction are extra layers.
- **Hardening**: `read_only: true`, `cap_drop: ALL`, `no-new-privileges`, `mem_limit` 32m, `pids_limit` 100, no init container
- **Volumes**: `./config/www` and `./data`, both mounted read-only
- **Deployed on**: svlazext only (listed in `servers.yaml`), never on svlnas

### Services

| Component                 | Runs as     | Role                                                               |
| ------------------------- | ----------- | ------------------------------------------------------------------ |
| `host-status-producer.sh` | root (cron) | Reads Docker state and apt state, writes `./data/status.json`      |
| `host-status`             | `3147`      | Serves the snapshot through `cgi-bin/status` with freshness fields |

The producer runs as root because it needs the Docker CLI and `apt-get`. The container never receives the Docker socket and cannot write to `./data`.

### Response fields

The CGI returns the producer snapshot plus three computed fields.

| Field                                               | Source   | Meaning                                                                         |
| --------------------------------------------------- | -------- | ------------------------------------------------------------------------------- |
| `health`                                            | Producer | `ok` or `degraded` (Docker unreachable or any unhealthy container)              |
| `epoch`, `generated_at`                             | Producer | Snapshot time (Unix seconds, UTC ISO 8601)                                      |
| `docker_reachable`                                  | Producer | Whether the producer could query Docker                                         |
| `containers_total`, `containers_unhealthy`          | Producer | Counts                                                                          |
| `pending_upgrades`, `pending_security_upgrades`     | Producer | From `apt-get -s upgrade`                                                       |
| `reboot_required`                                   | Producer | `true` if `/var/run/reboot-required` exists                                     |
| `apt_update_epoch`, `last_unattended_upgrade_epoch` | Producer | Mtime of the apt periodic stamp files (`0` if missing)                          |
| `problem_containers`                                | Producer | List of `name`, `state`, `health` for problem containers only                   |
| `status`                                            | CGI      | `ok`, `degraded`, `stale` (file older than 180 seconds), or `unknown` (no file) |
| `age_seconds`                                       | CGI      | Age of `status.json` (`-1` when unknown)                                        |
| `timestamp`                                         | CGI      | Current time on the container                                                   |

One-shot init containers that exit with code `0` do not count as problems. Pending updates do not change `health`; Gatus judges them with its own thresholds.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME`: base domain for Traefik routing
- `STATUS_TOKEN`: shared secret Gatus sends in the `X-Status-Token` header. Use the same value in the Gatus `secret.sops.env`.
- `STATUS_ALLOWED_HOSTNAME`: DNS name that resolves to the home public IP. `scripts/host-status-allowlist.sh` turns it into the Traefik allowlist. Never put the name in plaintext in the repo, logs or PR.

<!-- dprint-ignore -->
!!! note "Home IP changes are automatic"
    The allowlist follows the DNS record within a few minutes. If the record cannot be resolved for more than 24 hours, the allowlist fails closed and the `svlazext status - HTTP` endpoint alerts. See below.

## First-Run Setup

This app does not use a TrueNAS dataset or a TrueNAS Custom App. It is deployed on svlazext by the `-S` server mode of `dccd.sh`.

1. Create the `svc-app-host-status` group and user (GID/UID per [INFRASTRUCTURE.md](../INFRASTRUCTURE.md)) on svlazext. The container only needs read access to `./config/www` and `./data`.
2. Create `secret.sops.env` with `DOMAINNAME`, `STATUS_ALLOWED_HOSTNAME` and `STATUS_TOKEN`, encrypted for the `svlazext` age key, and add the same `STATUS_TOKEN` value to `services/gatus/secret.sops.env`. On the owner workstation, run one `Invoke-SopsOp` line per file with the same value:

    ```powershell
    Invoke-SopsOp -File services/host-status/secret.sops.env -Variable DOMAINNAME,STATUS_ALLOWED_HOSTNAME,STATUS_TOKEN
    Invoke-SopsOp -File services/gatus/secret.sops.env -Variable STATUS_TOKEN
    ```

3. Deploy the stack on svlazext:

    ```sh
    bash /opt/apps/scripts/dccd.sh -d /opt/apps -S svlazext -k /opt/apps/age.key -x shared -f
    ```

4. Install the producer and allowlist cron jobs as root on svlazext:

    ```sh
    sudo tee /etc/cron.d/host-status >/dev/null <<'EOF'
    * * * * * root /opt/apps/scripts/host-status-producer.sh
    */5 * * * * root /opt/apps/scripts/host-status-allowlist.sh
    EOF
    sudo chmod 0644 /etc/cron.d/host-status
    ```

5. Run both scripts once and verify the output:

    ```sh
    sudo /opt/apps/scripts/host-status-allowlist.sh
    sudo /opt/apps/scripts/host-status-producer.sh
    curl -s https://status-ext.${DOMAINNAME}/cgi-bin/status
    ```

    Run the `curl` from the allowlisted home network. Expect `"status":"ok"` and a small `age_seconds`.

Do not use `dccd-app` for this app. It is TrueNAS-specific and does not apply to svlazext.

## Dynamic home IP allowlist

Traefik's `ipAllowList` cannot take DNS names, so a root cron job (`*/5`) runs `scripts/host-status-allowlist.sh`. It resolves `STATUS_ALLOWED_HOSTNAME` (read from the decrypted `.env`) and writes `services/traefik/config/rules/host-status-allow.yml`, a gitignored file that the svlazext Traefik file provider hot-reloads.

- **Resolver**: Cloudflare DNS-over-HTTPS at `https://1.1.1.1/dns-query` (A and AAAA). It does not depend on the host or LAN resolver, and TLS authenticates the answer. The hostname is sent to Cloudflare.
- **Validation**: only global public unicast addresses are accepted. Private, loopback, link-local, CGNAT, documentation, multicast and reserved answers are dropped.
- **Writes**: atomic (temp file plus rename), only when the address set changes. The log line is `allowlist updated` and never contains the hostname or IP.
- **Failure handling**: on lookup failure the last known good value stays for 24 hours (`GRACE_SECONDS`). After that the allowlist fails closed with the unroutable sentinel `192.0.2.1/32`. Until the file first exists, the router is disabled (`404`). It never fails open.
- **State**: `/var/lib/host-status-allowlist` (root only).
- The `X-Status-Token` header gate stays the primary gate in every case.

## Gatus

Two endpoints in `services/gatus/config/config.yaml` poll the URL above from svlnas, both in the `External` group.

| Endpoint                  | Conditions                                                                                                                              | Alerting                                                                 |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------ |
| `svlazext status - HTTP`  | `[STATUS] == 200`, `[BODY].status == ok`, `[BODY].age_seconds < 300`, `[BODY].containers_unhealthy == 0`, certificate and response time | Inherits the shared `*defaults`                                          |
| `svlazext updates - HTTP` | `[STATUS] == 200`, `[BODY].reboot_required == false`, `[BODY].pending_security_upgrades == 0`                                           | Email only, `failure-threshold: 1440` (about a day at one-minute checks) |

The high threshold on the updates endpoint avoids notifications during a normal `unattended-upgrades` window.

## Backup

Stateless. `./data/status.json` is a cache that the producer regenerates every minute, so it needs no backup and no restore step. After a rebuild, redeploy the stack and reinstall `/etc/cron.d/host-status`. See [Backup](../BACKUP.md).

## Design principles borrowed from kashalls/kromgo

The endpoint follows the approach of [kashalls/kromgo](https://github.com/kashalls/kromgo), a small service that exposes selected metrics publicly.

| Principle                        | Status  | Notes                                                             |
| -------------------------------- | ------- | ----------------------------------------------------------------- |
| Fixed, whitelisted output fields | Adopted | The producer emits a fixed set of fields; nothing is user-defined |
| No user parameters or queries    | Adopted | The CGI ignores query strings and request bodies                  |
| `GET` and `HEAD` only            | Adopted | Enforced in the Traefik router rule and again in the CGI (`405`)  |
| Minimal JSON                     | Adopted | Problem containers only, names and state, no secrets              |
| Non-root, read-only container    | Adopted | UID `3147`, `read_only`, all capabilities dropped                 |
| Prometheus querying              | Skipped | There is no Prometheus in this setup                              |
| Badge rendering                  | Skipped | Gatus consumes JSON directly                                      |
| Config-driven metric definitions | Skipped | Too complex for a handful of fixed fields                         |

## Current Adoption Review (2026-11-28)

Review of `docker.io/library/busybox:1.38.0@sha256:fd8d9aa63ba2f0982b5304e1ee8d3b90a210bc1ffb5314d980eb6962f1a9715d` (same image and digest already used as the init image by other services), platform `linux/arm64` (svlazext).

| Item                | Finding                                                                                                                                                                                   |
| ------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Role                | Static `httpd` and a `sh` CGI only. No network egress and no writable paths. Static busybox binary with no package manager.                                                               |
| Exact artifact scan | `trivy image --platform linux/arm64 --scanners vuln` (Trivy 0.76.0, 2026-11-28) on this digest: no OS or language packages detected, 0 findings. Scanner has no package inventory for it. |
| Dependency tracking | Renovate bumps the tag and digest in this repo. Upstream is the Docker Official Image `busybox`, rebuilt by the Docker Library maintainers.                                               |
| Published policy    | Not independently verified: busybox release cadence and security policy were not reviewed in this pass (gap).                                                                             |
| Flag and confidence | **partial**, confidence **medium**. A zero-package scan cannot show whether busybox's own CVEs are covered, so this is not a claim of full upstream maintenance evidence.                 |
| Decision            | Adopt for this read-only, allowlisted, GET/HEAD-only endpoint. No known fixable HIGH/CRITICAL findings were evidenced. Revisit if the exposure widens.                                    |

## Upgrade Notes

No special upgrade procedures. Image updates are managed by Renovate. When changing the JSON fields, update `scripts/host-status-producer.sh`, the CGI, and the Gatus conditions together.
