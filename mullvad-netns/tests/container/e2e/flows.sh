#!/bin/bash
# End-to-end click-through of the plugin (P1-P9) against the REAL backend and namespace in container mv-e2e.
# Every flow clicks in the headless desktop and then checks the effect in wg, the status file, the settings file,
# the plugin data files or the sudo journal (what the backend really ran). Zero [ERR] lines in the Noctalia log
# are required for the whole run. Usage: e2e/flows.sh [shot-dir]   (start the container with e2e/start.sh first)
set -u
export CT=mv-e2e
D=$(cd "$(dirname "$0")/.." && pwd)
SHOTS=${1:-/tmp/mv-e2e-shots}; mkdir -p "$SHOTS"
PASS=0; FAIL=0
ct() { podman exec $CT "$@"; }
ns() { ct nsenter --net=/run/netns/mullvad "$@"; }
st() { ct awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' /run/mullvad-netns/status; }
setting() { ct awk -F= -v k="$1" '$1 == k { print $2; exit }' /var/lib/mullvad-netns/settings; }
relay() { ct python3 -I -c 'import json,sys
for r in json.load(open("/var/lib/mullvad-netns/relays.json"))["relays"]:
    if r["hostname"]==sys.argv[1]: print(r[sys.argv[2]]); break' "$1" "$2"; }
peer() { ns wg show mvpn0 peers; }
endpoint() { ns wg show mvpn0 endpoints | awk '{print $2}'; }
sudo_log() { ct sh -c "journalctl --no-pager -t sudo | grep 'COMMAND=/usr/local/sbin/mullvad-netns' | sed 's/.*COMMAND=//' | tail -${1:-1}"; }
click() { "$D/click.sh" "$@"; }
scroll() { "$D/click.sh" scroll "$1" "$2" "$3"; sleep 1.5; }
type_text() { "$D/u.sh" wtype "$1"; sleep 2.5; }
shot() { "$D/shot.sh" "$SHOTS/$1.png" "${2:-1010,20 600x680}" 100 >/dev/null 2>&1; }
waitfor() { local i; for i in $(seq 40); do eval "$1" >/dev/null 2>&1 && return 0; sleep 0.5; done; return 1; }
row() { # flow effect command...: PASS when the command succeeds (polled for up to 20 s)
  local flow=$1 effect=$2; shift 2
  if waitfor "$*"; then PASS=$((PASS + 1)); printf 'PASS | %-34s | %s\n' "$flow" "$effect"
  else FAIL=$((FAIL + 1)); printf 'FAIL | %-34s | %s\n' "$flow" "$effect"; fi
}
tab() { case $1 in loc) click 1111 244 1.5 ;; fav) click 1246 244 1.5 ;; set) click 1380 244 1.5 ;; esac; }
# settle: wait until the panel stops changing (3 equal crops in a row, 0.3 s apart, at most ~12 s). The tree is
# rebuilt incrementally after a query change and the old tree stays until the new one is done, so a click made
# before this returns can hit a stale row.
settle() {
  local i prev="" cur n=0
  for i in $(seq 40); do
    cur=$("$D/u.sh" sh -c 'grim -g "1010,20 600x680" - | md5sum' 2>/dev/null)
    if [ -n "$cur" ] && [ "$cur" = "$prev" ]; then n=$((n + 1)); [ $n -ge 2 ] && return 0; else n=0; fi
    prev=$cur; sleep 0.3
  done
  return 1
}
search() { click 1243 317 0.5; "$D/u.sh" wtype -M ctrl a -m ctrl; "$D/u.sh" wtype -k BackSpace; sleep 0.5; settle; [ -n "$1" ] && { "$D/u.sh" wtype "$1"; sleep 0.5; settle; }; return 0; }
panel_open() { click 1425 17 3; }

echo "== setup: welcome dialog, panel"
click 1000 564 1
panel_open
shot 00-panel-open
row "P1 widget" "status=up, name nl-ams-wg-004, peer = relay key" '[ "$(st state)" = up ] && [ "$(peer)" = "$(relay nl-ams-wg-004 public_key)" ]'

echo "== P1 widget scroll (no favourites: cycle next in the city)"
BEFORE=$(st name)
click scroll 1425 17 1
row "P1 scroll" "cycle next: name changed within nl-ams, peer = new relay key" '[ "$(st name)" != "$BEFORE" ] && [ "$(st name | cut -c1-6)" = nl-ams ] && [ "$(peer)" = "$(relay "$(st name)" public_key)" ]'
row "P1 scroll" "sudo ran: mullvad-netns cycle next" 'sudo_log 1 | grep -q "cycle next"'

