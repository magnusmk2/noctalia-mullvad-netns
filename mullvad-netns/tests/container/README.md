# Container click test

Disposable CachyOS desktop (rootless Podman, systemd, headless Sway, Noctalia 5.6.0, no network) adapted from the
Startup Manager kit. The plugin is mounted read-only at `/plugin` and installed fresh; a fake
`/usr/local/sbin/mullvad-netns`, a `sudo` shim and a stub `ping` log every argv to `/tmp/mv-argv.log` and rewrite
`/run/mullvad-netns/status` and `/var/lib/mullvad-netns/settings` to simulate the backend. Touch `/tmp/mv-fail` in the
container to make the fake backend fail (error path).

```sh
podman tag startup-test mv-click-test     # or build: podman build -t mv-click-test -f tests/container/Containerfile tests/container
tests/container/start.sh                   # container mv-test; first run: click.sh 1000 564 (dismiss welcome)
tests/container/click.sh 1425 17           # bar widget; scroll: click.sh scroll X Y N
tests/container/shot.sh /tmp/p.png "x,y WxH" 80
tests/container/u.sh sh -c 'tail /tmp/mv-argv.log'
podman rm -f mv-test
```

The image has no colour-emoji font: flags render as boxes. With Noto Color Emoji installed, Noctalia draws them at the
font's native bitmap size (about 130 px) and the header and rows blow up; check on the host before relying on flags.
