#!/usr/bin/env python3
"""Validate source plugin metadata and the repository template contract."""

from __future__ import annotations

import json
import re
from pathlib import Path
from plugin_common import PLUGINS, ROOT, load


STATUS = {"stable", "experimental", "compatibility", "deprecated"}
MANIFEST_LOCALES = ("en", "zh")
REQUIRED_I18N_LOCALES = (
    "en",
    "zh",
    "zh-Hant",
    "ja",
    "ko",
    "de",
    "fr",
    "es",
    "pt",
    "it",
    "ru",
    "ar",
)
MAX_I18N_BYTES = 64 * 1024


def validate_i18n_dir(directory: Path) -> None:
    i18n_dir = directory / "i18n"
    if not i18n_dir.is_dir():
        raise SystemExit(f"{directory.name}: i18n/ directory with locale JSON files is required")
    loaded: dict[str, dict] = {}
    for locale in REQUIRED_I18N_LOCALES:
        path = i18n_dir / f"{locale}.json"
        if not path.is_file():
            raise SystemExit(f"{directory.name}: missing required i18n/{locale}.json")
        if path.stat().st_size > MAX_I18N_BYTES:
            raise SystemExit(f"{directory.name}: i18n/{locale}.json exceeds {MAX_I18N_BYTES} bytes")
        try:
            payload = json.loads(path.read_text(encoding="utf-8"))
        except Exception as error:
            raise SystemExit(f"{directory.name}: invalid JSON in i18n/{locale}.json: {error}")
        if not isinstance(payload, dict):
            raise SystemExit(f"{directory.name}: i18n/{locale}.json must be a JSON object")
        for key in ("name", "description"):
            value = payload.get(key)
            if not isinstance(value, str) or not value.strip():
                raise SystemExit(f"{directory.name}: i18n/{locale}.json must define non-empty '{key}'")
        fields = payload.get("fields", {})
        if not isinstance(fields, dict):
            raise SystemExit(f"{directory.name}: i18n/{locale}.json 'fields' must be an object")
        for field_key, field_val in fields.items():
            if not isinstance(field_key, str) or not isinstance(field_val, dict):
                raise SystemExit(f"{directory.name}: i18n/{locale}.json has invalid field entry '{field_key}'")
            for subkey in ("label", "description"):
                if subkey in field_val and not isinstance(field_val[subkey], str):
                    raise SystemExit(f"{directory.name}: i18n/{locale}.json field '{field_key}.{subkey}' must be a string")
            if "options" in field_val:
                options = field_val["options"]
                if not isinstance(options, dict) or not all(
                    isinstance(k, str) and isinstance(v, str) for k, v in options.items()
                ):
                    raise SystemExit(f"{directory.name}: i18n/{locale}.json field '{field_key}.options' must map strings to strings")
        strings = payload.get("strings", {})
        if not isinstance(strings, dict) or not all(
            isinstance(k, str) and isinstance(v, str) for k, v in strings.items()
        ):
            raise SystemExit(f"{directory.name}: i18n/{locale}.json 'strings' must map strings to strings")
        loaded[locale] = payload

    en_fields = loaded["en"].get("fields", {})
    for field_key, en_field in en_fields.items():
        en_options = en_field.get("options")
        if not isinstance(en_options, dict) or not en_options:
            continue
        expected_keys = set(en_options.keys())
        for locale in REQUIRED_I18N_LOCALES:
            if locale == "en":
                continue
            loc_field = loaded[locale].get("fields", {}).get(field_key)
            loc_options = loc_field.get("options") if isinstance(loc_field, dict) else None
            if not isinstance(loc_options, dict):
                raise SystemExit(
                    f"{directory.name}: i18n/{locale}.json field '{field_key}' is missing 'options' matching en.json"
                )
            missing = sorted(expected_keys - set(loc_options.keys()))
            if missing:
                raise SystemExit(
                    f"{directory.name}: i18n/{locale}.json field '{field_key}.options' is missing keys {missing}"
                )
            empty = sorted(k for k in expected_keys if not loc_options[k].strip())
            if empty:
                raise SystemExit(
                    f"{directory.name}: i18n/{locale}.json field '{field_key}.options' has empty values for {empty}"
                )


