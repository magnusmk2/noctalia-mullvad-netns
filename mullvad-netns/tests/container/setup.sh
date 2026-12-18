#!/bin/sh
# Root inside the container: fake backend, fixtures, fresh plugin install, bar config.
set -e
H=~tester
P=$H/.local/share/noctalia/plugins/magnus-mullvad-netns
mkdir -p $P $H/.config/sway $H/.config/noctalia /run/mullvad-netns /var/lib/mullvad-netns
cp -r /plugin/. $P/ && rm -rf $P/tests $P/.git
install -m755 /fx/fake-backend.sh /usr/local/sbin/mullvad-netns
install -m755 /fx/fake-sudo.sh /usr/local/bin/sudo
install -m755 /fx/fake-ping.sh /usr/local/bin/ping
cp /plugin/tests/fixtures/relays.tsv /var/lib/mullvad-netns/relays.tsv
now=$(date +%s); sed -i "1s/fetched=[0-9]*/fetched=$now/" /var/lib/mullvad-netns/relays.tsv
printf 'dns=adguard\nfailover=off\nfailover_scope=city\n' > /var/lib/mullvad-netns/settings
printf 'state=up\nhealthy=yes\nmode=single\nname=nl-ams-wg-004\nlabel=NL-AMS-004\ncountry=nl\ncity=ams\nexit_ip=203.0.113.9\nhandshake_age=5\ndns_mode=adguard\nfailover=off\nfailover_note=\nrelays_fetched=%s\n' $now > /run/mullvad-netns/status
chown -R tester:tester /run/mullvad-netns /var/lib/mullvad-netns
: > /tmp/mv-argv.log; chmod 666 /tmp/mv-argv.log
cat > $H/.config/sway/config <<'X'
output HEADLESS-1 resolution 1600x1000
default_border none
X
printf '[bar.default]\nend = [ "volume", "mullvad", "session" ]\n\n[widget.mullvad]\ntype = "magnus/mullvad-netns:status"\n' > $H/.config/noctalia/config.toml
chown -R tester:tester $H
systemctl mask polkit >/dev/null 2>&1 || true
rm -f /usr/share/dbus-1/system-services/org.freedesktop.PolicyKit1.service
systemctl reload dbus || true
