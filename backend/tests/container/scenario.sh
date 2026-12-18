#!/bin/bash
# Runs as root inside the test container (see run.sh). No network.
# Installs the backend into the container's /, drives it against stubs and
# fixture relays, and asserts on namespace state, files and exit codes.
set -uo pipefail

SRC=/src
FIX=${SRC}/tests/fixtures
LIBD=/var/lib/mullvad-netns
RUND=/run/mullvad-netns
BIN=/usr/local/sbin/mullvad-netns
HELPER=/usr/local/libexec/mullvad-netns-relays.py
PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { # check "name" cmd...
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi
}
eq() { # eq "name" expected actual
  if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi
}
refuse() { # refuse "name" cmd... : must exit non-zero
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then bad "$name (was accepted)"; else ok "$name"; fi
}
mono() { local u; read -r u _ </proc/uptime; echo "${u%%.*}"; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
st() { awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$RUND/status"; }
mode_of() { stat -c %a "$1"; }
wg_ns() { ip netns exec mullvad wg show mvpn0 "$@" 2>/dev/null; }
relay_field() { # host field
  python3 -I - "$LIBD/relays.json" "$1" "$2" <<'PY'
import json, sys
for r in json.load(open(sys.argv[1]))["relays"]:
    if r["hostname"] == sys.argv[2]:
        print(r[sys.argv[3]]); break
PY
}
expect_peer() { # name host [exit]
  local name=$1 host=$2 exit_h=${3:-} pk ep
  if [[ -n $exit_h ]]; then
    pk=$(relay_field "$exit_h" public_key)
    ep="$(relay_field "$host" ipv4_addr_in):$(relay_field "$exit_h" multihop_port)"
  else
    pk=$(relay_field "$host" public_key)
    ep="$(relay_field "$host" ipv4_addr_in):51820"
  fi
  eq "$name: peer key" "$pk" "$(wg_ns peers)"
  eq "$name: endpoint" "$ep" "$(wg_ns endpoints | awk '{print $2}')"
}
set_curl() { printf '%s\n' "$1" >/tmp/curl.mode; }
fail_count_tick() { # publish once, then backdate the incident start so the 10 s debounce passes
  "$BIN" publish
  if [[ -s $RUND/connectivity-failed-count ]]; then
    read -r c _ <"$RUND/connectivity-failed-count"
    printf '%s %s\n' "$c" "$(( $(mono) - 30 ))" >"$RUND/connectivity-failed-count"
  fi
}
incident() { # three failed probes past the grace period
  echo 0 >"$RUND/wait_from"
  rm -f "$RUND/connectivity-failed-count"
  fail_count_tick; fail_count_tick; "$BIN" publish
}
# /tmp is sticky: root cannot truncate the file notify-send (running as alice) created.
clear_notify() { rm -f /tmp/notify.log; install -m 666 /dev/null /tmp/notify.log; }
backdate_ok() { echo $(( $(mono) - 400 )) >"$RUND/failover.ok_since"; }
deactivate() { # prefix... : mark relays whose hostname starts with a prefix inactive
  python3 -I - "$LIBD/relays.json" "$@" <<'PY'
import json, sys
p = sys.argv[1]
pre = tuple(sys.argv[2:])
d = json.load(open(p))
for r in d["relays"]:
    if r["hostname"].startswith(pre):
        r["active"] = False
json.dump(d, open(p, "w"))
PY
}
set_saved() { # host [mode entry]
  printf '%s\n' "$1" >/etc/wireguard/mullvad.active
  printf 'mode=%s\nentry=%s\n' "${2:-single}" "${3:-}" >"$LIBD/state"
}
is_ns_up() { ip netns list | grep -qx 'mullvad\( .*\)\?'; }

echo "== setup"
useradd -m -u 1500 alice 2>/dev/null
mkdir -p /run/user/1500 && chown alice /run/user/1500
python3 -c "import socket; s=socket.socket(socket.AF_UNIX); s.bind('/run/user/1500/bus')"
chown alice /run/user/1500/bus
# Rootless containers cannot remount sysfs, which `ip netns exec/list` do: shim them (nsenter/ls).
cat >/usr/local/bin/ip <<'E'
#!/bin/bash
if [[ ${1:-} == netns && ${2:-} == exec && $# -ge 4 ]]; then ns=$3; shift 3; exec nsenter --net="/run/netns/$ns" -- "$@"; fi
if [[ ${1:-} == -n && $# -ge 3 ]]; then ns=$2; shift 2; exec nsenter --net="/run/netns/$ns" -- /usr/bin/ip "$@"; fi
if [[ ${1:-} == netns && ( ${2:-list} == list ) ]]; then ls -1 /run/netns 2>/dev/null; exit 0; fi
if [[ ${1:-} == netns && ${2:-} == identify ]]; then
  me=$(stat -L -c %i "/proc/${3:-self}/ns/net")
  for f in /run/netns/*; do [[ -e $f && $(stat -L -c %i "$f") == "$me" ]] && basename "$f"; done
  exit 0
fi
exec /usr/bin/ip "$@"
E
cat >/usr/local/bin/curl <<'E'
#!/bin/bash
mode=$(cat /tmp/curl.mode 2>/dev/null || echo healthy)
ns=$(ip netns identify $$ 2>/dev/null || true)
out="" url="" args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case ${args[i]} in -o) out=${args[i+1]} ;; https://*) url=${args[i]} ;; esac
done
echo "ns=$ns url=$url envs=[${https_proxy:-}|${HTTPS_PROXY:-}|${CURL_CA_BUNDLE:-}|${SSL_CERT_FILE:-}] args=$*" >>/tmp/curl.log
case $url in
  *am.i.mullvad.net*)
    [[ $mode == fail ]] && exit 7
    echo '{"mullvad_exit_ip": true, "ip": "198.51.100.200", "country": "Sweden", "city": "Stockholm"}'
    exit 0 ;;
  */relays/wireguard/v2) feed=v2 ;;
  */relays/wireguard/) feed=www ;;
  *) exit 6 ;;
esac
case $mode in
  feeds-down) exit 7 ;;
  feeds-ns-down) [[ -n $ns ]] && exit 7 ;;
  feeds-bad) echo '{}' >"$out"; exit 0 ;;
esac
cp "/src/tests/fixtures/$feed.json" "$out"
E
cat >/usr/local/bin/notify-send <<'E'
#!/bin/bash
echo "$*" >>/tmp/notify.log
E
cat >/usr/local/bin/ping <<'E'
#!/bin/bash
mode=$(cat /tmp/ping.mode 2>/dev/null || echo up)
echo "$*" >>/tmp/ping.log
case $mode in
  up) exit 0 ;;
  down) exit 1 ;;
  gw-only) [[ ${*: -1} == 192.0.2.1 ]] ;;
esac
E
cat >/usr/local/bin/logger <<'E'
#!/bin/bash
echo "$*" >>/tmp/logger.log
E
chmod +x /usr/local/bin/{ip,curl,notify-send,logger,ping}
printf 'up\n' >/tmp/ping.mode
set_curl healthy
ip link add lan0 type veth peer name lan1 && ip addr add 192.0.2.2/24 dev lan0 && ip link set lan0 up && ip link set lan1 up
ip route add default via 192.0.2.1 dev lan0
check "lan route exists" bash -c 'ip -4 route show 192.0.2.0/24 | grep -q lan0'
mkdir -p /etc/wireguard/mullvad.d /etc/sudoers.d /etc/systemd/system /usr/local/sbin /usr/local/libexec
chmod 700 /etc/wireguard
PRIV=$(wg genkey)
SERVERPUB=$(wg genkey | wg pubkey)
cat >/etc/wireguard/mullvad.d/legacy-test.conf <<E
[Interface]
PrivateKey = ${PRIV}
Address = 10.66.1.2/32,fc00:bbbb:bbbb:bb01::2:102/128
MTU = 1380