def validate_catalog(catalog_path: Path) -> None:
    if not catalog_path.is_file():
        return
    data = json.loads(catalog_path.read_text(encoding="utf-8"))
    if data.get("schema_version") != 1 or not isinstance(data.get("plugins"), list):
        raise SystemExit(f"{catalog_path.relative_to(ROOT)}: invalid catalog schema")
    for entry in data["plugins"]:
        plugin_id = entry.get("id", "<unknown>")
        name_i18n = entry.get("name_i18n")
        desc_i18n = entry.get("description_i18n")
        logo_url = entry.get("logo_data_url")
        files = entry.get("files")
        if not isinstance(name_i18n, dict) or not all(
            isinstance(name_i18n.get(loc), str) and name_i18n[loc].strip()
            for loc in REQUIRED_I18N_LOCALES
        ):
            raise SystemExit(
                f"{catalog_path.relative_to(ROOT)}: {plugin_id} must preserve all 12 locales in name_i18n"
            )
        if not isinstance(desc_i18n, dict) or not all(
            isinstance(desc_i18n.get(loc), str) and desc_i18n[loc].strip()
            for loc in REQUIRED_I18N_LOCALES
        ):
            raise SystemExit(
                f"{catalog_path.relative_to(ROOT)}: {plugin_id} must preserve all 12 locales in description_i18n"
            )
        if not isinstance(logo_url, str) or not logo_url.startswith("data:image/png;base64,"):
            raise SystemExit(
                f"{catalog_path.relative_to(ROOT)}: {plugin_id} must include PNG logo_data_url"
            )
        if not isinstance(files, dict) or not all(
            isinstance(files.get(f"i18n/{loc}.json"), str)
            for loc in REQUIRED_I18N_LOCALES
        ):
            raise SystemExit(
                f"{catalog_path.relative_to(ROOT)}: {plugin_id} must include i18n/<lang>.json checksums for all 12 locales"
            )


