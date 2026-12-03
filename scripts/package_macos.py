#!/usr/bin/env python3
"""Package, sign, notarize, and bundle a built macOS Universal Release (.dmg / .tar.gz)."""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

from check_drivers import verify as verify_drivers
from plugin_common import verify_bundled_plugins, verify_no_duplicate_plugins

ROOT = Path(__file__).resolve().parents[1]
ENTITLEMENTS = ROOT / "packaging/macos/entitlements.plist"


def run(cmd: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    print(f"+ {' '.join(cmd)}", flush=True)
    return subprocess.run(cmd, check=check, text=True, capture_output=True)


def verify_universal_binary(binary: Path) -> None:
    """Confirm macOS release binaries include both x86_64 and arm64 slices."""
    if sys.platform != "darwin" or not shutil.which("lipo"):
        return
    result = run(["lipo", "-archs", str(binary)])
    archs = set(result.stdout.split())
    missing = {"x86_64", "arm64"} - archs
    if missing:
        raise SystemExit(
            f"Expected universal binary for {binary}, missing architectures: {sorted(missing)} (found: {sorted(archs)})"
        )


def collect_signable_nested(app: Path) -> list[Path]:
    """Return nested Mach-O binaries, dylibs, frameworks, and driver scripts inside-out."""
    nested: list[Path] = []
    contents = app / "Contents"
    for folder_name in ("Frameworks", "Resources"):
        folder = contents / folder_name
        if not folder.exists():
            continue
        for path in sorted(folder.rglob("*"), key=lambda p: len(p.parts), reverse=True):
            if path.is_symlink():
                continue
            if path.is_file() and (
                path.suffix in {".dylib", ".so"}
                or path.name == "still-platform-driver"
                or os.access(path, os.X_OK)
            ):
                nested.append(path)
            elif path.is_dir() and path.suffix == ".framework":
                nested.append(path)
    return nested


def sign_app(app: Path, identity: str, entitlements: Path = ENTITLEMENTS) -> None:
    if not entitlements.is_file():
        raise SystemExit(f"Missing entitlements file: {entitlements}")
    for target in collect_signable_nested(app):
        run([
            "codesign", "--force", "--timestamp", "--options", "runtime",
            "--sign", identity, str(target),
        ])
    run([
        "codesign", "--force", "--timestamp", "--options", "runtime",
        "--entitlements", str(entitlements), "--sign", identity, str(app),
    ])
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)])


def build_dmg(app: Path, output: Path, *, volume_name: str = "Still", identity: str | None = None) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="still-dmg-") as temp:
        staging = Path(temp) / "root"
        staging.mkdir()
        shutil.copytree(app, staging / "Still.app", symlinks=True)
        os.symlink("/Applications", staging / "Applications")
        shutil.copyfile(ROOT / "LICENSE", staging / "LICENSE")
        shutil.copyfile(ROOT / "THIRD_PARTY_NOTICES.txt", staging / "THIRD_PARTY_NOTICES.txt")
        tmp_dmg = output.with_name(f"{output.stem}.tmp.dmg")
        tmp_dmg.unlink(missing_ok=True)
        run([
            "hdiutil", "create",
            "-volname", volume_name,
            "-srcfolder", str(staging),
            "-ov",
            "-format", "ULMO",
            str(tmp_dmg),
        ])
        if identity:
            run(["codesign", "--force", "--timestamp", "--sign", identity, str(tmp_dmg)])
        tmp_dmg.replace(output)


def notarize_dmg(dmg: Path) -> None:
    key_path = os.environ.get("APPLE_NOTARY_KEY_PATH", "").strip()
    key_id = os.environ.get("APPLE_NOTARY_KEY_ID", "").strip()
    issuer = os.environ.get("APPLE_NOTARY_ISSUER_ID", "").strip()
    apple_id = os.environ.get("APPLE_ID", "").strip()
    app_password = os.environ.get("APPLE_APP_PASSWORD", "").strip()
    team_id = os.environ.get("APPLE_TEAM_ID", "").strip()

    if key_path and key_id and issuer:
        auth = ["--key", key_path, "--key-id", key_id, "--issuer", issuer]
    elif apple_id and app_password and team_id:
        auth = ["--apple-id", apple_id, "--password", app_password, "--team-id", team_id]
    else:
        raise SystemExit(
            "Notarization requested but credentials are missing "
            "(set APPLE_NOTARY_KEY_PATH/KEY_ID/ISSUER_ID or APPLE_ID/APPLE_APP_PASSWORD/APPLE_TEAM_ID)"
        )
    run(["xcrun", "notarytool", "submit", str(dmg), *auth, "--wait"])
    run(["xcrun", "stapler", "staple", str(dmg)])
    run(["xcrun", "stapler", "validate", str(dmg)])
    run(["spctl", "--assess", "--type", "open", "--context", "context:primary-signature", "-v", str(dmg)])


