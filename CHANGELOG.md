# Changelog

## Unreleased

### Backend
- Fix: LAN access from the namespace (and so Chrome reaching `*.home` and other LAN hosts) broke when the LAN uplink changed after start-up, for example Wi-Fi first and ethernet later at boot. The masquerade rule was bound to the interface found at start. It now matches any egress other than the veth, still limited to the LAN range. Forwarding is enabled on every LAN uplink and the ufw route rule no longer names an outgoing interface.

## 2.0.0 - 2026-12-07

A redesign of the v1 switcher, which could only use hand-installed configs.

### Plugin
- New panel:
  - A header card with server, location, exit IP, health, handshake, and Connect/Disconnect, Reconnect and Check buttons.
  - A Locations tree (country → city → server) with search, owned-only, inactive and provider filters, and Connect at every level.
  - Favourites and the last five connections, kept across restarts.
  - On-demand latency with a "fastest" connect.
  - Settings for DNS mode and content blocking, failover and its scope, multihop, relay-list refresh and diagnostics.
- The connected country (and its city) is pinned to the top of the Locations tree. The order is set when the panel opens, so rows never move under the pointer.
- Bar widget: server label (`IE→NL` for multihop), health colour, a detailed tooltip, and scroll to cycle favourites or servers in the current city.
- The relay list is parsed in bounded chunks, so no callback exceeds Noctalia's per-callback CPU budget with the full catalogue.
- Commands are built only from a whitelist and run as argv, never through a shell.
- Noctalia conventions: translations, `plugin_api` 43, the opaque background setting, the official README format and a thumbnail.
- Upgrading from v1: disable and enable the plugin after copying it, because hot reload keeps the old panel size and translations.

### Backend
- The full Mullvad relay catalogue, built from one device key: `use <host>`, `use-location`, `multihop`, and `cycle` within a city.
- `relays-refresh` fetches the list through the tunnel, falling back to the host, validates it, and replaces it atomically. A daily timer runs it.
- DNS modes: LAN resolver, Mullvad, or Mullvad content blocking.
- Opt-in failover: hysteresis, per-incident and hourly caps, uplink-down detection and monotonic timers.
- If the saved relay becomes unavailable at boot or reconnect, it is substituted from the same city, then the same country (fail closed). A failure part-way through `up` tears down the half-built namespace.
- Site values move to `/etc/mullvad-netns.conf`. The private key is kept only in a mode-600 device template.
- The installer backs up every replaced file, prints unit diffs, checks the sudoers rule per command (`--sudoers` adds one), and restores the previous state with `--uninstall`.
- Hardening: strict argument validation under passwordless sudo, a clean environment and PATH, and https-only curl with size limits.

### Tests
- Plugin core unit tests, plus behaviour tests driving the real panel and widget against host stubs.
- Backend unit tests, plus a rootless-Podman namespace scenario.
- An end-to-end click test in a CachyOS desktop container, with the real installer, backend, namespace and plugin, and real-size relay data.

## 1.0.0

- The initial switcher for hand-installed configs, imported unchanged as the baseline.
