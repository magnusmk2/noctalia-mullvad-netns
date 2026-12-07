#!/bin/sh
# (Re)create the end-to-end container mv-e2e: real backend (install.sh), real namespace, real plugin, headless sway
# and Noctalia (log: /tmp/noctalia.log). Needs the host's wireguard module (like backend/tests/container/run.sh).
#   podman build -t mv-e2e-test tests/container/e2e   (once; BASE=localhost/mullvad-netns-test)
set -e
D=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$D/../../.." && pwd)
export CT=mv-e2e
U=$D/u.sh
podman rm -f $CT >/dev/null 2>&1 || true
podman run -d --name $CT --systemd=always --network=none --cap-add NET_ADMIN --cap-add SYS_ADMIN \
  --security-opt unmask=/proc/sys -v "$ROOT":/repo:ro,Z -v "$D":/fx:ro,Z ${E2E_IMAGE:-mv-e2e-test} >/dev/null
podman exec $CT systemctl is-system-running --wait >/dev/null 2>&1 || true
podman cp $D/vpointer.py $CT:/root/vpointer.py
podman exec $CT sh -c 'mkdir -p /opt/vp && cp /root/vpointer.py /opt/vp/vpointer.py'
podman exec -e E2E_PLUGIN=${E2E_PLUGIN:-v2} $CT /fx/e2e/e2e-setup.sh
podman exec $CT sh -c 'mkdir -p /run/user/1000 && chown tester:tester /run/user/1000 && chmod 700 /run/user/1000 && rm -rf /run/user/1000/systemd'
for attempt in 1 2 3; do
  podman exec $CT sh -c 'systemctl reset-failed tester-manager 2>/dev/null; rm -rf /run/user/1000/systemd'
  podman exec $CT systemd-run -q --unit=tester-manager -p User=tester -p Delegate=yes -p Type=notify -p NotifyAccess=all -E XDG_RUNTIME_DIR=/run/user/1000 /usr/lib/systemd/systemd --user 2>/dev/null && break
  sleep 1
done
sleep 2
$U systemctl --user set-environment XDG_CURRENT_DESKTOP=sway WAYLAND_DISPLAY=wayland-1 SWAYSOCK=/run/user/1000/sway.sock
$U systemd-run -q --user --unit=sway -E WLR_BACKENDS=headless -E WLR_RENDERER=pixman -E WLR_LIBINPUT_NO_DEVICES=1 sway
sleep 2
$U systemctl --user daemon-reload
$U systemd-run -q --user --unit=session-autostart -p Wants=xdg-desktop-autostart.target -p After=xdg-desktop-autostart.target -p Type=oneshot -p RemainAfterExit=yes /usr/bin/true
$U sh -c ': > /tmp/noctalia.log; systemd-run -q --user --unit=noctalia -p StandardOutput=append:/tmp/noctalia.log -p StandardError=append:/tmp/noctalia.log noctalia'
for i in $(seq 90); do $U test -S /run/user/1000/noctalia-wayland-1.sock && break; sleep 1; done
sleep 3
$U noctalia msg plugins enable magnus/mullvad-netns >/dev/null 2>&1 || true
$U sh -c 'rm -f /run/user/1000/vp.fifo; mkfifo /run/user/1000/vp.fifo'
$U systemd-run -q --user --unit=vpointer python3 -I /opt/vp/vpointer.py /run/user/1000/vp.fifo
sleep 1
echo "e2e container up (noctalia socket after ${i}s)"
