#!/bin/bash
# Rootless containers cannot remount sysfs, which `ip netns exec/list` do: use nsenter and ls instead.
if [[ ${1:-} == netns && ${2:-} == exec && $# -ge 4 ]]; then ns=$3; shift 3; exec nsenter --net="/run/netns/$ns" -- "$@"; fi
if [[ ${1:-} == -n && $# -ge 3 ]]; then ns=$2; shift 2; exec nsenter --net="/run/netns/$ns" -- /usr/bin/ip "$@"; fi
if [[ ${1:-} == netns && ( ${2:-list} == list ) ]]; then ls -1 /run/netns 2>/dev/null; exit 0; fi
if [[ ${1:-} == netns && ${2:-} == identify ]]; then
  me=$(stat -L -c %i "/proc/${3:-self}/ns/net")
  for f in /run/netns/*; do [[ -e $f && $(stat -L -c %i "$f") == "$me" ]] && basename "$f"; done
  exit 0
fi
exec /usr/bin/ip "$@"
