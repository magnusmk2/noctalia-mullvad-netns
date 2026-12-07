# Changelog

## Unreleased

- Redesign in progress. The v1.0.0 baseline is imported unchanged.
- Plugin 2.0: new bar widget and panel (header card, Locations tree with search and filters, Favourites and recents, Settings for DNS, failover, multihop, relay list and diagnostics), on-demand latency measurement, translations, README and behaviour tests. `plugin_api` 43.
- Plugin fixes from review: catalogue matches 2.0.0; Check shows fixed text and opens Diagnostics; widget reads favourites.txt once, after panel toggles and every 30 s instead of every 2 s; un-starring keeps rows in place with undo; location check matches the backend city rule.
- Backend rebuilt: full relay catalogue from the device key, `use-location`, multihop, `cycle` within a city, DNS modes, opt-in failover, extended status file, `/etc/mullvad-netns.conf`, installer with backups, and container tests.
- Backend fixes from review: saved relay substitution at boot/reconnect (fail closed), failover incident hysteresis with per-incident and hourly caps, uplink-down detection, curl/env hardening, boot unit starts on either key file, installer checks sudoers per command (`--sudoers`) and backs up v1 state.
- Backend minors from review 2: uplink-down stops suppressing failure counting after 2 minutes when a default route exists, failover timers use uptime (clock jumps and corrupt state are tolerated), the chosen relay is saved only after the namespace is fully up (and `set -E` so failures inside functions tear it down), the installer prints a unit diff before replacing `mullvad-netns.service`, sudoers detection honours a later `PASSWD:` override, and `backend/tests/run-unit.sh` keeps `__pycache__` out of the tree (check_project ignores it).
