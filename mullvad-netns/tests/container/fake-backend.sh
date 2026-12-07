#!/bin/bash
# Fake /usr/local/sbin/mullvad-netns for the container click test: logs argv and
# rewrites the status/settings files the way the real backend would.
LOG=/tmp/mv-argv.log
ST=/run/mullvad-netns/status; SET=/var/lib/mullvad-netns/settings; TSV=/var/lib/mullvad-netns/relays.tsv
printf '%s\n' "$*" >> "$LOG"
[ -e /tmp/mv-fail ] && { echo "simulated backend failure: $1" >&2; exit 1; }
sv() { # key value in $ST
  grep -v "^$1=" "$ST" > "$ST.n"; echo "$1=$2" >> "$ST.n"; cat "$ST.n" > "$ST"; rm -f "$ST.n"; }
sset() { grep -v "^$1=" "$SET" > "$SET.n"; echo "$1=$2" >> "$SET.n"; cat "$SET.n" > "$SET"; rm -f "$SET.n"; }
connect() { # host
  local row; row=$(awk -F'\t' -v h="$1" '$1==h{print; exit}' "$TSV")
  [ -n "$row" ] || { echo "unknown relay $1" >&2; exit 1; }
  IFS=$'\t' read -r h cc cn ci cin act own prov ip da mh w <<<"$row"
  sv state up; sv healthy yes; sv mode single; sv name "$h"; sv label "${h^^}"
  sv country "$cc"; sv city "$ci"; sv exit_ip "203.0.113.$((RANDOM%200+1))"; sv handshake_age 4
  sv failover_note ""; grep -v '^entry=\|^exit=' "$ST" > "$ST.n"; cat "$ST.n" > "$ST"; rm -f "$ST.n"
}
case "$1" in
  use) connect "$2" ;;
  use-location) loc=$2; h=$(awk -F'\t' -v c="${loc%%-*}" -v ci="${loc#*-}" -v whole="$loc" '$6==1 && (($2==c && whole==c) || ($2"-"$4==whole)){print $1; exit}' "$TSV"); [ -n "$h" ] || { echo "no relay in $loc" >&2; exit 1; }; connect "$h" ;;
  multihop) connect "$3"; sv mode multihop; sv entry "$2"; sv exit "$3" ;;
  down) sv state down; sv healthy no; sv name none; sv label off ;;
  up|reconnect) sv state up; sv healthy yes; [ "$(grep -c '^name=none' "$ST")" = 1 ] && connect nl-ams-wg-001 ;;
  set) case "$2" in
         dns) sset dns "$3"; sv dns_mode "$3" ;;
         failover) sset failover "$3"; sv failover "$3" ;;
         failover-scope) sset failover_scope "$3" ;;
       esac ;;
  relays-refresh) n=$(date +%s); sed -i "1s/fetched=[0-9]*/fetched=$n/" "$TSV"; sv relays_fetched "$n" ;;
  check) echo "namespace: ok"; echo "tunnel: handshake 4s ago"; echo "egress: 203.0.113.7 (mullvad exit)"; echo "dns: ok" ;;
  cycle) : ;;
  *) echo "usage" >&2; exit 2 ;;
esac
exit 0
