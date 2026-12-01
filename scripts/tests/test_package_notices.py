import hashlib
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from package_notices import ROOT, dependency_packages


class NativeNoticeTests(unittest.TestCase):
    def test_locked_native_notices_include_adapted_code_and_tls_licenses(self):
        notice = (ROOT / "THIRD_PARTY_NOTICES.txt").read_text(encoding="utf-8")
        lock = hashlib.sha256((ROOT / "Cargo.lock").read_bytes()).hexdigest()
        self.assertIn(f"Cargo.lock SHA256: {lock}", notice,
                      "Regenerate locked notices with python scripts/package_notices.py")
        amd = (ROOT / "crates/wallpaper-flutter-bridge/src/enhancement/AMD-FSR-LICENSE.txt")
        self.assertIn(amd.read_text(encoding="utf-8"), notice)
        for required in ("=== rcgen 0.14.10 ===", "=== x509-parser 0.18.1 ===",
                         "Copyright (c) 2019-2026 est31", "Copyright (c) 2017 Pierre Chifflier",
                         "=== ring 0.17.14 ===", "LICENSE-BoringSSL", "third_party/fiat/LICENSE"):
            self.assertIn(required, notice)

    def test_native_dependency_walk_excludes_development_but_keeps_build_dependencies(self):
        packages = [{"id": name, "name": "wallpaper-flutter-bridge" if name == "host" else name,
                     "source": None if name == "host" else "registry"}
                    for name in ("host", "runtime", "build", "development", "transitive")]

        def edge(name, kind=None):
            return {"pkg": name, "dep_kinds": [{"kind": kind}]}

        nodes = [{"id": "host", "deps": [edge("runtime"), edge("build", "build"), edge("development", "dev")]},
                 {"id": "runtime", "deps": [edge("transitive")]},
                 *[{"id": name, "deps": []} for name in ("build", "development", "transitive")]]
        actual = dependency_packages({"packages": packages, "resolve": {"nodes": nodes}})
        self.assertEqual(set(actual), {"runtime", "build", "transitive"})


if __name__ == "__main__":
    unittest.main()
