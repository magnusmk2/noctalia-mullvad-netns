#!/bin/bash
# Stub curl for the end-to-end container: serves the relay feeds from the fixtures and answers the
# connectivity probe. `touch /tmp/curl.fail` makes the probe fail.
out="" url="" args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case ${args[i]} in -o) out=${args[i+1]} ;; https://*) url=${args[i]} ;; esac
done
echo "url=$url args=$*" >>/tmp/curl.log
case $url in
  *am.i.mullvad.net*)
    [[ -e /tmp/curl.fail ]] && exit 7
    echo '{"mullvad_exit_ip": true, "ip": "198.51.100.200", "country": "Sweden", "city": "Stockholm"}'
    exit 0 ;;
  */relays/wireguard/v2) feed=v2 ;;
  */relays/wireguard/) feed=www ;;
  *) exit 6 ;;
esac
cp "/repo/mullvad-netns/tests/fixtures/feeds/$feed.json" "$out"
