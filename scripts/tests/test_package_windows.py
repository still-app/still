import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from package_windows import sync_plugins_to_bundle
import package_windows


class WindowsPackageTests(unittest.TestCase):
    def test_archive_ships_native_notices_without_portable_user_data(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "bundle"
            bundle.mkdir()
            for name in ("still_desktop.exe", "flutter_windows.dll", "wallpaper_flutter_bridge.dll",
                         "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll",
                         "data/app.so", "data/icudtl.dat"):
                path = bundle / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"fixture")
            private = bundle / "StillData/credentials"
            private.parent.mkdir()
            private.write_bytes(b"user secret")
            expected = (package_windows.ROOT / "THIRD_PARTY_NOTICES.txt").read_bytes()
            (root / "LICENSE").write_text("project license")
            (root / "THIRD_PARTY_NOTICES.txt").write_bytes(expected)
            output = root / "release.zip"
            with patch.object(package_windows, "ROOT", root), \
                    patch.object(package_windows, "verify_drivers"), \
                    patch.object(sys, "argv", ["package_windows", "--bundle", str(bundle), "--output", str(output)]):
                package_windows.main()
                package_windows.sync_notices_to_bundle(bundle)
            with zipfile.ZipFile(output) as archive:
                self.assertEqual(archive.read("THIRD_PARTY_NOTICES.txt"), expected)
                self.assertIn("LICENSE", archive.namelist())
                self.assertNotIn(".still-installed", archive.namelist())
                self.assertFalse(any(name.startswith("StillData/") for name in archive.namelist()))
            self.assertEqual((bundle / "THIRD_PARTY_NOTICES.txt").read_bytes(), expected)
            self.assertEqual(private.read_bytes(), b"user secret")

    def test_staging_does_not_replace_installed_user_packages(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            packages, bundle = root / "packages", root / "bundle"
            fresh = packages / "example.plugin"
            fresh.mkdir(parents=True)
            (packages / "catalog.json").write_text('{"plugins": []}')
            (fresh / "plugin.toml").write_text('version = "2.0.0"')
            (fresh / "plugin.wasm").write_bytes(b"fresh package")
            installed = bundle / "StillData/plugins/example.plugin"
            installed.mkdir(parents=True)
            (installed / "plugin.toml").write_text('version = "1.0.0"')
            (installed / "plugin.wasm").write_bytes(b"installed package")
            (installed / "local-file").write_text("keep")
            before = {p.name: p.read_bytes() for p in installed.iterdir()}
            self.assertEqual(sync_plugins_to_bundle(packages, bundle), 1)
            self.assertEqual(
                {p.name: p.read_bytes() for p in installed.iterdir()}, before
            )
            self.assertEqual(
                (bundle / "plugin-packages/example.plugin/plugin.wasm").read_bytes(),
                b"fresh package",
            )


if __name__ == "__main__":
    unittest.main()