[Peer]
PublicKey = ${SERVERPUB}
AllowedIPs = 0.0.0.0/0,::0/0
Endpoint = 203.0.113.9:51820
E
chmod 600 /etc/wireguard/mullvad.d/legacy-test.conf
ln -s /etc/wireguard/mullvad.d/legacy-test.conf /etc/wireguard/mullvad.conf
echo legacy-test >/etc/wireguard/mullvad.active
mkdir -p "$LIBD"; echo legacy-test >"$LIBD/servers"
# Pre-existing "v1" files the installer must back up, and bystanders it must not touch.
printf '#!/bin/bash\necho v1-original\n' >$BIN; chmod 755 $BIN
printf '# old helper\n' >$HELPER; chmod 755 $HELPER
printf 'alice ALL=(root) NOPASSWD: /usr/bin/true\n' >/etc/sudoers.d/other; chmod 440 /etc/sudoers.d/other
printf '#!/bin/bash\n# chrome launcher\n' >/usr/local/bin/chrome-mullvad
printf '[Unit]\nDescription=spotify\n' >/etc/systemd/system/mullvad-spotify-relay-host.service
printf '[Unit]\nDescription=v1 unit\n' >/etc/systemd/system/mullvad-netns.service
H_BIN=$(sha $BIN); H_HELPER=$(sha $HELPER)
H_ACTIVE=$(sha /etc/wireguard/mullvad.active); H_SERVERS=$(sha "$LIBD/servers")
H_OTHER=$(sha /etc/sudoers.d/other); H_CHROME=$(sha /usr/local/bin/chrome-mullvad)
H_SPOT=$(sha /etc/systemd/system/mullvad-spotify-relay-host.service); H_UNIT=$(sha /etc/systemd/system/mullvad-netns.service)

echo "== install"
refuse "install without config values fails" bash $SRC/install.sh --skip-refresh
refuse "install rejects bad --lan" bash $SRC/install.sh --lan 'x;id' --lan-dns 192.0.2.53 --user alice
bash $SRC/install.sh --dry-run --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice >/tmp/dry.out 2>&1
eq "dry-run exits 0" 0 $?
check "dry-run printed actions" grep -q 'would install' /tmp/dry.out
eq "dry-run changed nothing (binary)" "$H_BIN" "$(sha $BIN)"
check "dry-run created no config" test ! -e /etc/mullvad-netns.conf
check "dry-run created no backup" test ! -d $LIBD/backup
bash $SRC/install.sh --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice --skip-refresh >/tmp/install1.out 2>&1
eq "install exits 0" 0 $?
check "script installed" cmp $SRC/mullvad-netns $BIN
check "helper installed" cmp $SRC/mullvad-netns-relays.py $HELPER
check "relays service installed" test -f /etc/systemd/system/mullvad-netns-relays.service
check "relays timer installed" grep -q 'OnCalendar=daily' /etc/systemd/system/mullvad-netns-relays.timer
for u in mullvad-netns-status.service mullvad-netns-status.timer mullvad-netns-failed.service; do
  check "installed unit ${u}" cmp $SRC/$u /etc/systemd/system/$u
done
check "timer has randomized delay + persistent" bash -c 'grep -q RandomizedDelaySec /etc/systemd/system/mullvad-netns-relays.timer && grep -q Persistent=true /etc/systemd/system/mullvad-netns-relays.timer'
check "config created with flags" bash -c 'grep -qx "LAN=192.0.2.0/24" /etc/mullvad-netns.conf && grep -qx "LAN_DNS=192.0.2.53" /etc/mullvad-netns.conf && grep -qx "NOTIFY_USER=alice" /etc/mullvad-netns.conf'
eq "config mode" 644 "$(mode_of /etc/mullvad-netns.conf)"
check "install without --sudoers writes no sudoers file" test ! -e /etc/sudoers.d/mullvad-netns-v2
check "install explains the missing sudoers rule" grep -q 'cannot run these without a password: set dns adguard relays-refresh multihop a b' /tmp/install1.out
check "install tells how to fix it" grep -q 'NOPASSWD: /usr/local/sbin/mullvad-netns' /tmp/install1.out
check "device template created" test -f /etc/wireguard/mullvad-device.conf
eq "device template mode" 600 "$(mode_of /etc/wireguard/mullvad-device.conf)"
check "device template has no Peer section" bash -c '! grep -q "^\[Peer\]" /etc/wireguard/mullvad-device.conf && grep -q "^Address" /etc/wireguard/mullvad-device.conf && grep -q "^MTU" /etc/wireguard/mullvad-device.conf'
nbackups=$(find $LIBD/backup -mindepth 1 -maxdepth 1 -type d | wc -l)
eq "one backup dir after first install" 1 "$nbackups"
check "manifest lists replaced v1 script" bash -c "grep -qP 'replaced\t/usr/local/sbin/mullvad-netns$' $LIBD/backup/*/MANIFEST"
eq "bystander sudoers untouched" "$H_OTHER" "$(sha /etc/sudoers.d/other)"
eq "chrome-mullvad untouched" "$H_CHROME" "$(sha /usr/local/bin/chrome-mullvad)"
eq "spotify unit untouched" "$H_SPOT" "$(sha /etc/systemd/system/mullvad-spotify-relay-host.service)"
check "boot unit installed from the repo" cmp $SRC/mullvad-netns.service /etc/systemd/system/mullvad-netns.service
check "boot unit starts on either file" bash -c "grep -qx 'ConditionPathExists=|/etc/wireguard/mullvad-device.conf' /etc/systemd/system/mullvad-netns.service && grep -qx 'ConditionPathExists=|/etc/wireguard/mullvad.conf' /etc/systemd/system/mullvad-netns.service"
check "unit diff printed before replacing a different unit" grep -q '^    -Description=v1 unit' /tmp/install1.out
check "unit diff announced" grep -q 'mullvad-netns.service differs from the packaged unit' /tmp/install1.out
check "manifest lists the replaced v1 unit" bash -c "grep -qP 'replaced\t/etc/systemd/system/mullvad-netns.service$' $LIBD/backup/*/MANIFEST"
check "manifest backs up v1 mullvad.active" bash -c "grep -qP 'replaced\t/etc/wireguard/mullvad.active$' $LIBD/backup/*/MANIFEST"
check "manifest backs up v1 servers index" bash -c "grep -qP 'replaced\t$LIBD/servers$' $LIBD/backup/*/MANIFEST"
check "manifest records state files as created" bash -c "grep -qP 'created\t$LIBD/state$' $LIBD/backup/*/MANIFEST && grep -qP 'created\t$LIBD/relays.tsv$' $LIBD/backup/*/MANIFEST"
helper_line=$(grep -n 'installed /usr/local/libexec/mullvad-netns-relays.py$' /tmp/install1.out | head -1 | cut -d: -f1)
main_line=$(grep -n 'installed /usr/local/sbin/mullvad-netns$' /tmp/install1.out | head -1 | cut -d: -f1)
check "helper installed before the main script" test "${helper_line:-99}" -lt "${main_line:-0}"

