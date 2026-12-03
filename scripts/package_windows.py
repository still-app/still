#!/usr/bin/env python3
"""Package (and optionally sign / build Inno Setup installer for) a Windows Release without user data."""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import tempfile
import zipfile
from pathlib import Path

from check_drivers import verify as verify_drivers
from plugin_common import verify_bundled_plugins, verify_no_duplicate_plugins

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_TIMESTAMP_URL = "http://timestamp.digicert.com"


def sync_notices_to_bundle(bundle: Path) -> None:
    for name in ("LICENSE", "THIRD_PARTY_NOTICES.txt"):
        shutil.copyfile(ROOT / name, bundle / name)


def sync_plugins_to_bundle(packages: Path, bundle: Path) -> int:
    """Stage distributable packages; installed user plugins belong to the app."""
    if not (packages / "catalog.json").is_file():
        raise SystemExit("Plugin catalog missing; run python scripts/package_plugins.py first")
    target = bundle / "plugin-packages"
    if target.exists():
        shutil.rmtree(target)
    shutil.copytree(packages, target)
    count = len(list(target.glob("*/plugin.toml")))
    return count


def collect_signable_files(staging: Path) -> list[Path]:
    """Return Still-authored Windows binaries that should receive Authenticode signatures."""
    targets: list[Path] = []
    for name in ("still_desktop.exe", "still_daemon.exe", "wallpaper_flutter_bridge.dll"):
        candidate = staging / name
        if candidate.is_file():
            targets.append(candidate)
    driver = staging / "data/flutter_assets/assets/bundled-drivers"
    if driver.is_dir():
        for exe in sorted(driver.rglob("still-platform-driver.exe")):
            if exe.is_file():
                targets.append(exe)
    return targets


def sign_files(
    files: list[Path],
    *,
    pfx_path: str | None = None,
    pfx_password: str | None = None,
    timestamp_url: str = DEFAULT_TIMESTAMP_URL,
) -> None:
    if not files:
        return
    if not pfx_path:
        print("Skipping Authenticode signing (WINDOWS_CERT_PFX_PATH not set)")
        return
    signtool = shutil.which("signtool") or shutil.which("signtool.exe")
    if not signtool:
        raise SystemExit("signtool.exe is required for Windows Authenticode signing")
    for target in files:
        cmd = [
            signtool, "sign",
            "/fd", "SHA256",
            "/tr", timestamp_url,
            "/td", "SHA256",
            "/f", pfx_path,
        ]
        if pfx_password:
            cmd.extend(["/p", pfx_password])
        cmd.append(str(target))
        # Never print password argument.
        print(f"+ signtool sign /fd SHA256 /tr {timestamp_url} {target.name}", flush=True)
        subprocess.run(cmd, check=True)


def build_inno_installer(
    staging: Path,
    output_dir: Path,
    *,
    version: str,
    base_filename: str,
    iss_script: Path | None = None,
) -> Path:
    iscc = (
        shutil.which("ISCC")
        or shutil.which("ISCC.exe")
        or next(
            (
                str(p)
                for p in (
                    Path(r"C:\Program Files (x86)\Inno Setup 6\ISCC.exe"),
                    Path(r"C:\Program Files\Inno Setup 6\ISCC.exe"),
                    Path(os.environ.get("LOCALAPPDATA", "")) / "Programs" / "Inno Setup 6" / "ISCC.exe",
                )
                if p.is_file()
            ),
            None,
        )
    )
    if not iscc:
        raise SystemExit("Inno Setup 6 (ISCC.exe) is required to build the Windows installer")
    script = iss_script or (ROOT / "packaging/windows/still.iss")
    if not script.is_file():
        raise SystemExit(f"Missing Inno Setup script: {script}")
    output_dir.mkdir(parents=True, exist_ok=True)
    clean_version = version.strip().lstrip("vV") or "0.1.0"
    cmd = [
        iscc,
        f"/DStillVersion={clean_version}",
        f"/DStillSourceDir={staging}",
        f"/DStillOutputDir={output_dir}",
        f"/DStillOutputBaseFilename={base_filename}",
        str(script),
    ]
    print(f"+ {' '.join(cmd)}", flush=True)
    subprocess.run(cmd, check=True)
    installer = output_dir / f"{base_filename}.exe"
    if not installer.is_file():
        raise SystemExit(f"Inno Setup completed but expected installer was not created: {installer}")
    return installer


