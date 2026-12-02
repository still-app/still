#!/usr/bin/env python3
"""Prepare the pinned, isolated Flutter framework dependency without downloads."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess

DEPENDENCY = Path(__file__).resolve().parents[1] / "dependencies/flutter-framework"
STAMP = ".still-flutter-sdk.json"


def digest(path, normalized=False):
    if normalized:
        return hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest()
    result = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def git(root, *arguments, input_bytes=None):
    return subprocess.check_output(
        ["git", "-c", "core.longpaths=true", "-C", str(root), *arguments],
        input=input_bytes,
        stderr=subprocess.STDOUT,
        text=input_bytes is None,
        encoding="utf-8" if input_bytes is None else None,
    ).strip()


def extended(path):
    # Python's filesystem operations also need extended paths on Windows hosts
    # where the system-wide long-path policy has not been enabled.
    value = str(path)
    if os.name != "nt" or value.startswith("\\\\?\\"):
        return path
    return Path("\\\\?\\UNC\\" + value[2:] if value.startswith("\\\\")
                else "\\\\?\\" + value)


def shared_link(path):
    return path.is_symlink() or (os.name == "nt" and path.exists()
                                and bool(path.lstat().st_file_attributes & 0x400))


def cache_digest(sdk, independent=False):
    result = hashlib.sha256()
    entries = []
    files_to_hash = []
    # Flutter legitimately regenerates tool snapshots/stamps on first use.
    # Authenticate immutable Dart and platform artifacts, not generated tool state.
    for subtree in ("dart-sdk", "artifacts"):
        root = sdk / "bin/cache" / subtree
        require(root.is_dir(), f"Missing cached {subtree}")
        physical_root = extended(root).resolve()
        for directory, dirs, files in os.walk(extended(root), followlinks=False):
            base = Path(directory)
            next_dirs = []
            for name in sorted(dirs):
                entry = base / name
                if entry.is_symlink():
                    target = os.readlink(entry)
                    require(not Path(target).is_absolute(), f"Cache symlink is absolute: {entry}")
                    resolved = entry.resolve()
                    require(resolved.is_relative_to(physical_root), f"Cache link escapes: {entry}")
                    require(resolved not in base.resolve().parents
                            and resolved != base.resolve(), f"Cache directory cycle: {entry}")
                    relative = subtree + "/" + entry.relative_to(extended(root)).as_posix()
                    entries.append(("L", relative, target))
                else:
                    if independent:
                        require(not shared_link(entry), f"Cache shared link: {entry}")
                    next_dirs.append(name)
            dirs[:] = next_dirs
            for name in sorted(files):
                entry = base / name
                relative = subtree + "/" + entry.relative_to(extended(root)).as_posix()
                if entry.is_symlink():
                    target = os.readlink(entry)
                    require(not Path(target).is_absolute(), f"Cache symlink is absolute: {entry}")
                    resolved = entry.resolve()
                    require(resolved.is_relative_to(physical_root), f"Cache link escapes: {entry}")
                    entries.append(("L", relative, target))
                else:
                    if independent:
                        require(not shared_link(entry), f"Cache shared link: {entry}")
                        require(entry.stat().st_nlink == 1, f"Cache hardlink: {entry}")
                    entries.append(("F", relative, entry.stat().st_size))
                    files_to_hash.append(entry)
    require(len(entries) > 0, "The SDK cache is empty")
    max_workers = max(1, min(32, (os.cpu_count() or 4) * 2))
    if len(files_to_hash) > 1 and max_workers > 1:
        with ThreadPoolExecutor(max_workers=max_workers) as pool:
            file_digests = iter(pool.map(digest, files_to_hash))
    else:
        file_digests = iter(digest(path) for path in files_to_hash)
    for item in entries:
        if item[0] == "L":
            _, relative, target = item
            result.update(f"L\0{relative}\0{target}\n".encode())
        else:
            _, relative, size = item
            result.update(f"{relative}\0{size}\0{next(file_digests)}\n".encode())
    return {"sha256": result.hexdigest(), "files": len(entries)}


def validate(sdk, lock, patched):
    require(git(sdk, "rev-parse", "HEAD") == lock["framework_revision"], "Wrong SDK Git revision")
    require((sdk / "bin/internal/engine.version").read_text().strip() == lock["engine_revision"],
            "Wrong framework engine pin")
    metadata = json.loads((sdk / "bin/cache/flutter.version.json").read_text())
    for key, expected in {"frameworkRevision": lock["framework_revision"],
                          "engineRevision": lock["engine_revision"],
                          "engineContentHash": lock["engine_content_hash"],
                          "frameworkVersion": lock["flutter_version"]}.items():
        require(metadata.get(key) == expected, f"Wrong cached SDK {key}")
    engine = json.loads((sdk / "bin/cache/engine_stamp.json").read_text())
    require(engine["git_revision"] == lock["engine_revision"]
            and engine["content_hash"] == lock["engine_content_hash"], "Wrong cached engine build")
    for name in ("engine.stamp", "engine-dart-sdk.stamp", "engine_stamp.stamp"):
        require((sdk / "bin/cache" / name).read_text().strip() == lock["engine_revision"],
                f"Wrong cached {name}")
    require((sdk / "bin/cache/dart-sdk/version").read_text().strip() == lock["dart_version"],
            "Wrong cached Dart SDK")
    require(digest(sdk / "LICENSE", True) == lock["license_sha256_lf"], "Wrong Flutter license")
    for name, hashes in lock["files"].items():
        require(digest(sdk / name, True) == hashes["patched" if patched else "base"],
                f"Unexpected framework contents: {name}")
    if patched:
        changed = set(git(sdk, "diff", "--name-only", "--ignore-space-at-eol", "HEAD").splitlines())
        require(changed == set(lock["files"]), "Prepared SDK has unrelated tracked modifications")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", type=Path, help="Existing matching, unpatched Flutter SDK")
    parser.add_argument("--output", type=Path, help="Separate empty destination directory")
    parser.add_argument("--verify", type=Path, help="Verify an existing prepared SDK without copying")
    args = parser.parse_args()
    lock_path = DEPENDENCY / "lock.json"
    lock = json.loads(lock_path.read_text())
    patch = DEPENDENCY / "semantics.patch"
    require(digest(patch, True) == lock["patch_sha256"], "Dependency patch hash mismatch")
    output = (args.verify or args.output)
    require(output is not None, "Supply --verify, or --sdk and --output")
    require(not shared_link(output), "Output must be an ordinary directory")
    output = output.resolve()
    if args.sdk:
        source = args.sdk.resolve()
        require(not output.is_relative_to(source) and not source.is_relative_to(output),
                "Input and output must not overlap or contain each other")
    receipt = output / STAMP
    if receipt.is_file():
        recorded = json.loads(receipt.read_text())
        require(recorded["lock_sha256"] == digest(lock_path), "Prepared SDK uses a different lock")
        validate(output, lock, True)
        require(cache_digest(output, True) == recorded["cache"], "Prepared cache contents changed")
        print(f"Verified isolated SDK: {output}")
        return
    require(not args.verify, "Not a prepared SDK: missing verification receipt")
    require(args.sdk is not None, "--sdk is required for preparation")
    require(not output.exists() or not any(output.iterdir()), "Refusing a nonempty unknown output directory")
    validate(source, lock, False)
    original = {name: digest(source / name) for name in lock["files"]}
    cache = cache_digest(source)
    subprocess.run(["git", "-c", "core.longpaths=true", "clone", "--no-hardlinks",
                    "--no-checkout", str(source), str(output)], check=True)
    git(output, "config", "core.longpaths", "true")
    git(output, "config", "core.autocrlf", "false")
    git(output, "checkout", "--detach", lock["framework_revision"])
    shutil.copytree(extended(source / "bin/cache"), extended(output / "bin/cache"), symlinks=True)
    patch_lf = patch.read_bytes().replace(b"\r\n", b"\n")
    git(output, "apply", "--check", "-", input_bytes=patch_lf)
    git(output, "apply", "-", input_bytes=patch_lf)
    validate(output, lock, True)
    require(cache_digest(output, True) == cache, "Copied cache differs from input")
    receipt.write_text(json.dumps({"lock_sha256": digest(lock_path), "cache": cache,
                                  "source": str(source), "source_files_sha256": original,
                                  "patched_files_sha256": {n: digest(output / n) for n in lock["files"]}},
                                 indent=2) + "\n", encoding="utf-8")
    print(f"Prepared isolated SDK: {output}\nUse its bin directory first on PATH.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError, KeyError) as error:
        raise SystemExit(f"Flutter SDK preparation failed: {error}") from error