echo "== sudoers"
bash $SRC/install.sh --sudoers --skip-refresh >/tmp/install_sudo.out 2>&1
eq "install --sudoers exits 0" 0 $?
check "sudoers drop-in valid" visudo -cf /etc/sudoers.d/mullvad-netns-v2
eq "sudoers mode" 440 "$(mode_of /etc/sudoers.d/mullvad-netns-v2)"
for inv in "set dns adguard" "relays-refresh" "multihop a b"; do
  # shellcheck disable=SC2086
  check "sudo permits: $inv" sudo -l -U alice $BIN $inv
done
eq "bystander sudoers untouched by --sudoers" "$H_OTHER" "$(sha /etc/sudoers.d/other)"
bash $SRC/install.sh --sudoers --skip-refresh >/tmp/install_sudo2.out 2>&1
check "second --sudoers run leaves sudoers alone" grep -q 'already run the new commands' /tmp/install_sudo2.out
nbackups=$(find $LIBD/backup -mindepth 1 -maxdepth 1 -type d | wc -l)

echo "== idempotent install"
bash $SRC/install.sh --skip-refresh >/tmp/install2.out 2>&1
eq "second install exits 0" 0 $?
eq "second install made no new backup" "$nbackups" "$(find $LIBD/backup -mindepth 1 -maxdepth 1 -type d | wc -l)"
check "second install reports unchanged" bash -c "grep -q 'unchanged /usr/local/sbin/mullvad-netns' /tmp/install2.out && ! grep -q 'installed /' /tmp/install2.out"
check "second install prints no unit diff" bash -c "! grep -q 'differs from the packaged unit' /tmp/install2.out"
check "second install left sudoers alone" grep -q 'leaving sudoers alone' /tmp/install2.out

echo "== relay list"
python3 -I $HELPER merge --v2 $FIX/v2.json --www $FIX/www.json --out-dir $LIBD >/dev/null
eq "relays.json mode" 644 "$(mode_of $LIBD/relays.json)"
eq "relays.tsv header" '#v1' "$(head -1 $LIBD/relays.tsv | cut -f1)"
cp $LIBD/relays.json /tmp/relays.fixture.json; cp $LIBD/relays.tsv /tmp/relays.fixture.tsv

echo "== argument validation (before any state exists)"
for args in "use ../../etc/shadow" "use x;id" "use unknown-xx-wg-001" "use-location se;id" "use-location ../x" "use-location zz" \
            "multihop se-sto-wg-001" "multihop se-sto-wg-001 se-sto-wg-001" "multihop se-sto-wg-001 x;id" "multihop nl-ams-wg-001 se-sto-wg-004" "multihop nl-ams-wg-001 se-sto-wg-007" \
            "set dns 8.8.8.8" "set dns block:0" "set dns block:64" "set dns block:07" "set dns" "set failover maybe" "set failover-scope planet" \
            "set bogus x" "cycle sideways" "cycle" "bogus" "up extra" "import-key /etc/shadow" "import-key /etc/wireguard/../shadow" \
            "import-key /etc/wireguard" "use" "use -h"; do
  # shellcheck disable=SC2086
  refuse "reject: $args" "$BIN" $args
done
refuse "reject: empty use argument" "$BIN" use ""
refuse "reject: newline in use argument" "$BIN" use $'se-sto-wg-001\nid'
refuse "reject: no arguments" "$BIN"
rm -f /tmp/pwned
"$BIN" use 'x;touch /tmp/pwned' >/dev/null 2>&1; "$BIN" use-location '$(touch /tmp/pwned)' >/dev/null 2>&1
check "no command injection" test ! -e /tmp/pwned
echo "key" >/tmp/outside.conf; ln -s /tmp/outside.conf /etc/wireguard/evil.conf
refuse "import-key rejects symlink pointing outside /etc/wireguard" "$BIN" import-key /etc/wireguard/evil.conf
rm -f /etc/wireguard/evil.conf
chmod 666 /etc/mullvad-netns.conf
refuse "writable site config is refused" "$BIN" publish
chmod 644 /etc/mullvad-netns.conf

echo "== up (legacy config fallback)"
"$BIN" up >/tmp/up.out 2>&1
eq "up exits 0" 0 $?
check "namespace exists" is_ns_up
check "ns firewall policy drop" bash -c 'ip netns exec mullvad nft list table inet mullvad_lock | grep -q "policy drop"'
check "host forward table exists" bash -c 'nft list table inet mullvad_lan | grep -q mvpn-h'
check "LAN masquerade is not tied to one uplink" bash -c 'nft list chain inet mullvad_lan postrouting | grep -q "oifname != \"mvpn-h\" ip daddr 192.0.2.0/24 masquerade"'
check "LAN masquerade names no single uplink" bash -c '! nft list chain inet mullvad_lan postrouting | grep -E "oifname \"(lan0|wlan0|enp[0-9a-z]+)\""'
eq "legacy peer key" "$SERVERPUB" "$(wg_ns peers)"
eq "legacy endpoint" "203.0.113.9:51820" "$(wg_ns endpoints | awk '{print $2}')"
eq "interface address" "10.66.1.2/32" "$(ip -n mullvad -4 -o addr show dev mvpn0 | awk '{print $4}')"
eq "resolv.conf (adguard)" "nameserver 192.0.2.53" "$(cat /etc/netns/mullvad/resolv.conf)"
check "wg private key not shown by status" bash -c "! $BIN status | grep -q '$PRIV'"
check "no wg temp files left" bash -c '! ls /run/mullvad-netns/wg.* 2>/dev/null | grep -q .'

echo "== status file"
"$BIN" publish
for k in exit name label state handshake_age netns healthy reason dns mode entry country city exit_ip dns_mode failover failover_note relays_fetched; do
  check "status has key $k" grep -q "^${k}=" $RUND/status
done
eq "status healthy" yes "$(st healthy)"
eq "status name" legacy-test "$(st name)"
eq "status state" up "$(st state)"
eq "status mode" single "$(st mode)"
eq "status exit_ip from probe" 198.51.100.200 "$(st exit_ip)"
eq "status dns" 192.0.2.53 "$(st dns)"
eq "status dns_mode" adguard "$(st dns_mode)"
eq "status failover default off" off "$(st failover)"
eq "status relays_fetched" "$(head -1 $LIBD/relays.tsv | sed 's/.*fetched=//')" "$(st relays_fetched)"
eq "status file mode" 644 "$(mode_of $RUND/status)"
eq "settings file mode" 644 "$(mode_of $LIBD/settings)"
check "netns key still readable like v1 indicator does" bash -c "awk -F= '\$1 == \"netns\" { print \$2; exit }' $RUND/status | grep -q net:"

echo "== use / use-location / multihop / cycle / reconnect"
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1; eq "use exits 0" 0 $?
expect_peer "use ie-dub-wg-001" ie-dub-wg-001
eq "active file" ie-dub-wg-001 "$(cat /etc/wireguard/mullvad.active)"
eq "status name after use" ie-dub-wg-001 "$(st name)"
eq "status label" IE-DUB-001 "$(st label)"
eq "status country is a code" ie "$(st country)"
eq "status city is a code" dub "$(st city)"
eq "status exit equals name" ie-dub-wg-001 "$(st exit)"
refuse "use inactive relay" "$BIN" use se-sto-wg-007
eq "peer unchanged after refused use" "$(relay_field ie-dub-wg-001 public_key)" "$(wg_ns peers)"
for i in 1 2 3 4 5 6; do
  "$BIN" use-location se-sto >/dev/null 2>&1
  h=$(st name)
  [[ $h == se-sto-wg-* && $h != se-sto-wg-007 && $h != se-sto-wg-014 ]] || [[ $h == se-sto-wg-014 ]] || bad "use-location picked $h"
  eq "use-location se-sto #$i peer matches ${h}" "$(relay_field "$h" public_key)" "$(wg_ns peers)"
