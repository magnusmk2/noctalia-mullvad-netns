#!/bin/sh
# Run a command as tester inside the test container with the user session environment.
exec podman exec -u tester -e XDG_RUNTIME_DIR=/run/user/1000 -e DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus -e WAYLAND_DISPLAY=wayland-1 -e SWAYSOCK=/run/user/1000/sway.sock -e XDG_CURRENT_DESKTOP=sway ${CT:-mv-test} "$@"