def _bundled_plugins_dir(app: Path) -> Path:
    return app / "Contents/Frameworks/App.framework/Resources/flutter_assets/assets/bundled-plugins"


def build_tarball(app: Path, output: Path, *, plugins: Path | None = None) -> None:
    if plugins is not None:
        verify_no_duplicate_plugins(_bundled_plugins_dir(app), plugins)
    output.parent.mkdir(parents=True, exist_ok=True)
    tmp = output.with_name(output.name + ".tmp")
    mode = "w:xz" if output.name.endswith(".tar.xz") else "w:gz"
    open_kwargs = {"preset": 9} if mode == "w:xz" else {"compresslevel": 9}
    try:
        with tarfile.open(tmp, mode, **open_kwargs) as archive:
            archive.add(app, arcname="Still.app")
            archive.add(ROOT / "LICENSE", arcname="LICENSE")
            archive.add(ROOT / "THIRD_PARTY_NOTICES.txt", arcname="THIRD_PARTY_NOTICES.txt")
            if plugins is not None:
                archive.add(plugins, arcname="plugin-packages")
        tmp.replace(output)
    finally:
        tmp.unlink(missing_ok=True)


def validate_app_bundle(app: Path, *, require_universal: bool = True) -> None:
    if not app.is_dir():
        raise SystemExit(f"Missing macOS app bundle: {app}")
    main_bin = app / "Contents/MacOS/still_desktop"
    if not main_bin.is_file():
        raise SystemExit(f"Missing macOS executable: {main_bin}")
    drivers_dir = app / "Contents/Frameworks/App.framework/Resources/flutter_assets/assets/bundled-drivers"
    verify_drivers(drivers_dir, "macos")
    verify_bundled_plugins(
        _bundled_plugins_dir(app),
        expected_dir=ROOT / "apps/wallpaper-flutter/assets/bundled-plugins",
    )
    if require_universal:
        verify_universal_binary(main_bin)
        bridge = app / "Contents/Frameworks/libwallpaper_flutter_bridge.dylib"
        if bridge.is_file():
            verify_universal_binary(bridge)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--app",
        type=Path,
        default=ROOT / "apps/wallpaper-flutter/build/macos/Build/Products/Release/still_desktop.app",
    )
    parser.add_argument("--dmg", type=Path, help="Output path for macOS .dmg installer")
    parser.add_argument("--tarball", type=Path, help="Output path for portable .tar.gz archive")
    parser.add_argument("--plugins", action="store_true", help="Include dist/plugins alongside the release")
    parser.add_argument("--sign-identity", default=os.environ.get("APPLE_SIGN_IDENTITY", "").strip())
    parser.add_argument("--notarize", action="store_true", help="Submit DMG to Apple notarization and staple ticket")
    parser.add_argument("--allow-single-arch", action="store_true", help="Skip universal slice check")
    args = parser.parse_args()

    app = args.app.resolve()
    validate_app_bundle(app, require_universal=not args.allow_single_arch)

    plugins_dir: Path | None = None
    if args.plugins:
        plugins_dir = ROOT / "dist/plugins"
        if not (plugins_dir / "catalog.json").is_file():
            raise SystemExit("Plugin catalog missing; run python scripts/package_plugins.py first")
        verify_no_duplicate_plugins(_bundled_plugins_dir(app), plugins_dir)

    if args.sign_identity:
        sign_app(app, args.sign_identity)
        print(f"Signed {app} with Developer ID identity")
    else:
        print("Skipping codesign (APPLE_SIGN_IDENTITY not set)")

    if args.dmg:
        build_dmg(app, args.dmg, identity=args.sign_identity or None)
        print(f"Created {args.dmg} ({args.dmg.stat().st_size:,} bytes)")
        if args.notarize:
            if not args.sign_identity:
                raise SystemExit("--notarize requires --sign-identity / APPLE_SIGN_IDENTITY")
            notarize_dmg(args.dmg)
            print(f"Notarized and stapled {args.dmg}")

    if args.tarball:
        build_tarball(app, args.tarball, plugins=plugins_dir)
        print(f"Created {args.tarball} ({args.tarball.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