done
"$BIN" use-location nl >/dev/null 2>&1; eq "use-location nl picks a nl relay" nl "$(st name | cut -d- -f1)"
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
"$BIN" cycle next >/dev/null 2>&1; eq "cycle next" ie-dub-wg-002 "$(st name)"; expect_peer "cycle next" ie-dub-wg-002
"$BIN" cycle prev >/dev/null 2>&1; eq "cycle prev" ie-dub-wg-001 "$(st name)"
"$BIN" cycle prev >/dev/null 2>&1; eq "cycle prev wraps within city" ie-dub-wg-020 "$(st name)"
"$BIN" use ie-dub-wg-006 >/dev/null 2>&1; "$BIN" cycle next >/dev/null 2>&1; eq "cycle skips inactive" ie-dub-wg-008 "$(st name)"
"$BIN" multihop nl-ams-wg-001 se-sto-wg-001 >/dev/null 2>&1; eq "multihop exits 0" 0 $?
expect_peer "multihop" nl-ams-wg-001 se-sto-wg-001
eq "multihop status mode" multihop "$(st mode)"
eq "multihop status entry" nl-ams-wg-001 "$(st entry)"
eq "multihop status name is exit" se-sto-wg-001 "$(st name)"
eq "multihop label" 'NL→SE' "$(st label)"
refuse "cycle refused in multihop" "$BIN" cycle next
"$BIN" use ie-dub-wg-003 >/dev/null 2>&1
eq "use returns to single hop" single "$(st mode)"; eq "entry cleared" "" "$(st entry)"
expect_peer "single again" ie-dub-wg-003
"$BIN" multihop ie-dub-wg-001 nl-ams-wg-002 >/dev/null 2>&1
"$BIN" use-location ie-dub >/dev/null 2>&1; eq "use-location returns to single hop" single "$(st mode)"
# reconnect re-applies the current peer
"$BIN" use nl-ams-wg-002 >/dev/null 2>&1
ip netns exec mullvad wg set mvpn0 peer "$(relay_field nl-ams-wg-002 public_key)" remove
eq "peer removed by hand" "" "$(wg_ns peers)"
"$BIN" reconnect >/dev/null 2>&1; eq "reconnect exits 0" 0 $?
expect_peer "reconnect restores peer" nl-ams-wg-002
echo "== legacy name still works"
"$BIN" use legacy-test >/dev/null 2>&1; eq "use legacy name" "$SERVERPUB" "$(wg_ns peers)"
eq "legacy symlink kept (v1 compat)" /etc/wireguard/mullvad.d/legacy-test.conf "$(readlink /etc/wireguard/mullvad.conf)"
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1

echo "== dns"
"$BIN" set dns mullvad >/dev/null 2>&1; eq "dns mullvad" "nameserver 10.64.0.1" "$(cat /etc/netns/mullvad/resolv.conf)"
eq "status dns_mode mullvad" mullvad "$(st dns_mode)"
"$BIN" set dns block:5 >/dev/null 2>&1; eq "dns block:5" "nameserver 100.64.0.5" "$(cat /etc/netns/mullvad/resolv.conf)"
eq "settings persisted" "dns=block:5" "$(grep ^dns= $LIBD/settings)"
"$BIN" set dns block:63 >/dev/null 2>&1; eq "dns block:63" "nameserver 100.64.0.63" "$(cat /etc/netns/mullvad/resolv.conf)"
"$BIN" set dns adguard >/dev/null 2>&1; eq "dns adguard" "nameserver 192.0.2.53" "$(cat /etc/netns/mullvad/resolv.conf)"
"$BIN" set dns block:7 >/dev/null 2>&1; "$BIN" reconnect >/dev/null 2>&1
eq "dns survives reconnect" "nameserver 100.64.0.7" "$(cat /etc/netns/mullvad/resolv.conf)"
"$BIN" set dns adguard >/dev/null 2>&1
check "nft rules unchanged by dns (still drop)" bash -c 'ip netns exec mullvad nft list table inet mullvad_lock | grep -q "policy drop"'

echo "== failover"
clear_notify
set_curl fail
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
incident
eq "failover off: no switch after 3 failures" ie-dub-wg-001 "$(st name)"
eq "failover off: healthy=no" no "$(st healthy)"
check "connectivity notification sent" grep -q 'connectivity check failed' /tmp/notify.log
set_curl healthy; "$BIN" publish
eq "recovers" yes "$(st healthy)"
"$BIN" set failover on >/dev/null 2>&1; eq "failover status on" on "$(st failover)"
set_curl fail
echo 0 >$RUND/wait_from; rm -f $RUND/connectivity-failed-count
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1; echo 0 >$RUND/wait_from
"$BIN" publish; "$BIN" publish; "$BIN" publish
eq "failover waits for the 10 s debounce" ie-dub-wg-001 "$(st name)"
incident
eq "failover #1 switches to next in city" ie-dub-wg-002 "$(st name)"
expect_peer "failover #1" ie-dub-wg-002
check "failover note" bash -c "st() { awk -F= -v k=\$1 '\$1==k{sub(/^[^=]*=/,\"\"); print}' $RUND/status; }; st failover_note | grep -q '^switched:ie-dub-wg-001:ie-dub-wg-002:'"
check "switch notified" grep -q 'switched relay' /tmp/notify.log
check "switch logged" grep -q 'failover 1/3: ie-dub-wg-001 -> ie-dub-wg-002' /tmp/logger.log
"$BIN" publish
eq "grace after switch (waiting)" waiting "$(st healthy)"
incident; eq "failover #2" ie-dub-wg-003 "$(st name)"
incident; eq "failover #3" ie-dub-wg-004 "$(st name)"
incident
eq "failover stops after 3 switches" ie-dub-wg-004 "$(st name)"
eq "failover note limit-reached" limit-reached "$(st failover_note)"
check "limit notification" grep -q 'gave up' /tmp/notify.log
incident; eq "still stopped on repeat" ie-dub-wg-004 "$(st name)"
eq "switch counter is 3" 3 "$(cat $RUND/failover.count)"
set_curl healthy; "$BIN" publish
check "a single good probe does not end the incident" test -e $RUND/failover.count
eq "counter kept after one good probe" 3 "$(cat $RUND/failover.count)"
set_curl fail; incident
eq "flap after one good probe: cap still holds" ie-dub-wg-004 "$(st name)"
eq "flap: no extra gave-up notification" 1 "$(grep -c 'gave up' /tmp/notify.log)"
check "tried relays stay excluded" bash -c "grep -qx ie-dub-wg-001 $RUND/failover.tried && grep -qx ie-dub-wg-003 $RUND/failover.tried"
set_curl healthy; "$BIN" publish; "$BIN" publish
check "not yet stable: incident still open" test -e $RUND/failover.count
backdate_ok; "$BIN" publish
check "healthy for 5 minutes ends the incident" test ! -e $RUND/failover.count
check "incident end clears the note" bash -c "! grep -q 'limit-reached' $RUND/status"
set_curl fail; incident; eq "new incident can switch again" ie-dub-wg-005 "$(st name)"
set_curl healthy; "$BIN" publish
# scope: make Rotterdam a one-relay city
python3 -I - <<'PY'
import json
p = "/var/lib/mullvad-netns/relays.json"
d = json.load(open(p))
for r in d["relays"]:
    if r["city_code"] == "rtm" and r["hostname"] != "nl-rtm-wg-001":
        r["active"] = False
