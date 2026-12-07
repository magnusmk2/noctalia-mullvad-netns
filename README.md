# Noctalia Mullvad namespace

A Noctalia bar plugin with a root backend that run **only Chrome** through Mullvad. Chrome runs in a fail-closed Linux network namespace with its own WireGuard interface, while the rest of the machine stays on your normal connection. You choose servers from the bar: every Mullvad WireGuard relay, not just the configs you downloaded.

## Features

- **The full relay catalogue:** every active Mullvad WireGuard relay (about 500, in 50 countries), built from a single device key. The relay list comes from Mullvad's public API, through the tunnel when it is up, and refreshes daily.
- **Locations:** a country → city → server tree with search, an owned-only filter, a provider filter and inactive servers. Connect to a country or city (a weighted random pick, as the Mullvad app does) or to a specific server.
- **Favourites and recent connections:** star servers, cities or countries; the last five connections are listed.
- **Latency:** on-demand ping of a city's relays, cached for 10 minutes, with a "fastest" connect.
- **Multihop:** an entry relay → exit relay through Mullvad's multihop ports.
- **DNS:** your LAN resolver, Mullvad DNS, or Mullvad's content-blocking DNS (ads, trackers, malware, adult, gambling, social).
- **Opt-in automatic failover:** after repeated failed connectivity checks, switch to another relay in the same city or country. It allows at most 3 switches per incident and 6 per hour, and won't switch while your own uplink is down.
- **Status:** the bar shows the server and health. The panel shows the exit IP, the handshake, and Connect/Disconnect, Reconnect and Check buttons.

The namespace blocks everything except the tunnel, loopback and your LAN, so Chrome traffic never leaves outside WireGuard. DAITA, quantum-resistant tunnels and obfuscation need the official Mullvad app and are not offered.

## Layout

- `mullvad-netns/`: the Noctalia plugin (`widget.luau`, `panel.luau`, pure core `relays.luau`, tests). See its [README](mullvad-netns/README.md).
- `backend/`: `mullvad-netns`, the root command; `mullvad-netns-relays.py`, which merges relays, builds peers and picks relays; the systemd units; the installer; and the tests. `chrome-mullvad` (launcher) and `chrome-vpn-indicator` (per-window VPN state) are included for reference.

## Install

Requirements: `wireguard-tools`, `nftables`, `iproute2`, `curl`, `python3`, `sudo`, Noctalia 5.6 or later, and a Mullvad WireGuard config (`.conf`) from your account page.

1. Put your Mullvad `.conf` at `/etc/wireguard/mullvad.conf`. The installer imports its key into `/etc/wireguard/mullvad-device.conf` (root only, mode 600).
2. Preview, then install:
   ```sh
   cd backend
   sudo ./install.sh --dry-run --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice
   sudo ./install.sh --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice
   ```
   Add `--sudoers` if the installer reports that your user can't run the commands without a password. Every replaced file is backed up, and `sudo ./install.sh --uninstall` restores them.
3. Copy `mullvad-netns/` (without `tests/`) to `~/.local/share/noctalia/plugins/mullvad-netns/`, enable the plugin, and add the `status` widget to the bar. **When upgrading from v1**, run `noctalia msg plugins disable magnus/mullvad-netns`, then `enable`. Hot reload keeps the old panel size and translations.

Site values (LAN, LAN DNS, namespace addresses, notification user) live in `/etc/mullvad-netns.conf`; see `backend/mullvad-netns.conf.example`.

## Command line

`sudo mullvad-netns up | down | reconnect | use <host> | use-location <cc>[-<city>] | multihop <entry> <exit> | cycle next|prev | relays-refresh | set dns adguard|mullvad|block:<1-63> | set failover on|off | set failover-scope city|country | check | list`

The status is in `/run/mullvad-netns/status` and the relay list in `/var/lib/mullvad-netns/relays.tsv`. Both are world-readable and contain no secrets.

## Tests

- `luau mullvad-netns/tests/relays_test.luau` and `bash mullvad-netns/tests/panel_test.sh`: the plugin core and behaviour against host stubs.
- `bash backend/tests/run-unit.sh` and `backend/tests/container/run.sh`: backend unit tests, plus a real namespace in rootless Podman (install, every command, failover, argument rejection, private-key scan, uninstall).
- `mullvad-netns/tests/container/e2e/`: an end-to-end click test in a disposable CachyOS desktop container, with the real installer, backend, namespace, plugin and real-size relay data.

## Privacy

Fetching the relay list contacts `api.mullvad.net`; no account data is sent. Latency measurement pings relay IPs from the host. DNS in LAN mode goes to your LAN resolver, outside the tunnel; choose Mullvad DNS to keep lookups inside it.

## Security

See [SECURITY.md](SECURITY.md). The backend runs as root through passwordless sudo, so every argument is whitelisted and hostnames must appear in the relay list.
