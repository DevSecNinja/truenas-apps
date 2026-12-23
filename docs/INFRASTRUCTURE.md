# Infrastructure

This page covers host-level setup, identity allocation, storage configuration, and multi-server deployment — everything outside the Docker Compose files themselves. For compose patterns and container security rules, see [Architecture](ARCHITECTURE.md).

## Hardware (svlnas)

The primary TrueNAS server is a compact, passively-cooled build optimised for low noise and low power consumption.

| Category    | Qty | Component                       | Notes                              |
| ----------- | --- | ------------------------------- | ---------------------------------- |
| CPU         | 1   | Intel Core i3-9100              | 4C/4T, 65 W TDP, UHD Graphics 630  |
| Motherboard | 1   | Fujitsu D3644-B                 | LGA 1151, supports ECC UDIMMs      |
| Memory      | 2   | Kingston KSM26ED8/32MF (32 GB)  | DDR4-2666 ECC UDIMM — 64 GB total  |
| Boot SSD    | 1   | Crucial M4 128 GB               | SATA 2.5″ — TrueNAS OS boot drive  |
| Apps SSD    | 1   | Samsung 970 Evo Plus 2 TB       | NVMe M.2 — apps pool (vm-pool)     |
| Data HDDs   | 2   | Seagate IronWolf 4 TB           | CMR, 5900 RPM — ZFS mirror pool    |
| Case        | 1   | Fractal Design Core 1000        | Micro-ATX tower, USB 3.0 front I/O |
| CPU Cooler  | 1   | Arctic Alpine 12 Passive        | Fanless — zero noise from CPU      |
| Case Fan    | 1   | Noctua NF-A9 PWM (92 mm)        |                                    |
| Case Fan    | 1   | Scythe Slip Stream PWM (120 mm) |                                    |
| PSU         | 1   | Mini-box PicoPSU-160-XT         | DC-DC picoPSU — very low idle draw |
| Accessory   | 1   | Mini-box PCI Bracket            | Mounts picoPSU connector to case   |

## DNS Configuration and Record Maintenance

