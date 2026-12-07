#!/bin/bash
# Run the namespace/installer scenario in a rootless podman container.
# Needs the host's wireguard kernel module. The container has no network.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
backend=$(cd "$here/../.." && pwd)
image=mullvad-netns-test

build() {
  podman build -q --build-arg "BASE=$1" -t "$image" "$here" >/dev/null
}

if ! podman image exists "$image" || [[ ${REBUILD:-0} == 1 ]]; then
  if ! { timeout 5 getent hosts registry-1.docker.io >/dev/null 2>&1 && build docker.io/archlinux:latest 2>/dev/null; }; then
    echo "registry unreachable: building from local base ${OFFLINE_BASE:-localhost/startup-test} with host packages" >&2
    for p in wireguard-tools; do
      f=$(ls -1 /var/cache/pacman/pkg/${p}-[0-9]*.pkg.tar.zst 2>/dev/null | sort -V | tail -n1)
      [[ -n $f ]] || { echo "no cached $p package" >&2; exit 1; }
      cp -f "$f" "$here/pkgs/"
    done
    build "${OFFLINE_BASE:-localhost/startup-test}"
    rm -f "$here"/pkgs/*.pkg.tar.zst
  fi
fi

exec podman run --rm --network none \
  --cap-add NET_ADMIN --cap-add SYS_ADMIN \
  --security-opt unmask=/proc/sys \
  -v "$backend:/src:ro" \
  "$image" bash /src/tests/container/scenario.sh
