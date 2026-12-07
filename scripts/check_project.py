#!/usr/bin/env python3
"""Check catalog consistency and the public source file set."""

from __future__ import annotations

import re
import tomllib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PLUGIN_DIR = ROOT / "mullvad-netns"
BACKEND_DIR = ROOT / "backend"  # root backend files are part of the published source
MAX_FILE_SIZE = 2_000_000
# Binary files allowed by path: the Noctalia plugin store thumbnail.
BINARY_ALLOWLIST = {"mullvad-netns/thumbnail.webp"}


def fail(message: str) -> None:
    raise SystemExit(message)


def main() -> None:
    manifest_path = PLUGIN_DIR / "plugin.toml"
    catalog_path = ROOT / "catalog.toml"
    if not manifest_path.is_file() or not catalog_path.is_file():
        fail("plugin.toml and catalog.toml are required")

    manifest = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
    catalog = tomllib.loads(catalog_path.read_text(encoding="utf-8"))
    plugin_id = manifest.get("id", "")
    row = next((item for item in catalog.get("plugin", []) if item.get("id") == plugin_id), None)
    if row is None:
        fail(f"catalog.toml has no row for {plugin_id!r}")
    for key in ("id", "name", "version", "author", "license", "icon", "description", "plugin_api"):
        if row.get(key) != manifest.get(key):
            fail(f"catalog.toml and plugin.toml differ for {key}")
    if plugin_id.split("/", 1)[-1] != PLUGIN_DIR.name:
        fail("plugin directory must match the final component of its ID")
    if not re.fullmatch(r"\d+\.\d+\.\d+", str(manifest.get("version", ""))):
        fail("plugin version must use MAJOR.MINOR.PATCH")
    if not isinstance(manifest.get("plugin_api"), int) or manifest["plugin_api"] < 1:
        fail("plugin_api must be a positive integer")

    required = [ROOT / "README.md", ROOT / "LICENSE", ROOT / "SECURITY.md", ROOT / "CHANGELOG.md"]
    if not BACKEND_DIR.is_dir():
        fail("backend/ directory is required")
    for table_name in ("widget", "panel"):
        for entry in manifest.get(table_name, []):
            path = Path(entry.get("entry", ""))
            if path.is_absolute() or ".." in path.parts or not (PLUGIN_DIR / path).is_file():
                fail(f"invalid or missing {table_name} entry: {path}")
    if not manifest.get("widget") or not manifest.get("panel"):
        fail("expected at least one widget and one panel entry")

    files = [
        path for path in ROOT.rglob("*")
        if path.is_file() and ".git" not in path.parts and "dist" not in path.relative_to(ROOT).parts
        and "__pycache__" not in path.relative_to(ROOT).parts  # untracked bytecode from local test runs
    ]
    for path in required:
        if not path.is_file():
            fail(f"required public file missing: {path.relative_to(ROOT)}")
    for path in files:
        relative = path.relative_to(ROOT).as_posix()
        if path.is_symlink():
            fail(f"symlinks are not allowed in published source: {relative}")
        if path.stat().st_size > MAX_FILE_SIZE:
            fail(f"unexpectedly large file: {relative}")
        if relative in BINARY_ALLOWLIST:
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            fail(f"binary file is not expected in this source repository: {relative}")
        if re.search("/" + "home/" + r"[^/\s]+", text):
            fail(f"personal home path found in {relative}")
        if re.search(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----", text):
            fail(f"private key material found in {relative}")
        if re.search(r"\bgh[pousr]_[A-Za-z0-9_]{30,}\b|\bAKIA[0-9A-Z]{16}\b", text):
            fail(f"credential-like value found in {relative}")
    print(f"Validated {plugin_id} {manifest['version']} ({len(files)} files)")


if __name__ == "__main__":
    main()
