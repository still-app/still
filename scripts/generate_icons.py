#!/usr/bin/env python3
"""Compatibility entry point for Still's unified brand resource exporter."""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
subprocess.run(
    ["node", str(root / "scripts/prepare_brand.mjs"), *sys.argv[1:]],
    cwd=root,
    check=True,
)
