# Contributing

Bug reports and focused improvements are welcome. Before opening an issue,
check that it applies to the latest release and include the Noctalia version,
plugin version, and a concise reproduction. Remove usernames, private paths,
IP addresses, and keys that you do not want to publish.

For code changes:

1. Keep the namespace fail-closed: do not add a path that lets Chrome traffic
   leave outside the tunnel.
2. Do not restart the namespace or stop running applications when changing
   server selection.
3. Run `python3 -I scripts/check_project.py` and the tests under
   `mullvad-netns/tests` and `backend/tests` (when present) before submitting.
4. Update `CHANGELOG.md` and keep the root catalog version aligned with
   `mullvad-netns/plugin.toml` when changing a release version.

By submitting a contribution, you agree that it may be distributed under the
MIT License in this repository.
