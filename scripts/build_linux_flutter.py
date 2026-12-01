#!/usr/bin/env python3
"""Build Still's pinned Release GTK/engine dependency in an isolated checkout."""

import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
DEPENDENCY = ROOT / "dependencies/flutter-linux"


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def run(*args, **kwargs):
    subprocess.run([str(arg) for arg in args], check=True, **kwargs)


def text(*args, **kwargs):
    return subprocess.check_output([str(arg) for arg in args], text=True, **kwargs).strip()


def checkout(url, revision, destination, reference=None):
    if not destination.exists():
        run("git", "clone", "--no-checkout", "--depth", "1", url, destination)
    if reference and not (destination / ".git").exists():
        raise SystemExit(f"Not a source checkout: {destination}")
    actual = text("git", "-C", destination, "rev-parse", "HEAD")
    if actual != revision:
        run("git", "-C", destination, "fetch", "--depth", "1", "origin", revision)
        run("git", "-C", destination, "checkout", "--detach", "FETCH_HEAD")


def verify_native_library(library):
    needed = text("readelf", "-d", library)
    flutter_dependencies = [name for name in re.findall(r"\(NEEDED\).*?\[(.*?)\]", needed)
                            if "flutter" in name.lower()]
    if flutter_dependencies:
        raise SystemExit(f"Unexpected second Flutter library: {flutter_dependencies}")
    exports = text("nm", "-D", "--defined-only", library)
    for symbol in ("fl_engine_shutdown", "fl_engine_runs_aot_compiled_dart_code"):
        if not re.search(rf"\b{symbol}$", exports, re.MULTILINE):
            raise SystemExit(f"The dependency lacks its public {symbol} API")
    engine_library = ctypes.CDLL(str(library))
    engine_library.fl_engine_runs_aot_compiled_dart_code.restype = ctypes.c_int
    if not engine_library.fl_engine_runs_aot_compiled_dart_code():
        raise SystemExit("The dependency is JIT; Release AOT support is required")


