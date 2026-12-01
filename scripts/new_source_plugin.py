#!/usr/bin/env python3
"""Create a source plugin from the repository template."""

from __future__ import annotations

import argparse
import re
import shutil
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = ROOT / "plugins" / "_template"


def normalize(value: str) -> str:
    name = re.sub(r"[^a-z0-9]+", "-", value.lower()).strip("-")
    if not name or len(name) > 64 or not name[0].isalpha():
        raise ValueError("plugin name must normalize to 1-64 characters and start with a letter")
    return name


def type_name(name: str) -> str:
    return "".join(part.capitalize() for part in name.split("-"))


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("name", help="plugin name, normalized to kebab-case")
    parser.add_argument("--display-name")
    parser.add_argument("--author", default="Wallpaper contributors")
    args = parser.parse_args()

    name = normalize(args.name)
    destination = ROOT / "plugins" / name
    if destination.exists():
        raise SystemExit(f"refusing to overwrite {destination}")

    replacements = {
        "{{plugin_name}}": name,
        "{{display_name}}": args.display_name or " ".join(p.capitalize() for p in name.split("-")),
        "{{type_name}}": type_name(name),
        "{{author}}": args.author,
    }
    for source in TEMPLATE.rglob("*.tmpl"):
        relative = source.relative_to(TEMPLATE)
        target = destination / relative.with_suffix("")
        target.parent.mkdir(parents=True, exist_ok=True)
        rendered = source.read_text(encoding="utf-8")
        for needle, replacement in replacements.items():
            rendered = rendered.replace(needle, replacement)
        target.write_text(rendered, encoding="utf-8")

    for source in TEMPLATE.rglob("*"):
        if source.is_file() and source.suffix != ".tmpl":
            target = destination / source.relative_to(TEMPLATE)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)

    (destination / "tests" / "fixtures").mkdir(parents=True)
    print(f"Created {destination.relative_to(ROOT)}")
    print("Next: implement parsing, replace example metadata, then run scripts/check_plugins.py")


if __name__ == "__main__":
    main()
