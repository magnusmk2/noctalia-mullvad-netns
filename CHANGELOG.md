# Changelog

## Unreleased

- Redesign in progress. The v1.0.0 baseline is imported unchanged.
- Plugin 2.0: new bar widget and panel (header card, Locations tree with search and filters, Favourites and recents, Settings for DNS, failover, multihop, relay list and diagnostics), on-demand latency measurement, translations, README and behaviour tests. `plugin_api` 43.
- Plugin fixes from review: catalogue matches 2.0.0; Check shows fixed text and opens Diagnostics; widget reads favourites.txt once, after panel toggles and every 30 s instead of every 2 s; un-starring keeps rows in place with undo; location check matches the backend city rule.
- Plugin fix (VPN-F3a): the 561-row relay list exceeded the host's per-callback CPU budget on the live install (panel showed "No relay list yet"). The read callback now only stores the text; parsing and the tree filter run a few rows per tick. Added a real-size fixture, per-step work bounds in the tests, and an end-to-end CachyOS container test (real backend and namespace, fresh plugin install, all flows, v1 to v2 upgrade; after copying v2 over v1, disable and enable the plugin or restart Noctalia).
- Backend rebuilt: full relay catalogue from the device key, `use-location`, multihop, `cycle` within a city, DNS modes, opt-in failover, extended status file, `/etc/mullvad-netns.conf`, installer with backups, and container tests.
- Backend fixes from review: saved relay substitution at boot/reconnect (fail closed), failover incident hysteresis with per-incident and hourly caps, uplink-down detection, curl/env hardening, boot unit starts on either key file, installer checks sudoers per command (`--sudoers`) and backs up v1 state.
