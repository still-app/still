import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import export_oss_repos as exporter


class CloudExporterTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name) / 'source';self.root.mkdir()
        app = self.root / 'apps/still-cloud';(app/'src').mkdir(parents=True);(app/'migrations').mkdir()
        (self.root/'Cargo.toml').write_text('[workspace]\nmembers=["apps/still-cloud"]\n[workspace.package]\nversion="0.1.0"\nedition="2024"\nrust-version="1.88"\n[workspace.dependencies]\n')
        (app/'Cargo.toml').write_text('[package]\nname="still-cloud"\nversion.workspace=true\nedition.workspace=true\nrust-version.workspace=true\nlicense="AGPL-3.0-only"\n[dependencies]\n')
        (self.root/'Cargo.lock').write_text('version = 4\n[[package]]\nname="still-cloud"\nversion="0.1.0"\n[[package]]\nname="private-worker"\nversion="9.9.0"\n')
        (app/'src/main.rs').write_text('fn main() {}\n');(app/'migrations/001.sql').write_text('SELECT 1;\n')
        (app/'LICENSE').write_text('GNU AFFERO GENERAL PUBLIC LICENSE\n'+('test-only license fixture\n'*1400)+'END OF TERMS AND CONDITIONS\n')
        (app/'README.md').write_text('do not copy monorepo README or unpublished marketing')
        (self.root/'website').mkdir();(self.root/'website/secret').write_text('private website')
        (self.root/'.env').write_text('private root password')
        self.source_patch = patch.object(exporter,'ROOT',self.root);self.source_patch.start()

    def tearDown(self):
        self.source_patch.stop();self.temporary.cleanup()

    def output(self,name='bundle'):return Path(self.temporary.name)/name

    def test_actual_standalone_metadata_prunes_without_upgrading_or_copying_private_files(self):
        expected = hashlib.sha256((self.root/'Cargo.lock').read_bytes()).hexdigest()
        out = self.output();exporter.export_cloud(out,'unpublished-label',dry_run=False)
        lock = tomllib.loads((out/'Cargo.lock').read_text())
        self.assertEqual([(p['name'],p['version']) for p in lock['package']],[('still-cloud','0.1.0')])
        self.assertEqual(hashlib.sha256((self.root/'Cargo.lock').read_bytes()).hexdigest(),expected)
        for name in ['Cargo.toml','Cargo.lock','Dockerfile','docker-compose.yml','.env.example','Caddyfile','README.md','LICENSE','src/main.rs','migrations/001.sql']:
            self.assertTrue((out/name).is_file(),name)
        self.assertEqual(tomllib.loads((out/'Cargo.toml').read_text())['workspace']['resolver'],'2')
        self.assertFalse((out/'website').exists());self.assertFalse((out/'deploy').exists());self.assertFalse((out/'.env').exists())
        docker=(out/'Dockerfile').read_text();self.assertIn('COPY LICENSE /usr/share/licenses/still-cloud/LICENSE',docker)
        self.assertIn('ARG CARGO_BUILD_JOBS=2',docker);self.assertNotIn('apps/still-cloud',docker)
        compose=(out/'docker-compose.yml').read_text();self.assertIn('context: .',compose);self.assertNotIn('../../..',compose)
        readme=(out/'README.md').read_text(encoding='utf-8');self.assertNotIn('https://github.com/',readme)
        self.assertNotIn('deploy/still-cloud',readme);self.assertNotIn('do not copy monorepo',readme)

    def test_existing_output_is_never_deleted_or_overwritten(self):
        out=self.output();out.mkdir();sentinel=out/'keep';sentinel.write_text('user data')
        with patch.object(sys,'argv',['export','--only','cloud','--output',str(out)]), patch.object(exporter,'export_cloud') as export:
            with self.assertRaises(SystemExit) as error:exporter.main()
            self.assertEqual(error.exception.code,2);export.assert_not_called()
        self.assertEqual(sentinel.read_text(),'user data')
        with self.assertRaises(FileExistsError):exporter.export_cloud(out,'label',dry_run=False)

    def test_cli_cloud_only_does_not_export_other_repositories(self):
        out=self.output()
        with patch.object(sys,'argv',['export','--only','cloud','--output',str(out)]), \
             patch.object(exporter,'align_cloud_lockfile'),patch.object(exporter,'export_desktop',side_effect=AssertionError('desktop')), \
             patch.object(exporter,'export_ops',side_effect=AssertionError('private ops')),patch.object(exporter,'export_org_profile',side_effect=AssertionError('profile')):
            exporter.main()
        self.assertTrue((out/'still-cloud/README.md').is_file());self.assertEqual([p.name for p in out.iterdir()],['still-cloud'])

    def test_dry_run_does_not_write_or_execute_cargo(self):
        out=self.output()
        with patch.object(exporter,'align_cloud_lockfile') as metadata:
            self.assertGreater(exporter.export_cloud(out,'label',dry_run=True),0);metadata.assert_not_called()
        self.assertFalse(out.exists())

    def test_license_summary_is_rejected_before_writing(self):
        (self.root/'apps/still-cloud/LICENSE').write_text('AGPL commercial summary')
        with self.assertRaisesRegex(ValueError,'complete AGPL'):exporter.export_cloud(self.output(),'label',dry_run=False)
        self.assertFalse(self.output().exists())

    def test_manifest_keeps_workspace_versions_and_combines_selected_features(self):
        root=self.root/'Cargo.toml';root.write_text(root.read_text()+'reqwest={version="0.12",default-features=false,features=["json"]}\n')
        app=self.root/'apps/still-cloud/Cargo.toml';app.write_text(app.read_text()+'reqwest={workspace=true,features=["rustls-tls"]}\n')
        manifest=tomllib.loads(exporter.build_standalone_cloud_cargo_toml(root,app))
        self.assertEqual(manifest['dependencies']['reqwest'],{'version':'0.12','default-features':False,'features':['json','rustls-tls']})

    def test_lockfile_resolution_cannot_silently_upgrade(self):
        out=self.output();out.mkdir()
        def resolve(*args,**kwargs):
            (out/'Cargo.lock').write_text('version=4\n[[package]]\nname="still-cloud"\nversion="0.2.0"\n')
            return type('Result',(),{'returncode':0})()
        with patch.object(exporter.subprocess,'run',side_effect=resolve):
            with self.assertRaisesRegex(RuntimeError,'outside the source'):exporter.align_cloud_lockfile(out,self.root/'Cargo.lock')

    def test_output_symlink_is_rejected_without_following_or_deleting(self):
        target=self.output('target');target.mkdir();(target/'keep').write_text('safe');link=self.output('alias')
        try:link.symlink_to(target,target_is_directory=True)
        except OSError:self.skipTest('Symlinks unavailable in this Windows session')
        with self.assertRaises(FileExistsError):exporter.export_cloud(link,'label',dry_run=False)
        self.assertEqual((target/'keep').read_text(),'safe')


class DesktopAndOpsExporterTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name) / "source"
        self.root.mkdir()
        (self.root / "Cargo.toml").write_text(
            '[workspace]\nmembers = [\n  "crates/wallpaper-core",\n  "apps/still-cloud",\n]\n'
            '[workspace.dependencies]\naxum = "0.8"\nreqwest = "0.12"\ntokio = "1"\nserde = "1"\n',
            encoding="utf-8",
        )
        (self.root / "README.md").write_text("# Still\n", encoding="utf-8")
        (self.root / "docs/verification/2026-11-30").mkdir(parents=True)
        (self.root / "docs/verification/2026-11-30/RESULTS.md").write_text(
            "internal verification record\n", encoding="utf-8"
        )
        (self.root / "docs/public.md").write_text("public doc\n", encoding="utf-8")
        (self.root / "deploy/still-production/secrets").mkdir(parents=True)
        (self.root / "deploy/still-production/README.md").write_text("ops\n", encoding="utf-8")
        (self.root / "deploy/still-production/secrets/key.pem").write_text("secret\n", encoding="utf-8")
        (self.root / ".codex").mkdir()
        (self.root / ".codex/local.txt").write_text("private\n", encoding="utf-8")
        (self.root / "website").mkdir()
        (self.root / "website/index.astro").write_text("site\n", encoding="utf-8")
        self.source_patch = patch.object(exporter, "ROOT", self.root)
        self.source_patch.start()

    def tearDown(self):
        self.source_patch.stop()
        self.temporary.cleanup()

    def test_desktop_export_excludes_verification_ops_and_agent_trees(self):
        out = Path(self.temporary.name) / "desktop"
        exporter.export_desktop(out, "still-app", dry_run=False)
        self.assertTrue((out / "docs/public.md").is_file())
        self.assertFalse((out / "docs/verification").exists())
        self.assertFalse((out / "deploy/still-production").exists())
        self.assertFalse((out / ".codex").exists())
        self.assertFalse((out / "website").exists())
        cargo_text = (out / "Cargo.toml").read_text(encoding="utf-8")
        self.assertNotIn("apps/still-cloud", cargo_text)
        self.assertNotIn("axum =", cargo_text)
        self.assertNotIn("reqwest =", cargo_text)
        self.assertNotIn("tokio =", cargo_text)
        self.assertIn('serde = "1"', cargo_text)

    def test_desktop_export_aligns_lockfile_when_present(self):
        (self.root / "Cargo.lock").write_text(
            'version = 4\n[[package]]\nname = "wallpaper-core"\nversion = "0.1.0"\n',
            encoding="utf-8",
        )
        out = Path(self.temporary.name) / "desktop-locked"
        with patch.object(exporter, "align_desktop_lockfile") as align:
            exporter.export_desktop(out, "still-app", dry_run=False)
        align.assert_called_once_with(out, self.root / "Cargo.lock")

    def test_ops_export_includes_verification_and_excludes_secrets(self):
        out = Path(self.temporary.name) / "ops"
        exporter.export_ops(out, "still-app", dry_run=False)
        self.assertTrue((out / "docs/verification/2026-11-30/RESULTS.md").is_file())
        self.assertTrue((out / "deploy/still-production/README.md").is_file())
        self.assertFalse((out / "deploy/still-production/secrets/key.pem").exists())


if __name__=='__main__':unittest.main()
