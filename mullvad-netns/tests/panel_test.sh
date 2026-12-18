#!/bin/sh
# Runs panel.luau and widget.luau against host stubs. Each script is built into
# one chunk: the harness, relays.luau (inlined in place of require), the script
# and its cases, with the relay fixture embedded as a long string.
set -eu
dir=$(cd "$(dirname "$0")/.." && pwd)
out=$(mktemp --suffix=.luau)
trap 'rm -f "$out"' EXIT

build() { # script cases
  {
    cat "$dir/tests/panel_harness.luau"
    echo 'RELAYS_TSV = [==['
    cat "$dir/tests/fixtures/relays.tsv"
    echo ']==]'
    echo 'RELAYS_FULL_TSV = [==['
    cat "$dir/tests/fixtures/relays_full.tsv"
    echo ']==]'
    echo 'local __relays = (function()'
    grep -v '^--!strict' "$dir/relays.luau" | sed 's/^export type/type/'
    echo 'end)()'
    sed 's|^local R = require("./relays.luau")|local R = __relays|' "$dir/$1"
    cat "$dir/tests/$2"
  } > "$out"
}

status=0
for pair in "panel.luau panel_cases.luau" "widget.luau widget_cases.luau"; do
  set -- $pair
  echo "== $1"
  build "$1" "$2"
  luau "$out" || status=1
done
exit $status
