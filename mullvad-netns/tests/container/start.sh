#!/bin/sh
# (Re)create the test container and bring up: user manager, headless sway, autostart target, noctalia.
set -e
D=$(cd "$(dirname "$0")" && pwd)
U=$D/u.sh
podman rm -f mv-test >/dev/null 2>&1 || true
podman run -d --name mv-test --systemd=always --network=none -v "$(cd "$D/../.." && pwd)":/plugin:ro,Z -v "$D":/fx:ro,Z mv-click-test >/dev/null
podman exec mv-test systemctl is-system-running --wait >/dev/null 2>&1 || true
podman cp $D/setup.sh mv-test:/root/setup.sh
podman cp $D/vpointer.py mv-test:/opt/vp/vpointer.py
podman exec mv-test /root/setup.sh
podman exec mv-test sh -c 'mkdir -p /run/user/1000 && chown tester:tester /run/user/1000 && chmod 700 /run/user/1000 && rm -rf /run/user/1000/systemd'
for attempt in 1 2 3; do
  podman exec mv-test sh -c 'systemctl reset-failed tester-manager 2>/dev/null; rm -rf /run/user/1000/systemd'
  podman exec mv-test systemd-run -q --unit=tester-manager -p User=tester -p Delegate=yes -p Type=notify -p NotifyAccess=all -E XDG_RUNTIME_DIR=/run/user/1000 /usr/lib/systemd/systemd --user 2>/dev/null && break
  sleep 1
done
sleep 2
$U systemctl --user set-environment XDG_CURRENT_DESKTOP=sway WAYLAND_DISPLAY=wayland-1 SWAYSOCK=/run/user/1000/sway.sock
$U systemd-run -q --user --unit=sway -E WLR_BACKENDS=headless -E WLR_RENDERER=pixman -E WLR_LIBINPUT_NO_DEVICES=1 sway
sleep 2
$U systemctl --user daemon-reload
$U systemd-run -q --user --unit=session-autostart -p Wants=xdg-desktop-autostart.target -p After=xdg-desktop-autostart.target -p Type=oneshot -p RemainAfterExit=yes /usr/bin/true
$U systemd-run -q --user --unit=noctalia noctalia
for i in $(seq 90); do $U test -S /run/user/1000/noctalia-wayland-1.sock && break; sleep 1; done
sleep 3
$U noctalia msg plugins enable magnus/mullvad-netns >/dev/null 2>&1 || true
echo "up after ${i}s"
podman cp $D/vpointer.py mv-test:/opt/vp/vpointer.py
$U sh -c 'rm -f /run/user/1000/vp.fifo; mkfifo /run/user/1000/vp.fifo'
$U systemd-run -q --user --unit=vpointer python3 -I /opt/vp/vpointer.py /run/user/1000/vp.fifo
sleep 1
