#!/bin/sh
# Container sudo shim: drops -n and runs the command (the fake backend logs it).
[ "$1" = "-n" ] && shift
exec "$@"
