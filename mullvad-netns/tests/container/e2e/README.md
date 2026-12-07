# End-to-end test (CachyOS container)

The real backend (`backend/install.sh`), a real network namespace with a fake device key, and the real plugin,
installed fresh, in a disposable CachyOS desktop (rootless Podman, systemd, headless Sway, Noctalia). Only the
network edges are stubbed, via `PATH`: `curl` (relay feeds from `tests/fixtures/feeds`, which are the real-size
Mullvad feeds, and the connectivity probe), `ping`, `notify-send`, and an `ip` shim (rootless containers cannot
remount sysfs for `ip netns exec`). No fake backend and no fake sudo: the plugin runs `sudo -n
/usr/local/sbin/mullvad-netns ...` against the sudoers file the installer wrote.

```sh
# once: the backend scenario image (desktop image + offline wireguard-tools), then the e2e image
backend/tests/container/run.sh            # builds localhost/mullvad-netns-test (needs the host wireguard module)
podman build -t mv-e2e-test mullvad-netns/tests/container/e2e

mullvad-netns/tests/container/e2e/start.sh              # container mv-e2e, about 15 s
mullvad-netns/tests/container/e2e/flows.sh /tmp/shots   # P1-P9 click-through, about 2.5 min, exit 1 on any failure
mullvad-netns/tests/container/e2e/upgrade.sh /tmp/shots # v1 -> v2 upgrade scenario
podman rm -f mv-e2e
```

`flows.sh` clicks through every flow with the virtual pointer and checks the effect in `wg show`, the status and
settings files, the plugin data files and the sudo journal (the commands the backend really ran). Every run must have
zero `[ERR]` lines in `/tmp/noctalia.log`. Screenshots are saved for the visual-only checks (filters, tooltips).
Coordinates are for the 1600x1000 headless output and the 590 px wide panel.
