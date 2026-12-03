"""Shared manifest loading and plugin path validation."""

from __future__ import annotations

from pathlib import Path
import json
import re

ROOT = Path(__file__).resolve().parents[1]
PLUGINS = ROOT / "plugins"
PLUGIN_NAME = re.compile(r"[a-z][a-z0-9]*(?:-[a-z0-9]+)*")
PLUGIN_ID = re.compile(r"org\.wallpaper\.(?:source|processor|policy|utility|widget)\.[a-z][a-z0-9]*(?:-[a-z0-9]+)*")


def load(path: Path) -> dict:
    import tomllib

    with path.open("rb") as handle:
        return tomllib.load(handle)


def plugin_directory(name: str) -> Path:
    if not PLUGIN_NAME.fullmatch(name):
        raise SystemExit(f"invalid plugin name: {name}")
    directory = PLUGINS / name
    if directory.is_symlink() or not (directory / "Cargo.toml").is_file():
        raise SystemExit(f"unknown plugin: {name}")
    return directory


def verify_bundled_plugins(bundled_dir: Path, *, expected_dir: Path | None = None) -> set[str]:
    """Validate bundled Flutter-asset plugins and ensure none are missing or stale."""
    catalog_path = bundled_dir / "catalog.json"
    if not catalog_path.is_file():
        raise SystemExit(f"Missing bundled plugin catalog: {catalog_path}")
    data = json.loads(catalog_path.read_text(encoding="utf-8"))
    plugins = data.get("plugins")
    if not isinstance(plugins, list) or not plugins:
        raise SystemExit(f"Bundled plugin catalog is empty or invalid: {catalog_path}")
    catalog_ids = {entry["id"] for entry in plugins if isinstance(entry, dict) and isinstance(entry.get("id"), str)}
    if len(catalog_ids) != len(plugins):
        raise SystemExit(f"Bundled plugin catalog has invalid or duplicate IDs: {catalog_path}")
    for pid in sorted(catalog_ids):
        if not (bundled_dir / pid / "plugin.toml").is_file():
            raise SystemExit(f"Incomplete bundled plugin manifest: {bundled_dir / pid}")
        if not (bundled_dir / pid / "plugin.wasm").is_file():
            raise SystemExit(f"Incomplete bundled plugin binary: {bundled_dir / pid}")
    wasm_ids = {path.parent.name for path in bundled_dir.glob("*/plugin.wasm")}
    if wasm_ids != catalog_ids:
        missing = sorted(catalog_ids - wasm_ids)
        extra = sorted(wasm_ids - catalog_ids)
        raise SystemExit(
            f"Bundled plugins mismatch against {catalog_path}: missing={missing}, extra={extra}"
        )
    if expected_dir is not None:
        expected_catalog = expected_dir / "catalog.json"
        if expected_catalog.is_file():
            expected_data = json.loads(expected_catalog.read_text(encoding="utf-8"))
            expected_ids = {
                entry["id"]
                for entry in expected_data.get("plugins", [])
                if isinstance(entry, dict) and isinstance(entry.get("id"), str)
            }
            if catalog_ids != expected_ids:
                missing = sorted(expected_ids - catalog_ids)
                extra = sorted(catalog_ids - expected_ids)
                raise SystemExit(
                    f"Bundled plugins in {bundled_dir} diverge from {expected_catalog}: "
                    f"missing={missing}, extra={extra}"
                )
    return catalog_ids


def verify_no_duplicate_plugins(bundled_dir: Path, packages_dir: Path) -> None:
    """Refuse packaging plugin-packages when any plugin module is already bundled in Flutter assets."""
    bundled_ids = {path.parent.name for path in bundled_dir.glob("*/plugin.wasm")} if bundled_dir.is_dir() else set()
    package_ids = {path.parent.name for path in packages_dir.glob("*/plugin.wasm")} if packages_dir.is_dir() else set()
    overlap = sorted(bundled_ids & package_ids)
    if overlap:
        raise SystemExit(
            f"Refusing duplicate plugin-packages alongside bundled-plugins ({len(overlap)} overlapping IDs: "
            f"{', '.join(overlap)}). Omit --plugins when plugins are bundled as Flutter assets."
        )