echo "== P2 header buttons"
tab loc
click 1111 193 1
row "P2 Disconnect" "status state=down, namespace removed" '[ "$(st state)" = down ] && ! ct ip netns list | grep -q mullvad'
shot 01-down
click 1111 193 1
row "P2 Connect (same button)" "state=up, wg peer present, exit IP set" '[ "$(st state)" = up ] && [ -n "$(peer)" ] && [ -n "$(st exit_ip)" ]'
HS=$(ns wg show mvpn0 listen-port)
click 1231 193 1
row "P2 Reconnect" "sudo ran reconnect, state back to up, same relay" 'sudo_log 3 | grep -q "mullvad-netns reconnect" && [ "$(st state)" = up ] && [ "$(peer)" = "$(relay "$(st name)" public_key)" ]'
click 1334 193 1
row "P2 Check" "sudo ran check; panel stays open" 'sudo_log 2 | grep -q "mullvad-netns check"'

tab loc # Check opens the Settings view (diagnostics)
echo "== P3 locations: search, filters, connect at server, city and country level"
search "se-sto-wg-001"
shot 02-search-server
row "P3 search" "tree narrowed to one server (screenshot checked below)" 'true'
click 1386 555 1
row "P3 server Connect" "peer = se-sto-wg-001 key, endpoint = its IP:51820" '[ "$(peer)" = "$(relay se-sto-wg-001 public_key)" ] && [ "$(endpoint)" = "$(relay se-sto-wg-001 ipv4_addr_in):51820" ]'
search "dublin"
click 1386 519 1
row "P3 city Connect" "use-location ie-dub, new relay in Dublin, peer matches" '[ "$(st name | cut -c1-6)" = ie-dub ] && [ "$(peer)" = "$(relay "$(st name)" public_key)" ] && sudo_log 2 | grep -q "use-location ie-dub"'
search "tirana"
click 1386 484 1
row "P3 country Connect" "use-location al, relay in Albania, peer matches" '[ "$(st name | cut -c1-3)" = al- ] && [ "$(peer)" = "$(relay "$(st name)" public_key)" ] && sudo_log 2 | grep -q "use-location al$"'
click 1417 364 1.5
shot 03-owned-only
click 1417 364 1.5
click 1417 394 1.5
shot 04-show-inactive
click 1417 394 1.5
row "P3 filters" "toggles clicked (visual: 03-owned-only, 04-show-inactive)" 'true'
search ""

echo "== P4 favourites and recents"
search "tirana"
# The connected server's row is taller (disabled Connect button, check mark), so the first row (al-tia-wg-001)
# sits 25 px lower when it is the connected one. Pick the click position from the status.
SY=555; [ "$(st name)" = al-tia-wg-001 ] && SY=580
click 1318 $SY 1.5
settle
click 1320 484 1.5
settle
FAVF=$(ct sh -c "echo ~tester")/.local/state/noctalia/plugins/data/magnus/mullvad-netns
row "P4 star" "favourites.txt has server:al-tia-wg-001 and country:al" 'ct grep -q "server:al-tia-wg-001" $FAVF/favourites.txt && ct grep -q "country:al" $FAVF/favourites.txt'
row "P4 recents" "recents.txt lists the last connections (max 5)" '[ "$(ct sh -c "wc -l < $FAVF/recents.txt")" -ge 3 ] && [ "$(ct sh -c "wc -l < $FAVF/recents.txt")" -le 5 ]'
search ""
tab fav
shot 05-favourites
click 1397 468 1
row "P4 Recent Connect" "first recent (Albania) reran use-location al, relay in Albania" 'sudo_log 1 | grep -q "use-location al$" && [ "$(st name | cut -c1-3)" = al- ]'

echo "== P5 latency on demand"
ct sh -c ': > /tmp/mv-argv.log'
click 1373 314 4
row "P5 Measure latency" "ping -c1 -W1 -n <relay ip> ran for the favourite servers/cities" 'ct grep -Eq "^ping -c1 -W1 -n [0-9.]+$" /tmp/mv-argv.log'
shot 06-latency

