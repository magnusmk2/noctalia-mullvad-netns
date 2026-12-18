#!/bin/bash
# Root inside the e2e container: stubs, a fake device key, the REAL backend via install.sh, the REAL plugin.
set -e
H=~tester
P=$H/.local/share/noctalia/plugins/magnus-mullvad-netns
install -m755 /fx/e2e/e2e-ip.sh /usr/local/bin/ip
install -m755 /fx/e2e/e2e-curl.sh /usr/local/bin/curl
install -m755 /fx/e2e/e2e-ping.sh /usr/local/bin/ping
printf '#!/bin/sh\necho "$*" >>/tmp/notify.log\n' >/usr/local/bin/notify-send; chmod 755 /usr/local/bin/notify-send
: >/tmp/mv-argv.log; chmod 666 /tmp/mv-argv.log
# Uplink: a veth with a default route, as in the backend scenario.
ip link add lan0 type veth peer name lan1
ip addr add 192.0.2.2/24 dev lan0; ip link set lan0 up; ip link set lan1 up
ip route add default via 192.0.2.1 dev lan0
# Fake device key (a real wg key pair so `wg setconf` accepts it).
mkdir -p /etc/wireguard; chmod 700 /etc/wireguard
cat >/etc/wireguard/mullvad.conf <<X
[Interface]
PrivateKey = $(wg genkey)
Address = 10.66.1.2/32,fc00:bbbb:bbbb:bb01::2:102/128
MTU = 1380

[Peer]
PublicKey = $(wg genkey | wg pubkey)
AllowedIPs = 0.0.0.0/0,::0/0
Endpoint = 203.0.113.9:51820
X
chmod 600 /etc/wireguard/mullvad.conf
echo nl-ams-wg-004 >/etc/wireguard/mullvad.active
# Real backend installer (the relay refresh uses the stub curl, which serves the real-size feeds).
bash /repo/backend/install.sh --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user tester --sudoers >/tmp/install.out 2>&1 || { cat /tmp/install.out; exit 1; }
# Bring the real namespace up (saved relay nl-ams-wg-004) and start the status timer (v1 hosts already have it running).
# (install.sh does not install the status timer or the OnFailure unit; they come from the v1 install.)
cp /repo/backend/mullvad-netns-status.service /repo/backend/mullvad-netns-status.timer /repo/backend/mullvad-netns-failed.service /etc/systemd/system/
systemctl daemon-reload
timeout 90 systemctl start mullvad-netns
systemctl start mullvad-netns-status.timer
for i in $(seq 20); do grep -q '^state=up' /run/mullvad-netns/status 2>/dev/null && break; sleep 1; done
# Real plugin, installed fresh.
mkdir -p $P $H/.config/sway $H/.config/noctalia
if [ "${E2E_PLUGIN:-v2}" = v1 ]; then
  cp -r /repo/mullvad-netns/tests/fixtures/plugin-v1/. $P/   # the v1 plugin as installed on the host
  mv $P/plugin.toml.v1 $P/plugin.toml   # (stored under another name so validators do not see a second manifest)
else
  cp -r /repo/mullvad-netns/. $P/ && rm -rf $P/tests $P/.git
fi
cat > $H/.config/sway/config <<'X'
output HEADLESS-1 resolution 1600x1000
default_border none
X
printf '[bar.default]\nend = [ "volume", "mullvad", "session" ]\n\n[widget.mullvad]\ntype = "magnus/mullvad-netns:status"\n' > $H/.config/noctalia/config.toml
chown -R tester:tester $H
systemctl mask polkit >/dev/null 2>&1 || true
rm -f /usr/share/dbus-1/system-services/org.freedesktop.PolicyKit1.service
systemctl reload dbus || true
