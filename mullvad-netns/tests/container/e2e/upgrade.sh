#!/bin/bash
# Upgrade scenario: the v1 plugin (tests/fixtures/plugin-v1, as installed on the host) is enabled and running;
# the v2 files are copied over it (what an install does); then the documented step (disable + enable) is applied.
# Screenshots go to the shot dir: 1 v1 panel, 2 after the copy (hot-reload artefact: narrow panel), 3 after
# disable+enable (full width, translations, relay tree). Zero [ERR] lines are required throughout.
set -u
export CT=mv-e2e
D=$(cd "$(dirname "$0")/.." && pwd)
SHOTS=${1:-/tmp/mv-e2e-shots}; mkdir -p "$SHOTS"
ct() { podman exec $CT "$@"; }
E2E_PLUGIN=v1 "$D/e2e/start.sh" >/dev/null 2>&1
P=$(ct sh -c "echo ~tester")/.local/share/noctalia/plugins/magnus-mullvad-netns
"$D/click.sh" 1000 564 1; "$D/click.sh" 1425 17 3
"$D/shot.sh" "$SHOTS/u1-v1-panel.png" "" 70 >/dev/null 2>&1
"$D/click.sh" 1425 17 2                          # close the v1 panel
ct sh -c "(cd /repo/mullvad-netns && tar cf - --exclude=tests --exclude=.git .) | tar xf - -C $P; chown -R tester:tester $P"
sleep 6
"$D/click.sh" 1425 17 4
"$D/shot.sh" "$SHOTS/u2-after-copy.png" "" 70 >/dev/null 2>&1
"$D/click.sh" 1425 17 2
"$D/u.sh" sh -c 'noctalia msg plugins disable magnus/mullvad-netns >/dev/null; sleep 2; noctalia msg plugins enable magnus/mullvad-netns >/dev/null'
sleep 5
"$D/click.sh" 1425 17 4
"$D/shot.sh" "$SHOTS/u3-after-disable-enable.png" "" 70 >/dev/null 2>&1
ERRS=$(ct sh -c 'grep -a -c "ERR" /tmp/noctalia.log')
echo "[ERR] lines: $ERRS"
ct sh -c "cd /repo/mullvad-netns && for f in plugin.toml panel.luau widget.luau relays.luau translations/en.json; do cmp -s \$f $P/\$f || echo \"differs: \$f\"; done"
[ "$ERRS" = 0 ]
