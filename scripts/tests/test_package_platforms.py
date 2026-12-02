import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import package_linux
import package_macos
import package_windows


class PlatformPackagingTests(unittest.TestCase):
    def _make_linux_bundle(self, root: Path) -> Path:
        bundle = root / "linux-bundle"
        for rel in (
            "still_desktop",
            "lib/libapp.so",
            "lib/libflutter_linux_gtk.so",
            "lib/libwallpaper_flutter_bridge.so",
            "data/icudtl.dat",
        ):
            target = bundle / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(b"fixture")
        return bundle

    def test_linux_tarball_deb_and_appdir_stage_cleanly(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            bundle = self._make_linux_bundle(root)
            (root / "LICENSE").write_text("MPL-2.0", encoding="utf-8")
            (root / "THIRD_PARTY_NOTICES.txt").write_text("notices", encoding="utf-8")
            tarball = root / "still-linux.tar.gz"
            deb_stage = root / "deb-stage"
            appdir = root / "Still.AppDir"

            with patch.object(package_linux, "ROOT", root), \
                    patch.object(package_linux, "verify_drivers"):
                package_linux.validate_bundle(bundle)
                package_linux.build_tarball(bundle, tarball, include_plugins=False)
                package_linux.stage_deb_tree(
                    bundle, deb_stage, version="v1.0.0", arch="amd64", include_plugins=False,
                )
                package_linux.stage_appdir(bundle, appdir, include_plugins=False)

            with tarfile.open(tarball, "r:gz") as archive:
                names = set(archive.getnames())
                self.assertIn("still_desktop", names)
                self.assertIn("LICENSE", names)
                self.assertIn("THIRD_PARTY_NOTICES.txt", names)

            control = (deb_stage / "DEBIAN/control").read_text(encoding="utf-8")
            self.assertIn("Package: still", control)
            self.assertIn("Version: 1.0.0", control)
            self.assertTrue((deb_stage / "usr/bin/still_desktop").is_file())
            self.assertTrue((deb_stage / "usr/share/applications/com.still.app.desktop").is_file())
            self.assertTrue((deb_stage / "usr/share/icons/hicolor/256x256/apps/com.still.app.png").is_file())
            self.assertTrue((appdir / "AppRun").is_file())
            self.assertTrue((appdir / ".DirIcon").is_file())
            self.assertNotIn("TryExec=", (appdir / "com.still.app.desktop").read_text(encoding="utf-8"))

    def test_macos_collect_signable_and_tarball(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            app = root / "still_desktop.app"
            for rel in (
                "Contents/MacOS/still_desktop",
                "Contents/Frameworks/libwallpaper_flutter_bridge.dylib",
                "Contents/Frameworks/App.framework/Resources/flutter_assets/assets/bundled-drivers/macos/still-platform-driver",
            ):
                p = app / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(b"macho")
            (root / "LICENSE").write_text("MPL-2.0", encoding="utf-8")
            (root / "THIRD_PARTY_NOTICES.txt").write_text("notices", encoding="utf-8")
            tarball = root / "still-macos.tar.gz"

            with patch.object(package_macos, "ROOT", root), \
                    patch.object(package_macos, "verify_drivers"):
                package_macos.validate_app_bundle(app, require_universal=False)
                nested = package_macos.collect_signable_nested(app)
                self.assertTrue(any(p.name == "libwallpaper_flutter_bridge.dylib" for p in nested))
                self.assertTrue(any(p.name == "still-platform-driver" for p in nested))
                package_macos.build_tarball(app, tarball)

            with tarfile.open(tarball, "r:gz") as archive:
                names = set(archive.getnames())
                self.assertIn("Still.app/Contents/MacOS/still_desktop", names)
                self.assertIn("LICENSE", names)

    def test_windows_signable_targets_and_inno_script_present(self):
        iss = package_windows.ROOT / "packaging/windows/still.iss"
        installed_marker = package_windows.ROOT / "packaging/windows/.still-installed"
        entitlements = package_macos.ROOT / "packaging/macos/entitlements.plist"
        self.assertTrue(iss.is_file())
        self.assertTrue(installed_marker.is_file())
        self.assertTrue(entitlements.is_file())
        iss_text = iss.read_text(encoding="utf-8")
        self.assertIn("PrivilegesRequired=lowest", iss_text)
        self.assertIn("--storage-mode=installed", iss_text)
        self.assertIn('Source: ".still-installed"', iss_text)

        with tempfile.TemporaryDirectory() as temp:
            stage = Path(temp)
            for rel in (
                "still_desktop.exe",
                "wallpaper_flutter_bridge.dll",
                "flutter_windows.dll",
                "data/flutter_assets/assets/bundled-drivers/windows-x64/still-platform-driver.exe",
            ):
                p = stage / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(b"pe")
            targets = [p.name for p in package_windows.collect_signable_files(stage)]
            self.assertEqual(
                targets,
                ["still_desktop.exe", "wallpaper_flutter_bridge.dll", "still-platform-driver.exe"],
            )


if __name__ == "__main__":
    unittest.main()
