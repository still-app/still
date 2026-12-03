from pathlib import Path
import sys
import tempfile
import json
import hashlib
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import package_plugins
from plugin_common import plugin_directory


class PackageTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.plugin = self.root / "plugins/demo"
        self.plugin.mkdir(parents=True)
        (self.plugin / "Cargo.toml").write_text('[package]\nname = "wallpaper-plugin-demo"\n', encoding="utf-8")
        (self.plugin / "plugin.toml").write_text(
            'id = "org.wallpaper.source.demo"\nmodule = "plugin.wasm"\nlogo = "logo.png"\n', encoding="utf-8")
        (self.plugin / "logo.png").write_bytes(b"logo")
        (self.plugin / "README.md").write_text("Demo", encoding="utf-8")
        artifact = self.root / "target" / package_plugins.TARGET / "release/wallpaper_plugin_demo.wasm"
        artifact.parent.mkdir(parents=True)
        artifact.write_bytes(b"new module")
        self.output = self.root / "dist"
        self.previous = self.output / "org.wallpaper.source.demo"
        self.previous.mkdir(parents=True)
        (self.previous / "plugin.wasm").write_bytes(b"previous module")
        self.root_patch = patch.object(package_plugins, "ROOT", self.root)
        self.root_patch.start()
        self.addCleanup(self.root_patch.stop)

    def package(self):
        return package_plugins.package_plugin(self.plugin, self.output, {}, build=False)

    def test_success_replaces_complete_package(self):
        self.assertEqual(self.package(), self.previous)
        self.assertEqual((self.previous / "plugin.wasm").read_bytes(), b"new module")
        self.assertIn("module_sha256", (self.previous / "plugin.toml").read_text())
        self.assertEqual(list(self.output.iterdir()), [self.previous])

    def test_missing_input_keeps_previous_package(self):
        (self.plugin / "logo.png").unlink()
        with self.assertRaises(SystemExit):
            self.package()
        self.assertEqual((self.previous / "plugin.wasm").read_bytes(), b"previous module")

    def test_failed_publication_restores_previous_package(self):
        rename = Path.rename

        def fail_staging(path, target):
            if path.name == "package":
                raise OSError("simulated publication failure")
            return rename(path, target)

        with patch.object(Path, "rename", fail_staging), self.assertRaises(OSError):
            self.package()
        self.assertEqual((self.previous / "plugin.wasm").read_bytes(), b"previous module")

    def test_package_id_cannot_escape_output_directory(self):
        (self.plugin / "plugin.toml").write_text('id = "../../outside"', encoding="utf-8")
        with self.assertRaises(SystemExit):
            self.package()
        self.assertEqual((self.previous / "plugin.wasm").read_bytes(), b"previous module")

    def test_failed_rollback_preserves_previous_package_for_recovery(self):
        rename = Path.rename

        def fail_publication_and_rollback(path, target):
            if path.name == "package" or path.name.endswith(".previous"):
                raise OSError("simulated filesystem failure")
            return rename(path, target)

        with patch.object(Path, "rename", fail_publication_and_rollback), self.assertRaises(OSError):
            self.package()
        backup = self.output / ".org.wallpaper.source.demo.previous"
        self.assertEqual((backup / "plugin.wasm").read_bytes(), b"previous module")
        with self.assertRaises(SystemExit):
            self.package()

    def test_cli_rejects_non_plugin_paths(self):
        for name in ("../apps", "_template", "bing/../reddit", "C:/other"):
            with self.subTest(name=name), self.assertRaises(SystemExit):
                plugin_directory(name)

    def test_channel_contains_the_complete_published_package_checksums(self):
        (self.plugin / "plugin.toml").write_text(
            'id = "org.wallpaper.source.demo"\n'
            'name = "Demo Photos"\n'
            'description = "Curated demo photos."\n'
            'version = "1.2.3"\n'
            'builtin = true\n'
            'module = "plugin.wasm"\n'
            'logo = "logo.png"\n\n'
            '[i18n.en]\n'
            'name = "Demo Photos"\n'
            'description = "Curated demo photos."\n\n'
            '[i18n.zh]\n'
            'name = "示例图库"\n'
            'description = "精选示例图片。"\n',
            encoding="utf-8")
        i18n_dir = self.plugin / "i18n"
        i18n_dir.mkdir()
        for loc, name, desc in (
            ("en", "Demo Photos", "Curated demo photos."),
            ("zh", "示例图库", "精选示例图片。"),
            ("zh-Hant", "範例圖庫", "精選範例圖片。"),
            ("ja", "デモ写真", "厳選されたデモ写真。"),
            ("ko", "데모 사진", "엄선된 데모 사진."),
            ("de", "Demo-Fotos", "Kuratierte Demo-Fotos."),
            ("fr", "Photos de démo", "Photos sélectionnées de démonstration."),
            ("es", "Fotos de demostración", "Fotos curadas de ejemplo."),
            ("pt", "Fotos de demonstração", "Fotos selecionadas de demonstração."),
            ("it", "Foto dimostrative", "Foto dimostrative selezionate."),
            ("ru", "Демо-фото", "Подборка демонстрационных фото."),
            ("ar", "صور تجريبية", "صور مختارة للتجربة."),
            ("nl", "Demofoto's", "Geselecteerde demofoto's."),
        ):
            (i18n_dir / f"{loc}.json").write_text(
                json.dumps({"name": name, "description": desc, "fields": {}, "strings": {}}, ensure_ascii=False),
                encoding="utf-8",
            )
        package = self.package()
        catalog = json.loads(package_plugins.write_catalog(self.output).read_text(encoding="utf-8"))
        entry, = catalog["plugins"]
        self.assertEqual(catalog["schema_version"], 1)
        self.assertEqual(entry["version"], "1.2.3")
        self.assertEqual(entry["name"], "Demo Photos")
        self.assertEqual(entry["description"], "Curated demo photos.")
        expected_locales = {"en", "zh", "zh-Hant", "ja", "ko", "de", "fr", "es", "pt", "it", "ru", "ar", "nl"}
        self.assertEqual(set(entry["name_i18n"]), expected_locales)
        self.assertEqual(entry["name_i18n"]["zh-Hant"], "範例圖庫")
        self.assertEqual(entry["name_i18n"]["nl"], "Demofoto's")
        self.assertEqual(set(entry["description_i18n"]), expected_locales)
        self.assertEqual(entry["kind"], "source")
        self.assertTrue(entry["builtin"])
        self.assertEqual(entry["logo_data_url"], "data:image/png;base64,bG9nbw==")
        expected_files = {
            "plugin.toml", "plugin.wasm", "logo.png", "README.md",
            *(f"i18n/{loc}.json" for loc in expected_locales),
        }
        self.assertEqual(set(entry["files"]), expected_files)
        for filename, checksum in entry["files"].items():
            self.assertEqual(hashlib.sha256((package / filename).read_bytes()).hexdigest(), checksum)

    def test_build_plugins_batches_cargo_packages_in_single_invocation(self):
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append((cmd, kwargs.get("cwd")))
            return None

        with patch.object(package_plugins.subprocess, "run", side_effect=fake_run):
            package_plugins.build_plugins(["wallpaper-plugin-a", "wallpaper-plugin-b"], {"PATH": ""})

        self.assertEqual(len(calls), 1)
        cmd, cwd = calls[0]
        self.assertEqual(cwd, package_plugins.ROOT)
        self.assertEqual(
            cmd,
            [
                "cargo",
                "build",
                "--locked",
                "--profile",
                "wasm-release",
                "--target",
                package_plugins.TARGET,
                "-p",
                "wallpaper-plugin-a",
                "-p",
                "wallpaper-plugin-b",
            ],
        )

    def test_partition_plugin_batches_isolates_extra_dependency_features(self):
        plugin_a = self.root / "plugins/a"
        plugin_b = self.root / "plugins/b"
        plugin_c = self.root / "plugins/c"
        for directory in (plugin_a, plugin_b, plugin_c):
            directory.mkdir(parents=True, exist_ok=True)
        (plugin_a / "Cargo.toml").write_text(
            '[package]\nname = "wallpaper-plugin-a"\n\n[dependencies]\nserde_json = { workspace = true }\n',
            encoding="utf-8",
        )
        (plugin_b / "Cargo.toml").write_text(
            '[package]\nname = "wallpaper-plugin-b"\n\n[dependencies]\nserde_json = { workspace = true, features = ["raw_value"] }\n',
            encoding="utf-8",
        )
        (plugin_c / "Cargo.toml").write_text(
            '[package]\nname = "wallpaper-plugin-c"\n\n[dependencies]\nserde_json = { workspace = true }\n',
            encoding="utf-8",
        )
        self.assertEqual(
            package_plugins.partition_plugin_batches([plugin_a, plugin_b, plugin_c]),
            [
                ["wallpaper-plugin-a", "wallpaper-plugin-c"],
                ["wallpaper-plugin-b"],
            ],
        )


if __name__ == "__main__":
    unittest.main()
