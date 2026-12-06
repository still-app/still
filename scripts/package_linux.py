#!/usr/bin/env python3
"""Package a built Linux x64 Release into portable .tar.gz, .deb, and AppDir / .AppImage."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
import re
import shutil
import stat
import subprocess
import tarfile
import tempfile
from pathlib import Path

from check_drivers import verify as verify_drivers
from plugin_common import verify_bundled_plugins, verify_no_duplicate_plugins

ROOT = Path(__file__).resolve().parents[1]
LINUX_PACKAGING = ROOT / "packaging/linux"


def validate_bundle(bundle: Path) -> None:
    required = [
        "still_desktop",
        "lib/libapp.so",
        "lib/libflutter_linux_gtk.so",
        "lib/libwallpaper_flutter_bridge.so",
        "data/icudtl.dat",
    ]
    for rel in required:
        if not (bundle / rel).is_file():
            raise SystemExit(f"Missing Linux Release file: {bundle / rel}; run flutter build linux --release first")
    verify_drivers(bundle / "data/flutter_assets/assets/bundled-drivers", "linux")
    verify_bundled_plugins(
        bundle / "data/flutter_assets/assets/bundled-plugins",
        expected_dir=ROOT / "apps/wallpaper-flutter/assets/bundled-plugins",
    )


def collect_bundle_entries(bundle: Path, *, include_plugins: bool) -> list[tuple[Path, str]]:
    entries: list[tuple[Path, str]] = []
    for rel in ("still_desktop",):
        entries.append((bundle / rel, rel))
    for folder in ("lib", "data"):
        root = bundle / folder
        if root.is_dir():
            for path in sorted(root.rglob("*")):
                if path.is_symlink():
                    raise SystemExit(f"Refusing linked package file: {path}")
                if path.is_file():
                    entries.append((path, path.relative_to(bundle).as_posix()))
    entries.append((ROOT / "LICENSE", "LICENSE"))
    entries.append((ROOT / "THIRD_PARTY_NOTICES.txt", "THIRD_PARTY_NOTICES.txt"))
    if include_plugins:
        packages = ROOT / "dist/plugins"
        if not (packages / "catalog.json").is_file():
            raise SystemExit("Plugin catalog missing; run python scripts/package_plugins.py first")
        verify_no_duplicate_plugins(bundle / "data/flutter_assets/assets/bundled-plugins", packages)
        entries.append((packages / "catalog.json", "plugin-packages/catalog.json"))
        manifests = sorted(packages.glob("*/plugin.toml"))
        if not manifests:
            raise SystemExit("No plugin packages found; run python scripts/package_plugins.py first")
        for manifest in manifests:
            if not (manifest.parent / "plugin.wasm").is_file():
                raise SystemExit(f"Incomplete plugin package: {manifest.parent}")
            for path in sorted(manifest.parent.rglob("*")):
                if path.is_symlink():
                    raise SystemExit(f"Refusing linked plugin file: {path}")
                if path.is_file():
                    entries.append((path, "plugin-packages/" + path.relative_to(packages).as_posix()))
    return entries


def build_tarball(bundle: Path, output: Path, *, include_plugins: bool) -> None:
    entries = collect_bundle_entries(bundle, include_plugins=include_plugins)
    output.parent.mkdir(parents=True, exist_ok=True)
    tmp = output.with_name(output.name + ".tmp")
    mode = "w:xz" if output.name.endswith(".tar.xz") else "w:gz"
    open_kwargs = {"preset": 9} if mode == "w:xz" else {"compresslevel": 9}
    try:
        with tarfile.open(tmp, mode, **open_kwargs) as archive:
            for path, arcname in entries:
                info = archive.gettarinfo(str(path), arcname=arcname)
                if arcname == "still_desktop":
                    info.mode = 0o755
                info.uid = 0
                info.gid = 0
                info.uname = "root"
                info.gname = "root"
                with path.open("rb") as handle:
                    archive.addfile(info, handle)
        tmp.replace(output)
    finally:
        tmp.unlink(missing_ok=True)


def normalize_deb_version(raw: str) -> str:
    cleaned = raw.strip().lstrip("vV")
    if not re.match(r"^[0-9][0-9A-Za-z.+~-]*$", cleaned):
        raise SystemExit(f"Invalid Debian package version: {raw!r}")
    return cleaned


def stage_deb_tree(
    bundle: Path,
    staging: Path,
    *,
    version: str,
    arch: str,
    include_plugins: bool,
) -> Path:
    entries = collect_bundle_entries(bundle, include_plugins=include_plugins)
    opt_dir = staging / "opt/still"
    total_bytes = 0
    for src, rel in entries:
        dst = opt_dir / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
        dst.chmod(0o755 if rel == "still_desktop" else 0o644)
        total_bytes += src.stat().st_size

    launcher = staging / "usr/bin/still_desktop"
    launcher.parent.mkdir(parents=True, exist_ok=True)
    launcher.write_text("#!/bin/sh\nexec /opt/still/still_desktop \"$@\"\n", encoding="utf-8", newline="\n")
    launcher.chmod(0o755)

    apps_dir = staging / "usr/share/applications"
    apps_dir.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(LINUX_PACKAGING / "com.still.app.desktop", apps_dir / "com.still.app.desktop")

    icon_256 = staging / "usr/share/icons/hicolor/256x256/apps/com.still.app.png"
    icon_256.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(LINUX_PACKAGING / "com.still.app.png", icon_256)

    icon_sym = staging / "usr/share/icons/hicolor/scalable/apps/com.still.app-symbolic.svg"
    icon_sym.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(LINUX_PACKAGING / "com.still.app-symbolic.svg", icon_sym)

    doc_dir = staging / "usr/share/doc/still"
    doc_dir.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ROOT / "LICENSE", doc_dir / "copyright")
    shutil.copyfile(ROOT / "THIRD_PARTY_NOTICES.txt", doc_dir / "THIRD_PARTY_NOTICES.txt")

    control_dir = staging / "DEBIAN"
    control_dir.mkdir(parents=True, exist_ok=True)
    installed_kb = max(1, (total_bytes + 1023) // 1024)
    control_text = (
        f"Package: still\n"
        f"Version: {normalize_deb_version(version)}\n"
        f"Section: graphics\n"
        f"Priority: optional\n"
        f"Architecture: {arch}\n"
        f"Installed-Size: {installed_kb}\n"
        f"Depends: libgtk-3-0, libgl1, libx11-6, libxrandr2, libwayland-client0, libsqlite3-0\n"
        f"Maintainer: Numolen <still@numolen.com>\n"
        f"Homepage: https://still.numolen.com/\n"
        f"Description: Quiet, local-first wallpaper gallery for Linux\n"
        f" Still is a local-first desktop wallpaper library with native X11 and Wayland\n"
        f" drivers, sandboxed WebAssembly plugins, and optional LAN/Cloud sync.\n"
    )
    (control_dir / "control").write_text(control_text, encoding="utf-8", newline="\n")
    return staging


def build_deb(bundle: Path, output: Path, *, version: str, arch: str = "amd64", include_plugins: bool = False) -> None:
    dpkg_deb = shutil.which("dpkg-deb")
    if not dpkg_deb:
        raise SystemExit("dpkg-deb is required to build .deb packages (available on Debian/Ubuntu)")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="still-deb-") as temp:
        staging = stage_deb_tree(
            bundle,
            Path(temp) / "pkg",
            version=version,
            arch=arch,
            include_plugins=include_plugins,
        )
        tmp_deb = output.with_suffix(".deb.tmp")
        tmp_deb.unlink(missing_ok=True)
        subprocess.run([dpkg_deb, "-Zxz", "-z9", "--root-owner-group", "--build", str(staging), str(tmp_deb)], check=True)
        tmp_deb.replace(output)


def stage_appdir(bundle: Path, appdir: Path, *, include_plugins: bool) -> Path:
    if appdir.exists():
        shutil.rmtree(appdir)
    appdir.mkdir(parents=True)
    entries = collect_bundle_entries(bundle, include_plugins=include_plugins)
    bin_root = appdir / "usr/lib/still"
    for src, rel in entries:
        dst = bin_root / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
        dst.chmod(0o755 if rel == "still_desktop" else 0o644)

    apprun = appdir / "AppRun"
    apprun.write_text(
        "#!/bin/sh\n"
        "HERE=\"$(dirname \"$(readlink -f \"$0\")\")\"\n"
        "export LD_LIBRARY_PATH=\"$HERE/usr/lib/still/lib:${LD_LIBRARY_PATH:-}\"\n"
        "exec \"$HERE/usr/lib/still/still_desktop\" --storage-mode=installed \"$@\"\n",
        encoding="utf-8",
        newline="\n",
    )
    apprun.chmod(0o755)

    desktop_src = (LINUX_PACKAGING / "com.still.app.desktop").read_text(encoding="utf-8")
    desktop_appimage = desktop_src.replace("TryExec=still_desktop\n", "")
    (appdir / "com.still.app.desktop").write_text(desktop_appimage, encoding="utf-8", newline="\n")
    shutil.copyfile(LINUX_PACKAGING / "com.still.app.png", appdir / "com.still.app.png")
    shutil.copyfile(LINUX_PACKAGING / "com.still.app.png", appdir / ".DirIcon")
    return appdir


def build_appimage(bundle: Path, output: Path, *, include_plugins: bool) -> None:
    tool = shutil.which("appimagetool") or shutil.which("appimagetool-x86_64.AppImage")
    if not tool:
        raise SystemExit("appimagetool is required to build .AppImage packages")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="still-appimage-") as temp:
        appdir = stage_appdir(bundle, Path(temp) / "Still.AppDir", include_plugins=include_plugins)
        tmp = output.with_suffix(".AppImage.tmp")
        tmp.unlink(missing_ok=True)
        env = dict(os.environ)
        env.setdefault("ARCH", "x86_64")
        subprocess.run([tool, str(appdir), str(tmp)], check=True, env=env)
        tmp.chmod(tmp.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        tmp.replace(output)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--bundle",
        type=Path,
        default=ROOT / "apps/wallpaper-flutter/build/linux/x64/release/bundle",
    )
    parser.add_argument("--version", default="0.1.4", help="Release version for .deb metadata")
    parser.add_argument("--arch", default="amd64", help="Debian architecture (default: amd64)")
    parser.add_argument("--tarball", type=Path, help="Output path for portable .tar.gz")
    parser.add_argument("--deb", type=Path, help="Output path for Debian/Ubuntu .deb")
    parser.add_argument("--appimage", type=Path, help="Output path for .AppImage")
    parser.add_argument("--stage-appdir", type=Path, help="Write validated AppDir without running appimagetool")
    parser.add_argument("--plugins", action="store_true", help="Include dist/plugins in packages")
    args = parser.parse_args()

    bundle = args.bundle.resolve()
    validate_bundle(bundle)

    tasks: list[tuple[callable, str]] = []
    if args.tarball:
        tasks.append((
            lambda: build_tarball(bundle, args.tarball, include_plugins=args.plugins),
            f"Created {args.tarball}",
        ))
    if args.deb:
        tasks.append((
            lambda: build_deb(bundle, args.deb, version=args.version, arch=args.arch, include_plugins=args.plugins),
            f"Created {args.deb}",
        ))
    if args.stage_appdir:
        tasks.append((
            lambda: stage_appdir(bundle, args.stage_appdir, include_plugins=args.plugins),
            f"Staged AppDir at {args.stage_appdir}",
        ))
    if args.appimage:
        tasks.append((
            lambda: build_appimage(bundle, args.appimage, include_plugins=args.plugins),
            f"Created {args.appimage}",
        ))

    if len(tasks) > 1:
        with ThreadPoolExecutor(max_workers=len(tasks)) as pool:
            futures = [pool.submit(fn) for fn, _ in tasks]
            for future in futures:
                future.result()
    else:
        for fn, _ in tasks:
            fn()

    if args.tarball:
        print(f"Created {args.tarball} ({args.tarball.stat().st_size:,} bytes)")
    if args.deb:
        print(f"Created {args.deb} ({args.deb.stat().st_size:,} bytes)")
    if args.stage_appdir:
        print(f"Staged AppDir at {args.stage_appdir}")
    if args.appimage:
        print(f"Created {args.appimage} ({args.appimage.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