The [DNS architecture](ARCHITECTURE.md#networking-dns-resolution) separates
TrueNAS recovery from LAN client filtering. The settings below describe the
operator's chosen configuration and reported gateway records, not independently
verified live host values.

### Current Resolver Settings

| Configuration surface          | Chosen setting                                                                                                                          |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------- |
| Client VLAN DHCP               | Advertise the NAS-local AdGuard address for everyday clients; no unavailable remote or public resolver mixed into this private DNS list |
| TrueNAS host DNS               | UniFi gateway, with the unavailable remote resolver removed                                                                             |
| UniFi gateway upstream/WAN DNS | Public resolver (currently Cloudflare), not NAS-local AdGuard                                                                           |

Set host DNS through the persistent **TrueNAS network configuration UI**, never
by editing the generated `/etc/resolv.conf`. Remove the unavailable remote
resolver from both host DNS and client DHCP lists.

Configure DHCP DNS on **each client's actual VLAN** in UniFi, not in the WAN DNS
setting. Automatic DHCP DNS commonly advertises that VLAN's gateway address,
which would send clients down the host/public path instead of through AdGuard.
Remove or update manual client DNS overrides and renew DHCP leases; flushing a
DNS cache alone does not update DHCP configuration. Where applicable, align
IPv6 RA/RDNSS/DHCPv6 DNS advertisements too, and check browser DoH or VPN DNS
overrides that can bypass the intended resolver.

### Manual Infrastructure Records

The operator has added this small record set to the gateway. Maintain the exact
hostname each consumer uses, not just a friendly alias, through UniFi's persistent
**DNS Records** UI. Never edit generated dnsmasq files.

| Hostname role                   | Destination                                                           | Known consumer                                                                                                   |
| ------------------------------- | --------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| Gatus status hostname           | `${IP_SVLNAS}`                                                        | Host-side `dccd.sh` status reporting                                                                             |
| Home Assistant webhook hostname | `${IP_HOME}`, not assumed to be the NAS                               | Gatus custom alert webhook                                                                                       |
| JetKVM management hostname      | Existing gateway-owned management record; reuse rather than duplicate | Homepage server-side `siteMonitor`                                                                               |
| NAS management hostname         | `${IP_SVLNAS}`                                                        | Homepage server-side `siteMonitor` and management access                                                         |
| Pocket ID hostname              | `${IP_SVLNAS}`                                                        | traefik-forward-auth and Dozzle server-side OIDC discovery, token, JWKS and userinfo calls to `id.${DOMAINNAME}` |

Keep the NAS, Gatus, Home Assistant, and Pocket ID records in Unbound's tracked
`services/adguard/config/unbound/conf.d/a-records.conf` as well. Update the gateway
and Unbound together whenever those names or destination addresses change; no
automatic sync service has been implemented. JetKVM's management record can
remain gateway-owned. Keep explicit records during container outages rather than
deleting them when an app stops: DNS availability does not imply service
availability.

The Pocket ID record must be created in the UniFi **DNS Records** UI as well as in
Unbound. Containers on Docker's default DNS, such as traefik-forward-auth and
Dozzle, do not
query Unbound; they resolve through the host and gateway path, so an Unbound-only
record is invisible to them.

Important consumer limits:

- traefik-forward-auth, and any container on Docker default DNS (no `dns:`
    setting), resolves internal names only through the gateway records. The
    symptom of a missing `id.${DOMAINNAME}` record is the Forward Auth callback
    page showing "An internal error occurred" after a successful Pocket ID login.
    See the
    [Traefik Forward Auth troubleshooting](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/README.md#troubleshooting).

- Homepage's browser links use client DNS, but `siteMonitor` lookups originate
    inside its container and need the gateway records on the host-derived path.
- Gatus's `dns-resolver` under `tcp-udp-defaults` applies only to checks using
    those defaults; it is not a global resolver for HTTP checks or alert delivery.
- The Gatus `traefik-ext - HTTP` and `adguard-ext - HTTP` checks set their own
    `client.dns-resolver` to the NAS DNS server (`${IP_SVLNAS}`) and need no
    gateway records. They also fail while NAS AdGuard is down.
- Gatus probes Pocket ID by IP through Traefik's monitoring entrypoint and no
    longer uses the gateway `id.${DOMAINNAME}` record. Keep that record for
    Traefik Forward Auth and LAN clients.
- `dccd.sh` can pre-resolve its status endpoint with an explicit `-r` resolver.
    Standard deployment aliases do not pass it; do not assume an automatic
    `IP_DNS_SERVER_1` fallback for status reporting.
- This record set covers known dependencies in tracked configuration, not every
    integration. Uninspected SMTP/OAuth environment values and runtime-managed
    Home Assistant or camera settings may introduce more internal names.
    Healthy container/network checks do not validate all those consumers.

### Second Local Resolver Configuration

**Desired state, not deployed:** use a separate always-on host with its own
AdGuard and independent Unbound or equivalent backend. Neither public resolution
nor internal answers may depend on the NAS-local resolver being available.

| Area                        | Required configuration                                                                                                                                                                                                 |
| --------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Shared DNS data             | Treat tracked Unbound local-data/templates as the source of truth; distribute the same records, record-address inputs, and selected domain-variable inputs to both backends, including zone/alias and A/AAAA behaviour |
| Filtering and client policy | Keep AdGuard policy settings and values consistent on both resolvers                                                                                                                                                   |
| Host-specific configuration | Set each host's IPs, service endpoints, storage, and secret identities separately; do not blindly clone runtime data or keys                                                                                           |
| Client VLANs                | Advertise both local resolver IPs through DHCP and compatible IPv6 DNS advertisements where applicable; no public/cloud third resolver; refresh leases and manual overrides                                            |
| TrueNAS host                | Prefer the independent second resolver, optionally listing NAS-local AdGuard as an additional resolver; ordering does not guarantee exclusive use                                                                      |
| Gateway                     | Keep its public upstream and small manual record set as a recovery path; do not make it depend exclusively on NAS-local DNS again                                                                                      |

Both backends must resolve gateway-owned management names (JetKVM role) through
replicated address records or narrowly scoped conditional forwarding of the
management zone to the gateway. The Unbound template contains only the CNAME, not
the target's A record; distributing it alone is insufficient. Forwarding is valid
only while the gateway remains independent of NAS-local DNS; the second resolver
must never rely on the NAS-local backend.

The distribution/synchronisation mechanism remains to be chosen and implemented
separately. Both resolvers must be complete because clients may use either.
Retaining the current gateway/public host path plus its small record set is also
a safe bootstrap alternative. Gateway records can remain for emergency recovery;
review their consumers before removing them.

### DNS Failure Validation

Before advertising the second resolver, and after relevant DNS changes:

1. Query each resolver directly for infrastructure names, a representative app,
    and public names. Test cold/uncached queries and both A and AAAA behaviour,
    including expected `NXDOMAIN` for missing names and `NODATA` for absent
    record types on existing names.
2. Stop the primary resolver, then test with the NAS unavailable. Verify the
    surviving resolver still answers public and internal queries, and that
    TrueNAS boot/recovery and image-registry resolution do not require its local
    DNS containers. Separately stop the secondary and verify the primary alone.
3. Check the DNS actually selected by clients and the effective Docker resolver
    path; exercise Homepage monitors, Gatus alert delivery, and deployment status
    reporting. Allow bounded OS-dependent timeouts, not a promise of instant
    failover.
4. Verify that the manual gateway records survive a gateway reboot.
5. Monitor actual DNS queries through each AdGuard, not only web UI health.
    Independently hosted DNS checks and alerting are preferable so a NAS outage
    cannot also silence the only monitor.

## Host Boot-Time Setup

TrueNAS SCALE resets host-level configuration (sysctl values, NIC settings, `/etc/avahi`, Incus network config) on system updates and reboots. Any host tweak required by the containerized services must therefore be re-applied at **every boot**.

All of these tweaks are consolidated into a single script, `scripts/host-init.sh`, registered as a TrueNAS **Post Init** Init/Shutdown script. It runs as root, and each block is idempotent — it checks the current state and skips work that is already applied. This single script replaces three previously separate Post Init entries (two `ethtool` commands and the standalone `host-sysctl.sh` entry).

### Init/Shutdown Scripts Configuration

Register the script in the TrueNAS GUI under **System Settings → Advanced → Init/Shutdown Scripts**:

| Setting | Value                                             |
| ------- | ------------------------------------------------- |
| Type    | Command                                           |
| Command | `bash /home/truenas_admin/host-init/host-init.sh` |
| When    | Post Init                                         |
| Enabled | Yes                                               |

Use **Type: Command**, not **Type: Script**. The Script file picker only browses paths under `/mnt`, so it cannot select the `/home` mirror; Command is a free-text field with no path restriction.

The command points at an **unencrypted mirror** of the script, not the repo copy on the encrypted apps pool — see [Why the script lives on unencrypted storage](#why-the-script-lives-on-unencrypted-storage) below.

After adding this entry, delete the three legacy Post Init entries it replaces (the two `ethtool` offload commands and the `host-sysctl.sh` script). Also delete any earlier entry that pointed at the encrypted-pool path `bash /mnt/vm-pool/apps/scripts/host-init.sh` — that path silently no-ops at boot because the dataset is still locked.

To apply the changes without a reboot, run the script by hand once with a clean environment:

```sh
env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin sudo bash /mnt/vm-pool/apps/scripts/host-init.sh
```

<!-- dprint-ignore -->
!!! note "Post Init runs before the Avahi config exists"
    TrueNAS runs Post Init scripts before its middleware writes `/etc/avahi/avahi-daemon.conf` and starts `avahi-daemon`. The boot run alone therefore cannot apply the Avahi fix. Instead it arms the transient `host-init-avahi.path` watcher, which applies the fix once TrueNAS writes the config, and the transient `host-init-avahi-reconcile.timer`, which re-checks it every 5 minutes. See [Boot timing and config regeneration](#boot-timing-and-config-regeneration).

### Why the script lives on unencrypted storage

The repository lives on an **encrypted ZFS dataset** at `/mnt/vm-pool/apps`, which is unlocked **manually after every boot**. When TrueNAS runs its Post Init scripts, that dataset is still locked, so `/mnt/vm-pool/apps/scripts/host-init.sh` does not yet exist — which is why pointing the Post Init entry at the repo copy never ran anything at boot.

To fix this, `scripts/dccd.sh` mirrors the script to an **unencrypted, always-mounted** boot-pool path that is available immediately at boot:

| Property        | Value                                                                                      |
| --------------- | ------------------------------------------------------------------------------------------ |
| Function        | `sync_host_init()` in `scripts/dccd.sh`                                                    |
| Destination     | `/home/truenas_admin/host-init/` (override via `HOST_INIT_SYNC_DEST`)                      |
| Files mirrored  | `host-init.sh` → `host-init/host-init.sh`, `lib/log.sh` → `host-init/lib/log.sh`           |
| When it runs    | Every TrueNAS-mode (`-t`) dccd run, immediately after `update_compose_files()`             |
| Update strategy | Overwrites the destination unconditionally on every run (no change tracking — kept simple) |
| Privileges      | Plain `cp` (no `sudo`) into the user-owned `/home/truenas_admin` path                      |

The `lib/log.sh` dependency is preserved under `host-init/lib/log.sh` so the relative `source` inside `host-init.sh` still resolves. The copy runs **without `sudo`**, writing only to the user-owned `/home/truenas_admin` path, so it stays safe to run from a passwordless cron job. The destination can be changed by setting `HOST_INIT_SYNC_DEST` (default `/home/truenas_admin/host-init`); the Post Init command must then point at `<HOST_INIT_SYNC_DEST>/host-init.sh` to match.

<!-- dprint-ignore -->
!!! note "First-run bootstrap"
    The mirror only appears after at least one TrueNAS-mode dccd run completes following an unlock. For the very first setup, run dccd manually once after unlocking the dataset (or copy `host-init.sh` and `lib/log.sh` by hand) before relying on the boot hook.

### What the Script Does

`scripts/host-init.sh` performs four independent, idempotent blocks:

| Block                  | Action                                                                                                                                     | Why                                                                                                                                                            |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intel NIC offload      | Runs `ethtool -K <nic> tso off gso off` on `enp0s31f6` and `eno1` (only if present)                                                        | The Intel I219 (`e1000e` driver) periodically resets under load with "Detected Hardware Unit Hang" unless segmentation offload is off                          |
| Host sysctl tuning     | Sets `net.ipv4.igmp_max_memberships=256`                                                                                                   | The default of 20 is too low for matter-server's Zeroconf multicast joins (see below)                                                                          |
| Avahi mDNS coexistence | Sets `disallow-other-stacks=no` in `/etc/avahi/avahi-daemon.conf`, removes a redundant `deny-interfaces` line, and restarts `avahi-daemon` | Lets the matter-server container share mDNS UDP port 5353 with the host's Avahi, and prevents an overflow-prone interface list from breaking Avahi (see below) |
| Incus dnsmasq port     | Runs `incus network set incusbr0 raw.dnsmasq="port=5354"`                                                                                  | Moves the `incusbr0` bridge's dnsmasq off port 5353 so it never contends with matter-server's mDNS responder                                                   |

Every full run (Post Init or by hand) applies the NIC, sysctl and Incus blocks. The Avahi block is applied at boot only when `/etc/avahi/avahi-daemon.conf` already exists. Every full run also arms the transient `host-init-avahi.path` watcher, which re-applies it whenever TrueNAS writes to `/etc/avahi`, and the transient `host-init-avahi-reconcile.timer`, which re-checks it every 5 minutes (see [Boot timing and config regeneration](#boot-timing-and-config-regeneration)).

### Host sysctl Tuning (`igmp_max_memberships`)

The matter-server service uses Zeroconf (mDNS) for device discovery, which tries to join a multicast group on every interface. The default `net.ipv4.igmp_max_memberships` of 20 is too low and the join fails with:

```text
OSError: [Errno 105] No buffer space available
```

`host-init.sh` raises the limit to 256.

### Avahi mDNS Coexistence (port 5353)

The matter-server container runs with `network_mode: host` and binds its own CHIP mDNS responder to UDP port 5353. The host's `avahi-daemon` already owns 5353 with an **exclusive** lock, so after a reboot the container fails to start with:

```text
chip.exceptions.ChipStackError: ... OS Error 0x02000062: Address already in use
```

Setting `disallow-other-stacks=no` in `/etc/avahi/avahi-daemon.conf` lifts Avahi's exclusivity lock (enables `SO_REUSEPORT`) so both mDNS responders coexist on port 5353. Avahi keeps full functionality — `.local` hostname resolution and SMB/SSH/printer discovery all continue to work. Avahi and the CHIP stack advertise different service types (Avahi: host/SSH/SMB records; CHIP: `_matter`/`_matterc` commissioning records), so record collisions are not a practical concern.

The Incus dnsmasq block exists for the same reason: it moves a second 5353 listener (the `incusbr0` bridge's dnsmasq) onto port 5354 so only Avahi and CHIP share 5353.

The block also removes a `deny-interfaces` line from the Avahi config whenever an `allow-interfaces` line is present. Avahi ignores `deny-interfaces` entirely once `allow-interfaces` is set, and TrueNAS auto-populates `deny-interfaces` with every Docker bridge (`br-*`). That list grows unbounded as containers come and go and eventually overflows Avahi's per-line config parse buffer, causing the daemon to fail at startup with `Missing assignment ... <r-...>`. Dropping the redundant line is behaviour-neutral (the allow-list still governs which interfaces Avahi binds) and prevents the overflow from recurring. The block backs up the config before editing and verifies the restart — if `avahi-daemon` fails to come back up, the original config is restored so the host is never left without a working responder.

#### Boot timing and config regeneration

On 18 December 2026, after a TrueNAS software update, matter-server crash-looped with the `Address already in use` error above (exit code 139), and `ss` showed `avahi-daemon` holding `0.0.0.0:5353`. The boot journal showed that host-init had run at Post Init and the other blocks had worked, but the Avahi block had logged `/etc/avahi/avahi-daemon.conf not found, skipping Avahi tuning`. The `/home/truenas_admin/host-init` mirror was present and current. The cause was timing: TrueNAS middleware writes the Avahi config and starts `avahi-daemon` after Post Init scripts run. The middleware can also regenerate the config later (for example after network or service changes), which silently drops `disallow-other-stacks=no` again.

Every full run of `host-init.sh` (Post Init or by hand) therefore arms a watcher and a reconcile timer before it checks the Avahi config:

- **Units:** `systemd-run --unit=host-init-avahi --path-property=PathChanged=/etc/avahi` creates `host-init-avahi.path` and `host-init-avahi.service`. `systemd-run --unit=host-init-avahi-reconcile --on-active=5min --on-unit-active=5min` creates `host-init-avahi-reconcile.timer` and `host-init-avahi-reconcile.service`. Both services run the same script with `--avahi-reapply`.
- **Directory watch:** the path unit watches the `/etc/avahi` directory, not the file. A directory watch also fires when the file is first created and when it is replaced by an atomic rename, both of which a watch on the file itself can miss. On systemd 257 this was verified to trigger once each for creation, atomic rename and an in-place `sed` edit, with no loop.
- **Reconcile timer:** on systemd 252 (TrueNAS, Debian 12) a path unit removes its inotify watch while its triggered service runs. If the middleware rewrites the config after the re-apply has edited it but before that run finishes, the write is missed and no new run is scheduled. The timer runs the same idempotent re-apply 5 minutes after it is armed and every 5 minutes after that, which repairs such a missed write within about 5 minutes. systemd's default timer accuracy can add up to a minute.
- **Settle delay:** `--avahi-reapply` waits 5 seconds so the middleware can finish writing the config and starting `avahi-daemon`, then runs only the Avahi block.
- **Lock:** boot, manual, watcher and timer runs of the Avahi block take an exclusive `flock` on `/run/host-init-avahi.lock`, so their edits never interleave. `flock` is part of util-linux in the TrueNAS base system. If it is missing, the block logs a warning and runs unlocked.
- **Convergence:** unrelated writes in `/etc/avahi`, the script's own edits and timer ticks on an already fixed host also trigger a run. That run finds the config already fixed and `avahi-daemon` active, and does nothing.
- **Quiet no-op:** in `--avahi-reapply` mode the `Avahi already configured ... skipping` message is logged at debug level, which the default INFO level hides. Timer runs and no-op watcher runs therefore do not flood the journal. Real changes and warnings are still logged.
- **Lifetime:** the units are transient. They disappear at reboot and the next Post Init run creates them again. A run that finds `host-init-avahi.path` or `host-init-avahi-reconcile.timer` already active does not re-arm that unit. If `systemd-run` is missing or fails to arm either unit, the script logs a warning and the rest of the run continues.

When the config does not exist yet, the boot run logs `/etc/avahi/avahi-daemon.conf not found yet; host-init-avahi.path applies the Avahi fix once TrueNAS writes it`. To inspect the units and their runs, the commands below check that the watcher is armed, show when the reconcile timer last fired and fires next, read all host-init log lines from this boot, then show only the watcher-triggered runs and finally only the timer-triggered runs:

```sh
systemctl status host-init-avahi.path
systemctl list-timers host-init-avahi-reconcile.timer
journalctl -t host-init -b
journalctl -u host-init-avahi.service -b
journalctl -u host-init-avahi-reconcile.service -b
```

#### Recovery from a port 5353 conflict

If matter-server fails with `Address already in use`, check which process holds UDP 5353 and whether the Avahi fix is in place:

```sh
sudo ss -lunpH 'sport = :5353'
grep -n disallow-other-stacks /etc/avahi/avahi-daemon.conf
```

If `avahi-daemon` holds the port and the config has no `disallow-other-stacks=no` line, re-apply the fix and redeploy matter-server:

```sh
env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin sudo bash /mnt/vm-pool/apps/scripts/host-init.sh
dccd-app matter-server
```

`dccd-app` is an alias from `/mnt/vm-pool/apps/scripts/aliases.sh`, so source that file first. Running the script by hand also arms `host-init-avahi.path` and `host-init-avahi-reconcile.timer` if they are missing, so later config rewrites are repaired until the next reboot.

#### Why matter-server-init does not fail fast

`matter-server-init` is a busybox container with `network_mode: none` and only the `CHOWN` and `DAC_OVERRIDE` capabilities. To detect an exclusive holder of UDP 5353 it would have to join the host network namespace and attempt an `SO_REUSEPORT` bind on a privileged port, which needs `NET_BIND_SERVICE`. That is extra privilege for a one-shot chown container, and busybox has no tool for that bind. `/proc/net/udp` shows that the port is in use, but not whether the holder allows sharing. The init container therefore does not check, matter-server exits on the conflict, and the diagnosis and recovery above apply.

## Sudo Audit Logging and Secret Hygiene

On TrueNAS SCALE 24.10 through 25.10.x (community edition), the middleware-generated sudoers file sets `Defaults log_subcmds` and `Defaults log_format=json`. A cron job configured with **Run As User: truenas_admin** is started by root as `sudo -H -u truenas_admin sh -c '<command>'`. Every command started inside that sudo session, including each child process of `dccd.sh`, is logged as a JSON syslog record (`@cee:{"sudo":{"accept":{...}}}`) that contains:

- `runargv`: the full argument vector of the command
- `runenv`: the full environment of the command

These records land in the systemd journal. On svlnas, `vector-journal` ships the journal only to the local VictoriaLogs and drops sudo audit records; on svlazext, Alloy ships the journal to Grafana Cloud Loki (see [Host-Side Mitigation](#host-side-mitigation)). TrueNAS also stores them as SUDO events in its own audit database (**System → Audit**). TrueNAS 26.0 and later set the two Defaults only on support-entitled (Enterprise) systems (NAS-140319, "Disable sudo auditing on community edition"), so community hosts on 26.0 or later no longer produce these records.

### Rules for Host Scripts

These rules apply to every script that runs on the TrueNAS host, especially under cron (`dccd.sh`, aliases, helpers). Assume the argv and environment of every child process are logged.

- Never export secrets. Do not `set -a` and `source` a decrypted `.env`: every key then reaches the environment of every child process.
- Read individual keys into unexported shell variables, with `read_dotenv_value FILE KEY VAR` from `scripts/dccd.sh` or a `grep` into a `local`.
- Never pass a secret on argv (for example `curl -H "Authorization: Bearer ..."`).
- Hand secrets to tools on stdin: `docker login --password-stdin`, `curl --config -`, here-strings.

`dccd.sh` follows these rules:

- `unexport_secret_vars` is the first thing the script runs, before any external command, including the script-directory lookup (parameter expansion instead of `dirname`) and library sourcing. It removes the export attribute from inherited variables whose names contain `TOKEN`, `PASSWORD`, `PASSPHRASE`, or `SECRET`; the values stay usable inside the script. `SOPS_*` variables stay exported because `sops` reads them.
- Only `GATUS_CD_TOKEN`, `DOMAINNAME`, and `GATUS_URL` are read from `services/gatus/.env`, through `read_dotenv_value` (bash builtins only). The file is no longer sourced.
- The Gatus CD report passes the bearer token to `curl` as a config file on stdin (`curl --config -` with a here-string).

### Host-Side Mitigation

The sudoers Defaults are generated by the middleware and are not configurable from the TrueNAS UI or API. Do not hand-edit `/etc/sudoers`: the middleware regenerates it. The durable host-side fix is upgrading to TrueNAS 26.0 or later, which no longer enables `log_subcmds` and JSON logging on community systems. Until then, the repo-side rules above are what protect 24.10 to 25.10 hosts.

The journal pipelines add a second layer. Both replace every complete `runenv` and `submitenv` array with the string `"<redacted>"` before shipping, and fail closed by dropping any line where either key is still followed by anything other than a string (for example a truncated array).

- **svlnas:** `vector-journal` also drops every sudo audit record (`identifier=sudo`) and every `dccd` line with a secret-looking assignment, and ships the journal only to the local VictoriaLogs. The redaction covers records relayed under another tag. See [Vector § Journal Pipeline](services/vector.md#journal-pipeline) and `tests/vector/journal.vector-test.yaml`.
- **svlazext:** Alloy's journal pipeline (`services/alloy/config/journal.alloy`) ships to Grafana Cloud Loki. `runargv` is shipped as-is for its audit value, so a secret on argv still reaches Loki (see [Architecture § Metrics Scrape Entrypoint](ARCHITECTURE.md#metrics-scrape-entrypoint) and `tests/alloy/journal_sudo_redaction.bats`).

Neither pipeline is a reason to relax the rules above: never put secrets on argv, on any host. Redaction and drops apply only to what the pipelines ship: the local journal and the TrueNAS audit database keep the full records.

Sources (checked 2026-12-18):

- TrueNAS 25.10 sudoers template, audit Defaults set unconditionally: [`sudoers.mako` (stable/goldeye)](https://github.com/truenas/middleware/blob/stable/goldeye/src/middlewared/middlewared/etc_files/local/sudoers.mako)
- TrueNAS 26 sudoers template, audit Defaults for entitled systems only: [`sudoers.mako` (stable/26)](https://github.com/truenas/middleware/blob/stable/26/src/middlewared/middlewared/etc_files/local/sudoers.mako)
- Cron wrapper `run_command_with_user_context`: [`user_context.py` (stable/goldeye)](https://github.com/truenas/middleware/blob/stable/goldeye/src/middlewared/middlewared/utils/user_context.py)
- `log_subcmds` and `log_format`: [sudoers manual](https://www.sudo.ws/docs/man/sudoers.man/)

## UID/GID Allocation

Every service runs under a dedicated non-root user with a unique UID. Each user has an auto-created primary group with the same GID (UID = GID). This ensures file ownership is unambiguous in `ls -la` and allows fine-grained access control via TrueNAS group membership.

### Naming Convention

TrueNAS service accounts follow the pattern `svc-app-<name>` (e.g., `svc-app-traefik`). This distinguishes them from human users and makes their purpose immediately clear in `ls -la` output.

### VM and Host Naming Convention

All servers and workstations follow a structured naming scheme:

```
<type><os>[az]<description>
```

| Segment         | Values          | Meaning                                          |
| --------------- | --------------- | ------------------------------------------------ |
| `<type>`        | `sv`            | Server                                           |
|                 | `ws`            | Workstation                                      |
| `<os>`          | `l`             | Linux                                            |
|                 | `w`             | Windows                                          |
| `[az]`          | `az` (optional) | Running in Azure; omit for on-premises           |
| `<description>` | short noun      | What the machine does (e.g. `nas`, `dev`, `ext`) |

**Examples:**

| Name       | Meaning                                       |
| ---------- | --------------------------------------------- |
| `svlnas`   | Server · Linux · NAS (the TrueNAS host)       |
| `svlazdev` | Server · Linux · Azure · development VM       |
| `svlazext` | Server · Linux · Azure · external-facing      |
| `wsldev`   | Workstation · Linux · development workstation |

### ID Ranges

| Range     | Purpose                                          |
| --------- | ------------------------------------------------ |
| 911       | Reserved for Plex (LinuxServer image default)    |
| 3100–3199 | Per-app service accounts (UID = GID)             |
| 3200+     | Shared purpose groups (no matching user account) |

Each service account has a matching `svc-app-<name>` group created at the same GID as its UID. These groups are **GID reservations only** — they exist to prevent TrueNAS from assigning the GID to an unrelated group in the future. The app's _functional_ primary group is typically a shared purpose group (e.g., `media` at GID 3200), not the `svc-app-*` placeholder. There is generally no need to add `truenas_admin` or other users to the `svc-app-*` groups. Dawarich is an exception: `truenas_admin` belongs to `svc-app-dawarich` for operational access to its mode `770` runtime directories.

### Personal Accounts

Personal SMB/SSH users are separate from app identities. For
[Personal Home Folders](HOME-FOLDERS.md), choose unused personal UID and private
primary GID values at least `3000`, below the reserved `3100–3199` app range;
do not consume `3200+`, which is reserved for shared purpose groups.
Check actual host allocations first, preserve existing personal IDs, and
record assigned IDs securely in the operator inventory. Do not add fictional
users to the app tables or grant personal users app-group, sudo, or admin access.
An SMB password is still required when SSH is public-key-only.

### App Service Accounts

| UID/GID | TrueNAS user              | Service(s)                                                                                                                           | Git-tracked config?                                                         |
| ------- | ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------- |
| 3101    | `svc-app-adguard`         | adguard, adguard-init, adguard-unbound-init                                                                                          | No (`./data/conf`)                                                          |
| 3140    | `svc-app-airtrail`        | airtrail, airtrail-db-backup process; airtrail-init ownership target (not provisioned yet)                                           | Read-only Squid config for the egress proxy (`./config`); no runtime writes |
| 3125    | `svc-app-alloy`           | alloy, alloy-init                                                                                                                    | Yes (`./config`)                                                            |
| 3126    | `svc-app-bitwarden`       | bitwarden                                                                                                                            | No                                                                          |
| 3131    | `svc-app-changedetection` | changedetection; changedetection-init ownership target                                                                               | No (`./data`)                                                               |
| 3128    | `svc-app-dawarich`        | dawarich, dawarich-sidekiq, dawarich-init, dawarich-db-backup                                                                        | No                                                                          |
| 3109    | `svc-app-dozzle`          | dozzle, dozzle-init                                                                                                                  | No                                                                          |
| 3119    | `svc-app-drawio`          | drawio                                                                                                                               | No                                                                          |
| 3104    | `svc-app-echo`            | echo-server                                                                                                                          | No                                                                          |
| 3103    | `svc-app-gatus`           | gatus, gatus-db-backup                                                                                                               | No                                                                          |
| 3102    | `svc-app-homepage`        | homepage, homepage-init                                                                                                              | Yes (`./config`)                                                            |
| 3106    | `svc-app-immich`          | immich-server, immich-ml, immich-init                                                                                                | No                                                                          |
| 3130    | `svc-app-karakeep`        | karakeep, karakeep-workers, karakeep-meilisearch, karakeep-init, karakeep-db-backup                                                  | No                                                                          |
| 3124    | `svc-app-matter`          | matter-server, matter-server-init                                                                                                    | No                                                                          |
| 3129    | `svc-app-memos`           | memos, memos-init                                                                                                                    | No                                                                          |
| 3107    | `svc-app-metube`          | metube, metube-init                                                                                                                  | No                                                                          |
| 3122    | `svc-app-mosquitto`       | mosquitto, mosquitto-init                                                                                                            | Yes (`./config`)                                                            |
| 3132    | `svc-app-open-archiver`   | open-archiver, open-archiver-migrate, open-archiver-meilisearch, open-archiver-db-backup; open-archiver-init ownership target        | Read-only SQL init hook (`./config`); no runtime writes                     |
| 3127    | `svc-app-openclaw`        | openclaw, openclaw-init, openclaw-mcp-install                                                                                        | No                                                                          |
| 3120    | `svc-app-outline`         | outline-db-backup†                                                                                                                   | No                                                                          |
| 3133    | `svc-app-pocket-id`       | pocket-id, pocket-id-db-backup process; pocket-id-init ownership target (declared, not provisioned)                                  | Read-only backup guard (`./config`)                                         |
| 3100    | `svc-app-traefik`         | traefik, traefik-init                                                                                                                | Yes (`./config`)                                                            |
| 3105    | `svc-app-tfa`             | traefik-forward-auth, init                                                                                                           | No (`./data`)                                                               |
| 3134    | `svc-app-trek`            | trek, trek-db-backup process; trek-init ownership target                                                                             | Read-only backup wrapper (`./config`)                                       |
| 3137    | `svc-app-trek-export`     | trek-export; trek-export-init ownership target                                                                                       | No (read-only script mount)                                                 |
| 3118    | `svc-app-tubesync`        | tubesync                                                                                                                             | No                                                                          |
| 3108    | `svc-app-unifi`           | unifi, unifi-db-backup                                                                                                               | No                                                                          |
| 3146    | `svc-app-vector`          | vector, vector-syslog, vector-journal (and GID 102, `systemd-journal` on svlnas); vector-init ownership target (not provisioned yet) | Read-only pipeline config (`./config`); no runtime writes                   |
| 3142    | `svc-app-victoria`        | victoria-metrics, victoria-logs; victoria-init ownership target (not provisioned yet)                                                | No                                                                          |
| 3149    | `svc-app-vmagent`         | vmagent, node-exporter; vmagent-init ownership target (not provisioned yet)                                                          | Read-only scrape config (`./config`); no runtime writes                     |
| 3139    | `svc-app-warehouse`       | warehouse-db-backup process, warehouse-load (inbox ACL reader); warehouse-init target is PostgreSQL `70:70`                          | Read-only SQL hook and loader (`./config`); no writes                       |
| 3123    | `svc-app-wmbusmeters`     | wmbusmeters, wmbusmeters-init                                                                                                        | Yes (`./config`)                                                            |

† The `outlinewiki/outline` image does not support PUID/PGID — it runs as the
image-internal `node` user, explicitly selected by `user: "1000:1000"`.
The registry's `svc-app-outline` account has UID and primary GID `3120`,
used by `outline-db-backup` through `USER_DBBACKUP` and `GROUP_DBBACKUP`.
It does not replace the main application's image-internal identity:
`outline-init` still uses `docker.io/library/busybox:1.38.0` to chown
`./data/data` to `1000:1000`. See:
https://github.com/outline/outline/discussions/9452

The registry's `svc-app-airtrail` account (key `airtrail`, not
provisioned yet) has UID and primary GID `3140`, no shared-purpose group
memberships, and `admin_group_member: false`. The app runs directly as
`3140:3140`, and `airtrail-init` assigns `./data/uploads` to it. The
nfrastack `4.9.2` backup supervisor starts as root, then creates and checks the
image-local `airtrailbackup` identity with the same UID and GID through
`CONTAINER_INIT_PRE_COMMAND` and `DBBACKUP_USER`/`DBBACKUP_GROUP`, because the
image ignores `USER_DBBACKUP`
([#1382](https://github.com/DevSecNinja/truenas-apps/issues/1382)). The egress
proxy and exporter use `65534:65534`. UIDs `3135` to `3139` are claimed by open
pull requests. See [AirTrail](services/airtrail.md).

The `svc-app-changedetection` account has UID `3131`, primary group
`svc-app-changedetection` (GID `3131`), and no shared-purpose group memberships.
The app uses this identity; `changedetection-init` runs as root and assigns
the datastore to it. Registry key `changedetection` sets
`admin_group_member=false`, so the helper does not add the administrator to
the service group. `changedetection-chrome` uses DHI's `65532:65532`;
its browser proxy uses `65534:65534`.
Neither uses the TrueNAS app allocation.

The `svc-app-dawarich` user has UID 3128, primary group
`svc-app-dawarich` (GID 3128), and no shared-purpose group memberships.
The application, worker, init ownership target, and database backup sidecar
use this identity. The nfrastack/db-backup `4.9.2` compatibility release selects
it through `USER_DBBACKUP=3128` and `GROUP_DBBACKUP=3128`.

The `svc-app-memos` user has UID 3129, primary group `svc-app-memos` (GID
3129), and no shared-purpose group memberships. The Memos application and init
container use this identity.

The `svc-app-karakeep` account has matching UID and primary GID `3130` and no
shared-purpose group memberships. The web, worker, and Meilisearch processes
use this identity; `karakeep-init` assigns their runtime paths and the database
backup output child to it. The `karakeep-db-backup` s6 supervisor starts as
root, then maps `USER_DBBACKUP` and `GROUP_DBBACKUP` to `3130` so the backup
process uses this identity. `karakeep-chrome` uses DHI's `65532:65532`,
while its proxy uses `65534:65534`.
Neither needs a new TrueNAS account or shared-group membership.

#### Open Archiver Identity

| Username                | UID  | Primary group           | Primary GID | Shared memberships | Services using the identity                                             |
| ----------------------- | ---- | ----------------------- | ----------- | ------------------ | ----------------------------------------------------------------------- |
| `svc-app-open-archiver` | 3132 | `svc-app-open-archiver` | 3132        | None               | App, migrations, Meilisearch, backup process, and init ownership target |

Registry key `open-archiver` sets `admin_group_member=false`: the preparation
helper does not add the administrator to this private service group. The backup
supervisor starts as root. Its idempotent `CONTAINER_INIT_PRE_COMMAND` uses
the verified image-provided `adduser`/`addgroup` tools to create the
image-local `archivebackup` user/group and assert the dedicated UID and
primary GID, selected through `DBBACKUP_USER` and `DBBACKUP_GROUP`.
An earlier Open Archiver run showed that `USER_DBBACKUP`/`GROUP_DBBACKUP`
were ignored and dumps retained image-default ownership. The explicit named
identity corrected this: the rootless Podman AMD64 synthetic run verified
output directory ownership `3132:3132`, mode `0700`, and fresh dump mode
`0600`. This is not evidence of host provisioning or deployment.
The init container also starts as root; it assigns the declared service
identities to runtime directory roots rather than running as the app account.
Routine init does not
repair nested files; restored trees require the explicit
[permission repair procedure](BACKUP.md#recovery-procedure).

PostgreSQL uses image identity `70:70`, Valkey uses `999:1000`, and Tika uses
`35002:35002`, as declared in Compose. These do not require additional TrueNAS
service accounts. Use elevated operator access for recovery; do not broaden
private data permissions or grant shared media/document group access.

#### TREK Identity

Registry key `trek` declares the account below (`account_id: 3134`,
`admin_group_member: false`), separate from Pocket ID's identity.
`truenas-prep-app.sh trek` provisions it during the
[post-merge deployment](services/trek.md#post-merge-deployment).

| App  | Username       | UID  | Primary group  | Primary GID | Shared memberships | Services using the identity                                           |
| ---- | -------------- | ---- | -------------- | ----------- | ------------------ | --------------------------------------------------------------------- |
| TREK | `svc-app-trek` | 3134 | `svc-app-trek` | 3134        | None               | `trek`, `trek-db-backup` backup process, `trek-init` ownership target |

Init and the backup supervisor start as root; they do not run as the host
account. Backup's pre-init creates and checks image-local `trekbackup` using
the same identity, selected by `DBBACKUP_USER`/`DBBACKUP_GROUP`.
Keep administrative recovery elevated, not enabled by broader group
access.

#### Warehouse Identity

Registry key `warehouse` declares the account below (`account_id: 3139`,
`admin_group_member: false`). `truenas-prep-app.sh warehouse` provisions it
during the [rollout after merge](services/warehouse.md#rollout-after-merge);
host provisioning is pending.

| App       | Username            | UID  | Primary group       | Primary GID | Shared memberships | Services using the identity                                                  |
| --------- | ------------------- | ---- | ------------------- | ----------- | ------------------ | ---------------------------------------------------------------------------- |
| Warehouse | `svc-app-warehouse` | 3139 | `svc-app-warehouse` | 3139        | None               | `warehouse-db-backup` backup process, `warehouse-load`; inbox ACL Read entry |

The backup supervisor starts as root. Its idempotent
`CONTAINER_INIT_PRE_COMMAND` creates and checks image-local `warehousebackup`
with this UID and primary GID, selected by `DBBACKUP_USER`/`DBBACKUP_GROUP`.
`warehouse-load` runs directly as `3139:3139`. The
[inbox dataset](#warehouse-storage) ACL names this account with Read only, so
the loader cannot change or delete inbox files.
PostgreSQL uses image identity `70:70`, which `warehouse-init` assigns to
`./data/postgres`; the exporter runs as `65534:65534`. Neither needs a TrueNAS
account.

#### Pocket ID Identity

Registry key `pocket-id` in `truenas-apps.json` declares the account below for
[Pocket ID](services/pocket-id.md); `truenas-prep-app.sh pocket-id` provisions
it during the [fresh deployment runbook](services/pocket-id.md#fresh-deployment-runbook).

| Username            | UID  | Primary group       | Primary GID | Shared memberships | Services using the identity                         |
| ------------------- | ---- | ------------------- | ----------- | ------------------ | --------------------------------------------------- |
| `svc-app-pocket-id` | 3133 | `svc-app-pocket-id` | 3133        | None               | App, backup process, init `./data` ownership target |

Registry key `pocket-id` sets `admin_group_member=false`; the helper must not
add the administrator to the private service group. Init starts as root;
the nonroot app uses the explicit Compose `user:`, and the backup supervisor
creates image-local `pocketbackup` with the same UID/primary GID.

The allocation is unavailable for reuse; verify host allocations before
preparation. [Synthetic ownership evidence](services/pocket-id.md#current-adoption-review-2026-11-22)
does not prove TrueNAS provisioning or ACL behavior. Follow the
[fresh deployment runbook](services/pocket-id.md#fresh-deployment-runbook)
and [private dataset requirements](#pocket-id-dataset).

### Retained Arr Account Reservations

The eight apps retired on **2026-10-25** are not active service accounts in the
table above, but their existing users, groups, memberships, and file ownership
must remain. Do not reuse their UID or matching `svc-app-*` group GID for a new
app. Values below come from the retired Compose definitions and service READMEs;
Prowlarr and Spottarr were also recorded in `truenas-apps.json`.

| Retired app | Username              | UID  | Primary group      | Primary GID | Shared memberships | Reserved matching app-group GID |
| ----------- | --------------------- | ---- | ------------------ | ----------- | ------------------ | ------------------------------- |
| Bazarr      | `svc-app-bazarr`      | 3111 | `media`            | 3200        | `media` (primary)  | 3111                            |
| Lidarr      | `svc-app-lidarr`      | 3112 | `media`            | 3200        | `media` (primary)  | 3112                            |
| Prowlarr    | `svc-app-prowlarr`    | 3113 | `svc-app-prowlarr` | 3113        | None               | 3113                            |
| qBittorrent | `svc-app-qbittorrent` | 3114 | `media`            | 3200        | `media` (primary)  | 3114                            |
| Radarr      | `svc-app-radarr`      | 3110 | `media`            | 3200        | `media` (primary)  | 3110                            |
| SABnzbd     | `svc-app-sabnzbd`     | 3115 | `media`            | 3200        | `media` (primary)  | 3115                            |
| Sonarr      | `svc-app-sonarr`      | 3116 | `media`            | 3200        | `media` (primary)  | 3116                            |
| Spottarr    | `svc-app-spottarr`    | 3117 | `svc-app-spottarr` | 3117        | None               | 3117                            |

The listed apps used their identities through `PUID`/`PGID`, except Spottarr,
which used `user:`. Its retired `spottarr-chown` init used
`docker.io/library/busybox:1.38.0` as root to chown `./data` to the Spottarr
UID/primary GID above, never `./config`.

Removal of Prowlarr and Spottarr from active provisioning does **not** release
their `account_id` reservations or authorize host account deletion. Preserve any
existing supplementary memberships as well; this table records the documented
shared-purpose memberships, not a fresh audit of the host.
The shared `media` group remains necessary for active Plex, MeTube, and TubeSync.
See [retirement and restoration](RETIRED-SERVICES.md#arr-stack-retirement).

### Stateless Browser Proxies

changedetection.io and Karakeep each use a dedicated Canonical Squid
`7.2-26.04_edge` proxy using the same approved digest and shared read-only
`services/shared/config/browser/squid.conf`. Both browser and proxy services
are active by default in Compose, without profiles. Neither proxy needs a
dataset, host service account, ownership init, new secret, or database backup.
Each uses only `/tmp` scratch, a read-only root filesystem, dropped
capabilities, `${BROWSER_PROXY_MEM_LIMIT:-256m}`, and a 100-PID limit.

Only each proxy joins its app's browser-egress bridge. Chrome is attached
only to the internal browser network, which it shares with app clients and
the proxy. There are no host-published proxy ports or new host firewall or
dependency requirements. Internal-site crawling/monitoring is intentionally
unsupported by the [public-website-only policy](ARCHITECTURE.md#browser-egress-policy-public-websites-only);
do not add direct fallbacks, bypass rules, or Chrome egress networks.
Non-browser Basic HTTP app traffic is not filtered through this proxy.

The DHI browser mounts `services/shared/config/browser/launch.mjs`
read-only. The minimum `153.0.8010.52` is mandatory: neither browser definition
sets `BROWSER_ALLOW_UNPATCHED_VERSION`, so older cached `153.0.8010.47`
images fail closed. A fresh pull of the unchanged DHI tag
reported Chromium `153.0.8010.52` from the actual binary on a disposable
rootful Podman VM; see the
[verified image references](ARCHITECTURE.md#browser-egress-policy-public-websites-only).
Both services watch the
shared `browser` directory for config changes. Initial DHI adoption is
tag-only, with Renovate digest pinning to follow; no custom image publication
or new persistent storage is required.

Normal deployment recreates changed browser definitions; no profile-related
shutdown is required for this transition. For existing apps **without a pending
database migration/recovery**, use the sourced aliases to run
`dccd-app karakeep`, `dccd-app changedetection`, then `dccd-all`.
If Karakeep still has the older Meilisearch database, follow
[snapshot-protected recovery](BACKUP.md#snapshot-protected-app-recovery)
first; do not use these aliases to install the recovery changes.
Verify both browsers meet the version floor without an exception
warning and that service health and browser workflows pass.
See [Browser Runtime Validation](ARCHITECTURE.md#browser-runtime-validation)
for historical synthetic checks on the older image and remaining checks.
The new binary-version verification is not a production deployment or a
full application/proxy revalidation.

**Test runtime:** use rootful Podman on the test VM. The Canonical image
contains layer file ownership outside that VM's default rootless subordinate
UID range, preventing unpack there; this is distinct from the configured
runtime identity. The target TrueNAS runtime is rootful Docker. The proxy's
effective runtime UID remains the explicitly configured non-root identity,
which worked in the proxy test. No host UID-range or dependency change is
required by this deployment.

### Immich Egress Proxies

Immich runs two per-service Squid proxies, `immich-server-proxy` and
`immich-ml-proxy`, on the same digest-pinned Canonical image as the browser
proxies. Each mounts its own read-only config from
`services/immich/config/squid/` and allows HTTPS `CONNECT` only to a fixed host
allowlist. Like the browser proxies, neither needs a dataset, host service
account, ownership init, new secret, or backup. Each runs as `65534:65534`
with `/tmp` scratch, a read-only root, dropped capabilities,
`${PROXY_MEM_LIMIT:-256m}`, and a 100-PID limit, with no published ports.
See the [Immich network and egress model](ARCHITECTURE.md#immich-network-and-egress-model).

### Shared Purpose Groups

These groups have no matching user account. They grant cross-service access to shared datasets.

changedetection.io, Open Archiver, Pocket ID, TREK, Vector, Victoria, vmagent, and Warehouse use only their dedicated primary groups; they require no
membership in the shared groups below.

| GID  | Group               | Purpose                                                                    | Active services using as primary group                 |
| ---- | ------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------ |
| 3200 | `media`             | Read/write access to media datasets; retain retired memberships separately | MeTube (UID 3107), Plex (UID 911), TubeSync (UID 3118) |
| 3202 | `private-photos`    | Access to private photos (Immich upload dir)                               | Immich (UID 3106)                                      |
| 3203 | `private-documents` | Access to private documents (reserved)                                     | —                                                      |

### Plex Exception

Plex stays at UID 911 (LinuxServer image default) with PGID 3200 (`media`). The s6-overlay init system manages permissions internally. UID 911 is reserved exclusively for Plex — no other service may use it. For naming consistency, create a `svc-app-plex` user on TrueNAS with UID 911 and primary group `media` (GID 3200).

Retirement does not change this account or its primary `media` membership.
`plex-init` also prepares `./data/config` and `./backups` for Plex's
`PUID`/`PGID`; see the [init container inventory](ARCHITECTURE.md#volume-permissions-init-container-pattern).

### TrueNAS Host Setup

For apps supported by `scripts/truenas-prep-app.sh`, run the reusable
preparation command from the repository root instead of manually creating the
app identity and child dataset. The root `truenas-apps.json` provisioning
registry is the declarative source for supported apps. Each `apps.<name>` entry
defines the dedicated account name, shared UID/GID, and whether the
administrative user needs auxiliary app-group membership.
`truenas-apps.schema.json`, CI, and Lefthook validate the registry fields and
service directory references. The helper requires `jq` on `PATH` to read the
JSON registry and construct TrueNAS API payloads.

#### Registry Coverage

The registry currently declares **26 app stacks** using the existing dedicated
account model: `adguard`, `airtrail`, `alloy`, `bitwarden`, `changedetection`, `dawarich`,
`dozzle`, `drawio`, `gatus`, `homepage`, `karakeep`, `memos`, `mosquitto`,
`open-archiver`, `openclaw`, `outline`, `pocket-id`, `traefik`, `trek`, `trek-export`, `unifi`,
`vector`, `victoria`, `vmagent`, `warehouse`, and `wmbusmeters`.

Registry declaration is not host provisioning or deployment approval.
For a Pocket ID rebuild, use its
[fresh deployment runbook](services/pocket-id.md#fresh-deployment-runbook)
to sync/decrypt before preparation and create the app network before deploying Traefik.

Each uses the exact `svc-app-<key>` account/group name and a matching UID and
primary GID from the registry. `admin_group_member` is `false` for every
enrolled app except Dawarich, whose existing administrative-access requirement
remains enabled. Enrollment does not change Compose runtime identities or
make every container use the host account.

TREK was added to the registry on 2026-12-12 when it was activated; follow its
[post-merge deployment](services/trek.md#post-merge-deployment) for the
app-first sequence.

A registry key identifies an app stack under `services/`, not an individual
init, browser, database, or backup container. Outline is enrolled because its
dedicated host account is used by the backup sidecar; the main application's
image-internal identity remains managed separately as described above.

Advanced provisioning remains deferred to
[issue #772](https://github.com/DevSecNinja/truenas-apps/issues/772):

- Legacy account-name aliases: `echo-server`, `matter-server`, and
    `traefik-forward-auth`.
- Shared media/photo primary groups and [Plex's fixed identity](#plex-exception).
- Apps requiring no host account or dataset-only provisioning.

Do not treat these deferred cases as helper-supported or allocate replacement
identities to force them into the current model. The registry and the helper's
generated usage output remain the authoritative supported-key list.

#### TrueNAS Script Dependency Policy

Scripts executed directly on TrueNAS must minimize external dependencies:

- Verify each new command or library against the actual TrueNAS baseline or a
    documented provisioning path before using it.
- Prefer shell built-ins and existing dependencies. The provisioning helper
    reuses `jq` for the JSON registry rather than adding `yq`.
- Python may be used when appropriate after verifying its interpreter and
    required libraries against the host baseline. Its standard library does not
    parse YAML; JSON plus the existing `jq` dependency lets this helper avoid
    PyYAML or another package.
- Do not assume tools installed by `mise` for development or CI are available
    at TrueNAS runtime.
- For an unavoidable dependency, add an explicit availability check, document
    its installation or provisioning path, and validate it on the TrueNAS host.
    Redesign the implementation if those conditions cannot be met.
- Test behavior without optional or non-guaranteed commands when relevant.

The `yq` requirement in [Multi-Server Deployment](#multi-server-deployment)
applies only to explicitly provisioned non-TrueNAS server mode.

#### Existing-App Recovery Helper

`scripts/truenas-recover-app.sh` is separate from the provisioning helper:
it stops and snapshots an **existing** Custom App before Git sync/decryption,
then redeploys it, without creating accounts or datasets. Its generic argument
is the directory name under `services/`; passing a name does not establish
migration compatibility.
Follow the [recovery workflow and first-install warning](BACKUP.md#snapshot-protected-app-recovery)
before running it as the deployment user:

```sh
cd /mnt/vm-pool/apps
bash scripts/truenas-recover-app.sh karakeep
```

The helper needs the usual Git/SOPS/Docker deployment environment, `age.key`,
sudo access for Docker and ZFS, and host commands including `flock`, `jq`,
and `zfs`. The operator confirmed those three at `/usr/bin/flock`,
`/usr/bin/jq`, and `/usr/sbin/zfs`; this is an availability check, not a
production recovery test. Do not run the entire helper with sudo.
`RECOVERY_WAIT_TIMEOUT` defaults to 900 seconds; see the recovery workflow
for overrides, coverage limits, retry behavior, and explicit snapshot cleanup.

**Deployment coordination:** `scripts/lib/deployment-lock.sh` supplies one
advisory `.dccd.lock` per canonical repository checkout, shared by DCCD and
the helper. Git, SOPS, and shared configuration make an app-only lock
insufficient. A competing DCCD operation fails rather than deploying
concurrently, including sync-only and removal operations. Only the recovery
helper's selected-app child DCCD is admitted through its maintenance marker;
the lock descriptor is inherited across that child and DCCD's update re-exec.
Other apps keep running but cannot be deployed concurrently from this checkout.

All DCCD hosts require `flock`, including non-TrueNAS server-mode (`-S`) hosts;
missing `flock` fails before sync or deployment. The TrueNAS operator already
confirmed it is available. On Debian/Ubuntu non-TrueNAS servers, provision
`util-linux` before updating DCCD (for example, `sudo apt-get install util-linux`).
Do not install packages on the TrueNAS appliance.

The process lock ends when its last inherited descriptor closes, but
**`.dccd.lock` intentionally persists**. Never delete it to unlock a deployment:
replacement would split locks across different inodes. The separate
`.dccd-maintenance` marker continues blocking ordinary DCCD after failure,
including initial validation failures before a snapshot exists. Before the
first deployment attempt, sync, target-coverage, or image-pull failures leave
the app stopped with its pre-sync snapshot retained. A same-app retry may sync
again until
`org.truenas-apps:recovery-target-revision` is set; afterwards the checkout
and resolved image inventory must match the frozen target; Git sync is skipped.
The image inventory is persisted in `org.truenas-apps:recovery-target-images`
before freezing the revision and guards against mutable-tag drift.
Success clears the marker, not the lock file or retained snapshot. Default to
a same-app rerun; unsupported storage or deliberately abandoned recovery
needs operator resolution, not blind marker removal.

**TrueNAS UI actions, manual Docker commands, other tools, and separate
checkouts do not honor this coordination.** Do not use them to restart,
deploy, or modify app state during recovery; read-only diagnostics are fine.
Old pre-lock DCCD processes also cannot participate: first installation
requires pausing cron, waiting for them to finish, and taking a manual
protective snapshot **before updating code**. The updated DCCD's `-D` mode
skips both deployment and orphan cleanup; follow the linked bootstrap procedure
before using an older installation's `dccd-decrypt` alias to obtain it.

#### App Destroy Helper

`scripts/truenas-destroy-app.sh` resets or removes **one** registered app
(an app listed in `truenas-apps.json`) on `svlnas`. The `destroy-app` alias
in `scripts/aliases.sh` wraps `bash /mnt/vm-pool/apps/scripts/truenas-destroy-app.sh`
and refuses to run elsewhere. Run it as the deployment user, **not root**: host
commands use `sudo` internally, and `dccd.sh` refuses root.

<!-- dprint-ignore -->
!!! note "Validated with mocks only"
    The helper is covered by mock-based tests. It has not yet been exercised on
    a real TrueNAS host, and the exact `midclt` `app.delete`, `user.delete`,
    and `group.delete` payloads are unverified there. Confirm on first real use
    and always start with `--dry-run`.

```sh
destroy-app --dry-run <app>
destroy-app <app>
destroy-app --dry-run --purge <app>
destroy-app --purge --accept-data-loss <app>
```

<!-- dprint-ignore -->
!!! warning "Purge a retired app before its retirement PR is merged"
    The helper refuses apps that are not listed in `truenas-apps.json`, and a
    purge needs `services/<app>/compose.yaml` to classify database backups.
    The retirement PR removes both, so `destroy-app --purge` cannot run after
    that PR is merged and deployed. Run `destroy-app --dry-run --purge <app>`
    and then the real purge while the app is still registered and its compose
    file exists. If the PR is already merged, clean up manually (Custom App,
    dataset, admin group membership, `svc-app-<app>` user and group) instead of
    weakening the unknown-app guard.

Full syntax:

```text
destroy-app [--dry-run] [--purge --accept-data-loss] [--recursive]
            [--include-backups] [--remove-images] [--skip-backup-check]
            [--allow-protected] <app>
```

| Option                | Applies to | Effect                                                                           |
| --------------------- | ---------- | -------------------------------------------------------------------------------- |
| `--dry-run`           | Both       | Read-only: lists every item with its command; needs no TTY and takes no lock     |
| `--purge`             | Purge      | Also deletes the Custom App, dataset, and account; requires `--accept-data-loss` |
| `--accept-data-loss`  | Purge      | Acknowledges that the dataset is destroyed permanently                           |
| `--recursive`         | Purge      | Also destroys child datasets and snapshots of the app dataset                    |
| `--include-backups`   | Wipe       | Also wipes `./backups`                                                           |
| `--remove-images`     | Both       | Removes images used only by this app's containers                                |
| `--skip-backup-check` | Purge      | Skips the `*-db-backup` freshness check; allows a missing `compose.yaml`         |
| `--allow-protected`   | Both       | Allows infrastructure apps (see Guardrails)                                      |

Two modes exist. The default **wipe** keeps everything needed for
`dccd-app <app>` to redeploy a fresh instance. **Purge** removes the app from
the host entirely.

| Item                                | Wipe (default)                | Purge                       |
| ----------------------------------- | ----------------------------- | --------------------------- |
| Stop and remove the compose project | Yes (`dccd.sh -R`)            | Yes (`dccd.sh -R`)          |
| Kept ZFS safety snapshot            | Yes                           | No                          |
| Contents of `./data`                | Wiped                         | Destroyed with dataset      |
| Contents of `./backups`             | Only with `--include-backups` | Destroyed with dataset      |
| `./config`                          | Kept                          | Destroyed with dataset      |
| TrueNAS Custom App registration     | Kept                          | Deleted                     |
| App dataset                         | Kept                          | Destroyed                   |
| Admin auxiliary group membership    | Kept                          | Removed                     |
| `svc-app-<app>` user and group      | Kept                          | Deleted                     |
| Images                              | Only with `--remove-images`   | Only with `--remove-images` |

```mermaid
flowchart LR
    subgraph Wipe
        direction LR
        W1[Remove containers] --> W2[Safety snapshot] --> W3[Wipe ./data]
    end
    subgraph Purge
        direction LR
        P1[Remove containers] --> P2[Custom App] --> P3[Dataset] --> P4[Admin membership] --> P5[User] --> P6[Group]
    end
```

Purge takes no snapshot because it would be destroyed with the dataset. Each
step runs only if the steps it depends on were confirmed and completed:

| Step                          | Requires completed                     |
| ----------------------------- | -------------------------------------- |
| Snapshot                      | Containers                             |
| `./data` and `./backups` wipe | Containers and snapshot                |
| Custom App                    | Containers                             |
| Dataset                       | Containers and Custom App              |
| Admin membership              | Dataset                                |
| User (account)                | Dataset and admin membership           |
| Group                         | Dataset, admin membership, and account |

A step whose requirement was declined or skipped is reported as skipped. A
failed step stops the run with exit code 1; the summary table (step and
status) is still printed, and later steps are not run. Exit code 2 means the
run finished but some items were declined.

**Wipe details:** the safety snapshot is named `<dataset>@pre-destroy-<UTC timestamp>-<pid>`
and carries the user properties `org.truenas-apps:destroy-app` and
`org.truenas-apps:destroy-mode`. It is never removed by the helper; see
[pre-destroy snapshots](BACKUP.md#pre-destroy-safety-snapshots) for cleanup.
The `./data` directory and the dataset stay in place.

**Purge details:**

- The Custom App deletion removes the registration only; images and ix volumes
    are not selected.
- The app dataset also holds the tracked service files and the decrypted `.env`.
    After destroying it, the helper restores tracked files with
    `git checkout -- services/<app>`.
- The dataset is destroyed before the account steps. The helper cannot be
    rerun for the app afterwards (its mounted-dataset guard fails), so if the
    admin membership, user, or group step is declined or fails, remove the
    remaining admin aux-group membership, `svc-app-<app>` user, and group
    manually in the TrueNAS UI.
- The `svc-app-<app>` user and group are deleted. While the app is still in
    `truenas-apps.json` its IDs are reserved there. A retirement PR removes that
    entry, so it must first record the UID and GID in a retained-reservations
    table (see [Retained Arr Account Reservations](#retained-arr-account-reservations))
    and they must never be reused.
- The Docker frontend network is not removed. In wipe mode it is kept for the
    `dccd-app <app>` redeploy. In purge mode, remove the app's attachment from
    Traefik through the retirement process, then remove the network manually.
    Do not use `dccd-all` for this: it force-deploys every registered app.
- Local `./backups` are lost with the dataset. Rely on replicated or off-site
    copies and confirm they are current first. For apps with a `*-db-backup`
    service, the helper requires a completed local dump under 48 hours old
    (see Guardrails).

**Guardrails** (each refusal happens before any change):

- Unknown app: not listed in `truenas-apps.json`.
- Protected app (`traefik`, `adguard`, `alloy`, `gatus`, `pocket-id`, `_bootstrap`,
    `shared`), unless `--allow-protected` is given. Wiping Pocket ID reopens the
    unauthenticated first-administrator setup on the next deploy, so pause
    scheduled deployments until the administrator is claimed (see the
    [Pocket ID README](services/pocket-id.md)).
- An app directory that is not its own mounted dataset, or a symlinked service
    directory.
- A user or group whose UID/GID differs from `truenas-apps.json`.
- Wipe while the dataset has child datasets. Handle them manually or use
    `--purge --recursive`.
- Purge while the dataset has child datasets or snapshots, unless
    `--recursive` is given. Auto-snapshots are the 3-2-1 backups, so review the
    printed list first.
- Purge when `compose.yaml` has a `*-db-backup` service and `./backups/db-backup`
    has no completed dump. A completed dump is a non-empty file newer than
    48 hours with a non-empty sibling `<dump>.sha1`. When the service declares
    `dccd.backup-jobs`, every listed job needs its own such dump, matched by the
    engine prefix of its `DBnn_TYPE` (for example `pgsql_` and `redis_`). Files ending in `.sha1`,
    `.log`, `.tmp`, or `.part` do not count. Override with `--skip-backup-check`.
- Purge when `services/<app>/compose.yaml` is missing, because backups cannot
    be classified. Verify a fresh backup manually, then pass `--skip-backup-check`.
- A live or dry purge run from inside `services/<app>` (the shell would keep the
    dataset busy, so `zfs destroy` would fail after the Custom App was deleted).
    Run it from another directory such as `/mnt/vm-pool/apps`.
- A foreign dataset mounted anywhere below the app directory (nested mount)
    that is not a child of the app dataset.
- Wipe with a `./data` directory (and `./backups` with `--include-backups`)
    that is a symlink or lives on another device.
- A pending deployment recovery marker (`.dccd-maintenance`). It is checked
    after the deployment lock is taken, so it blocks live runs only (not
    `--dry-run`). Resolve the recovery first, as described above.
- A ZFS inventory, `docker ps`, `docker network ls`, or image listing failure.
    The helper aborts instead of treating the result as empty or the app as
    stopped.
- Running as root.

A running `*-db-backup` container is not a refusal: the helper waits for it for
up to `DESTROY_WAIT_TIMEOUT` seconds before removing the containers.

**Confirmation model:** there is intentionally **no** `--yes` or bypass flag.

1. `--dry-run` prints every item and its command, then exits without changes.
2. A live run needs a terminal and first asks for the typed app name.
3. Immediately before each item, a `y/N` prompt appears. The dataset and
    account prompts require typing the dataset name or account name.
4. Declining an item skips the items that depend on it. Declining the container
    removal aborts the run. Closed input (EOF) fails closed.

| Exit code | Meaning                                 |
| --------- | --------------------------------------- |
| `0`       | Done                                    |
| `1`       | Refused or failed                       |
| `2`       | Partially applied (declined items kept) |

**Deployment coordination:** a live run holds the deployment lock from
`scripts/lib/deployment-lock.sh` for its whole duration, so cron deployments
from this checkout are blocked until it finishes. `--dry-run` takes no lock.

**Not changed automatically:** the helper only prints a hint for repo-side
configuration: `services/<app>/` in Git, the Traefik frontend network, AdGuard
DNS records, Gatus checks, SOPS secrets, `truenas-apps.json`, and docs. For a
retirement, follow `.github/skills/retire-docker-app/SKILL.md` and
[Retiring an App](#retiring-an-app). To onboard the app again after a
purge, use the [Brand-New Custom App Rollout](#brand-new-custom-app-rollout).

Environment overrides:

| Variable               | Default         | Purpose                               |
| ---------------------- | --------------- | ------------------------------------- |
| `TRUENAS_ADMIN_USER`   | `truenas_admin` | Administrative user in the app groups |
| `DESTROY_WAIT_TIMEOUT` | `900`           | Seconds to wait for a running backup  |

For a broken app that only needs a clean state, see
[Reset a broken app to a clean state](TROUBLESHOOTING.md#reset-a-broken-app-to-a-clean-state).

#### Brand-New Custom App Rollout

Use this sequence after merging a new registry-supported app. On `svlnas`, the
aliases must already be sourced from `/mnt/vm-pool/apps/scripts/aliases.sh`.

Registry enrollment is not production approval. For blocked candidates such
as Open Archiver, first complete the
[service-specific activation prerequisites](services/open-archiver.md#first-run-setup):
per-image adoption and runtime clearance, a reviewed Compose pin of the
approved current-source, published and digest-verified derivative, and the
administrator-only Entra app-role assignment before Custom App creation.
No separate onboarding profile is required. Manual Custom App creation
controls initial enrollment: TrueNAS-mode dccd skips a missing
`/mnt/.ix-apps/app_configs/<app>/versions` directory. Generic/unscoped dccd
outside TrueNAS mode and raw Compose do not have this guard; Open Archiver
has no profile and all eight services are selected normally. Use the sourced
TrueNAS aliases and sequence below, not generic discovery.

1. Pull the merged changes and decrypt SOPS files while limiting the first pass
    to the new app:

    ```sh
    dccd-app <app>
    ```

    Because the TrueNAS Custom App does not exist yet, dccd reports that its
    TrueNAS app config directory is missing and skips deployment. This is
    expected during the first pass. Do not run `dccd-all` first: Traefik may
    already reference the new frontend network before its Custom App and network
    exist.
2. From the updated checkout, provision the registry-declared account, group,
    and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh <app>
    ```

    The helper preserves the files already checked out under the service
    directory.
3. In the TrueNAS UI, create a Custom App named `<app>` with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/<app>/compose.yaml
    services: {}
    ```

    Confirm the app's frontend network exists before adding any deferred shared
    Traefik attachment and external declaration through normal reviewed,
    tracked changes.
4. Run the canonical final deployment:

    ```sh
    dccd-all
    ```

    This force-deploys all TrueNAS apps in the normal order, includes the new
    app and dependent AdGuard and Traefik changes, decrypts secrets, and runs the
    default backup freshness check.
5. Complete the application-specific first-run setup and verify health and
    access.

Do not replace this handoff with raw `git pull`, raw `dccd.sh` invocations, or
an improvised series of targeted app deployments unless troubleshooting or
explicitly requested.

The helper reads the selected registry entry and creates or verifies the app
group and user using the allocation in the
[App Service Accounts](#app-service-accounts) table. It adds the administrative
user to the app group only when requested, creates the app child dataset beneath
the ZFS dataset mounted at `services/`, and sets the app directory to the
administrative owner with mode `0770`. If the service directory already
contains the checkout, the command stages and restores those files around
dataset creation. Repeated runs are safe: existing matching resources are
reused, while account name or ID collisions stop the operation. It also refuses
to create a missing dataset while the app is running. The helper's usage output
lists the current registry keys. Set `TRUENAS_ADMIN_USER` only when the local
administrative account is not `truenas_admin`.

The `services/` parent must already be a mounted ZFS dataset. Use the manual
creation procedure below only for justified apps that cannot use the helper.

**Important:** When creating service accounts in TrueNAS, always **create the group first**, then the user. If you rely on TrueNAS's "auto-create primary group" checkbox when creating a user, TrueNAS assigns the earliest available GID — which may not match the desired UID. By pre-creating the group with the correct GID, the auto-created primary group step is skipped and UID = GID is guaranteed.

Creation order for each app service account:

1. Create group `svc-app-<name>` with GID matching the UID (e.g., GID 3100) — this is a GID reservation to prevent conflicts
2. Create user `svc-app-<name>` with UID matching the GID (e.g., UID 3100), primary group set to the app's functional group (e.g., `media` for media apps, or the `svc-app-*` placeholder for apps that don't need shared access)
3. For apps with git-tracked config (`./config`): add `truenas_admin` to the app's functional primary group — this grants group-write access to chown'd config files, allowing `git pull` without permission conflicts

For shared purpose groups (`media`, `private-photos`, `private-documents`):

1. Create the groups with the designated GIDs (3200, 3202, 3203).
2. Configure the relevant service accounts' group memberships:
    - `svc-app-plex` (911): primary group `media` (3200)
    - `svc-app-metube` (3107): primary group `media` (3200)
    - `svc-app-immich` (3106): primary group `private-photos` (3202)
3. Add `truenas_admin` as an auxiliary group member of each group if admin access to those datasets is needed

### apps Dataset ACLs

The git repo lives on the `vm-pool/apps` dataset. Because `dccd.sh` decrypts `secret.sops.env` → `.env` files into this tree, access must be restricted to prevent other users from reading secrets.

Create the `vm-pool/apps` dataset via the TrueNAS GUI with these properties:

| Setting      | Value | Why                                                                                            |
| ------------ | ----- | ---------------------------------------------------------------------------------------------- |
| Compression  | `lz4` | Low CPU overhead; reduces snapshot size, replication transfer time, and Cloud Sync uploads     |
| Enable Atime | Off   | Prevents a write on every read; no benefit for app data workloads                              |
| ACL Type     | Off   | Plain Unix permissions; NFSv4 adds complexity with no benefit (same as `archive-pool/content`) |

Verify compression is active: `zfs get compression vm-pool/apps` should return `lz4`. For the `archive-pool/content` dataset, `zstd` is configured instead — see [Dataset Layout](#dataset-layout).

**Owner:** `truenas_admin` — allows `git pull` without sudo. Root does not need ownership because it bypasses all permission checks on Linux/ZFS.

**Owning group:** `truenas_admin`.

Configure the following Unix permissions on the `vm-pool/apps` dataset using the TrueNAS **Unix Permissions Editor**:

| Setting | Value                    |
| ------- | ------------------------ |
| User    | `truenas_admin`          |
| Group   | `truenas_admin`          |
| User    | Read ✓ Write ✓ Execute ✓ |
| Group   | Read ✓ Write ✓ Execute ✓ |
| Other   | No permissions           |

Enable both **Apply permissions recursively** and **Apply permissions to child datasets**. Child datasets are created as `root:root` regardless of the parent's permissions, so this must be done after all child datasets exist.

This gives `truenas_admin` full access while blocking all other users from reading decrypted `.env` files containing secrets. Root does not need explicit permissions — it bypasses all permission checks.

**Per-app runtime directories** are handled separately by init containers,
not by broad dataset-level permission resets:

1. Init containers prepare runtime-only `./data` paths for the declared
    service identities; they never chown or chmod tracked `./config`.
2. Keep tracked configuration owned by the deployment user and mount it
    read-only. If runtime changes are needed, seed a separate `./data` copy.
3. Apply administrative group membership only when the registry requests it.
    Private apps such as Open Archiver require elevated recovery access instead.

### AirTrail Dataset

**Nothing is provisioned yet (2026-12-16).** Registry key
`airtrail` declares the child dataset `vm-pool/apps/services/airtrail`, listed
in the setup dataset list. The image gate is cleared by an owner-accepted
exception (see [adoption status](services/airtrail.md#adoption-status-2026-12-16)).
Do not create the dataset until the pull request merges. Then the
[after-merge rollout](services/airtrail.md#after-merge) provisions it with:

```sh
cd /mnt/vm-pool/apps
sudo bash scripts/truenas-prep-app.sh airtrail
```

The helper preserves the checked-out files and creates or verifies the
`svc-app-airtrail` account (UID `3140`) and its matching primary group without
administrative group membership (`admin_group_member: false`).

| Path                        | Owner                                         | Purpose                                                                                                                     |
| --------------------------- | --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| `./data/db`                 | PostgreSQL image-internal user                | PostgreSQL 18 cluster (`/var/lib/postgresql`), created with `--data-checksums`                                              |
| `./data/uploads`            | `3140:3140`, mode `u=rwX,g=rwX,o=`            | **Critical mutable file state**: airline icons (re-downloaded from upstream) and any custom uploads; small, not in the dump |
| `./backups/db-backup`       | `3140:3140` through the named backup identity | ZSTD-compressed, GPG-encrypted PostgreSQL dumps with SHA1 sidecars; 48-hour retention                                       |
| `./config/squid/squid.conf` | Deployment user (Git-tracked)                 | Egress allowlist, mounted read-only into `airtrail-egress-proxy`; never chowned by init                                     |

`airtrail-init` chowns only `./data/uploads` to `3140:3140` and applies
`u=rwX,g=rwX,o=`. Before that it refuses empty, `CHANGE_ME` or `GENERATE`
secrets and a non-alphanumeric database password. PostgreSQL and
`airtrail-db-upgrade` manage `./data/db` themselves. The nfrastack `4.9.2`
backup creates and checks image-local `airtrailbackup` (`3140:3140`) through
`DBBACKUP_USER`/`DBBACKUP_GROUP`, because the image ignores `USER_DBBACKUP`
([#1382](https://github.com/DevSecNinja/truenas-apps/issues/1382)); see
[AirTrail backup and restore](BACKUP.md#airtrail-backup-and-restore).

`airtrail-frontend` and `airtrail-backend` are owned by the AirTrail stack, not
`_bootstrap`, and Traefik and vmagent reference them as external networks. They
exist only after the Custom App starts. Storage-layer coverage is unverified
until the dataset exists; after deployment, verify snapshots, replication and
off-site recovery for the child dataset before claiming protection. See the
[network and access model](ARCHITECTURE.md#airtrail-network-and-access-model).

### changedetection.io Dataset

Registry key `changedetection` provisions
`vm-pool/apps/services/changedetection`. Follow the complete
[brand-new Custom App rollout](#brand-new-custom-app-rollout), using:

```sh
cd /mnt/vm-pool/apps
sudo bash scripts/truenas-prep-app.sh changedetection
```

The helper preserves the checked-out files and creates or verifies the
dedicated account and matching primary group without administrative group
membership.

| Path                    | Purpose                                                                                                  |
| ----------------------- | -------------------------------------------------------------------------------------------------------- |
| `./data` → `/datastore` | **Critical mutable file state**: global/watch/tag JSON, `secret.txt`, history snapshots, and screenshots |

There is no SQLite or other formal database, database-backup sidecar, or
encrypted database dump. The complete directory uses the existing vm-pool
snapshot, replication, and encrypted off-site Cloud Sync coverage. Live file
snapshots are not multi-file application-consistent: gracefully stop the app
before a manual consistent snapshot/export, and restore the complete stopped
datastore. See [Restore changedetection.io file state](BACKUP.md#restore-changedetectionio-file-state).

`changedetection-init` chowns only `./data` to the app account and applies
`u=rwX,g=,o=`. Use elevated privileges for recovery rather than broadening
permissions or granting shared-group access.

#### Static Browser Subnet Reservation

| Reservation                | Value                                             |
| -------------------------- | ------------------------------------------------- |
| Internal IPv4-only network | `changedetection-browser`                         |
| Subnet                     | `172.30.100.16/29`                                |
| Dynamic allocation range   | `172.30.100.16/30`                                |
| Chrome static address      | `172.30.100.22`                                   |
| CDP endpoint               | `PLAYWRIGHT_DRIVER_URL=http://172.30.100.22:9222` |

Reserve this subnet against overlap with Docker, LAN, and VPN networks.
Chrome's address is outside the dynamic allocation range. If relocating the
subnet, update IPAM, Chrome's `ipv4_address`, and `PLAYWRIGHT_DRIVER_URL`
together. The app uses the IP-based HTTP discovery endpoint on each
connection. App, Chrome, and proxy share the control network. Only the proxy joins
`changedetection-browser-egress`. Chrome remains internal-network-only, with
no published ports or frontend membership. See the
[network and access model](ARCHITECTURE.md#changedetectionio-network-and-access-model).

### Dawarich Dataset

Create `vm-pool/apps/services/dawarich` as a child dataset. It contains the
Compose definition and encrypted secrets alongside all Dawarich runtime data:

| Path                  | Purpose                                                                               |
| --------------------- | ------------------------------------------------------------------------------------- |
| `./data/app-tmp`      | Rails application temporary paths, including PID, cache, socket, and home directories |
| `./data/db`           | PostGIS database                                                                      |
| `./data/public`       | Generated public assets                                                               |
| `./data/redis`        | Redis persistence                                                                     |
| `./data/sidekiq-tmp`  | Sidekiq worker cache and home directories                                             |
| `./data/storage`      | Dawarich application storage                                                          |
| `./data/watched`      | Watched GPS import directory                                                          |
| `./backups/db-backup` | ZSTD-compressed, GPG-encrypted PostgreSQL backups with SHA1 sidecars                  |

Before the first deployment:

1. From the repository root on TrueNAS, provision the account, administrative
    group membership, and child dataset:

    ```sh
    sudo bash scripts/truenas-prep-app.sh dawarich
    ```

    The helper ensures that the `svc-app-dawarich` group uses GID 3128, adds
    `truenas_admin` as an auxiliary member for access to mode `770` runtime
    directories, creates the `svc-app-dawarich` user with UID 3128 and that
    primary group, and creates the `vm-pool/apps/services/dawarich` dataset.
2. Manually populate every required value in
    `services/dawarich/secret.sops.env`.

`dawarich-init` assigns the public assets, storage, watched imports, and the
app/worker temporary paths to `3128:3128`. Redis is assigned to its
image-internal `999:999` identity. PostGIS manages its own runtime directory
permissions. The nfrastack/db-backup `4.9.2` compatibility release manages the
backup path while mapping its internal user and group to `3128:3128` through
`USER_DBBACKUP` and `GROUP_DBBACKUP`. The init container retains `CHOWN`,
`FOWNER`, and `DAC_OVERRIDE`; `DAC_OVERRIDE` lets repeat deployments traverse
mode `770` runtime paths. Before changing ownership, it fails if any required
decrypted value is empty or `CHANGE_ME`. PostGIS and Redis depend on successful
init completion, so a placeholder database password cannot initialize PostGIS.

The internal `dawarich-backend` network is owned by `_bootstrap` and referenced
as external by both vmagent and Dawarich. A full `dccd.sh` deployment processes
`_bootstrap` first, so the network exists before either consumer on a fresh
host. Redis and the database backup container remain backend-only. The backup
container sets `ENABLE_NOTIFICATIONS=FALSE` and does not join
`dawarich-frontend`; all remaining `NOTIFICATIONS_EMAIL_*` variables configure
Dawarich application email only.

The backup container runs `backup-now` with `MODE=MANUAL` on every full
`dccd.sh` deployment. It uses ZSTD compression, GPG passphrase encryption
through `DEFAULT_ENCRYPT` and `DEFAULT_ENCRYPT_PASSPHRASE`, a SHA1 sidecar, and
`DEFAULT_CLEANUP_TIME=2880`. Runtime testing successfully decrypted and
restored the dump into a fresh PostgreSQL database. Version 5.0.0 was
intentionally not selected because runtime restore validation failed with an
invalid bigint conversion; `4.9.2` preserves the proven v4 workflow but is an
unsupported artifact from the actively maintained nfrastack upstream project.
Pocket ID's backup-only exception does not cover Dawarich; see the
[v4 compatibility constraint](BACKUP.md#v4-compatibility-constraint).

### OpenClaw Home Assistant Network

The internal `openclaw-home-assistant` network is owned by `_bootstrap`
(attached to `arr-egress-init` so Docker creates it) and referenced as external
by `openclaw` and `home-assistant` only. A full `dccd.sh` deployment processes
`_bootstrap` first, so the network exists before either consumer on a fresh
host. It is `internal: true` and Docker allocates its subnet. It gives OpenClaw
read-only access to the svlnas Home Assistant through the MCP endpoint and does
not reach `iot-backend`. It does not block routed access to the
production Home Assistant on VLAN50, because OpenClaw keeps egress through its
`openclaw-frontend` bridge; a verified router or UniFi firewall block is a
prerequisite. No dataset, UID, or GID changes are involved. See
[Architecture](ARCHITECTURE.md#exception-openclaw-home-assistant) and the
[OpenClaw guide](services/openclaw.md#home-assistant-access-read-only).

### Internal API Gateway Consumer Network (api-openclaw)

The internal `api-openclaw` network is OpenClaw's consumer network for the
Internal API gateway. It is owned by `_bootstrap` (attached to
`arr-egress-init` so Docker creates it) and referenced as external by
`openclaw` and `traefik` only; providers such as Karakeep do not join it. It
has the fixed subnet `172.30.100.40/29` (dynamic range `172.30.100.40/30`), IPv4-only (`enable_ipv6: false`) from
the reserved `172.30.100.32/27` consumer block, listed in
`internal-api-ipallowlist` on Traefik's unpublished `:8446` entrypoint.
OpenClaw's stdio Karakeep MCP server uses it to reach the
`karakeep-api-openclaw` router.
On rollout, run `dccd-app _bootstrap` before `dccd-all` so the network exists
before Traefik or OpenClaw redeploys; a full `dccd.sh` run processes
`_bootstrap` first on a fresh host. No dataset, UID, GID, secret, or DNS
changes are involved; the `./mcp` install directory stays inside the `openclaw`
dataset. See [Architecture](ARCHITECTURE.md#internal-api-gateway) and the
[OpenClaw guide](services/openclaw.md#karakeep-access-read-only).

### Internal API Gateway Consumer Network (api-trek)

The internal `api-trek` network is TREK's consumer network for the
Internal API gateway. It is owned by `_bootstrap` (attached to
`arr-egress-init` so Docker creates it) and referenced as external by `trek`
and `traefik` only; providers such as Dawarich do not join it. It has the fixed
subnet `172.30.100.32/29` (dynamic range `172.30.100.32/30`), IPv4-only (`enable_ipv6: false`) from the reserved
`172.30.100.32/27` consumer block, listed in `internal-api-ipallowlist` on
Traefik's unpublished `:8446` entrypoint.
On rollout, run `dccd-app _bootstrap` before `dccd-all` so the network exists
before Traefik or TREK redeploys; a full `dccd.sh` run processes `_bootstrap`
first on a fresh host. No dataset, UID, GID, secret, or DNS changes are
involved. See [Architecture](ARCHITECTURE.md#internal-api-gateway) and the
[TREK guide](services/trek.md#dawarich-integration-setup).

### Internal API Gateway Consumer Network (api-trek-export)

The internal `api-trek-export` network is the TREK exporter's consumer network
for the Internal API gateway. It is owned by `_bootstrap` (attached to
`arr-egress-init` so Docker creates it) and referenced as external by
`trek-export` and `traefik` only; TREK does not join it. It has the fixed
subnet `172.30.100.48/29` (dynamic range `172.30.100.48/30`), IPv4-only (`enable_ipv6: false`) from the reserved
`172.30.100.32/27` consumer block, listed in `internal-api-ipallowlist`.
Traefik takes the static address `172.30.100.54` with alias
`trek.internal-api`. On rollout, run `dccd-app _bootstrap` before `dccd-all`
so the network exists before Traefik redeploys; a full `dccd.sh` run processes
`_bootstrap` first on a fresh host. No DNS record is involved. See
[Architecture](ARCHITECTURE.md#internal-api-gateway) and the
[TREK exporter guide](services/trek-export.md#network-and-router).

### Internal API Gateway Consumer Network (api-dawarich)

The internal `api-dawarich` network is Dawarich's consumer network for the
Internal API gateway, used by Dawarich's TREK trip import. It is owned by
`_bootstrap` (attached to `arr-egress-init` so Docker creates it) and
referenced as external by `dawarich`, `dawarich-sidekiq` and `traefik` only;
TREK and the other Dawarich containers do not join it. It has the fixed subnet
`172.30.100.56/29` (dynamic range `172.30.100.56/30`), IPv4-only (`enable_ipv6: false`) from the reserved
`172.30.100.32/27` consumer block, listed in `internal-api-ipallowlist`.
Traefik takes the static address `172.30.100.62` with alias
`trek.internal-api`, and `arr-egress-init` takes the static address
`172.30.100.61`: the two Dawarich containers fill the `/30` dynamic range, so
the bootstrap endpoint must sit outside it. On rollout, run `dccd-app _bootstrap` before `dccd-all`
so the network exists before Traefik or Dawarich redeploys; a full `dccd.sh`
run processes `_bootstrap` first on a fresh host. No dataset, UID, GID, secret,
or DNS changes are involved. See
[Architecture](ARCHITECTURE.md#internal-api-gateway) and the
[Dawarich guide](services/dawarich.md#trek-integration-internal-api-consumer).

### Karakeep Dataset

`vm-pool/apps/services/karakeep` is the child dataset containing the
Compose definition and encrypted secrets alongside Karakeep's persistent data:

| Path                  | Purpose                                                          |
| --------------------- | ---------------------------------------------------------------- |
| `./backups/db-backup` | ZSTD-compressed, GPG-encrypted SQLite backups with SHA1 sidecars |
| `./data/karakeep`     | SQLite database and saved assets                                 |
| `./data/meilisearch`  | Regeneratable Meilisearch full-text search index                 |

Before the first deployment:

1. From the repository root on TrueNAS, provision the account and child
    dataset:

    ```sh
    sudo bash scripts/truenas-prep-app.sh karakeep
    ```

    The helper creates or verifies the `svc-app-karakeep` group with GID 3130,
    the `svc-app-karakeep` user with UID 3130 and that primary group, and the
    `vm-pool/apps/services/karakeep` child dataset. It does not add
    `truenas_admin` to the service group (`ADMIN_GROUP_MEMBER=false`). When
    creating the child dataset, it stages and restores the existing service
    directory. The command is safe to rerun and refuses account identity
    collisions or mismatches.
2. Populate the required Karakeep secrets through SOPS before deploying.

On every deployment, `karakeep-init` creates `./backups/db-backup` through its
`./backups:/backups` parent mount, assigns it and `./data/karakeep` and
`./data/meilisearch` to `3130:3130`, and restricts them to the service account.
The one-shot `karakeep-db-backup` sidecar reads
`./data/karakeep/db.db` read-only. Its s6 supervisor starts as root, then drops
the backup process to `3130:3130` through `USER_DBBACKUP` and
`GROUP_DBBACKUP`. The sidecar mounts the parent `./backups` directory at
`/backup-data` and writes to `/backup-data/db-backup`; this preserves the
pre-owned child when the image resets the read-write mount root to root
ownership, so host output remains exactly `./backups/db-backup`. ZFS snapshots,
replication, and off-site sync protect the full child dataset, including saved
assets and the regeneratable search index that are outside the SQLite backup.

### Open Archiver Dataset

Registry key `open-archiver` provisions
`vm-pool/apps/services/open-archiver` while preserving the checkout.
**This is a blocked candidate, not an approved deployment.** All eight image
inputs remain unapproved in the
[dated review](https://github.com/DevSecNinja/truenas-apps/issues/789#issuecomment-5859558979);
record clearance before activation. Shared Traefik intentionally omits the
candidate's frontend attachment and external network declaration until the
app network exists. All eight services, including init, migration, and backup,
have no Compose profile and are selected normally. Manual Custom App creation
controls initial TrueNAS enrollment; only TrueNAS-mode dccd skips a missing
app config directory. Generic/unscoped dccd outside TrueNAS mode and raw
Compose do not have that guard.
Use the [service-specific first-run procedure](services/open-archiver.md#first-run-setup),
which preserves the canonical `dccd-app open-archiver`, preparation, Custom
App, then `dccd-all` sequence. It requires image/runtime clearance and the
approved current-source image pin, with the tracked Traefik network entries
added through normal review after the Custom App creates its network.
Before Custom App creation or route exposure, configure the enabled
`open-archiver-access` Users/Groups role in the Entra registration selected by
`${AZURE_CLIENT_ID}` and assign only the bootstrap administrator in the
corresponding Enterprise application. Do not restrict the shared portal or
improvise network configuration outside Git. Host provisioning and real
Entra checks remain pending; earlier synthetic recovery is not risk acceptance.

| Path                  | Classification and protection                                                                                          |
| --------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup` | GPG-encrypted, ZSTD-compressed PostgreSQL and Valkey dumps with SHA1 sidecars; 48-hour local retention                 |
| `./data/archive`      | Critical encrypted email/attachment files; requires independent storage-layer backup matching database state           |
| `./data/meilisearch`  | Rebuildable full-text index containing sensitive searchable plaintext                                                  |
| `./data/postgres`     | PostgreSQL metadata, users, and encrypted source credentials; separate logical dump                                    |
| `./data/scratch`      | Regeneratable imports/temp files that may contain sensitive plaintext or in-flight work; drain and stop before cleanup |
| `./data/valkey`       | Persisted queue and transient MFA state; AOF plus RDB, also backed up through Redis protocol                           |

With `OPEN_ARCHIVER_REPAIR_PERMISSIONS=false` explicitly set, routine
`open-archiver-init` uses `umask 077` and pre-owns only the archive, scratch,
and search directory roots for the dedicated app identity, and database/queue
directory roots for their Compose identities. It applies `u=rwX,g=,o=` to
those five directories and mode `0700` to `./data`, without recursive
traversal. Restored descendants require an explicit
`OPEN_ARCHIVER_REPAIR_PERMISSIONS=true` recovery run with all writers stopped
and the prior state preserved; an ordinary deployment does not repair them.
The SQL initialization hook is mounted read-only from `./config`; no tracked
config is modified. The backup image manages its output ownership separately.

The child dataset belongs under the existing recursive vm-pool snapshots,
replication, and encrypted off-site Task A. Verify actual child snapshots,
replicas, exclusions, and off-site recovery before claiming coverage.
Database dumps do not include archive files or form a full-archive atomic
backup. Follow [Restore Open Archiver](BACKUP.md#restore-open-archiver) for a
quiesced checkpoint, matching queue recovery, and preservation of the original
encryption keys. Do not export these private paths through shared media or SMB
datasets.

### TREK Storage

Registry key `trek` declares `vm-pool/apps/services/trek`, listed in the
setup dataset list; `truenas-prep-app.sh trek` creates it during the
[post-merge deployment](services/trek.md#post-merge-deployment). Storage-layer
backup coverage still needs verification after deployment.

| Path                  | Role                                                                                                                                                                                            |
| --------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup` | GPG/ZSTD binary SQLite and SHA1 sidecars; deployment-triggered, 48-hour retention; `5.1.4` synthetic live-WAL backup, full recovery, and retention verified 2026-11-21, not production coverage |
| `./config`            | Read-only Git-tracked backup wrapper; never chowned by init                                                                                                                                     |
| `./data/app`          | SQLite `travel.db`, WAL/SHM, and persisted encryption/JWT key material                                                                                                                          |
| `./data/uploads`      | Private travel documents, separate from the database dump                                                                                                                                       |

`trek-init` recursively assigns both data children to the
[dedicated identity](#trek-identity), applies `u=rwX,g=,o=`, and
restricts `./data` to mode `0700`. The backup image manages its output
ownership separately. Do not share these paths through media groups or SMB.
The [2026-11-21 Linux AMD64 evidence](services/trek.md#november-21-candidate-514)
verified full synthetic recovery of all 554 schema objects, original keys,
encrypted values, uploads, and pre-upgrade sessions, repeated after recreation,
against the superseded `5.1.4`.
Read-only live-WAL backup, output ownership/mode `0600`, 48-hour
retention, and test-resource cleanup passed. Keys/uploads were unchanged
while the writer changed database records; this is not a coordinated backup
of changing uploads.
Target-host coordinated recovery and a real-container retention drill are
[post-merge checks](services/trek.md#post-merge-checks) for the adopted `5.3.0`;
see the [December 12 synthetic evidence](services/trek.md#december-12-530-upgrade-synthetic).
Main's v5 backup harness does not prove TREK-specific consistent recovery
with a replacement backup image.
After deployment, verify recursive snapshots, replication, and
off-site recovery for the actual child dataset before claiming protection.
Restore the database, original keys, and uploads as one consistent set; see
[TREK coverage and restore](BACKUP.md#trek-coverage-and-restore).

### TREK Exporter Dataset

Registry key `trek-export` declares the account below (`account_id: 3137`,
`admin_group_member: false`) and the `vm-pool/apps/services/trek-export`
dataset. Host provisioning is pending the
[exporter rollout](services/trek-export.md#rollout).

| Username              | UID  | Primary group         | Primary GID | Shared memberships | Services using the identity                        |
| --------------------- | ---- | --------------------- | ----------- | ------------------ | -------------------------------------------------- |
| `svc-app-trek-export` | 3137 | `svc-app-trek-export` | 3137        | None               | `trek-export`; `trek-export-init` ownership target |

| Path            | Role                                                                         |
| --------------- | ---------------------------------------------------------------------------- |
| `./config`      | Git-tracked exporter script, mounted read-only; never chowned by init        |
| `./data/export` | Organized trip export; `_deleted/` holds tombstones of trips deleted in TREK |
| `./data/state`  | `manifest.json` and `last-run.json`                                          |

`trek-export-init` creates both data children owned by `3137:3137` with mode
`0700`. Provision the account and dataset before creating the Custom App:

```sh
cd /mnt/vm-pool/apps
sudo bash scripts/truenas-prep-app.sh trek-export
```

The child dataset falls under the existing recursive vm-pool snapshots,
replication and off-site Task A; see the exporter's
[persistent state](services/trek-export.md#persistent-state).

### Pocket ID Dataset

Registry key `pocket-id` declares `vm-pool/apps/services/pocket-id`.
The preparation helper preserves the checkout while provisioning the dedicated
account/group and dataset during the
[fresh deployment runbook](services/pocket-id.md#fresh-deployment-runbook).
No shared-purpose group or SMB access is needed.

| Path                  | Classification and protection                                                                                                                                             |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup` | Sensitive GPG-encrypted, ZSTD-compressed SQLite snapshots and SHA1 sidecars; 48-hour local retention under the bounded backup exception                                   |
| `./config`            | Tracked backup verifier mounted read-only; never an ownership-repair target                                                                                               |
| `./data`              | Irreplaceable SQLite identity state, database-backed uploads and encrypted signing/session keys; init changes only this root to the declared app identity and mode `0700` |

Routine init does not repair descendants. Follow the
[bounded restore procedure](BACKUP.md#pocket-id-coverage-and-restore)
with the original `ENCRYPTION_KEY` and independent `DB_ENC_PASSPHRASE` recovery.
Verify child snapshots, replication, off-site inclusion and recovery before
claiming storage-layer coverage; a production restore has not been exercised.

### Warehouse Storage

Registry key `warehouse` declares `vm-pool/apps/services/warehouse`, listed in
the setup dataset list; `truenas-prep-app.sh warehouse` creates it during the
[rollout after merge](services/warehouse.md#rollout-after-merge). No
shared-purpose group is needed.

| Path                                     | Classification and protection                                                                                         |
| ---------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup`                    | GPG-encrypted, ZSTD-compressed `pg_dump` output with SHA1 sidecars; deployment-triggered, 48-hour retention           |
| `./config/initdb/10-warehouse-roles.sql` | Git-tracked role bootstrap mounted read-only; never chowned                                                           |
| `./config/loader`                        | Git-tracked loader script, SQL, and source definitions mounted read-only; never chowned                               |
| `./data/postgres`                        | PostgreSQL data directory and source of truth for history; owned by `70:70`, mode `0700`, created by `warehouse-init` |

`warehouse-init` creates only `./data/postgres` and sets `./data` and
`./data/postgres` to mode `0700`; it does not recurse into existing data. The
backup image manages its output ownership separately. Storage-layer backup
coverage of the child dataset still needs verification after deployment. See
[Restore Warehouse](BACKUP.md#restore-warehouse).

#### Warehouse Inbox

Export files reach `warehouse-load` through the SMB share `warehouse-inbox`,
backed by its own dataset `vm-pool/warehouse-inbox` at
`/mnt/vm-pool/warehouse-inbox`. The apps tree is `0770 truenas_admin`, and SMB
clients must traverse every parent directory, so a share under `vm-pool/apps`
would loosen the permissions that protect decrypted `.env` files. Docker
resolves the bind mount as the root daemon, so the container needs no
traversal rights on the parents.

| Setting      | Value                                                                                                                                                                    |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Dataset      | SMB preset, NFSv4 ACL, Restricted mode, Exec off, case-insensitive; encryption verified or enabled                                                                       |
| Dataset ACL  | `truenas_admin` Full Control; personal SMB user Modify; `svc-app-warehouse` Read; all inherited                                                                          |
| Share        | `warehouse-inbox`, Default Share, guest off; share ACL CHANGE for the personal user only; LAN or VPN                                                                     |
| Loader mount | `/inbox`, read-only, `create_host_path: false`; a missing dataset fails the deployment                                                                                   |
| Intake       | Regular files matching the source glob (`*.json` for TripIt and Untappd), up to 32 MiB; symbolic links rejected; temporary names skipped; files newer than 30 s deferred |

The dataset is not provisioned by `truenas-prep-app.sh`; the owner creates it
before the first full deployment. Follow
[Inbox Share](services/warehouse.md#inbox-share) for the steps, access checks,
and [copy rules](services/warehouse.md#copy-exports). Inbox files are critical
only until loaded; snapshot coverage of the new dataset is not verified.

### Vector Dataset

Registry key `vector` declares the account below (`account_id: 3146`,
`admin_group_member: false`) and the `vm-pool/apps/services/vector` dataset.
The [rollout after merge](services/vector.md#rollout-after-merge) provisions
them with `truenas-prep-app.sh vector`. No shared-purpose group or SMB access is
needed.

| Username         | UID  | Primary group    | Primary GID | Shared memberships | Services using the identity                                                 |
| ---------------- | ---- | ---------------- | ----------- | ------------------ | --------------------------------------------------------------------------- |
| `svc-app-vector` | 3146 | `svc-app-vector` | 3146        | None               | `vector`, `vector-journal`, `vector-syslog`; `vector-init` ownership target |

`vector-journal` also gets the supplementary group `102` (`systemd-journal`
on svlnas) through `group_add`, so it can read the host journal files, which
are mode `0640` `root:systemd-journal`. This is a host group added at
container level, not a shared-purpose group or an account membership. Check
the GID with `getent group systemd-journal` if svlnas is rebuilt.

| Path                    | Classification and protection                                                                                                               |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `./config`              | Git-tracked pipeline config (`vector.yaml`, `journal.yaml`, `syslog.yaml`), mounted read-only; never chowned                                |
| `./data/vector`         | Sink disk buffer only; no docker_logs checkpoints (regeneratable cache); owned by `3146:3146`, created by `vector-init`                     |
| `./data/vector-journal` | journald cursor checkpoint plus sink disk buffer for `vector-journal` (regeneratable cache); owned by `3146:3146`, created by `vector-init` |
| `./data/vector-syslog`  | Sink disk buffer only for `vector-syslog` (regeneratable cache); owned by `3146:3146`, created by `vector-init`                             |

`vector-docker-proxy` runs as root by design and mounts only the Docker socket,
read-only. `vector-journal` mounts `/var/log/journal` and `/etc/machine-id`
read-only and has no Docker socket. `vector-syslog` mounts only `./config` and
`./data/vector-syslog` and publishes `127.0.0.1:5514/tcp` on loopback only.
There is no database and no `db-backup`
sidecar; see the
[Vector persistent state](services/vector.md#persistent-state).

### Victoria Dataset

Registry key `victoria` declares the account below (`account_id: 3142`,
`admin_group_member: false`) and the `vm-pool/apps/services/victoria` dataset.
The [rollout after merge](services/victoria.md#rollout-after-merge) provisions
them with `truenas-prep-app.sh victoria`. No shared-purpose group or SMB access is
needed.

| Username           | UID  | Primary group      | Primary GID | Shared memberships | Services using the identity                                           |
| ------------------ | ---- | ------------------ | ----------- | ------------------ | --------------------------------------------------------------------- |
| `svc-app-victoria` | 3142 | `svc-app-victoria` | 3142        | None               | `victoria-metrics`, `victoria-logs`; `victoria-init` ownership target |

| Path             | Classification and protection                                                     |
| ---------------- | --------------------------------------------------------------------------------- |
| `./data/logs`    | VictoriaLogs storage (database); owned by `3142:3142`, created by `victoria-init` |
| `./data/metrics` | VictoriaMetrics TSDB (database); owned by `3142:3142`, created by `victoria-init` |

There is no `db-backup` sidecar. The approved exception (owner, 2026-12-20) relies on the vm-pool
snapshot, replication and off-site layers; see the
[Victoria backup](services/victoria.md#backup). Storage-layer coverage of the
child dataset still needs verification after deployment.

### vmagent Dataset

Registry key `vmagent` declares the account below (`account_id: 3149`,
`admin_group_member: false`) and the `vm-pool/apps/services/vmagent` dataset.
The [first-run rollout](services/vmagent.md#first-run-rollout) provisions
them with `truenas-prep-app.sh vmagent`. No shared-purpose group or SMB access
is needed.

| Username          | UID  | Primary group     | Primary GID | Shared memberships | Services using the identity                                 |
| ----------------- | ---- | ----------------- | ----------- | ------------------ | ----------------------------------------------------------- |
| `svc-app-vmagent` | 3149 | `svc-app-vmagent` | 3149        | None               | `vmagent`, `node-exporter`; `vmagent-init` ownership target |

| Path             | Classification and protection                                                                       |
| ---------------- | --------------------------------------------------------------------------------------------------- |
| `./config`       | Git-tracked scrape config (`scrape.yml`), mounted read-only; never chowned                          |
| `./data/vmagent` | vmagent's remote-write queue (regeneratable cache); owned by `3149:3149`, created by `vmagent-init` |

`node-exporter` mounts the host `/`, `/proc` and `/sys` read-only and writes
nothing. There is no database and no `db-backup` sidecar; see the
[vmagent persistent state](services/vmagent.md#persistent-state). Storage-layer
coverage of the child dataset still needs verification after deployment.

## Media Access

> **Troubleshooting:** If a container cannot read or write media files, see [TROUBLESHOOTING.md § Permissions](TROUBLESHOOTING.md#permissions).

All services that interact with media datasets share a single `media` group (GID 3200). Every media-touching service account on TrueNAS has `media` as its primary group. Unix permissions replace NFSv4 ACLs on these datasets.

**Why not separate reader/writer groups?** Consumer services (e.g., Plex) are already restricted to read-only at the kernel level via `:ro` Docker volume mounts — a filesystem-level write restriction would only be a secondary layer for a modest risk. The same `media` group for all services keeps the model simple, debuggable with plain `ls -la`, and trivially extensible to SMB (add a user to the group, done).

Each media service (e.g., MeTube) runs under its own dedicated UID so file ownership is auditable — `ls -la` shows which service wrote a file.

### Dataset Layout

All media and download data lives under a **single** ZFS dataset `archive-pool/content`, mounted at `/mnt/archive-pool/content/`. No child datasets are created beneath it — everything is plain directories. The arr retirement leaves this dataset, all media/download files, group ownership, and Plex's read-only media mount intact.

**Why one dataset?** Hardlinks only work within the same filesystem. When an arr app (Radarr, Sonarr) imports a finished download, it can create a hardlink from `downloads/` to `media/` instead of copying the file — but only if both paths are on the same ZFS dataset. Child datasets would act as separate filesystems and break this.

```text
/mnt/archive-pool/content/
├── downloads/           ← retained staging data from retired download clients
│   ├── isos/
│   ├── torrents/        ← torrent client (qBittorrent, Deluge, etc.)
│   │   ├── movies/
│   │   ├── music/
│   │   └── tv/
│   └── usenet/          ← Usenet client (SABnzbd, NZBGet, etc.)
│       ├── incomplete/
│       └── complete/
│           ├── movies/
│           ├── music/
│           └── tv/
└── media/               ← final library; Plex reads this
    ├── audiobooks/
    ├── movies/
    ├── music/
    ├── study/
    ├── tv/
    └── youtube/
        └── metube/      ← MeTube writes here
```

All folder names are lowercase — Linux is case-sensitive and lowercase avoids ambiguity.

### Retained Arr Datasets

Keep the following existing datasets and everything within them, including
runtime configuration, databases, session state, and backups. They are retained
storage, **not active deployment or provisioning targets**:

```text
vm-pool/apps/services/bazarr
vm-pool/apps/services/lidarr
vm-pool/apps/services/prowlarr
vm-pool/apps/services/qbittorrent
vm-pool/apps/services/radarr
vm-pool/apps/services/sabnzbd
vm-pool/apps/services/sonarr
vm-pool/apps/services/spottarr
```

Do not delete these mount directories when Git removes the tracked service
files. DCCD skips directories without Compose files. Preserve
`archive-pool/content/downloads/` and `archive-pool/content/media/` as ordinary
directories in the same dataset, including existing hardlinks. Plex's dataset,
account, and shared `media` group stay in use. Keep the
[reserved arr identities](#retained-arr-account-reservations) and
[existing backup scope](BACKUP.md#retained-arr-state).

### TrueNAS Scale Setup

On the TrueNAS host, create or confirm:

- A `media` group (GID 3200) — for all media-touching services
- A `svc-app-plex` user (UID 911) with primary group `media` (GID 3200)
    - UID 911 is fixed by the LinuxServer image; it cannot be changed via `PUID`
    - **UID 911 is reserved exclusively for Plex.** No other service may use this UID unless strictly necessary, and any exception must be documented with a comment in the relevant compose file.
- A dedicated user per media service (e.g., `svc-app-metube` at UID 3107)
    - Primary group: `media` (GID 3200)
    - Use a distinct UID per tool so file ownership is unambiguous in `ls -la`
    - To add a new media service: create its user with primary group `media` — no dataset permission changes needed
- Add `truenas_admin` as an auxiliary group member of `media` for admin access

Create the `archive-pool/content` dataset via the TrueNAS GUI as a **Dataset** (not a zvol) with the following settings:

| Setting      | Value   | Why                                                                                       |
| ------------ | ------- | ----------------------------------------------------------------------------------------- |
| ACL Type     | Off     | Plain Unix permissions; NFSv4 adds complexity with no benefit                             |
| ACL Mode     | Discard | Ensures `chmod` works cleanly without ACL interference                                    |
| Compression  | `zstd`  | Free compression on metadata and small files; video/audio files are already compressed    |
| Enable Atime | Off     | Prevents a write on every read; useless for media workloads                               |
| Exec         | Off     | No binaries run from this path; init containers use their own image layer, not this mount |

Do **not** create child datasets beneath it — everything under `content/` must be plain directories on the same filesystem for hardlinks and atomic moves to work.

The `content-init` container (in the `_bootstrap` service) creates the full directory tree, sets group ownership to `media` (GID 3200), and applies the setgid bit (`2775`) on all directories on every deploy. The `_bootstrap` service deploys first because its directory name sorts before all other services alphabetically. No manual shell setup is needed after the dataset exists. It runs `mkdir` and `chown` quietly and prints one summary line, `OK: content tree ready (group 3200, directories 2775)`; errors still go to stderr.

The **setgid bit** (`2775`) on every directory causes new files and subdirectories to inherit the `media` group automatically. `UMASK=002` in writing services ensures new files are created as `664` (group-readable).

### Container Configuration

All media-touching services hardcode GID 3200 (`media`). Consumer services mount paths `:ro`:

```yaml
environment:
  - PUID=911
  - PGID=3200 # media group — all media-touching services use this GID
volumes:
  - /mnt/archive-pool/content/media/movies:/media/movies:ro
```

Media-writing services omit `:ro` and set `UMASK=002` so created files are group-readable (`664`) and directories group-traversable (`775`):

```yaml
user: "3107:3200" # svc-app-metube:media
environment:
  - UMASK=002
volumes:
  - /mnt/archive-pool/content/media/youtube/metube:/downloads  # read-write; no :ro
```

Future arr apps (Radarr, Sonarr) must mount the entire `/mnt/archive-pool/content/` root so that `downloads/` and `media/` are on the same filesystem inside the container — this is what enables hardlinks and atomic moves:

```yaml
volumes:
  - /mnt/archive-pool/content:/data  # downloads/ and media/ both visible; hardlinks work
```

> **Plex exception:** The LinuxServer Plex image starts as root and drops to `PUID:PGID` via s6-overlay — `read_only: true` breaks this silently, so it is omitted. `user:` is also omitted for the same reason. Despite this, Plex ends up running as 911:3200 matching the dataset group ownership. **UID 911 is reserved for Plex** — no other service may use it unless strictly necessary, and any exception must be documented with a comment in the relevant compose file.

### Service Summary

| Service  | UID               | Primary group  | Media mount | UMASK |
| -------- | ----------------- | -------------- | ----------- | ----- |
| MeTube   | 3107              | 3200 (`media`) | read-write  | `002` |
| Plex     | 911 (image-fixed) | 3200 (`media`) | `:ro`       | —     |
| TubeSync | 3118              | 3200 (`media`) | read-write  | —     |

Retired media writers are listed separately under
[Retained Arr Account Reservations](#retained-arr-account-reservations);
their absence from this active summary does not release ownership IDs.

## Private Storage: Access Model

Private data (photos, documents) is intentionally separated from the shared media group hierarchy. Each category of private data gets its own dedicated group, ensuring services can only access the specific subdirectory they need — Immich cannot read a future documents directory, and a future documents service cannot read photos.

### Isolation Model

Access isolation is enforced at two layers:

1. **Parent dataset (`/mnt/archive-pool/private`):** Owned by `truenas_admin:truenas_admin` with Unix permissions 770 (no access for others). Same model as the `apps` dataset. This prevents any service account from traversing the parent path unless Docker mounts it directly — and Docker bind-mounts are resolved by the root daemon, so the container does not need host-path traversal rights.

2. **Subdirectory ownership via init containers:** Each service's init container chowns its specific subdirectory to the service's UID:GID. Because the parent dataset is root-inaccessible to service accounts, a service that doesn't have its path bind-mounted cannot reach sibling directories even if it somehow escapes its container.

### Per-Category Group Allocation

Each private data category has its own group. Services only receive the group for their specific category:

| GID  | Group               | Subdirectory                              | Service           |
| ---- | ------------------- | ----------------------------------------- | ----------------- |
| 3202 | `private-photos`    | `/mnt/archive-pool/private/photos/immich` | Immich (UID 3106) |
| 3203 | `private-documents` | `/mnt/archive-pool/private/documents/...` | Reserved          |

`truenas_admin` is added as an auxiliary group member of each group, granting admin access to each category's subdirectory after the init container sets ownership.

### TrueNAS Host Setup

On the TrueNAS host, create or confirm:

- A `private-photos` group (GID 3202), with `truenas_admin` as an auxiliary member
- A `svc-app-immich` user (UID 3106) with primary group `private-photos` (GID 3202)

On the parent private dataset (`/mnt/archive-pool/private`), using the TrueNAS **Unix Permissions Editor**:

| Setting | Value                    |
| ------- | ------------------------ |
| User    | `truenas_admin`          |
| Group   | `truenas_admin`          |
| User    | Read ✓ Write ✓ Execute ✓ |
| Group   | Read ✓ Write ✓ Execute ✓ |
| Other   | No permissions           |

No NFSv4 ACLs are needed on the parent dataset. Subdirectory permissions are managed entirely by init containers.

The init container chowns the service-specific subdirectory to the service UID:GID on every deploy. This is the single recovery point that restores access after any host-level permission reset.

### Container Configuration

Private-data containers hardcode the category-specific GID in `user:` directives and the init container:

```yaml
user: "3106:3202" # svc-app-immich:private-photos
```

### Adding a New Private-Data Service

1. Allocate the next GID from the `private-documents` row (3203+) in the Shared Purpose Groups table
2. Create the group on TrueNAS with that GID, add `truenas_admin` as auxiliary member
3. Create the service account user with its UID and the new group as primary
4. Add an init container that chowns the service's specific subdirectory under `/mnt/archive-pool/private/`
5. Bind-mount only that subdirectory into the container — never the parent `private/` path

## Personal Home Storage

The approved [Personal Home Folders](HOME-FOLDERS.md) guide targets TrueNAS
25.10 on `svlnas`; native-host setup and verification remain pending. It uses
**one shared `vm-pool/homes` dataset**, mounted at `/mnt/vm-pool/homes`,
with Multiprotocol/NFSv4/Passthrough, case-sensitive names, Atime Off, and
Exec On. Disable automatic SMB/NFS shares at dataset creation; do not inherit
SMB-only Restricted ACL mode. Review the new shared root's ACL nonrecursively:
root/admin ownership, ordinary-user traversal only, **no inheritance** on that
traversal ACE, and no broad named/group grants. Users must not list, create,
delete, or change ACLs there; middleware creates their homes administratively.
Mode `0711` alone does not prove named ACL grants are absent.

For **each** personal account, select parent `/mnt/vm-pool/homes` with
**Create Home Directory checked** and explicit owner-only `0700` permissions.
TrueNAS creates an ordinary directory owned by the personal user/private group;
verify the saved full path `/mnt/vm-pool/homes/<username>` and its folder ACL.
No per-user dataset or manual home `mkdir` is required. Separately create private
`Files/` and its individual SMB **Multi-protocol Share**; automatic home creation
does neither. `.ssh`, `.config`, and shell dotfiles are not exported.

Set a shared dataset quota and optionally **Datasets → homes → Manage User
Quotas → User Data Quota / User Object Quota**. User quotas count ownership
across the dataset, not folder size or per-user snapshot retention. All homes
share dataset properties, encryption, snapshots, and replication; monitor
snapshot growth and pool reserve. Rollback of this dataset affects **all users**.
Owner-only privacy and user quotas do not require separate datasets.

For initial adoption, if an existing parent/home has data or per-user child
datasets, stop, snapshot/back up, and plan migration separately; creating the
shared parent does not merge them. Do not change populated ACL types, create
datasets over directories, delete child datasets, or recursively reset homes.
Once the shared dataset is prepared and verified, adding another user repeats
only per-user setup without altering existing homes. When attaching an existing
or restored home, use its **full path with creation unchecked** instead.

Keep `truenas_admin` and `/home/truenas_admin/host-init` unchanged, and do not
give app/service accounts homes. `homes` does not inherit encryption from its
`apps` sibling, and locked homes cannot replace early-boot admin access.
Verify [backup coverage and sample restores](BACKUP.md#personal-home-protection)
for every user before relying on this storage.

## Historical Archives over SMB

**Setup status (2026-09-13):** The operator reported creating the new, empty
`archive-pool/archives` dataset and completing its NFSv4 / Restricted ACL setup.
This has not been independently host-verified. Other dataset settings (including encryption),
SMB share activation and file-transfer tests, off-site sync, and sample restores remain unverified.

The dedicated dataset, mounted at `/mnt/archive-pool/archives`, is intended for historical
blog backup archives, UniFi backups, password-manager exports, and similar imported files.
It is a top-level sibling of `content`, `private`, and `replication` on the mirrored HDD
pool, with independent ACLs and snapshots. The procedures below remain a setup reference;
skip completed dataset and ACL steps rather than recreating or resetting them.

Do not put these files under `vm-pool/apps` (live apps), `replication` (a managed replication
target), or `content` (shared media and its hardlink layout). Keeping the dataset outside
`private` avoids that parent's Unix `770` traversal restrictions; **the archives remain
private** through their own ACLs. Do not add container bind mounts or grant media/service-account
access. No new app user, fixed UID/GID allocation, or automated short-retention cleanup is needed.
This uses TrueNAS built-in SMB, not Compose, Traefik, a Custom App, or `dccd`.

### Create the Dataset

In **Datasets → archive-pool → Add Dataset**, create `archives` with the **SMB** preset.
UI labels vary by TrueNAS version; see the official
[dataset guide](https://www.truenas.com/docs/scale/datasets/managingdatasets/).

| Setting                      | Recommended value                                                             |
| ---------------------------- | ----------------------------------------------------------------------------- |
| Dataset name / mount path    | `archive-pool/archives` / `/mnt/archive-pool/archives`                        |
| Preset / ACL Type / ACL Mode | SMB / NFSv4 / Restricted; set explicitly unless inherited values are verified |
| Sync                         | Standard                                                                      |
| Compression                  | LZ4                                                                           |
| Enable Atime / Deduplication | Off / Off                                                                     |
| Case Sensitivity             | Insensitive; immutable after creation                                         |
| Checksum                     | On                                                                            |
| Read-only                    | Off, to permit SMB uploads                                                    |
| Exec                         | Off; prevents host-side execution, not execution on SMB clients               |
| Snapshot Directory           | Default / Invisible; hides `.zfs` from listings, does not schedule snapshots  |
| Snapdev                      | Hidden; applies to zvol snapshots, not this filesystem dataset                |
| Copies                       | 1 data copy per block; independent of the pool's mirror redundancy            |
| Record Size                  | 128 KiB; no archive-specific tuning needed                                    |
| Special Small Block Size     | 0                                                                             |
| Quota                        | Optional, sized to the actual collection and available pool capacity          |
| Encryption                   | Enable at creation, or inherit only after verifying parent encryption         |

These are recommended settings, not a verified inventory. **Inherit** follows the parent's
value; verify the effective value or set the property on `archive-pool/archives` explicitly.
Do not change the whole pool or sibling datasets just to obtain archive-specific properties.

Case sensitivity cannot be changed after creation. Case-insensitive naming is suitable for
storing original, unextracted archive files. Preserve the internal case of Linux website
trees inside their original archives rather than extracting them here.
Keep the dataset encryption key/passphrase independently of the NAS. If the dataset is
locked after a restart, unlock it before SMB access or Cloud Sync. ZFS encryption protects
data at rest, **not** against an authorized SMB user reading an unlocked dataset.

<!-- dprint-ignore -->
!!! warning "Changing ACL type does not migrate permissions"
    For a **new, empty dataset**, acknowledge the ACL-type warning, select **NFSv4** and
    **Restricted**, and create the dataset. There are no existing file ACLs to migrate,
    so no pre-change snapshot or recursive ACL application is needed. Manually define
    the dataset ACL with file and directory inheritance as described below.

    For an **existing, populated dataset**, take a snapshot **before** changing ACL type.
    Changing the format does not translate existing permissions. Review the replacement
    ACL and deliberately reapply it recursively only within the affected dataset if
    existing files need it; never blanket-reset the pool parent or sibling datasets.

### Restrict Filesystem and Share Access

1. Create or reuse a **personal, non-admin local user** with **SMB Access / Samba
    Authentication** enabled and a password. Do not log in to SMB as `root` or
    `truenas_admin`; do not enable guest access or create an app service account.
2. In **Datasets → archives → Permissions → Edit ACL**, define the new dataset's NFSv4
    ACL before uploading anything. Retain explicit owner/admin
    **Full Control**, using the documented administrative owner `truenas_admin` after
    confirming that account on the host. Grant the personal user **Modify**, with both
    file and directory inheritance on these entries. A named-user entry avoids adding a
    shared group. Leave recursive application off while the dataset is empty.
3. Review every preset/inherited entry: remove general data access for `builtin_users`,
    domain users, or `everyone@`. Ensure `group@` refers only to intended administrators,
    or remove its broad grants while retaining explicit admin access. Do not blindly trust
    the SMB preset or inherited ACL.
4. If parent traversal blocks access, stop and diagnose it separately. Do not broaden
    parent permissions or change `archive-pool` or sibling ACLs as part of this setup.
    **Never recursively reset permissions on the pool or sibling datasets.**
5. In **Shares → Windows (SMB)**, create a share named `archives` for
    `/mnt/archive-pool/archives`, using **Default Share** (or the version-equivalent basic
    SMB purpose). Leave read-only export **off** and guest access **disabled**.
    Dataset creation might already have created a share: edit it rather than duplicating it.
6. Restrict the **share ACL** as well as the filesystem ACL: allow the personal user
    **CHANGE**, and only intended administrators **FULL** if needed; remove default
    general/Everyone access. Both permission layers must allow the intended access.
    Enable the SMB service and automatic startup.
7. Enable **per-share SMB3 encryption** if supported by the installed version and clients.
    Do not change global settings for unrelated shares. Allow access only over a trusted
    LAN or VPN; never expose TCP 445 to the WAN.

The official [SMB share guide](https://www.truenas.com/docs/scale/shares/smb/addmanagesmbshares/)
describes local SMB-enabled users, share presets, and version-dependent UI controls.

### Connect and Import Safely

Connect as the personal SMB user:

- **Windows Explorer:** `\\svlnas\archives`
- **macOS Finder → Go → Connect to Server:** `smb://svlnas/archives`

First use harmless test files to verify create, read, rename, and delete operations.
Create a subfolder, disconnect/reconnect, and confirm new files and directories inherit
the intended permissions. Test with a different ordinary user and confirm access is denied.

Use ordinary folders such as `blog/`, `unifi/`, and `password-manager/`, not child datasets.
Keep dated original archives intact, with the originating application/version, restore notes,
and checksums alongside them. Use neutral filenames for sensitive material: the existing
Cloud Sync configuration encrypts file contents but **not filenames**.

<!-- dprint-ignore -->
!!! warning "Encrypt sensitive exports before copying"
    LastPass CSV exports are typically plaintext credentials. Encrypt them on the client
    with modern authenticated encryption before uploading; keep the recovery key/passphrase
    independently of the NAS and the export itself. Do not upload a plaintext CSV and then
    delete it: snapshots can retain it. Apply the same care to sensitive blog or UniFi backups.

**Copy first; do not move or delete the source originals.** Verify checksums against the
source and read files back, or perform a representative restore into an isolated target.
Then run and verify the snapshot/off-site steps in
[Historical Archive Protection](BACKUP.md#historical-archive-protection) before considering
any deliberate source cleanup.

## Multi-Server Deployment

This repository supports deploying apps to multiple servers beyond the primary TrueNAS host. Server-app mappings are defined in `servers.yaml` at the repo root.

### servers.yaml

The `servers.yaml` file maps servers to the apps they should deploy. Schema is validated by `servers.schema.json`.

```yaml
servers:
  svlazext:
    description: "Azure VM — DNS (AdGuard + Unbound), edge routing, and telemetry collection"
    age_public_key: "age1..."
    apps:
      - adguard
      - alloy
      # - cloudflared  # Temporarily disabled — no services to tunnel after hadiscover retirement
      - traefik
      - traefik-forward-auth
```

The retained cloud server definition includes DNS filtering (AdGuard + Unbound),
telemetry collection (Alloy), and Traefik with forward-auth. The Azure VM is
currently unavailable after its credits were exhausted: these files are retained
deployment definitions, **not a working DNS backup**.
The Cloudflare Tunnel agent (`cloudflared`) remains commented out until a new
public-facing service is added. The desired redundancy is instead a
[second independent local resolver](#second-local-resolver-configuration).

**TrueNAS (svlnas)** uses TrueNAS mode (`-t`) which has its own app discovery, but is listed in `servers.yaml` for SOPS key scoping.

Every server in `servers.yaml` also needs a host entry (`reach` and `reason`) in `image-exposure.yaml`; `scripts/image-exposure.sh` fails without it. See [Exposure Tiers and Likelihood](ARCHITECTURE.md#exposure-tiers-and-likelihood).

### Deploying to a Server

Use the `-S <server>` flag with `dccd.sh`:

```sh
# Deploy only apps assigned to svlazext
bash scripts/dccd.sh -d /opt/apps -S svlazext -k /opt/apps/age.key -x shared -f

# Cron job example (runs every 5 minutes)
*/5 * * * * bash /opt/apps/scripts/dccd.sh -d /opt/apps -S svlazext -k /opt/apps/age.key -x shared
```

The `-S` flag:

- Reads `servers.yaml` and resolves the app list for the named server
- Only decrypts `secret.sops.env` files for those apps (not all apps)
- Only deploys compose stacks for those apps
- Auto-detects server-specific compose overrides (`compose.<server>.yaml`)
- Can be combined with `-a` (repeatable, or a comma list) to deploy only some of the server's apps; every requested app must be assigned to the server
- Is mutually exclusive with `-t` (TrueNAS mode)
- Requires `yq` on `PATH`

### Compose Overrides

Some apps (notably Traefik) need different configurations per server. Server-specific compose override files use the naming convention:

```text
services/<app>/compose.<server>.yaml
```

When `dccd.sh -S <server>` detects a matching override file, it automatically applies it using Docker Compose's multi-file syntax (`-f compose.yaml -f compose.<server>.yaml`). Docker Compose merges most lists and labels from the override into the base by default. The overrides use the `!override` YAML tag to replace a section such as the network or label list instead.

<!-- dprint-ignore -->
!!! warning "`labels: !override` drops the config-change labels"
    An overridden label list no longer contains `config.sha256=${CONFIG_HASH:-}` (or `config.watch`) from the base, so the container stops being recreated on config changes. Repeat these labels in the override. See [Config-Change Container Recreation](ARCHITECTURE.md#config-change-container-recreation). `tests/dccd/unit/server_override_config_hash.bats` fails when an override loses them.

**Example**: Traefik on svlnas joins 25+ app frontend networks, but Traefik on svlazext only needs `adguard-frontend`. The override at `services/traefik/compose.svlazext.yaml` replaces the network list and adjusts labels.

Shared config (traefik.yml, rules/, TLS options) is reused via the same volume mounts — no config duplication.

### Removed Services Within an App

For every app except the one-shot `_bootstrap` app, in every mode (`-t`, `-S` or the default), `dccd.sh` deploys through `compose_up_wait_tolerant`, which runs `docker compose up` with `--remove-orphans`. When a service is deleted from an app's Compose file, the next run that deploys the app stops and removes that service's container. Each removal is logged as a warning on stderr: `<app>: removed container <name> (its service was deleted from the Compose file or scaled down)`. Compose prints the same line when a lower `deploy.replicas` removes a replica, so the message names both causes.

- **Scope.** Only the app's own Compose project is affected (`ix-<app>` on TrueNAS, `<app>` elsewhere). Compose keeps containers of services that a profile disables and of one-shot services that have exited (init containers, backup sidecars), because both are still defined in the file. `tests/dccd/e2e/remove_orphans_real.bats` covers this against real Docker Compose.
- **Graceful mode.** In the default and `-S` modes, `-g` only runs `up` for an app whose dry run shows a recreate, so the container is removed the next time that app changes or on the next non-graceful run (`dccd-all` and cron are non-graceful). TrueNAS mode (`-t`) has no dry-run gate, so it removes the container whenever it deploys the app, also with `-g`.
- **Whole apps.** Removing an entire `services/<app>/` directory is handled by the auto-cleanup described in [Retiring an App](#retiring-an-app), which tears down the whole project.

### Local Build Cleanup

A service with `build:` instead of a pinned `image:` is built on the host by `docker compose up --build`. Every rebuild leaves the previous image behind untagged, a service that switches to a pinned image leaves its last build behind, and the BuildKit cache grows with each build. After every run that deploys, in every mode (`-t`, `-S` or the default), `dccd.sh` runs `cleanup_local_builds`:

1. **Images.** It lists images carrying the `com.docker.compose.project` label, which Compose sets, with `com.docker.compose.service`, on every image it builds; pulled images do not carry it. It keeps only images whose project is one dccd deploys: `ix-<app>` on TrueNAS or `<app>` elsewhere, for each `services/<app>/` directory, plus projects torn down earlier in the same run. It skips any image that a container, running or stopped, was created from. It removes the rest with `docker image rm` by tag, or by ID when untagged, without `--force`, so Docker itself refuses an image still in use. Each removal is logged as `Removed unused local build <tag> (<id>) of <project>/<service>`.
2. **Build cache.** It runs `docker builder prune --all --force --filter until=168h`, which removes only build cache that no build has used for 7 days, and logs the reclaimed total. It skips this step with a warning unless `docker version` works and reports no Podman engine, because Podman runs `builder prune` as `image prune`, which removes every image no container uses.

The cleanup never runs `docker image prune -a` or `docker system prune` (the opt-in `-p` flag does). If it cannot list or inspect containers, it removes nothing. A failure only logs a warning; it never fails the deployment. A removed build is rebuilt from its pinned `build:` context the next time Compose needs it. It does not touch Docker networks or volumes.

### Unused Image Cleanup

Every image update leaves the version it replaced on the host. Docker only records when an image was built, not when it was pulled or stopped being used, and the `until` prune filter uses that build date, so a version replaced minutes ago can already look old enough to remove. After the [local build cleanup](#local-build-cleanup), every run that deploys therefore runs `cleanup_unused_images`, which keeps its own record of when each image became unused:

1. **Record.** It stores when it first saw each image unused (tab-separated image ID and epoch) in `unused-images` under `DCCD_STATE_DIR`, which defaults to `${XDG_STATE_HOME:-$HOME/.local/state}/dccd`. That is outside the git checkout, so a pull never touches it, and on TrueNAS it is `/home/truenas_admin/.local/state/dccd` on the boot pool, so it survives a reboot. A missing or unreadable record only restarts the 14-day clock; it never causes an immediate removal. An image counts as used while any container, running or stopped, was created from it, so the image of a stopped one-shot job or backup sidecar stays. An image is dropped from the record as soon as a container uses it again.
2. **Retention.** It removes an image only once its record is 14 days old (`IMAGE_RETENTION_DAYS` at the top of `dccd.sh`), so the version an update replaced stays as a rollback copy. To roll back within those 14 days, revert the image pin: the previous digest is still on the host, so the redeploy does not need to download it again. Each run logs how many unused images it keeps as rollback copies.
3. **Scope.** Images Compose built (`com.docker.compose.project` label) are left to the local build cleanup.
4. **Removal.** It removes each expired image's tags and digest references with `docker image rm`, or its ID when it has none, without `--force`. Each removal is logged as `Removed image <refs> (<id>), unused for at least 14 days`. A refused removal logs a warning and keeps its record, so the next run retries.

The cleanup never runs `docker image prune -a` or `docker system prune` (the opt-in `-p` flag does). If it cannot list images or containers, or cannot save the record file, it removes nothing. A failure only logs a warning; it never fails the deployment.

### Per-Server Age Keys

Each server has its own Age keypair for SOPS decryption. The `.sops.yaml` creation_rules scope which servers can decrypt which app secrets:

```yaml
creation_rules:
  # adguard key scope includes the retained cloud deployment
  - path_regex: services/adguard/secret\.sops\.env$
    age: "deploy_key,svlnas_key,svlazext_key"
  # cloudflared runs on svlnas + svlazext
  - path_regex: services/cloudflared/secret\.sops\.env$
    age: "deploy_key,svlnas_key,svlazext_key"
  # traefik runs on svlnas + svlazext
  - path_regex: services/traefik/secret\.sops\.env$
    age: "deploy_key,svlnas_key,svlazext_key"
  # fallback: new apps default to deploy + svlnas
  - path_regex: secret\.sops\.env$
    age: "deploy_key,svlnas_key"
```

**Key roles**:

- **Deploy key**: Lives on your dev machine. Can decrypt everything. Used for `sops -e` / `sops -d` during development.
- **Server keys**: Each server stores only its own private key at `age.key`. It can only decrypt secrets for apps assigned to it.

Generate rules from `servers.yaml` using:

```sh
bash scripts/generate-sops-rules.sh -d /path/to/repo
```

The script reads the deploy key from `age.key` (the `# public key:` comment) and all server keys from `servers.yaml`. Servers without an `apps` list are treated as all-access.

After updating rules, re-encrypt all files: `sops updatekeys services/<app>/secret.sops.env` for each app.

### Docker Hub Authentication (dhi.io)

Several services use Docker Hardened Images from `dhi.io` (see [Architecture](ARCHITECTURE.md)). These require Docker Hub credentials even for pulling — unauthenticated pulls are rejected. `dccd.sh` will fail with a clear error if any compose file in scope references a `dhi.io` image but Docker has no stored credentials.

#### Automated approach (recommended)

Store a Docker Hub Personal Access Token in the SOPS-encrypted shared credentials file. `dccd.sh` decrypts this file on every run and automatically executes `docker login dhi.io` before pulling images — no manual per-server setup needed.

**Step 1 — Create a Docker Hub PAT**

1. Log in to [hub.docker.com](https://hub.docker.com)
2. Go to **Account Settings → Personal Access Tokens → Generate new token**
3. Give it a memorable description (e.g. `dhi-pull-<servername>`)
4. Set permissions to **Read-only** (pull is sufficient)
5. Copy the token — it is shown only once

**Step 2 — Create `services/shared/secret.sops.env`**

```sh
# On your dev machine (where the deploy Age key is available)
cat > /tmp/shared-secret.env <<'EOF'
DOCKERHUB_USERNAME=<your-dockerhub-username>
DOCKERHUB_TOKEN=<your-read-only-personal-access-token>
EOF

sops -e /tmp/shared-secret.env > services/shared/secret.sops.env
rm /tmp/shared-secret.env
```

The SOPS rule in `.sops.yaml` for `services/shared/secret.sops.env` includes all server Age keys, so every server can decrypt it. The file is committed encrypted; `dccd.sh` decrypts it to `services/shared/.env` at deploy time.

**How it works at runtime**

```
dccd.sh run
  └─ decrypt_sops_files()          # decrypts services/shared/secret.sops.env → services/shared/.env
  └─ auto_login_dhi()              # reads DOCKERHUB_USERNAME + DOCKERHUB_TOKEN, runs:
  │                                #   sudo docker login dhi.io --username ... --password-stdin
  └─ check_dhi_login()             # verifies root's Docker config has dhi.io credentials
  └─ docker compose pull ...       # succeeds because Docker is authenticated
```

#### Manual approach (one-time per server)

If you prefer not to store Docker Hub credentials in the repo, log in once on each server:

```sh
sudo docker login dhi.io
# Enter your Docker Hub username and a Personal Access Token when prompted
```

The credentials are stored in `/root/.docker/config.json` and persist across reboots. Re-run this command if the PAT expires or is rotated.

`dccd.sh` detects the existing credentials and proceeds without needing `services/shared/secret.sops.env`.

### Ansible Integration

Each remote server (Azure VMs) is managed by Ansible-pull which:

1. Clones this repository to the configured directory (e.g., `/opt/apps`)
2. Installs `yq` (required for server mode)
3. Places the server's Age private key at `<base_dir>/age.key`
4. Sets up a cron job running `dccd.sh -S <server>` at the desired interval

## Retiring an App

Retirement is the inverse of adding an app. Use the skill at `.github/skills/retire-docker-app/SKILL.md` for the full checklist — it covers removing compose files, Traefik networks/middleware, DNS records, documentation entries, and post-merge host cleanup.

Key mechanisms:

- **`dccd-down <app>`** (or `dccd.sh -R <app>`): Server-aware teardown that applies compose overrides and uses the correct project name for each deployment mode.
- **Auto-cleanup**: During normal deployment, when `dccd.sh` pulls new commits that remove a service directory, it detects the orphaned Compose project and tears it down. Decrypt-only (`-D`) and recovery runs skip this cleanup. Images the app built locally are removed by the [local build cleanup](#local-build-cleanup) in the same run. For a service removed from an app that still exists, see [Removed Services Within an App](#removed-services-within-an-app).
- **`destroy-app`**: Run `destroy-app --dry-run --purge <app>`, then the real purge, **before** the retirement PR is merged and deployed. The [App Destroy Helper](#app-destroy-helper) removes the leftover dataset, Custom App, and service account (`destroy-app --purge`), but refuses apps missing from `truenas-apps.json` and needs `services/<app>/compose.yaml`, so it cannot run after the retirement merge. In that case, clean up manually. Because the purge deletes the host user and group, the retirement PR must record the app's UID and GID in a retained-reservations table (see [Retained Arr Account Reservations](#retained-arr-account-reservations)) and never reuse them.
- **Retired services log**: Add an entry to `docs/RETIRED-SERVICES.md` with the retirement date, reason, and the last active commit hash so the old configuration is easy to find.