json.dump(d, open(p, "w"))
PY
"$BIN" set failover-scope city >/dev/null 2>&1
"$BIN" use nl-rtm-wg-001 >/dev/null 2>&1
set_curl fail; incident
eq "scope city: no candidate, stays" nl-rtm-wg-001 "$(st name)"
eq "scope city: note no-candidate" no-candidate "$(st failover_note)"
set_curl healthy; "$BIN" publish
"$BIN" set failover-scope country >/dev/null 2>&1; eq "status scope" country "$(st failover_scope)"
set_curl fail; incident
eq "scope country: leaves the city, stays in the country" nl "$(st name | cut -d- -f1)"
eq "scope country: other city" ams "$(st name | cut -d- -f2)"
set_curl healthy; "$BIN" publish
"$BIN" set failover off >/dev/null 2>&1
cp /tmp/relays.fixture.json $LIBD/relays.json

echo "== failover: hourly cap"
"$BIN" set failover on >/dev/null 2>&1; "$BIN" set failover-scope city >/dev/null 2>&1
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
now=$(mono)
for i in 1 2 3 4 5 6; do echo $((now - 4000 - i)); done >$RUND/failover.hist
set_curl fail; incident
eq "stale switches (over an hour old) do not count" ie-dub-wg-002 "$(st name)"
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
now=$(mono)
for i in 1 2 3 4 5 6; do echo $((now - 100 - i)); done >$RUND/failover.hist
clear_notify
incident
eq "6 switches in the last hour: no further switch" ie-dub-wg-001 "$(st name)"
eq "hourly cap note" hourly-limit "$(st failover_note)"
eq "hourly cap: one gave-up notification" 1 "$(grep -c 'gave up' /tmp/notify.log)"
incident
eq "hourly cap: still one notification" 1 "$(grep -c 'gave up' /tmp/notify.log)"
rm -f $RUND/failover.hist
set_curl healthy; "$BIN" publish

echo "== failover: timers ignore wall-clock values and corrupt state (N3)"
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
future=$(( $(mono) + 5000 ))
for i in 1 2 3 4 5 6; do echo $((future + i)); done >$RUND/failover.hist
echo garbage >>$RUND/failover.hist
set_curl fail; incident
eq "future-dated hist entries (clock jump) do not pause failover" ie-dub-wg-002 "$(st name)"
rm -f $RUND/failover.hist
set_curl healthy; "$BIN" publish
set_curl fail; incident
check "incident is open" test -e $RUND/failover.count
echo "$future" >$RUND/failover.ok_since
set_curl healthy; "$BIN" publish
check "future ok_since does not close the incident" test -e $RUND/failover.count
eq "future ok_since is restarted" 0 "$(( $(cat $RUND/failover.ok_since) > $(mono) ))"
echo "not-a-number" >$RUND/failover.ok_since
"$BIN" publish; eq "corrupt ok_since: publish exits 0" 0 $?
check "corrupt ok_since is replaced by a number" grep -Eq '^[0-9]+$' $RUND/failover.ok_since
backdate_ok; "$BIN" publish
check "stable period still ends the incident" test ! -e $RUND/failover.count
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
rm -f $RUND/connectivity-failed-count
printf '2 %s\n' "$future" >$RUND/connectivity-failed-count
echo 0 >$RUND/wait_from
set_curl fail; "$BIN" publish
read -r _ first <$RUND/connectivity-failed-count
eq "future first-failure time is reset to now" 0 "$(( first > $(mono) ))"
eq "no switch inside the debounce window" ie-dub-wg-001 "$(st name)"
echo garbage >$RUND/wait_from; rm -f $RUND/connectivity-failed-count
"$BIN" publish; eq "corrupt wait_from: publish exits 0" 0 $?
rm -f $RUND/wait_from; "$BIN" publish; eq "missing wait_from: publish exits 0" 0 $?
set_curl healthy; "$BIN" publish; backdate_ok; "$BIN" publish

echo "== failover: flapping probe sequence"
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
rm -f $RUND/failover.hist
clear_notify
for i in 1 2 3 4 5; do
  set_curl healthy; "$BIN" publish
  set_curl fail; incident
done
eq "flapping: exactly 3 switches, then stays" ie-dub-wg-004 "$(st name)"
eq "flapping: 3 switch notifications" 3 "$(grep -c 'switched relay' /tmp/notify.log)"
eq "flapping: one gave-up notification" 1 "$(grep -c 'gave up' /tmp/notify.log)"
eq "flapping: switches recorded for the hour" 3 "$(wc -l <$RUND/failover.hist)"
check "flapping: every tried relay stays excluded" bash -c "[[ \$(sort -u $RUND/failover.tried | wc -l) -eq 4 ]]"
set_curl healthy; "$BIN" publish; backdate_ok; "$BIN" publish
check "flapping ends only after the stable period" test ! -e $RUND/failover.tried
rm -f $RUND/failover.hist

echo "== failover: host uplink down"
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
clear_notify
set_curl fail
printf 'down\n' >/tmp/ping.mode
incident
eq "uplink down (no ping): no switch" ie-dub-wg-001 "$(st name)"
eq "uplink down: note" uplink-down "$(st failover_note)"
check "uplink down: failures are not counted" test ! -e $RUND/connectivity-failed-count
check "uplink down: no connectivity alarm" bash -c "! grep -q 'connectivity check failed' /tmp/notify.log"
printf 'up\n' >/tmp/ping.mode
ip route del default
incident
eq "no default route: no switch" ie-dub-wg-001 "$(st name)"
eq "no default route: note" uplink-down "$(st failover_note)"
ip route add default via 192.0.2.1 dev lan0
printf 'gw-only\n' >/tmp/ping.mode
incident
eq "uplink back: tunnel gets its grace period first" ie-dub-wg-001 "$(st name)"
eq "uplink back: note cleared" "" "$(st failover_note)"
incident
eq "gateway answers (endpoint does not): failure counts and fails over" ie-dub-wg-002 "$(st name)"
printf 'up\n' >/tmp/ping.mode
set_curl healthy; "$BIN" publish

echo "== failover: uplink-down that persists with a default route (N1)"
"$BIN" use ie-dub-wg-001 >/dev/null 2>&1
clear_notify
set_curl fail
printf 'down\n' >/tmp/ping.mode
incident
check "uplink-down starts a timer" grep -Eq '^[0-9]+$' $RUND/uplink.down
check "fresh uplink-down (default route present): still not counted" test ! -e $RUND/connectivity-failed-count
eq "fresh uplink-down: no switch" ie-dub-wg-001 "$(st name)"
echo $(( $(mono) - 500 )) >$RUND/uplink.down
ip route del default
incident
eq "no default route: never believed to be a tunnel fault" ie-dub-wg-001 "$(st name)"
eq "no default route, long down: note stays" uplink-down "$(st failover_note)"
check "no default route, long down: not counted" test ! -e $RUND/connectivity-failed-count
ip route add default via 192.0.2.1 dev lan0
echo $(( $(mono) - 130 )) >$RUND/uplink.down
incident
eq "uplink-down for over 2 minutes with a default route: failures count again" ie-dub-wg-002 "$(st name)"
check "connectivity alarm is raised again" grep -q 'connectivity check failed' /tmp/notify.log
printf 'up\n' >/tmp/ping.mode
set_curl healthy; "$BIN" publish
check "healthy probe clears the uplink-down timer" test ! -e $RUND/uplink.down
"$BIN" set failover off >/dev/null 2>&1
cp /tmp/relays.fixture.json $LIBD/relays.json

