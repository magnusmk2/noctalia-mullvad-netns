# Changelog

## Unreleased

- Redesign in progress. The v1.0.0 baseline is imported unchanged.
- Plugin 2.0: new bar widget and panel (header card, Locations tree with search and filters, Favourites and recents, Settings for DNS, failover, multihop, relay list and diagnostics), on-demand latency measurement, translations, README and behaviour tests. `plugin_api` 43.
- Backend rebuilt: full relay catalogue from the device key, `use-location`, multihop, `cycle` within a city, DNS modes, opt-in failover, extended status file, `/etc/mullvad-netns.conf`, installer with backups, and container tests.
- Backend fixes from review: saved relay substitution at boot/reconnect (fail closed), failover incident hysteresis with per-incident and hourly caps, uplink-down detection, curl/env hardening, boot unit starts on either key file, installer checks sudoers per command (`--sudoers`) and backs up v1 state.
