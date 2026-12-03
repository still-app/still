#!/usr/bin/env python3
"""Build independently installable, portable no-WASI source packages."""

from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from plugin_common import PLUGINS, PLUGIN_ID, ROOT, load, plugin_directory

TARGET = "wasm32-unknown-unknown"
I18N_FILENAME = re.compile(r"^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})?\.json$")
MAX_I18N_BYTES = 64 * 1024
MAX_I18N_FILES = 32
DEV_ONLY_PLUGINS = frozenset({"wallpaper-notes"})


def _iter_i18n_files(package_dir: Path) -> list[Path]:
    i18n_dir = package_dir / "i18n"
    if not i18n_dir.exists():
        return []
    if i18n_dir.is_symlink() or not i18n_dir.is_dir():
        raise SystemExit(f"{package_dir.name}: i18n must be a regular directory")
    files = sorted(i18n_dir.iterdir(), key=lambda p: p.name)
    if len(files) > MAX_I18N_FILES:
        raise SystemExit(f"{package_dir.name}: too many i18n files (max {MAX_I18N_FILES})")
    for item in files:
        if item.is_symlink() or not item.is_file():
            raise SystemExit(f"{package_dir.name}: i18n entries must be regular files")
        if not I18N_FILENAME.fullmatch(item.name):
            raise SystemExit(f"{package_dir.name}: invalid i18n filename {item.name}")
        if item.stat().st_size > MAX_I18N_BYTES:
            raise SystemExit(f"{package_dir.name}: i18n/{item.name} exceeds {MAX_I18N_BYTES} bytes")
    return files


def _extract_i18n(manifest: dict, package_dir: Path) -> tuple[dict[str, str], dict[str, str]]:
    raw_i18n = manifest.get("i18n")
    name_i18n: dict[str, str] = {}
    description_i18n: dict[str, str] = {}
    if isinstance(raw_i18n, dict):
        for locale, values in sorted(raw_i18n.items()):
            if not isinstance(locale, str) or not isinstance(values, dict):
                continue
            loc = locale.strip().lower()
            if not loc:
                continue
            loc_name = values.get("name")
            if isinstance(loc_name, str) and loc_name.strip():
                name_i18n[loc] = loc_name.strip()
            loc_desc = values.get("description")
            if isinstance(loc_desc, str) and loc_desc.strip():
                description_i18n[loc] = loc_desc.strip()
    for path in _iter_i18n_files(package_dir):
        locale = path.stem
        payload = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(payload, dict):
            loc_name = payload.get("name")
            if isinstance(loc_name, str) and loc_name.strip():
                name_i18n[locale] = loc_name.strip()
            loc_desc = payload.get("description")
            if isinstance(loc_desc, str) and loc_desc.strip():
                description_i18n[locale] = loc_desc.strip()
    return dict(sorted(name_i18n.items())), dict(sorted(description_i18n.items()))


