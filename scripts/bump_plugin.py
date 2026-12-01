#!/usr/bin/env python3
"""Bump one source plugin without coupling it to the application version."""

from __future__ import annotations

import argparse
import re
from pathlib import Path

from plugin_common import plugin_directory

SEMVER = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-[0-9A-Za-z.-]+)?$")


def replace_version(path: Path, version: str) -> None:
    text = path.read_text(encoding="utf-8")
    updated, count = re.subn(
        r'(?m)^version = "[^"]+"$', f'version = "{version}"', text, count=1
    )
    if count != 1:
        raise SystemExit(f"could not find exactly one version in {path}")
    path.write_text(updated, encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("plugin")
    parser.add_argument("version")
    args = parser.parse_args()
    if not SEMVER.fullmatch(args.version):
        raise SystemExit("version must be semantic versioning, for example 1.2.3 or 1.2.3-beta.1")
    plugin = plugin_directory(args.plugin)
    replace_version(plugin / "Cargo.toml", args.version)
    replace_version(plugin / "plugin.toml", args.version)
    print(f"Bumped {args.plugin} to {args.version}; run cargo check to refresh Cargo.lock")


if __name__ == "__main__":
    main()
