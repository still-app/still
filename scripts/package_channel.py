#!/usr/bin/env python3
"""Prepare a public plugin channel, including corresponding source and notices."""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import tempfile
import tomllib
import zipfile
from pathlib import Path

from plugin_common import ROOT, PLUGINS


def prepare(output: Path, metadata: dict) -> None:
    catalog = json.loads((output / "catalog.json").read_text(encoding="utf-8"))
    assert catalog["schema_version"] == 1
    directories = [path for path in sorted(PLUGINS.iterdir())
                   if not path.name.startswith("_") and (path / "Cargo.toml").is_file()]
    source_paths = [ROOT / "crates/wallpaper-plugin-sdk", *directories]
    source_files = [ROOT / "Cargo.lock", ROOT / "LICENSE",
                    ROOT / "scripts/package_plugins.py", ROOT / "scripts/plugin_common.py"]
    excluded_parts = {"target", "StillData", "__pycache__", ".git", "research"}
    excluded_rel = {
        "plugins/super-resolution/RESEARCH.zh-CN.md",
        "plugins/super-resolution/DESIGN.zh-CN.md",
    }
    for directory in source_paths:
        for path in sorted(directory.rglob("*")):
            if not path.is_file():
                continue
            rel = path.relative_to(ROOT)
            if any(part in excluded_parts for part in rel.parts) or rel.as_posix() in excluded_rel:
                continue
            source_files.append(path)
    workspace = (ROOT / "Cargo.toml").read_text(encoding="utf-8")
    workspace = re.sub(r"members = \[.*?\]", 'members = ["crates/wallpaper-plugin-sdk", "plugins/*"]',
                       workspace, count=1, flags=re.S)
    required_dependencies = set()
    for directory in source_paths:
        manifest = tomllib.loads((directory / "Cargo.toml").read_text(encoding="utf-8"))
        for section in ("dependencies", "dev-dependencies", "build-dependencies"):
            required_dependencies.update(name for name, value in manifest.get(section, {}).items()
                                         if isinstance(value, dict) and value.get("workspace"))
    before, dependencies = workspace.split("[workspace.dependencies]", 1)
    dependencies, after = dependencies.split("[profile.release]", 1)
    workspace = before + "[workspace.dependencies]\n" + "\n".join(
        line for line in dependencies.splitlines()
        if line.split("=", 1)[0].strip() in required_dependencies
    ) + "\n\n[profile.release]" + after
    with tempfile.TemporaryDirectory(prefix="still-channel-source-") as temporary:
        snapshot = Path(temporary)
        (snapshot / "Cargo.toml").write_text(workspace, encoding="utf-8")
        for path in source_files:
            relative = path.relative_to(ROOT)
            if path.is_symlink() or any(part in {"target", "StillData", "__pycache__", ".git"}
                                        for part in relative.parts):
                raise SystemExit(f"Unexpected source input: {relative}")
            destination = snapshot / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, destination)
        # Keep the exact existing dependency resolutions while removing app and
        # host-only workspace members. The published snapshot builds --locked.
        subprocess.run(["cargo", "metadata", "--offline", "--format-version", "1",
                        "--filter-platform", "wasm32-unknown-unknown"], cwd=snapshot,
                       check=True, stdout=subprocess.DEVNULL)
        with zipfile.ZipFile(output / "source.zip", "w", zipfile.ZIP_DEFLATED) as archive:
            for path in sorted(snapshot.rglob("*")):
                if path.is_file():
                    archive.write(path, "Still-plugin-source/" + path.relative_to(snapshot).as_posix())
    shutil.copyfile(ROOT / "LICENSE", output / "LICENSE")

    packages = {package["id"]: package for package in metadata["packages"]}
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    pending = [package["id"] for package in packages.values()
               if package["source"] is None and Path(package["manifest_path"]).parent in source_paths]
    included = set()
    while pending:
        identifier = pending.pop()
        if identifier in included:
            continue
        included.add(identifier)
        pending.extend(dep["pkg"] for dep in nodes[identifier]["deps"]
                       if any(kind["kind"] != "dev" for kind in dep["dep_kinds"]))
    notices = ["Still plugin dependency notices\n\nPlugin and SDK source: source.zip\n"]
    for identifier in sorted(included):
        package = packages[identifier]
        if package["source"] is None:
            continue
        notices.append(f'\n=== {package["name"]} {package["version"]} ===\n'
                       f'License: {package["license"] or "See package source"}\n'
                       f'Source: https://crates.io/crates/{package["name"]}/{package["version"]}\n')
        directory = Path(package["manifest_path"]).parent
        for path in sorted(directory.iterdir()):
            if path.is_file() and path.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "COPYRIGHT")):
                notices.append(f'\n--- {path.name} ---\n' + path.read_text(encoding="utf-8", errors="replace") + "\n")
    (output / "THIRD_PARTY_NOTICES.txt").write_text("".join(notices), encoding="utf-8")
    (output / "README.md").write_text(
        "# Still plugin channel\n\n"
        "Public, independently versioned Still source and image-processing packages.\n\n"
        "Subscribe in Still → Plugins → Updates & channels using this repository's "
        "`catalog.json` file link. GitHub raw file links and ordinary HTTPS static "
        "directories use the same channel format.\n\n"
        "The channel contains plugin packages, checksums, corresponding plugin/SDK "
        "[source](source.zip), and [dependency notices](THIRD_PARTY_NOTICES.txt). "
        "It contains no application runtime data, accounts, keys, or wallpaper library.\n\n"
        "## Building\n\n"
        "Extract `source.zip`, install Rust's `wasm32-unknown-unknown` target, and run "
        "`python scripts/package_plugins.py` inside `Still-plugin-source`. "
        "To publish a new version, update the corresponding plugin's Cargo.toml "
        "and plugin.toml version together and regenerate the source snapshot. "
        "The manual Rebuild channel workflow builds that snapshot and commits only "
        "the resulting package files and catalog.\n\n"
        "Clients only upgrade installed packages, verify all four files, preserve "
        "configuration, and keep the previous version if validation or migration fails. "
        "HTTPS authenticates the subscribed host; the checksums are integrity checks, "
        "not an independent publisher signature.\n",
        encoding="utf-8")
    workflow = output / ".github/workflows/rebuild.yml"
    workflow.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ROOT / "scripts/plugin-channel-workflow.yml", workflow)
    (output / ".gitignore").write_text(".build/\n", encoding="utf-8")
    # Checksums cover exact package bytes, including text file line endings.
    (output / ".gitattributes").write_text("* -text\n", encoding="utf-8")
    print(f"Prepared public channel with {len(catalog['plugins'])} packages and source archive: {output}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "dist/plugins")
    parser.add_argument("--metadata", type=Path)
    args = parser.parse_args()
    if args.metadata:
        metadata = json.loads(args.metadata.read_text(encoding="utf-8"))
    else:
        result = subprocess.run(["cargo", "metadata", "--locked", "--format-version", "1",
                                 "--filter-platform", "wasm32-unknown-unknown"],
                                cwd=ROOT, check=True, capture_output=True, text=True)
        metadata = json.loads(result.stdout)
    prepare(args.output.resolve(), metadata)


if __name__ == "__main__":
    main()