echo "== relays-refresh"
h_before=$(sha $LIBD/relays.tsv)
: >/tmp/curl.log
set_curl healthy
sleep 1
"$BIN" relays-refresh >/dev/null 2>&1; eq "refresh exits 0" 0 $?
check "refresh tried the namespace first" bash -c "head -1 /tmp/curl.log | grep -q 'ns=mullvad'"
check "refresh uses https-only and a size cap" bash -c "grep -q -- '--proto =https' /tmp/curl.log && grep -q -- '--max-filesize 5M' /tmp/curl.log && grep -q -- '--max-time 20' /tmp/curl.log"
eq "refresh produced 60 relays" 61 "$(wc -l <$LIBD/relays.tsv)"
check "refresh updated fetched stamp" test "$(sha $LIBD/relays.tsv)" != "$h_before"
cp $LIBD/relays.tsv /tmp/tsv.good; cp $LIBD/relays.json /tmp/json.good
set_curl feeds-down
refuse "refresh failure exits non-zero" "$BIN" relays-refresh
eq "failed download keeps tsv" "$(sha /tmp/tsv.good)" "$(sha $LIBD/relays.tsv)"
eq "failed download keeps json" "$(sha /tmp/json.good)" "$(sha $LIBD/relays.json)"
set_curl feeds-bad
refuse "invalid feed rejected" "$BIN" relays-refresh
eq "invalid feed keeps tsv" "$(sha /tmp/tsv.good)" "$(sha $LIBD/relays.tsv)"
set_curl feeds-ns-down; : >/tmp/curl.log; sleep 1
"$BIN" relays-refresh >/dev/null 2>&1; eq "falls back to host when namespace fetch fails" 0 $?
check "fallback attempted both" bash -c "grep -q 'ns=mullvad' /tmp/curl.log && grep -q '^ns= ' /tmp/curl.log"
check "host fallback replaced list" test "$(sha $LIBD/relays.tsv)" != "$(sha /tmp/tsv.good)"
set_curl healthy

echo "== check command"
"$BIN" check >/dev/null 2>&1; eq "check exits 0" 0 $?