def write_catalog(output_root: Path) -> Path:
    """A static HTTPS directory is an update channel, including GitHub Pages."""
    entries = []
    for manifest_path in sorted(output_root.glob("*/plugin.toml")):
        package_dir = manifest_path.parent
        manifest = load(manifest_path)
        name_i18n, description_i18n = _extract_i18n(manifest, package_dir)
        raw_description = manifest.get("description")
        description = (
            raw_description.strip()
            if isinstance(raw_description, str) and raw_description.strip()
            else description_i18n.get("en", "")
        )
        logo_bytes = (package_dir / manifest.get("logo", "logo.png")).read_bytes()
        logo_data_url = f"data:image/png;base64,{base64.b64encode(logo_bytes).decode('ascii')}"
        files = {
            name: hashlib.sha256((package_dir / name).read_bytes()).hexdigest()
            for name in ("plugin.toml", "plugin.wasm", "logo.png", "README.md")
        }
        for i18n_file in _iter_i18n_files(package_dir):
            files[f"i18n/{i18n_file.name}"] = hashlib.sha256(i18n_file.read_bytes()).hexdigest()
        entries.append({
            "id": manifest["id"],
            "version": manifest["version"],
            "name": manifest.get("name", manifest["id"]),
            "description": description,
            "name_i18n": name_i18n,
            "description_i18n": description_i18n,
            "kind": manifest.get("kind", "source"),
            "builtin": bool(manifest.get("builtin", False)),
            "logo_data_url": logo_data_url,
            "files": files,
        })
    path = output_root / "catalog.json"
    temporary = output_root / ".catalog.json.tmp"
    temporary.write_text(json.dumps({"schema_version": 1, "plugins": entries},
                                   ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
    temporary.replace(path)
    return path


def _find_wasm_opt() -> Path | None:
    which = shutil.which("wasm-opt")
    if which:
        return Path(which)
    binaryen_root = ROOT / ".tools" / "binaryen"
    for candidate in (
        binaryen_root / "bin" / "wasm-opt.exe",
        binaryen_root / "bin" / "wasm-opt",
    ):
        if candidate.is_file():
            return candidate
    return None


def _optimize_wasm(source: Path, destination: Path) -> bytes:
    raw = source.read_bytes()
    tool = _find_wasm_opt() if raw.startswith(b"\x00asm") else None
    if tool is None:
        destination.write_bytes(raw)
        return raw
    subprocess.run(
        [
            str(tool),
            "-Oz",
            "--strip-debug",
            "--strip-producers",
            "--enable-bulk-memory",
            "--enable-sign-ext",
            "--enable-mutable-globals",
            "--enable-nontrapping-float-to-int",
            str(source),
            "-o",
            str(destination),
        ],
        check=True,
    )
    optimized = destination.read_bytes()
    if len(optimized) >= len(raw):
        destination.write_bytes(raw)
        return raw
    return optimized


def _plugin_feature_signature(
    cargo: dict,
) -> tuple[tuple[str, bool, tuple[str, ...]], ...]:
    """Group only plugins with identical dependency and feature sets so Cargo
    batching never unifies extra direct or transitive features."""
    entries: list[tuple[str, bool, tuple[str, ...]]] = []
    dependencies = cargo.get("dependencies", {})
    if isinstance(dependencies, dict):
        for dep_name, spec in dependencies.items():
            if isinstance(spec, dict):
                default_features = bool(spec.get("default-features", True))
                raw_features = spec.get("features", ())
                features = (
                    tuple(sorted(str(f) for f in raw_features))
                    if isinstance(raw_features, (list, tuple))
                    else ()
                )
            else:
                default_features = True
                features = ()
            entries.append((str(dep_name), default_features, features))
    return tuple(sorted(entries))


def partition_plugin_batches(directories: list[Path]) -> list[list[str]]:
    """Group plugins with matching feature sets into separate Cargo batches."""
    groups: dict[tuple[tuple[str, bool, tuple[str, ...]], ...], list[str]] = {}
    for directory in directories:
        cargo = load(directory / "Cargo.toml")
        signature = _plugin_feature_signature(cargo)
        groups.setdefault(signature, []).append(cargo["package"]["name"])
    return list(groups.values())


def build_plugins(crates: list[str], cargo_env: dict[str, str], *, fast: bool = False) -> None:
    """Compile all selected Wasm plugins in a single Cargo invocation."""
    if not crates:
        return
    profile = "wasm-release-fast" if fast else "wasm-release"
    command = [
        "cargo",
        "build",
        "--locked",
        "--profile",
        profile,
        "--target",
        TARGET,
    ]
    for crate_name in crates:
        command.extend(["-p", crate_name])
    subprocess.run(command, cwd=ROOT, check=True, env=cargo_env)


def package_plugin(
    directory: Path,
    output_root: Path,
    cargo_env: dict[str, str],
    *,
    build: bool,
    fast: bool = False,
) -> Path:
    cargo = load(directory / "Cargo.toml")
    manifest = load(directory / "plugin.toml")
    crate_name = cargo["package"]["name"]
    plugin_id = manifest["id"]
    if not isinstance(plugin_id, str) or not PLUGIN_ID.fullmatch(plugin_id):
        raise SystemExit(f"{directory.name}: invalid plugin id")
    destination = output_root / plugin_id
    if destination.is_symlink():
        raise SystemExit(f"refusing to replace a symlink: {destination}")
    backup = output_root / f".{plugin_id}.previous"
    if backup.exists() or backup.is_symlink():
        raise SystemExit(f"recover the interrupted package before retrying: {backup}")
    profile = "wasm-release-fast" if fast else "wasm-release"
    if build:
        subprocess.run(
            [
                "cargo",
                "build",
                "--profile",
                profile,
                "--target",
                TARGET,
                "-p",
                crate_name,
            ],
            cwd=ROOT,
            check=True,
            env=cargo_env,
        )
    wasm_name = f"{crate_name.replace('-', '_')}.wasm"
    artifact = ROOT / "target" / TARGET / profile / wasm_name
    if not build and not artifact.is_file():
        artifact = ROOT / "target" / TARGET / "release" / wasm_name
    if not artifact.is_file():
        raise SystemExit(f"missing Wasm artifact: {artifact}")

    logo_relative = Path(manifest["logo"])
    if logo_relative.is_absolute() or ".." in logo_relative.parts:
        raise SystemExit(f"{directory.name}: logo must stay inside its package")
    logo_source = directory / logo_relative
    if not logo_source.is_file():
        raise SystemExit(f"{directory.name}: missing logo {logo_relative}")
    logo_checksum = hashlib.sha256(logo_source.read_bytes()).hexdigest()
    metadata = (directory / "plugin.toml").read_text(encoding="utf-8")
    lines = [
        line
        for line in metadata.splitlines()
        if not line.startswith(("module_sha256 =", "logo_sha256 ="))
    ]
    module_index = next(
        (index for index, line in enumerate(lines) if line.startswith("module =")), None
    )
    if module_index is None:
        raise SystemExit(f"{directory.name}: plugin.toml does not declare module")
    logo_index = next(
        (index for index, line in enumerate(lines) if line.startswith("logo =")), None
    )
    if logo_index is None:
        raise SystemExit(f"{directory.name}: plugin.toml does not declare logo")
    output_root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".package-", dir=output_root) as temporary:
        staging = Path(temporary) / "package"
        staging.mkdir()
        target_wasm = staging / "plugin.wasm"
        if fast:
            shutil.copyfile(artifact, target_wasm)
            wasm_bytes = target_wasm.read_bytes()
        else:
            wasm_bytes = _optimize_wasm(artifact, target_wasm)
        module_checksum = hashlib.sha256(wasm_bytes).hexdigest()
        # Insert checksums after optimization so module_sha256 matches the final binary.
        lines.insert(module_index + 1, f'module_sha256 = "{module_checksum}"')
        adjusted_logo_index = logo_index + (1 if logo_index > module_index else 0)
        lines.insert(adjusted_logo_index + 1, f'logo_sha256 = "{logo_checksum}"')
        logo = staging / logo_relative
        logo.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(logo_source, logo)
        (staging / "plugin.toml").write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
        shutil.copyfile(directory / "README.md", staging / "README.md")
        i18n_files = _iter_i18n_files(directory)
        if i18n_files:
            staged_i18n = staging / "i18n"
            staged_i18n.mkdir()
            for i18n_file in i18n_files:
                shutil.copyfile(i18n_file, staged_i18n / i18n_file.name)
        if destination.exists():
            destination.rename(backup)
        try:
            staging.rename(destination)
        except OSError:
            if backup.exists():
                backup.rename(destination)
            raise
        if backup.exists():
            shutil.rmtree(backup)
    return destination


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "plugins",
        nargs="*",
        help="plugin directory names; omit to package every source",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=ROOT / "dist" / "plugins",
        help="package output directory (default: dist/plugins)",
    )
    parser.add_argument(
        "--target-sysroot",
        type=Path,
        help="optional wasm32 sysroot path; useful for a temporary distro target package",
    )
    parser.add_argument(
        "--skip-build",
        action="store_true",
        help="reuse existing target/wasm32-unknown-unknown/release artifacts",
    )
    parser.add_argument(
        "--fast",
        action="store_true",
        help="use incremental wasm-release-fast profile without wasm-opt for rapid iteration",
    )
    args = parser.parse_args()
    names = args.plugins or [
        path.name
        for path in sorted(PLUGINS.iterdir())
        if not path.name.startswith("_") and (path / "Cargo.toml").is_file()
    ]
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    cargo_env = os.environ.copy()
    if args.target_sysroot:
        key = "CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_RUSTFLAGS"
        existing = cargo_env.get(key, "").strip()
        flag = f"--sysroot={args.target_sysroot.resolve()}"
        cargo_env[key] = f"{existing} {flag}".strip()
    bundled_root = ROOT / "apps/wallpaper-flutter/assets/bundled-plugins"
    bundled_root.mkdir(parents=True, exist_ok=True)
    directories = [plugin_directory(name) for name in names]
    if not args.skip_build:
        for batch in partition_plugin_batches(directories):
            build_plugins(batch, cargo_env, fast=args.fast)

    def _package_one(directory: Path) -> Path:
        return package_plugin(directory, output, cargo_env, build=False, fast=args.fast)

    max_workers = max(1, min(len(directories), os.cpu_count() or 4))
    if max_workers > 1:
        with ThreadPoolExecutor(max_workers=max_workers) as pool:
            destinations = list(pool.map(_package_one, directories))
    else:
        destinations = [_package_one(directory) for directory in directories]

    bundled_ids: set[str] = set()
    for name, directory, destination in zip(names, directories, destinations):
        plugin_manifest = load(directory / "plugin.toml")
        if name not in DEV_ONLY_PLUGINS:
            plugin_id = plugin_manifest["id"]
            bundled_ids.add(plugin_id)
            bundled = bundled_root / plugin_id
            bundled.mkdir(parents=True, exist_ok=True)
            for filename in ("plugin.toml", "plugin.wasm", "logo.png", "README.md"):
                shutil.copyfile(destination / filename, bundled / filename)
            bundled_i18n = bundled / "i18n"
            if bundled_i18n.exists():
                shutil.rmtree(bundled_i18n)
            i18n_files = _iter_i18n_files(destination)
            if i18n_files:
                bundled_i18n.mkdir(parents=True, exist_ok=True)
                for i18n_file in i18n_files:
                    shutil.copyfile(i18n_file, bundled_i18n / i18n_file.name)
        print(f"Packaged {name}: {destination}")
    if not args.plugins:
        for existing in list(bundled_root.iterdir()):
            if existing.is_dir() and existing.name not in bundled_ids:
                shutil.rmtree(existing)
    write_catalog(output)
    write_catalog(bundled_root)


if __name__ == "__main__":
    main()