def main() -> None:
    sdk = (ROOT / "crates/wallpaper-plugin-sdk/src/lib.rs").read_text(encoding="utf-8")
    match = re.search(r'PLUGIN_API_VERSION: &str = "([^"]+)"', sdk)
    if not match:
        raise SystemExit("cannot read PLUGIN_API_VERSION")
    api_version = match.group(1)
    ids: set[str] = set()
    crates: set[str] = set()
    checked = 0

    for directory in sorted(PLUGINS.iterdir()):
        if directory.name.startswith("_") or not (directory / "Cargo.toml").exists():
            continue
        cargo = load(directory / "Cargo.toml")
        metadata_path = directory / "plugin.toml"
        source_path = directory / "src/lib.rs"
        readme_path = directory / "README.md"
        logo_path = directory / "logo.png"
        fixtures_path = directory / "tests/fixtures"
        if (
            not metadata_path.exists()
            or not source_path.exists()
            or not readme_path.exists()
            or not logo_path.exists()
        ):
            raise SystemExit(
                f"{directory.name}: Cargo.toml, plugin.toml, README.md, logo.png and src/lib.rs are required"
            )
        if not fixtures_path.is_dir() or not any(fixtures_path.iterdir()):
            raise SystemExit(f"{directory.name}: tests/fixtures must contain an offline fixture")
        metadata = load(metadata_path)
        package = cargo["package"]
        expected_crate = f"wallpaper-plugin-{directory.name}"
        if package["name"] != expected_crate:
            raise SystemExit(f"{directory.name}: crate must be {expected_crate}")
        if package["version"] != metadata.get("version"):
            raise SystemExit(f"{directory.name}: Cargo and plugin versions differ")
        kind = metadata.get("kind", "source")
        expected_api = (metadata["api_version"] if metadata.get("api_version") in ("1.8.0", "1.9.0", "1.10.0", "1.11.0", "1.12.0", "1.13.0") else "1.7.0" if kind == "text_processor" else "1.5.0" if kind == "content_policy" else
                        "1.6.0" if metadata.get("api_version") == "1.6.0" and kind == "image_processor" else api_version)
        if metadata.get("api_version") != expected_api:
            raise SystemExit(f"{directory.name}: api_version must be {api_version}")
        if metadata.get("status") not in STATUS:
            raise SystemExit(f"{directory.name}: invalid status")
        if "schema_version" in metadata or metadata.get("config_schema_version", 0) < 1:
            raise SystemExit(f"{directory.name}: invalid metadata/schema version")
        plugin_id = metadata.get("id", "")
        kind = metadata.get("kind", "source")
        if kind not in ("source", "image_processor", "content_policy", "text_processor", "utility", "widget"):
            raise SystemExit(f"{directory.name}: invalid plugin kind")
        namespace = {"image_processor": "processor", "text_processor": "processor", "content_policy": "policy", "utility": "utility", "widget": "widget"}.get(kind, "source")
        expected_id = f"org.wallpaper.{namespace}.{directory.name}"
        if plugin_id != expected_id or plugin_id in ids:
            raise SystemExit(f"{directory.name}: invalid or duplicate plugin id")
        if package["name"] in crates:
            raise SystemExit(f"{directory.name}: duplicate crate name")
        compliance = metadata.get("compliance", {})
        if not all(compliance.get(key) for key in ("access", "attribution", "cache")):
            raise SystemExit(f"{directory.name}: incomplete compliance metadata")
        description = metadata.get("description")
        if not isinstance(description, str) or not description.strip():
            raise SystemExit(f"{directory.name}: plugin.toml must define non-empty description")
        if "builtin" in metadata and not isinstance(metadata["builtin"], bool):
            raise SystemExit(f"{directory.name}: builtin must be a boolean")
        i18n = metadata.get("i18n")
        if not isinstance(i18n, dict):
            raise SystemExit(f"{directory.name}: plugin.toml must define [i18n.en] and [i18n.zh]")
        for locale in MANIFEST_LOCALES:
            localized = i18n.get(locale)
            if not isinstance(localized, dict):
                raise SystemExit(f"{directory.name}: plugin.toml missing [i18n.{locale}]")
            for field in ("name", "description"):
                value = localized.get(field)
                if not isinstance(value, str) or not value.strip():
                    raise SystemExit(
                        f"{directory.name}: [i18n.{locale}].{field} must be a non-empty string"
                    )
        validate_i18n_dir(directory)
        serialized = metadata_path.read_text(encoding="utf-8")
        if "example.com" in serialized or "TODO" in serialized:
            raise SystemExit(f"{directory.name}: placeholder metadata is not allowed")
        source = source_path.read_text(encoding="utf-8")
        if "fn config_ui_schema" not in source:
            raise SystemExit(f"{directory.name}: card configuration layout is required")
        if "ConfigSchema::default()" not in source and "CardConfigItem" not in source and "fn ui(" not in source:
            raise SystemExit(f"{directory.name}: non-empty schema must declare a card or native UI")
        if metadata.get("module") != "plugin.wasm":
            raise SystemExit(f"{directory.name}: module must be plugin.wasm")
        if metadata.get("logo") != "logo.png":
            raise SystemExit(f"{directory.name}: logo must be logo.png")
        logo = logo_path.read_bytes()
        if (
            len(logo) < 24
            or not logo.startswith(b"\x89PNG\r\n\x1a\n")
            or logo[12:16] != b"IHDR"
            or int.from_bytes(logo[16:20], "big") != 64
            or int.from_bytes(logo[20:24], "big") != 64
            or len(logo) > 256 * 1024
        ):
            raise SystemExit(f"{directory.name}: logo.png must be a compact PNG image")
        if "cdylib" not in cargo.get("lib", {}).get("crate-type", []):
            raise SystemExit(f"{directory.name}: crate-type must include cdylib")
        if "export_source_plugin!" not in source:
            raise SystemExit(f"{directory.name}: portable Wasm ABI export is required")
        ids.add(plugin_id)
        crates.add(package["name"])
        checked += 1

    if checked == 0:
        raise SystemExit("no source plugins found")
    validate_catalog(ROOT / "apps/wallpaper-flutter/assets/bundled-plugins/catalog.json")
    validate_catalog(ROOT / "dist/plugins/catalog.json")
    print(f"Validated {checked} plugins against API {api_version}")


if __name__ == "__main__":
    main()