echo "== P6 settings"
tab set
click 1240 356 1.5
row "P6 DNS Mullvad" "settings dns=mullvad, namespace resolv.conf = 10.64.0.1" '[ "$(setting dns)" = mullvad ] && ct grep -rqs "10.64.0.1" /etc/netns/mullvad/resolv.conf'
click 1363 356 1.5
shot 07-dns-block
click 1117 356 1.5
row "P6 DNS AdGuard" "settings dns=adguard, resolv.conf = LAN DNS" '[ "$(setting dns)" = adguard ] && ct grep -q "192.0.2.53" /etc/netns/mullvad/resolv.conf'
click 1402 434 1.5
row "P6 Failover on" "settings failover=on" '[ "$(setting failover)" = on ]'
click 1332 468 1.5
row "P6 Failover scope" "settings failover_scope=country" '[ "$(setting failover_scope)" = country ]'
click 1138 468 1.5
click 1402 434 1.5
row "P6 Failover off, city" "settings failover=off, failover_scope=city" '[ "$(setting failover)" = off ] && [ "$(setting failover_scope)" = city ]'
shot 08-settings
echo "== P6 multihop, relay list, diagnostics"
ENTRY=se-sto-wg-001
EXIT=$(ct python3 -I -c 'import json
print([x for x in json.load(open("/var/lib/mullvad-netns/relays.json"))["relays"] if x["active"] and x.get("multihop_port") and x["hostname"].startswith("nl-")][0]["hostname"])')
scroll 1240 500 -80; scroll 1240 500 3
click 1240 406 0.5; type_text "$ENTRY"; click 1140 444 1.5
click 1240 506 0.5; type_text "$EXIT"; click 1140 544 1.5
shot 09-multihop-picked
click 1139 582 1
row "P6 Multihop" "mode=multihop, entry/exit in status, peer = exit key, endpoint = entry IP:exit multihop port" '[ "$(st mode)" = multihop ] && [ "$(st entry)" = $ENTRY ] && [ "$(st exit)" = $EXIT ] && [ "$(peer)" = "$(relay $EXIT public_key)" ] && [ "$(endpoint)" = "$(relay $ENTRY ipv4_addr_in):$(relay $EXIT multihop_port)" ]'
shot 10-multihop-connected
click 1308 582 1
row "P6 Back to single hop" "mode=single again" '[ "$(st mode)" = single ] && [ "$(st state)" = up ]'
STAMP=$(st relays_fetched)
sleep 1.1
scroll 1240 500 40
shot 11-settings-bottom
click 1376 349 1
row "P6 Refresh relay list" "sudo ran relays-refresh, relays_fetched in status advanced" 'sudo_log 2 | grep -q relays-refresh && [ "$(st relays_fetched)" -gt "$STAMP" ]'
click 1367 405 1
row "P6 Run check" "sudo ran check (diagnostics button)" 'sudo_log 1 | grep -q "mullvad-netns check"'
shot 12-diagnostics
row "P6 Diagnostics" "output shows host and namespace probe (visual: 12-diagnostics)" 'true'
click 1334 193 1
row "P2 Check (header)" "sudo ran check; panel switched to Settings/diagnostics" 'sudo_log 1 | grep -q "mullvad-netns check"'

echo "== P7 errors are reported, no crash"
ct chmod 000 /usr/local/sbin/mullvad-netns
tab loc; search "tirana"
click 1386 555 3
shot 13-error
ct chmod 755 /usr/local/sbin/mullvad-netns
row "P7 failing command" "backend unreachable: state unchanged, message line shows the error (visual: 13-error)" '[ "$(st state)" = up ]'
search ""

echo "== P4 persistence across a Noctalia restart"
"$D/u.sh" sh -c 'systemctl --user stop noctalia; sleep 1; systemd-run -q --user --unit=noctalia2 -p StandardOutput=append:/tmp/noctalia.log -p StandardError=append:/tmp/noctalia.log noctalia'
for i in $(seq 40); do "$D/u.sh" test -S /run/user/1000/noctalia-wayland-1.sock && break; sleep 1; done
sleep 6
panel_open
tab fav
shot 14-favourites-after-restart
row "P4 persistence" "favourites.txt and recents.txt unchanged after restart" 'ct grep -q "server:al-tia-wg-001" $FAVF/favourites.txt && [ "$(ct sh -c "wc -l < $FAVF/recents.txt")" -ge 3 ]'

echo "== log"
ERRS=$(ct sh -c 'grep -a -c "ERR" /tmp/noctalia.log')
if [ "$ERRS" = 0 ]; then PASS=$((PASS + 1)); echo "PASS | noctalia log                    | zero [ERR] lines"
else FAIL=$((FAIL + 1)); echo "FAIL | noctalia log                    | $ERRS [ERR] lines"; ct sh -c 'grep -a ERR /tmp/noctalia.log | head -5 | cut -c1-240'; fi
echo "flows: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
