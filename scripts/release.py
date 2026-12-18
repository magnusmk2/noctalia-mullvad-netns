#!/usr/bin/env python3
"""Create a deterministic source archive and checksum."""

from __future__ import annotations

import gzip
import hashlib
import io
import tarfile
import tomllib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FILES = [
    Path("README.md"),
    Path("LICENSE"),
    Path("SECURITY.md"),
    Path("CONTRIBUTING.md"),
    Path("CHANGELOG.md"),
    Path("catalog.toml"),
    Path("mullvad-netns/README.md"),
    Path("mullvad-netns/plugin.toml"),
    Path("mullvad-netns/widget.luau"),
    Path("mullvad-netns/panel.luau"),
    Path("mullvad-netns/relays.luau"),
    Path("mullvad-netns/translations/en.json"),
    Path("mullvad-netns/thumbnail.webp"),
    Path("backend/mullvad-netns"),
    Path("backend/mullvad-netns-relays.py"),
    Path("backend/install.sh"),
    Path("backend/mullvad-netns.conf.example"),
    Path("backend/sudoers.example"),
    Path("backend/mullvad-netns.service"),
    Path("backend/mullvad-netns-status.service"),
    Path("backend/mullvad-netns-status.timer"),
    Path("backend/mullvad-netns-failed.service"),
    Path("backend/mullvad-netns-relays.service"),
    Path("backend/mullvad-netns-relays.timer"),
    Path("backend/chrome-mullvad"),
    Path("backend/chrome-vpn-indicator"),
    Path("scripts/check_project.py"),
    Path("scripts/release.py"),
]


def main() -> None:
    manifest = tomllib.loads((ROOT / "mullvad-netns/plugin.toml").read_text(encoding="utf-8"))
    version = manifest["version"]
    output = ROOT / "dist"
    output.mkdir(exist_ok=True)
    archive = output / f"noctalia-mullvad-netns-{version}.tar.gz"
    prefix = f"noctalia-mullvad-netns-{version}"
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.PAX_FORMAT) as tar:
        for relative in sorted(FILES, key=lambda item: item.as_posix()):
            path = ROOT / relative
            data = path.read_bytes()
            info = tarfile.TarInfo(f"{prefix}/{relative.as_posix()}")
            info.size = len(data)
            info.mode = 0o644
            info.mtime = 0
            info.uid = 0
            info.gid = 0
            info.uname = ""
            info.gname = ""
            tar.addfile(info, io.BytesIO(data))
    with archive.open("wb") as target:
        with gzip.GzipFile(fileobj=target, mode="wb", filename="", mtime=0, compresslevel=9) as compressed:
            compressed.write(raw.getvalue())
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (output / f"{archive.name}.sha256").write_text(f"{digest}  {archive.name}\n", encoding="ascii")
    (output / "version.txt").write_text(version, encoding="ascii")
    print(f"Created {archive.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