def verify_overlay(directory):
    """Validate a complete local overlay without preparing sources or building."""
    try:
        overlay = directory.resolve(strict=True)
        lock = json.loads((DEPENDENCY / "lock.json").read_text())
        patched = json.loads((DEPENDENCY / "patched-files.json").read_text())
        report = json.loads((overlay / "verification.json").read_text())
        if report.get("schema_version") != 1 or report.get("lock") != lock:
            raise ValueError("the report does not match the pinned dependency/runtime")
        if report.get("source_patch_sha256") != digest(DEPENDENCY / "lifecycle.patch"):
            raise ValueError("the source patch does not match")
        if report.get("patched_sources") != patched or report.get("aot_runtime") is not True:
            raise ValueError("the patched source/runtime declaration does not match")
        gn = report.get("gn_args", "")
        for key, value in {"flutter_runtime_mode": '"release"',
                           "dart_runtime_mode": '"release"',
                           "host_os": '"linux"', "target_os": '"linux"',
                           "host_cpu": '"x64"', "target_cpu": '"x64"',
                           "engine_version": json.dumps(lock["framework_revision"]),
                           "content_hash": json.dumps(lock["engine_content_hash"])}.items():
            if not re.search(rf"^{key}\s*=\s*{re.escape(value)}\s*$", gn, re.MULTILINE):
                raise ValueError(f"GN {key} does not match the locked build")
        artifacts = report.get("artifacts")
        if not isinstance(artifacts, dict) or not artifacts:
            raise ValueError("artifact hashes are missing")
        required = {"lib/libflutter_linux_gtk.so", "flutter_linux/fl_engine.h",
                    "LICENSE.flutter", "LICENSE.engine"}
        if not required.issubset(artifacts):
            raise ValueError("required engine, public headers or license notices are missing")
        actual_paths = set()
        for path in overlay.rglob("*"):
            if path.is_symlink():
                raise ValueError(f"artifact symlinks are not allowed: {path}")
            if path.is_file() and path != overlay / "verification.json":
                actual_paths.add(path.relative_to(overlay).as_posix())
        if actual_paths != set(artifacts):
            raise ValueError("the overlay has missing or unlisted artifacts")
        for relative, expected in artifacts.items():
            relative_path = Path(relative)
            if relative_path.is_absolute() or ".." in relative_path.parts or "\\" in relative:
                raise ValueError(f"unsafe artifact path: {relative}")
            path = (overlay / relative_path).resolve(strict=True)
            if overlay not in path.parents:
                raise ValueError(f"artifact escapes the overlay: {relative}")
            if (path.stat().st_size != expected["bytes"] or
                    digest(path) != expected["sha256"]):
                raise ValueError(f"artifact hash/size mismatch: {relative}")
        header = overlay / "flutter_linux/fl_engine.h"
        header_source = "engine/src/flutter/shell/platform/linux/public/flutter_linux/fl_engine.h"
        if digest(header) != patched[header_source]:
            raise ValueError("the public engine header does not match the patched source")
        library = overlay / "lib/libflutter_linux_gtk.so"
        verify_native_library(library)
        return {"overlay": str(overlay), "aot_runtime": True,
                "files": len(artifacts), "library_sha256": digest(library)}
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Invalid Flutter Linux overlay: {error}") from error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", type=Path, help="Read-only input Flutter SDK")
    parser.add_argument("--output", type=Path, help="Separate dependency checkout/output")
    parser.add_argument("--verify-overlay", type=Path,
                        help="Only validate a built local overlay; never download or compile")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--prepare-only", action="store_true", help="Synchronize sources without compiling")
    args = parser.parse_args()
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        raise SystemExit("This lock currently supports Linux x86_64 Release")
    if args.verify_overlay:
        if args.sdk or args.output or args.prepare_only:
            parser.error("--verify-overlay cannot be combined with build arguments")
        print(json.dumps(verify_overlay(args.verify_overlay)))
        return
    if not args.sdk or not args.output:
        parser.error("--sdk and --output are required for a build")
    sdk = args.sdk.resolve(strict=True)
    output = args.output.resolve()
    if output == sdk or sdk in output.parents or output in sdk.parents:
        raise SystemExit("Output must be separate from the input SDK")
    if args.jobs < 1:
        raise SystemExit("--jobs must be positive")
    output.mkdir(parents=True, exist_ok=True)
    lock = json.loads((DEPENDENCY / "lock.json").read_text())
    version = json.loads((sdk / "bin/cache/flutter.version.json").read_text())
    for sdk_key, lock_key in (("frameworkRevision", "framework_revision"),
                              ("engineRevision", "engine_revision"),
                              ("engineContentHash", "engine_content_hash")):
        if version[sdk_key] != lock[lock_key]:
            raise SystemExit(f"Input SDK {sdk_key} does not match the dependency lock")

    # Clone locally where possible, so the original SDK is never modified and
    # a first build does not download the same framework objects twice.
    source = output / "flutter"
    if not source.exists():
        run("git", "clone", "--shared", sdk, source)
        run("git", "-C", source, "remote", "set-url", "origin", "https://github.com/flutter/flutter.git")
    checkout("https://github.com/flutter/flutter.git", lock["framework_revision"], source)
    depot = output / "depot_tools"
    checkout("https://chromium.googlesource.com/chromium/tools/depot_tools.git",
             lock["depot_tools_revision"], depot)
    environment = os.environ.copy()
    environment["PATH"] = str(depot) + os.pathsep + environment["PATH"]
    environment["DEPOT_TOOLS_UPDATE"] = "0"
    # Keep bootstrap interpreters/packages with this checkout. An interrupted
    # container must not leave a half-extracted shared vpython installation for
    # another build to consume.
    environment["VPYTHON_VIRTUALENV_ROOT"] = str(output / "vpython")
    environment["CIPD_CACHE_DIR"] = str(output / "cipd-cache")
    solution = {"name": ".", "url": "https://github.com/flutter/flutter.git", "managed": False,
                "deps_file": "DEPS", "custom_deps": {}, "custom_vars": {
                    "download_android_deps": False, "download_fuchsia_deps": False,
                    "download_windows_deps": False, "download_esbuild": False,
                    "setup_githooks": False}}
    (source / ".gclient").write_text("solutions = " + repr([solution]) + "\n")
    started = time.monotonic()
    run(depot / "gclient", "sync", "--no-history", "--nohooks", "-j", args.jobs,
        cwd=source, env=environment)
    run(depot / "gclient", "runhooks", cwd=source, env=environment)

    patch = DEPENDENCY / "lifecycle.patch"
    already_applied = subprocess.run(["git", "apply", "--reverse", "--check", str(patch)],
                                     cwd=source, capture_output=True).returncode == 0
    if not already_applied:
        inputs = json.loads((DEPENDENCY / "source-files.json").read_text())
        for relative, expected in inputs.items():
            actual = hashlib.sha256((source / relative).read_text().encode()).hexdigest()
            if actual != expected:
                raise SystemExit(f"Pinned source differs: {relative}")
        run("git", "apply", "--check", patch, cwd=source)
        run("git", "apply", patch, cwd=source)
    patched_inputs = json.loads((DEPENDENCY / "patched-files.json").read_text())
    for relative, expected in patched_inputs.items():
        if digest(source / relative) != expected:
            raise SystemExit(f"Patched source differs: {relative}")
    if args.prepare_only:
        print(source)
        return
    engine = source / "engine/src"
    run(engine / "flutter/tools/gn", *lock["gn_arguments"], cwd=engine, env=environment)
    build = engine / "out/host_release"
    run("ninja", "-C", build, "-j", args.jobs, *lock["ninja_targets"], env=environment)

    bundle = output / "overlay"
    (bundle / "lib").mkdir(parents=True, exist_ok=True)
    library = bundle / "lib/libflutter_linux_gtk.so"
    shutil.copyfile(build / "libflutter_linux_gtk.so", library)
    # Symbols are build evidence, separate from the distributable overlay.
    symbols = output / "symbols/libflutter_linux_gtk.so.debug"
    symbols.parent.mkdir(parents=True, exist_ok=True)
    run("objcopy", "--only-keep-debug", library, symbols)
    run("strip", "--strip-unneeded", library)
    run("objcopy", f"--add-gnu-debuglink={symbols}", library)
    shutil.copytree(build / "flutter_linux", bundle / "flutter_linux", dirs_exist_ok=True)
    shutil.copyfile(source / "LICENSE", bundle / "LICENSE.flutter")
    shutil.copyfile(source / "engine/src/flutter/sky/packages/sky_engine/LICENSE",
                    bundle / "LICENSE.engine")
    verify_native_library(library)
    report = {"schema_version": 1, "lock": lock, "seconds": time.monotonic() - started,
              "source_patch_sha256": digest(patch),
              "patched_sources": patched_inputs, "aot_runtime": True,
              "symbols": {"path": str(symbols), "sha256": digest(symbols)},
              "artifacts": {
                  str(path.relative_to(bundle)): {"sha256": digest(path), "bytes": path.stat().st_size}
                  for path in bundle.rglob("*") if path.is_file() and path != bundle / "verification.json"},
              "gn_args": (build / "args.gn").read_text(),
              "dependency_revisions": text(depot / "gclient", "revinfo", "-a", cwd=source, env=environment)}
    (bundle / "verification.json").write_text(json.dumps(report, indent=2) + "\n")
    verify_overlay(bundle)
    print(bundle)


if __name__ == "__main__":
    main()
