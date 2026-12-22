# Matter Server

Python Matter Server is a WebSocket-based bridge between Home Assistant's Matter integration and Matter/Thread smart home devices.

## Why

Matter is the emerging open standard for smart home device interoperability. The Python Matter Server handles the low-level Matter protocol (device commissioning, fabric management, Thread border router communication) and exposes a WebSocket API that Home Assistant connects to. Running it as a dedicated container keeps the Matter stack isolated and independently updatable, while `network_mode: host` ensures reliable mDNS device discovery and IPv6 Thread communication.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/matter-server/compose.yaml)

## Access

| Endpoint                       | Protocol  | Description                                        |
| ------------------------------ | --------- | -------------------------------------------------- |
| `ws://<svlnas-lan-ip>:5580/ws` | WebSocket | Home Assistant connects via the Matter integration |

Matter Server has no web UI. Home Assistant connects to it via WebSocket on port 5580. Configure the URL in HA's Matter integration settings.

Use the SVLNAS LAN IP, which is the address set by `MATTER_LISTEN_ADDRESS` (default `192.168.1.30`, giving `ws://192.168.1.30:5580/ws`). Do **not** accept the `ws://localhost:5580/ws` default that Home Assistant pre-fills:

- Home Assistant runs on bridge networks, so `localhost` inside its container is Home Assistant itself, not the host.
- Matter Server runs with `network_mode: host` and binds the WebSocket API only to `127.0.0.1` (for its own healthcheck) and `MATTER_LISTEN_ADDRESS`.
- `host.docker.internal` (via `extra_hosts: host-gateway`) also does not work: it resolves to a Docker bridge gateway address, which is not a listen address.

A hostname such as `svlnas.<domain>` also resolves to the same IP through AdGuard/Unbound, but it adds a DNS dependency to the Matter connection. The literal IP is the more robust choice.

## Architecture

- **Image**: [home-assistant-libs/python-matter-server](https://github.com/home-assistant-libs/python-matter-server)
- **User/Group**: `3124:3124` (`svc-app-matter`)
- **Network mode**: `host` — required for mDNS device discovery (multicast DNS) and IPv6 Thread border router communication. Bridge networking isolates the container from both multicast and IPv6 link-local traffic, preventing device pairing and communication.
- **Reverse proxy**: None — no web UI

### Security

- `read_only: true` with tmpfs for `/tmp`
- `user: "3124:3124"` — runs as non-root
- `cap_add: NET_RAW` — required for mDNS multicast on the host network
- `--listen-address` limits the WebSocket API to `127.0.0.1` and the LAN IP instead of every host interface
- Port 5580 is reachable from the LAN by design. If tighter exposure is wanted later, a host firewall rule on SVLNAS limiting port 5580 to Home Assistant and the Gatus monitor is the recommended approach.

### Init Container

`matter-server-init` chowns `./data` to UID `3124:3124` so the non-root container can write fabric and device data.

### Services

| Container            | Role                                              |
| -------------------- | ------------------------------------------------- |
| `matter-server-init` | One-shot init: chowns `./data` to `3124:3124`     |
| `matter-server`      | Matter/Thread bridge — WebSocket API on port 5580 |

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain (used for consistency; not required by Matter Server itself)

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/matter-server` in TrueNAS
2. Create TrueNAS service account `svc-app-matter` (UID/GID 3124)
3. Deploy the stack
4. In Home Assistant, add the Matter integration and replace the pre-filled `ws://localhost:5580/ws` with the SVLNAS LAN IP, e.g. `ws://192.168.1.30:5580/ws` (see [Access](#access))
5. Commission Matter devices through the Home Assistant UI

## Known Issues

### `Address already in use` on UDP port 5353

Because Matter Server runs with `network_mode: host`, its CHIP mDNS responder binds UDP port 5353 — the same port the TrueNAS host's `avahi-daemon` owns with an exclusive lock. After a reboot the container fails to start with:

```text
chip.exceptions.ChipStackError: ... OS Error 0x02000062: Address already in use
```

The fix lives in the host-level boot script `scripts/host-init.sh`, which sets `disallow-other-stacks=no` in `/etc/avahi/avahi-daemon.conf` so Avahi and CHIP can share port 5353 (`SO_REUSEPORT`). It also raises `net.ipv4.igmp_max_memberships` for mDNS multicast joins and moves the Incus dnsmasq listener off 5353. See [Host Boot-Time Setup](../INFRASTRUCTURE.md#host-boot-time-setup) for the full explanation and TrueNAS Init/Shutdown configuration.

TrueNAS writes the Avahi config and starts `avahi-daemon` after Post Init scripts run, and can regenerate the config later. `host-init.sh` therefore arms the transient `host-init-avahi.path` watcher, which re-applies the fix whenever the config is written or regenerated, plus the `host-init-avahi-reconcile.timer`, which re-checks it every 5 minutes. The `matter-server-init` container cannot detect an exclusive holder of port 5353 (it has no host network and no extra privileges), so matter-server exits instead. To recover on the host, with `/mnt/vm-pool/apps/scripts/aliases.sh` sourced for `dccd-app`:

```sh
env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin sudo bash /mnt/vm-pool/apps/scripts/host-init.sh
dccd-app matter-server
```

See [Boot timing and config regeneration](../INFRASTRUCTURE.md#boot-timing-and-config-regeneration) and [Recovery from a port 5353 conflict](../INFRASTRUCTURE.md#recovery-from-a-port-5353-conflict) for the watcher design and the diagnosis commands.

## Upgrade Notes

Review the [python-matter-server changelog](https://github.com/home-assistant-libs/python-matter-server/releases) before upgrading. Major version bumps may require re-commissioning devices or updating the Matter integration in HA.
