#!/bin/bash
# Timing with real-size data in the e2e container: time from the bar click to (a) the panel frame and (b) the first
# country rows of the Locations tree, polled with grim (about 0.1-0.2 s resolution), on the first open after a fresh
# Noctalia start (the relay list is parsed then). Run e2e/start.sh first; this clicks the welcome dialog away.
set -u
export CT=mv-e2e
D=$(cd "$(dirname "$0")/.." && pwd)
"$D/click.sh" 1000 564 1
now() { date +%s.%N; }
region_std() { # crop "x,y WxH" -> standard deviation of the crop (0 = flat)
  "$D/u.sh" grim -g "$1" /tmp/t.png && podman cp mv-e2e:/tmp/t.png /tmp/mv-timing.png >/dev/null 2>&1 && magick /tmp/mv-timing.png -format '%[fx:standard_deviation]' info:
}
t0=$(now)
"$D/click.sh" 1425 17 0
frame="" tree=""
for i in $(seq 120); do
  [ -z "$frame" ] && [ "$(region_std '1030,60 300x30')" != "0" ] && frame=$(now)
  s=$(region_std '1340,470 100x30')
  if [ -z "$tree" ] && [ "$s" != "0" ] && awk -v s="$s" 'BEGIN{exit !(s > 0.02)}'; then tree=$(now); break; fi
done
echo "bar click -> panel frame: $(awk -v a="${frame:-0}" -v b="$t0" 'BEGIN{printf "%.2f", a-b}') s"
echo "bar click -> first tree rows: $(awk -v a="${tree:-0}" -v b="$t0" 'BEGIN{printf "%.2f", a-b}') s"