echo "== private key hygiene"
leaks=$(grep -rlF --exclude-dir=proc --exclude-dir=sys --exclude-dir=dev -- "$PRIV" / 2>/dev/null | sort)
bad_leak=0
while IFS= read -r f; do
  [[ -z $f ]] && continue
  m=$(stat -c %a "$f")
  if (( (8#$m & 8#044) != 0 )); then bad_leak=1; echo "  world/group-readable copy: $f ($m)"; fi
  echo "  key present in: $f ($m)"
done <<<"$leaks"
eq "no group/world-readable file contains the private key" 0 $bad_leak
check "key only in the two root-only files" bash -c "[[ \$(echo '$leaks' | grep -c .) -eq 2 ]]"
check "key not in status file" bash -c "! grep -qF '$PRIV' $RUND/status"
check "key not in logs" bash -c "! grep -qF '$PRIV' /tmp/logger.log /tmp/notify.log /tmp/install1.out /tmp/up.out"

echo "== down"
LAST=$(st name)
echo 1 >/proc/sys/net/ipv4/ip_forward 2>/dev/null
"$BIN" down >/dev/null 2>&1; eq "down exits 0" 0 $?
check "namespace gone" bash -c '! ip netns list | grep -q mullvad'
check "host nft table gone" bash -c '! nft list tables | grep -q mullvad_lan'
check "host veth gone" bash -c '! ip link show mvpn-h 2>/dev/null | grep -q .'
check "wg link gone" bash -c '! ip link show mvpn0 2>/dev/null | grep -q .'
eq "status state down" down "$(st state)"
eq "status name none when down" none "$(st name)"
eq "status reason down" down "$(st reason)"
check "down notification sent" grep -q 'namespace is down' /tmp/notify.log
check "ip_forward bookkeeping removed" test ! -e $RUND/ip_forward.prev
"$BIN" up >/dev/null 2>&1; eq "up again from relay state" 0 $?
"$BIN" publish; eq "rebuilt on last relay" "$LAST" "$(st name)"
expect_peer "rebuild peer" "$LAST"
"$BIN" multihop nl-ams-wg-001 se-sto-wg-001 >/dev/null 2>&1; "$BIN" down >/dev/null 2>&1; "$BIN" up >/dev/null 2>&1
"$BIN" publish; eq "up restores multihop" multihop "$(st mode)"
expect_peer "multihop survives down/up" nl-ams-wg-001 se-sto-wg-001
"$BIN" down >/dev/null 2>&1

echo "== saved relay substitution (boot and reconnect)"
"$BIN" down >/dev/null 2>&1
cp $LIBD/relays.json /tmp/json.sub
clear_notify; : >/tmp/logger.log
set_saved ie-dub-wg-007
"$BIN" up >/tmp/sub.out 2>&1; eq "up with an inactive saved relay exits 0" 0 $?
"$BIN" publish; h=$(st name)
check "inactive saved relay replaced from the same city" bash -c "[[ $h == ie-dub-wg-* && $h != ie-dub-wg-007 && $h != ie-dub-wg-014 ]]"
eq "saved relay updated" "$h" "$(cat /etc/wireguard/mullvad.active)"
expect_peer "substituted relay is applied" "$h"
check "substitution logged" grep -q 'saved relay ie-dub-wg-007 is unavailable' /tmp/logger.log
check "substitution notified" grep -q 'Mullvad relay replaced' /tmp/notify.log
"$BIN" down >/dev/null 2>&1
set_saved ie-dub-wg-777
"$BIN" up >/dev/null 2>&1; eq "up with a relay missing from the list exits 0" 0 $?
"$BIN" publish; check "missing relay replaced from its city (hostname prefix)" bash -c "[[ $(st name) == ie-dub-wg-* ]]"
"$BIN" down >/dev/null 2>&1
deactivate se-sto-
set_saved se-sto-wg-001
"$BIN" up >/dev/null 2>&1; eq "up with the whole city inactive exits 0" 0 $?
"$BIN" publish; check "falls to the same country" bash -c "[[ $(st name) == se-got-wg-* ]]"
"$BIN" down >/dev/null 2>&1
deactivate se-
set_saved se-sto-wg-001
"$BIN" up >/dev/null 2>&1; eq "up with the whole country inactive exits 0" 0 $?
"$BIN" publish
eq "country empty: legacy config, never another country" legacy-test "$(st name)"
eq "legacy peer applied" "$SERVERPUB" "$(wg_ns peers)"
eq "saved relay updated to legacy" legacy-test "$(cat /etc/wireguard/mullvad.active)"
"$BIN" down >/dev/null 2>&1
mv /etc/wireguard/mullvad.d/legacy-test.conf /tmp/legacy-test.conf; rm /etc/wireguard/mullvad.conf
set_saved se-sto-wg-001
refuse "nothing usable and no legacy config: up fails" "$BIN" up
"$BIN" up >/tmp/sub_fail.out 2>&1
check "clear message" grep -q 'staying down' /tmp/sub_fail.out
check "namespace not created (fail-closed)" bash -c '! ip netns list | grep -q mullvad'
eq "saved relay untouched on failure" se-sto-wg-001 "$(cat /etc/wireguard/mullvad.active)"
mv /tmp/legacy-test.conf /etc/wireguard/mullvad.d/legacy-test.conf
ln -s /etc/wireguard/mullvad.d/legacy-test.conf /etc/wireguard/mullvad.conf
cp /tmp/json.sub $LIBD/relays.json
set_saved se-sto-wg-014 multihop nl-ams-wg-007
"$BIN" up >/dev/null 2>&1; eq "multihop with both legs inactive: up exits 0" 0 $?
"$BIN" publish
eq "multihop kept" multihop "$(st mode)"
check "entry replaced within its own city" bash -c "[[ $(st entry) == nl-ams-wg-* && $(st entry) != nl-ams-wg-007 && $(st entry) != nl-ams-wg-014 ]]"
check "exit replaced within its own city" bash -c "[[ $(st name) == se-sto-wg-* && $(st name) != se-sto-wg-014 && $(st name) != se-sto-wg-007 ]]"
check "substituted exit has a multihop port" bash -c "[[ $(relay_field "$(st name)" multihop_port) -gt 0 ]]"
expect_peer "multihop substitution applied" "$(st entry)" "$(st name)"
eq "saved entry updated" "entry=$(st entry)" "$(grep ^entry= $LIBD/state)"
"$BIN" down >/dev/null 2>&1
deactivate nl-
set_saved se-sto-wg-001 multihop nl-ams-wg-001
refuse "multihop entry with an empty country: up fails" "$BIN" up
check "multihop failure leaves no namespace" bash -c '! ip netns list | grep -q mullvad'
cp /tmp/json.sub $LIBD/relays.json
set_saved ie-dub-wg-001
"$BIN" up >/dev/null 2>&1
deactivate ie-dub-wg-001
"$BIN" reconnect >/tmp/rec.out 2>&1; eq "reconnect with the saved relay gone inactive exits 0" 0 $?
"$BIN" publish; h=$(st name)
check "reconnect substituted from the same city" bash -c "[[ $h == ie-dub-wg-* && $h != ie-dub-wg-001 ]]"
expect_peer "reconnect applied the substitute" "$h"
"$BIN" down >/dev/null 2>&1
cp /tmp/json.sub $LIBD/relays.json

echo "== go() saves the relay only after it was applied"
set_saved ie-dub-wg-001
ip link set lan0 down
refuse "use fails while the LAN route is missing" "$BIN" use ie-dub-wg-002
eq "saved relay unchanged after a failed start" ie-dub-wg-001 "$(cat /etc/wireguard/mullvad.active)"
check "no namespace left" bash -c '! ip netns list | grep -q mullvad'
ip link set lan0 up; ip route add default via 192.0.2.1 dev lan0
"$BIN" use ie-dub-wg-002 >/dev/null 2>&1; eq "use from down exits 0" 0 $?
eq "saved relay committed after success" ie-dub-wg-002 "$(cat /etc/wireguard/mullvad.active)"
expect_peer "use from down" ie-dub-wg-002
"$BIN" down >/dev/null 2>&1

echo "== go() does not save the relay when a later step fails (N2)"
cat >/usr/local/bin/nft <<'E'
#!/bin/bash
if [[ -e /tmp/nft.fail && $1 == -f && $(ip netns identify $$ 2>/dev/null) == mullvad ]]; then exit 1; fi
exec /usr/bin/nft "$@"
E
chmod +x /usr/local/bin/nft
set_saved ie-dub-wg-001
touch /tmp/nft.fail
refuse "use fails when the namespace firewall step fails" "$BIN" use ie-dub-wg-002
eq "saved relay unchanged after a failure past apply_peer" ie-dub-wg-001 "$(cat /etc/wireguard/mullvad.active)"
check "no namespace left after the failure" bash -c '! ip netns list | grep -q mullvad'
rm -f /tmp/nft.fail /usr/local/bin/nft

echo "== list"
"$BIN" list >/tmp/list.out 2>&1; eq "list exits 0" 0 $?
eq "list prints the active relays of relays.tsv" "$(awk -F'\t' 'NR > 1 && $6 == "1" { n++ } END { print n }' $LIBD/relays.tsv)" "$(wc -l </tmp/list.out)"
check "list has an active relay" grep -qx ie-dub-wg-001 /tmp/list.out
check "list omits inactive relays" bash -c '! grep -qx ie-dub-wg-007 /tmp/list.out'
mv $LIBD/relays.tsv /tmp/relays.tsv.bak
"$BIN" list >/tmp/list2.out 2>&1
eq "without a relay list: legacy names" legacy-test "$(cat /tmp/list2.out)"
mv /tmp/relays.tsv.bak $LIBD/relays.tsv

echo "== hardening: curl, shell environment, run directory"
"$BIN" up >/dev/null 2>&1
: >/tmp/curl.log
https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 CURL_CA_BUNDLE=/nonexistent SSL_CERT_FILE=/nonexistent "$BIN" publish
https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 CURL_CA_BUNDLE=/nonexistent SSL_CERT_FILE=/nonexistent "$BIN" check >/dev/null 2>&1
https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 CURL_CA_BUNDLE=/nonexistent SSL_CERT_FILE=/nonexistent "$BIN" relays-refresh >/dev/null 2>&1
check "curl was called (probe, check, refresh)" bash -c '[[ $(wc -l </tmp/curl.log) -ge 5 ]]'
check "every curl call uses -q, https only and a size cap" bash -c "! grep -v 'args=-q -4 --proto =https --proto-redir =https --max-filesize ' /tmp/curl.log"
check "proxy and CA variables never reach curl" bash -c "! grep -v 'envs=\[|||\]' /tmp/curl.log"
printf 'echo ran >>/tmp/be.log\n' >/tmp/be.sh; : >/tmp/be.log
BASH_ENV=/tmp/be.sh "$BIN" publish
eq "BASH_ENV is not passed on to child shells" 1 "$(wc -l </tmp/be.log)"
# env(1): SHELLOPTS is readonly in this shell, a prefix assignment would be dropped
out=$(env SHELLOPTS=xtrace PS4='+ ' "$BIN" import-key /etc/wireguard/mullvad.conf 2>&1)
eq "SHELLOPTS=xtrace does not print the private key" 0 "$(grep -cF "$PRIV" <<<"$out")"
printf '%s\n' "$out" >/tmp/xtrace.out
check "xtrace is switched off at the top" bash -c "[[ \$(grep -c '^+' /tmp/xtrace.out) -le 4 ]]"
"$BIN" down >/dev/null 2>&1
rm -rf $RUND; "$BIN" relays-refresh >/dev/null 2>&1
eq "relays-refresh leaves the run dir world-readable" 755 "$(mode_of $RUND)"
rm -rf $RUND; "$BIN" notify-failed >/dev/null 2>&1
eq "notify-failed leaves the run dir world-readable" 755 "$(mode_of $RUND)"

echo "== uninstall"
bash $SRC/install.sh --uninstall --dry-run >/tmp/un_dry.out 2>&1; eq "uninstall dry-run exits 0" 0 $?
check "uninstall dry-run changed nothing" cmp $SRC/mullvad-netns $BIN
bash $SRC/install.sh --uninstall >/tmp/un.out 2>&1; eq "uninstall exits 0" 0 $?
eq "v1 script restored byte-identical" "$H_BIN" "$(sha $BIN)"
eq "old helper restored byte-identical" "$H_HELPER" "$(sha $HELPER)"
eq "restored mode" 755 "$(mode_of $BIN)"
eq "v1 mullvad.active restored byte-identical" "$H_ACTIVE" "$(sha /etc/wireguard/mullvad.active)"
eq "v1 servers index restored byte-identical" "$H_SERVERS" "$(sha $LIBD/servers)"
eq "v1 boot unit restored byte-identical" "$H_UNIT" "$(sha /etc/systemd/system/mullvad-netns.service)"
for f in /etc/systemd/system/mullvad-netns-relays.service /etc/systemd/system/mullvad-netns-relays.timer /etc/mullvad-netns.conf \
         /etc/systemd/system/mullvad-netns-status.service /etc/systemd/system/mullvad-netns-status.timer /etc/systemd/system/mullvad-netns-failed.service \
         /etc/sudoers.d/mullvad-netns-v2 /etc/wireguard/mullvad-device.conf $LIBD/settings $LIBD/state $LIBD/relays.json $LIBD/relays.tsv; do
  check "removed ${f}" test ! -e "$f"
done
eq "bystander sudoers still untouched" "$H_OTHER" "$(sha /etc/sudoers.d/other)"
eq "chrome-mullvad still untouched" "$H_CHROME" "$(sha /usr/local/bin/chrome-mullvad)"
check "legacy conf and symlink untouched" bash -c "[[ -f /etc/wireguard/mullvad.d/legacy-test.conf && -L /etc/wireguard/mullvad.conf ]]"
bash $SRC/install.sh --uninstall >/dev/null 2>&1; eq "second uninstall is a no-op" 0 $?

echo "== install with a rule that limits arguments"
printf 'alice ALL=(root) NOPASSWD: /usr/local/sbin/mullvad-netns use *\n' >/etc/sudoers.d/mine; chmod 440 /etc/sudoers.d/mine
H_MINE=$(sha /etc/sudoers.d/mine)
bash $SRC/install.sh --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice --skip-refresh >/tmp/install_part.out 2>&1
eq "install with a limited rule exits 0" 0 $?
check "limited rule is reported as insufficient" grep -q 'cannot run these without a password' /tmp/install_part.out
check "existing matching rule is printed" grep -q 'mullvad-netns use \*' /tmp/install_part.out
check "instruction mentions --sudoers" grep -q -- '--sudoers' /tmp/install_part.out
check "no sudoers file written without the flag" test ! -e /etc/sudoers.d/mullvad-netns-v2
bash $SRC/install.sh --sudoers --skip-refresh >/tmp/install_part2.out 2>&1
check "--sudoers writes the v2 drop-in" visudo -cf /etc/sudoers.d/mullvad-netns-v2
check "sudo now permits multihop" sudo -l -U alice $BIN multihop a b
eq "the user's own rule file is untouched" "$H_MINE" "$(sha /etc/sudoers.d/mine)"
bash $SRC/install.sh --uninstall >/dev/null 2>&1; eq "uninstall after limited-rule install exits 0" 0 $?
check "v2 drop-in removed again" test ! -e /etc/sudoers.d/mullvad-netns-v2
eq "the user's own rule file still untouched" "$H_MINE" "$(sha /etc/sudoers.d/mine)"
printf 'alice ALL=(root) NOPASSWD: /usr/local/sbin/mullvad-netns\n' >/etc/sudoers.d/mine

echo "== install keeps an existing sudoers rule"
printf 'alice ALL=(root) NOPASSWD: /usr/local/sbin/mullvad-netns\n' >/etc/sudoers.d/mine; chmod 440 /etc/sudoers.d/mine
H_MINE=$(sha /etc/sudoers.d/mine)
bash $SRC/install.sh --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice --skip-refresh >/dev/null 2>&1
eq "install with existing rule exits 0" 0 $?
check "no second sudoers file written" test ! -e /etc/sudoers.d/mullvad-netns-v2
eq "existing sudoers file untouched" "$H_MINE" "$(sha /etc/sudoers.d/mine)"
echo "== sudoers: a later PASSWD rule overrides an earlier NOPASSWD (N5)"
printf 'alice ALL=(root) PASSWD: /usr/local/sbin/mullvad-netns relays-refresh\n' >/etc/sudoers.d/zz-pw; chmod 440 /etc/sudoers.d/zz-pw
bash $SRC/install.sh --skip-refresh >/tmp/install_pw.out 2>&1
eq "install with an overriding PASSWD rule exits 0" 0 $?
check "overridden command is reported as needing a password" grep -q 'cannot run these without a password: relays-refresh' /tmp/install_pw.out
check "unaffected commands are not reported" bash -c "! grep -q 'without a password:.*multihop' /tmp/install_pw.out"
rm -f /etc/sudoers.d/zz-pw

bash $SRC/install.sh --uninstall >/dev/null 2>&1; eq "final uninstall exits 0" 0 $?
eq "script back to v1 again" "$H_BIN" "$(sha $BIN)"

echo "== systemd timers (stub systemctl)"
SU=/etc/systemd/system
mkdir -p /run/systemd/system
printf '#!/bin/sh\necho "$*" >>/tmp/systemctl.log\n' >/usr/local/bin/systemctl; chmod +x /usr/local/bin/systemctl
sysrun() { : >/tmp/systemctl.log; bash $SRC/install.sh "$@" >/tmp/sys.out 2>&1; }
sysrun --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice --skip-refresh
eq "stub systemd install exits 0" 0 $?
check "status timer enabled on install" grep -qx 'enable --now mullvad-netns-status.timer' /tmp/systemctl.log
sysrun --uninstall
eq "stub systemd uninstall exits 0" 0 $?
check "status timer disabled on uninstall (created by install)" grep -qx 'disable --now mullvad-netns-status.timer' /tmp/systemctl.log
check "relays timer disabled on uninstall (created by install)" grep -qx 'disable --now mullvad-netns-relays.timer' /tmp/systemctl.log
for u in mullvad-netns-status.service mullvad-netns-status.timer mullvad-netns-failed.service; do
  check "removed ${u} (did not exist before)" test ! -e $SU/$u
done
for u in mullvad-netns-status.service mullvad-netns-status.timer mullvad-netns-failed.service mullvad-netns-relays.timer; do
  printf '[Unit]\nDescription=preexisting %s\n' "$u" >$SU/$u
done
H_PRE=$(sha $SU/mullvad-netns-status.timer)
sysrun --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice --skip-refresh
eq "stub systemd install over existing units exits 0" 0 $?
sysrun --uninstall
eq "stub systemd uninstall over existing units exits 0" 0 $?
check "status timer not disabled when it pre-existed" bash -c '! grep -q "disable.*mullvad-netns-status.timer" /tmp/systemctl.log'
check "relays timer not disabled when it pre-existed" bash -c '! grep -q "disable.*mullvad-netns-relays.timer" /tmp/systemctl.log'
eq "pre-existing status timer restored unchanged" "$H_PRE" "$(sha $SU/mullvad-netns-status.timer)"
check "pre-existing status service restored" grep -q 'preexisting' $SU/mullvad-netns-status.service
check "pre-existing failed service restored" grep -q 'preexisting' $SU/mullvad-netns-failed.service
rm -f $SU/mullvad-netns-status.service $SU/mullvad-netns-status.timer $SU/mullvad-netns-failed.service $SU/mullvad-netns-relays.timer
rm -rf /usr/local/bin/systemctl /run/systemd/system

echo
echo "RESULT: ${PASS} passed, ${FAIL} failed"
[[ $FAIL -eq 0 ]]