def collect_release_entries(bundle: Path, *, include_plugins: bool) -> list[tuple[Path, str]]:
    required = [
        "still_desktop.exe", "flutter_windows.dll", "wallpaper_flutter_bridge.dll",
        "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll", "data/app.so", "data/icudtl.dat",
    ]
    for name in required:
        if not (bundle / name).is_file():
            raise SystemExit(f"Missing Release file: {bundle / name}; run flutter build windows --release first")
    verify_drivers(bundle / "data/flutter_assets/assets/bundled-drivers", "windows")
    bundled_plugins = bundle / "data/flutter_assets/assets/bundled-plugins"
    verify_bundled_plugins(bundled_plugins, expected_dir=ROOT / "apps/wallpaper-flutter/assets/bundled-plugins")
    entries = [
        (path, path.relative_to(bundle).as_posix())
        for path in [
            bundle / "still_desktop.exe",
            *([bundle / "still_daemon.exe"] if (bundle / "still_daemon.exe").is_file() else []),
            *sorted(bundle.glob("*.dll")),
            *sorted((bundle / "data").rglob("*")),
        ]
        if path.is_file()
    ]
    entries.append((ROOT / "LICENSE", "LICENSE"))
    entries.append((ROOT / "THIRD_PARTY_NOTICES.txt", "THIRD_PARTY_NOTICES.txt"))
    if include_plugins:
        packages = ROOT / "dist/plugins"
        if not (packages / "catalog.json").is_file():
            raise SystemExit("Plugin catalog missing; run python scripts/package_plugins.py first")
        verify_no_duplicate_plugins(bundled_plugins, packages)
        entries.append((packages / "catalog.json", "plugin-packages/catalog.json"))
        manifests = sorted(packages.glob("*/plugin.toml"))
        if not manifests:
            raise SystemExit("No plugin packages found; run python scripts/package_plugins.py first")
        for manifest in manifests:
            if not (manifest.parent / "plugin.wasm").is_file():
                raise SystemExit(f"Incomplete plugin package: {manifest.parent}")
            entries.extend(
                (path, "plugin-packages/" + path.relative_to(packages).as_posix())
                for path in sorted(manifest.parent.rglob("*"))
                if path.is_file()
            )
    return entries


def stage_clean_bundle(entries: list[tuple[Path, str]], target: Path) -> Path:
    for src, rel in entries:
        if src.is_symlink():
            raise SystemExit(f"Refusing linked package file: {src}")
        dst = target / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
    return target


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, default=ROOT / "apps/wallpaper-flutter/build/windows/x64/runner/Release")
    parser.add_argument("--output", type=Path, default=ROOT / "dist/Still-windows-x64.zip")
    parser.add_argument("--installer", type=Path, help="Optional output path for Inno Setup installer .exe")
    parser.add_argument("--version", default="0.1.0", help="Release version for Inno Setup metadata")
    parser.add_argument("--plugins", action="store_true", help="Include the independently installable official plugin packages")
    parser.add_argument("--sync-bundle-plugins", action="store_true", help="Copy dist/plugins into the Release bundle's plugin-packages; leave user profiles unchanged")
    parser.add_argument("--sign-pfx", default=os.environ.get("WINDOWS_CERT_PFX_PATH", "").strip())
    parser.add_argument("--timestamp-url", default=os.environ.get("WINDOWS_TIMESTAMP_URL", DEFAULT_TIMESTAMP_URL).strip())
    args = parser.parse_args()

    bundle = args.bundle.resolve()
    if args.sync_bundle_plugins:
        synced = sync_plugins_to_bundle(ROOT / "dist/plugins", bundle)
        sync_notices_to_bundle(bundle)
        print(f"Synced {synced} plugin packages into {bundle / 'plugin-packages'}")
        return

    entries = collect_release_entries(bundle, include_plugins=args.plugins)
    pfx_path = args.sign_pfx or None
    pfx_password = os.environ.get("WINDOWS_CERT_PASSWORD", "").strip() or None

    with tempfile.TemporaryDirectory(prefix="still-win-stage-") as temp:
        staging = stage_clean_bundle(entries, Path(temp) / "Still")
        if pfx_path:
            sign_files(
                collect_signable_files(staging),
                pfx_path=pfx_path,
                pfx_password=pfx_password,
                timestamp_url=args.timestamp_url or DEFAULT_TIMESTAMP_URL,
            )

        args.output.parent.mkdir(parents=True, exist_ok=True)
        temporary = args.output.with_suffix(".zip.tmp")
        try:
            with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
                for path in sorted(staging.rglob("*")):
                    if path.is_symlink():
                        raise SystemExit(f"Refusing linked package file: {path}")
                    if path.is_file():
                        archive.write(path, path.relative_to(staging).as_posix())
            temporary.replace(args.output)
        finally:
            temporary.unlink(missing_ok=True)
        print(f"Created {args.output} ({args.output.stat().st_size:,} bytes)")

        if args.installer:
            installer_path = build_inno_installer(
                staging,
                args.installer.parent.resolve(),
                version=args.version,
                base_filename=args.installer.stem,
            )
            if pfx_path:
                sign_files(
                    [installer_path],
                    pfx_path=pfx_path,
                    pfx_password=pfx_password,
                    timestamp_url=args.timestamp_url or DEFAULT_TIMESTAMP_URL,
                )
            print(f"Created {installer_path} ({installer_path.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
