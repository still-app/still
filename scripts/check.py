#!/usr/bin/env python3
"""Run the same checks locally and in CI. Requires Python 3.11+."""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
FLUTTER = ROOT / "apps/wallpaper-flutter"


def run(command: list[str], *, cwd: Path = ROOT) -> None:
    executable = shutil.which(command[0])
    if not executable:
        raise SystemExit(f"Required tool is missing from PATH: {command[0]}")
    print(f"+ {' '.join(command)}", flush=True)
    subprocess.run([executable, *command[1:]], cwd=cwd, check=True)


def check_docs(root: Path = ROOT) -> None:
    flutter = root / "apps/wallpaper-flutter"
    documents = [
        doc for doc in [
            root / "README.md",
            *(sorted((root / "docs").rglob("*.md")) if (root / "docs").exists() else []),
            *(sorted((root / "plugins").rglob("*.md")) if (root / "plugins").exists() else []),
            flutter / "README.md",
        ]
        if doc.is_file()
    ]
    errors = []
    for document in documents:
        for target in re.findall(r"\[[^\]]*\]\(([^\s)]+)(?:\s+[^)]*)?\)", document.read_text(encoding="utf-8")):
            lower = target.lower()
            if target.startswith("#") or lower.startswith(("http://", "https://", "mailto:")):
                continue
            if re.match(r"^[a-zA-Z]:[/\\]", target) or target.startswith("\\\\") or lower.startswith("file:"):
                errors.append(f"{document.relative_to(root)}: forbidden local path link {target}")
                continue
            path = document.parent / unquote(target.split("#", 1)[0])
            if not path.exists():
                errors.append(f"{document.relative_to(root)}: missing link target {target}")
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"Validated links in {len(documents)} documents", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("group", nargs="?", choices=["all", "contracts", "rust", "flutter"], default="all")
    args = parser.parse_args()
    if args.group in ("all", "contracts"):
        check_docs()
        run([sys.executable, "scripts/check_plugins.py"])
        run([sys.executable, "scripts/check_drivers.py"])
        run([sys.executable, "-m", "unittest", "discover", "-s", "scripts/tests"])
    if args.group in ("all", "rust"):
        run(["cargo", "fmt", "--all", "--", "--check"])
        run(["cargo", "test", "--locked", "--workspace"])
        run(["cargo", "clippy", "--locked", "--workspace", "--all-targets", "--", "-D", "warnings"])
    if args.group in ("all", "flutter"):
        run(["flutter", "--no-version-check", "pub", "get", "--enforce-lockfile"], cwd=FLUTTER)
        run(["flutter", "--no-version-check", "gen-l10n"], cwd=FLUTTER)
        run(["dart", "format", "--output=none", "--set-exit-if-changed", "lib", "test"], cwd=FLUTTER)
        run(["flutter", "--no-version-check", "analyze", "--fatal-infos"], cwd=FLUTTER)
        run(["cargo", "build", "--locked", "-p", "wallpaper-flutter-bridge"])
        run(["flutter", "--no-version-check", "test"], cwd=FLUTTER)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode) from error
