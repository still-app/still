#!/usr/bin/env python3
"""Run the same checks locally and in CI. Requires Python 3.11+."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
FLUTTER = ROOT / "apps/wallpaper-flutter"


def _resolve(command: list[str]) -> list[str]:
    executable = shutil.which(command[0])
    if not executable:
        raise SystemExit(f"Required tool is missing from PATH: {command[0]}")
    return [executable, *command[1:]]


def run(command: list[str], *, cwd: Path = ROOT, capture: bool = False) -> subprocess.CompletedProcess[str]:
    resolved = _resolve(command)
    print(f"+ {' '.join(command)}", flush=True)
    if capture:
        return subprocess.run(
            resolved,
            cwd=cwd,
            check=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
    return subprocess.run(resolved, cwd=cwd, check=True)


def _run_parallel(tasks: list[tuple[str, callable]], *, sequential: bool) -> None:
    if sequential or len(tasks) <= 1:
        for _, fn in tasks:
            fn()
        return
    with ThreadPoolExecutor(max_workers=len(tasks)) as pool:
        futures = [(name, pool.submit(fn)) for name, fn in tasks]
        for _, future in futures:
            future.result()


def check_docs(root: Path = ROOT) -> None:
    flutter = root / "apps/wallpaper-flutter"
    documents = [
        doc for doc in [
            root / "README.md",
            root / "README.zh-CN.md",
            root / "CONTRIBUTING.md",
            root / "SECURITY.md",
            root / "TRADEMARKS.md",
            root / "CHANGELOG.md",
            *(sorted((root / "docs").rglob("*.md")) if (root / "docs").exists() else []),
            *(sorted((root / "plugins").rglob("*.md")) if (root / "plugins").exists() else []),
            *(sorted((root / "dependencies").rglob("*.md")) if (root / "dependencies").exists() else []),
            *(sorted((root / "platform-drivers").rglob("*.md")) if (root / "platform-drivers").exists() else []),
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


def _pub_get_needed(flutter_dir: Path, *, force: bool = False) -> bool:
    if force or os.environ.get("CI"):
        return True
    package_config = flutter_dir / ".dart_tool/package_config.json"
    if not package_config.is_file():
        return True
    config_mtime = package_config.stat().st_mtime
    for input_name in ("pubspec.yaml", "pubspec.lock"):
        candidate = flutter_dir / input_name
        if candidate.is_file() and candidate.stat().st_mtime > config_mtime:
            return True
    return False


def _l10n_gen_needed(flutter_dir: Path, *, force: bool = False) -> bool:
    if force:
        return True
    l10n_dir = flutter_dir / "lib/l10n"
    main_output = l10n_dir / "app_localizations.dart"
    if not main_output.is_file():
        return True
    outputs = sorted(l10n_dir.glob("app_localizations*.dart"))
    if not outputs:
        return True
    oldest_output = min(path.stat().st_mtime for path in outputs)
    inputs = [flutter_dir / "l10n.yaml", *l10n_dir.glob("*.arb")]
    for candidate in inputs:
        if candidate.is_file() and candidate.stat().st_mtime > oldest_output:
            return True
    return False


def run_contracts(*, sequential: bool = False) -> None:
    def _capture_script(args: list[str]) -> None:
        result = run(args, capture=not sequential)
        if result.stdout:
            print(result.stdout, end="" if result.stdout.endswith("\n") else "\n", flush=True)

    tasks = [
        ("docs", check_docs),
        ("plugins", lambda: _capture_script([sys.executable, "scripts/check_plugins.py"])),
        ("drivers", lambda: _capture_script([sys.executable, "scripts/check_drivers.py"])),
        ("unittest", lambda: _capture_script([sys.executable, "-m", "unittest", "discover", "-s", "scripts/tests"])),
    ]
    try:
        _run_parallel(tasks, sequential=sequential)
    except subprocess.CalledProcessError as error:
        if error.stdout:
            print(error.stdout, file=sys.stderr, flush=True)
        raise


def run_rust_tests_parallel(*, sequential: bool = False) -> None:
    if sequential:
        run(["cargo", "test", "--locked", "--workspace"])
        return

    cmd = [
        "cargo",
        "test",
        "--locked",
        "--workspace",
        "--no-run",
        "--lib",
        "--tests",
        "--bins",
        "--message-format=json",
    ]
    resolved = _resolve(cmd)
    print(f"+ {' '.join(cmd)}", flush=True)
    build = subprocess.run(
        resolved,
        cwd=ROOT,
        check=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        stdout=subprocess.PIPE,
    )
    binaries: list[tuple[Path, Path]] = []
    seen: set[Path] = set()
    for line in build.stdout.splitlines():
        if not line.startswith("{"):
            continue
        try:
            message = json.loads(line)
        except json.JSONDecodeError:
            continue
        if message.get("reason") != "compiler-artifact":
            continue
        executable = message.get("executable")
        if not executable or not message.get("profile", {}).get("test"):
            continue
        exe_path = Path(executable)
        if exe_path in seen:
            continue
        seen.add(exe_path)
        manifest_path = message.get("manifest_path")
        cwd = Path(manifest_path).parent if manifest_path else ROOT
        binaries.append((exe_path, cwd))

    def _exec_binary(item: tuple[Path, Path]) -> tuple[Path, int, str]:
        exe_path, cwd = item
        completed = subprocess.run(
            [str(exe_path)],
            cwd=cwd,
            text=True,
            encoding="utf-8",
            errors="replace",
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        return exe_path, completed.returncode, completed.stdout

    max_workers = max(1, min(len(binaries), os.cpu_count() or 4))
    failures: list[tuple[Path, int, str]] = []
    if binaries:
        print(f"Running {len(binaries)} Rust test binaries across {max_workers} workers", flush=True)
        with ThreadPoolExecutor(max_workers=max_workers) as pool:
            for exe_path, returncode, output in pool.map(_exec_binary, binaries):
                if returncode != 0:
                    failures.append((exe_path, returncode, output))
                elif output:
                    summary = [ln for ln in output.splitlines() if ln.startswith("test result:")]
                    if summary:
                        print(f"[{exe_path.name}] {summary[-1]}", flush=True)
    if failures:
        for exe_path, _, output in failures:
            print(f"\n=== FAILED: {exe_path} ===\n{output}", file=sys.stderr, flush=True)
        raise subprocess.CalledProcessError(failures[0][1], [str(failures[0][0])])

    doc_crates = [
        tomllib.loads(manifest.read_text(encoding="utf-8"))["package"]["name"]
        for manifest in sorted((ROOT / "crates").glob("*/Cargo.toml"))
    ]
    if doc_crates:
        doc_cmd = ["cargo", "test", "--locked", "--doc"]
        for crate_name in doc_crates:
            doc_cmd.extend(["-p", crate_name])
        run(doc_cmd)


def run_rust(*, sequential: bool = False) -> None:
    def _fmt() -> None:
        run(["cargo", "fmt", "--all", "--", "--check"])

    _run_parallel(
        [
            ("cargo-fmt", _fmt),
            ("cargo-test", lambda: run_rust_tests_parallel(sequential=sequential)),
        ],
        sequential=sequential,
    )
    run(["cargo", "clippy", "--locked", "--workspace", "--all-targets", "--", "-D", "warnings"])


def run_flutter_prep(*, force_pub: bool = False, sequential: bool = False, build_bridge: bool = True) -> None:
    if _pub_get_needed(FLUTTER, force=force_pub):
        run(["flutter", "--no-version-check", "pub", "get", "--enforce-lockfile"], cwd=FLUTTER)
    else:
        print("Skipping flutter pub get (package_config.json is up to date)", flush=True)

    if _l10n_gen_needed(FLUTTER, force=force_pub):
        run(["flutter", "--no-version-check", "gen-l10n"], cwd=FLUTTER)
    else:
        print("Skipping flutter gen-l10n (localizations are up to date)", flush=True)

    tasks: list[tuple[str, callable]] = [
        ("dart-format", lambda: run(["dart", "format", "--output=none", "--set-exit-if-changed", "lib", "test"], cwd=FLUTTER)),
        ("dart-analyze", lambda: run(["dart", "analyze", "--fatal-infos"], cwd=FLUTTER)),
    ]
    if build_bridge:
        tasks.append(("cargo-bridge", lambda: run(["cargo", "build", "--locked", "-p", "wallpaper-flutter-bridge"])))
    _run_parallel(tasks, sequential=sequential)


def run_flutter_tests() -> None:
    jobs = str(max(4, min(os.cpu_count() or 4, 16)))
    run(
        [
            "flutter",
            "--no-version-check",
            "test",
            "--no-pub",
            "--no-dds",
            "-x",
            "manual",
            "-j",
            jobs,
        ],
        cwd=FLUTTER,
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("group", nargs="?", choices=["all", "contracts", "rust", "flutter"], default="all")
    parser.add_argument("--force-pub", action="store_true", help="Always run flutter pub get and flutter gen-l10n")
    parser.add_argument("--sequential", action="store_true", help="Disable parallel task orchestration")
    args = parser.parse_args()

    if args.group == "contracts":
        run_contracts(sequential=args.sequential)
    elif args.group == "rust":
        run_rust(sequential=args.sequential)
    elif args.group == "flutter":
        run_flutter_prep(force_pub=args.force_pub, sequential=args.sequential, build_bridge=True)
        run_flutter_tests()
    else:
        _run_parallel(
            [
                ("contracts", lambda: run_contracts(sequential=args.sequential)),
                ("flutter-prep", lambda: run_flutter_prep(force_pub=args.force_pub, sequential=args.sequential, build_bridge=False)),
                ("rust", lambda: run_rust(sequential=args.sequential)),
            ],
            sequential=args.sequential,
        )
        run(["cargo", "build", "--locked", "-p", "wallpaper-flutter-bridge"])
        run_flutter_tests()


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode) from error
