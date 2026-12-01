from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check


class CheckDocsTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        (self.root / "docs").mkdir()
        (self.root / "docs/target.md").write_text("# Target\n", encoding="utf-8")
        (self.root / "README.md").write_text(
            "[ok](docs/target.md)\n[web](https://example.invalid)\n[mail](mailto:hi@example.invalid)\n[anchor](#top)\n",
            encoding="utf-8",
        )

    def tearDown(self):
        self.temporary.cleanup()

    def test_valid_relative_and_external_links_pass(self):
        check.check_docs(self.root)

    def test_windows_drive_path_link_is_rejected(self):
        (self.root / "docs/bad.md").write_text(
            "[leak](C:/Users/alice/.codex/skill.md)\n", encoding="utf-8"
        )
        with self.assertRaises(SystemExit) as ctx:
            check.check_docs(self.root)
        self.assertIn("forbidden local path link", str(ctx.exception))

    def test_file_uri_link_is_rejected(self):
        (self.root / "docs/bad.md").write_text(
            "[leak](file:///etc/passwd)\n", encoding="utf-8"
        )
        with self.assertRaises(SystemExit) as ctx:
            check.check_docs(self.root)
        self.assertIn("forbidden local path link", str(ctx.exception))

    def test_missing_relative_link_is_rejected(self):
        (self.root / "docs/bad.md").write_text(
            "[broken](missing.md)\n", encoding="utf-8"
        )
        with self.assertRaises(SystemExit) as ctx:
            check.check_docs(self.root)
        self.assertIn("missing link target", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
