"""Read-only acceptance checks against the actual macOS JXA/AppKit driver."""
import json
from pathlib import Path
import subprocess
import sys
import unittest


@unittest.skipUnless(sys.platform == 'darwin', 'requires the macOS JXA/AppKit runtime')
class NativeDriverTests(unittest.TestCase):
    def call(self, operation):
        driver = Path(__file__).with_name('driver')
        # Invoke the OS shell explicitly so a source checkout need not preserve
        # the executable mode. The driver still runs its actual osascript host.
        result = subprocess.run(['/bin/sh', str(driver), operation], check=True,
                                capture_output=True, text=True, timeout=30)
        return json.loads(result.stdout)

    def test_read_only_operations_exit_normally_and_display_ids_are_stable(self):
        probe = self.call('probe')
        self.assertEqual(probe['adapter'], 'macos-appkit')
        displays = self.call('listDisplays')
        self.assertEqual(probe['desktop'], bool(displays))
        ids = [display['id'] for display in displays]
        self.assertEqual(len(ids), len(set(ids)))
        for identity in ids:
            self.assertRegex(identity, r'^(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|display-[0-9]+)$')
        for _ in range(5):
            self.assertEqual([d['id'] for d in self.call('listDisplays')], ids)
        state = self.call('currentDesktopState')
        self.assertEqual(state['schemaVersion'], 1)
        self.assertEqual(state['restoration'], 'exact')
        self.assertEqual(state['scope'], 'per_display')
        self.assertTrue({d['id'] for d in state['displays']}.issubset(ids))
        wallpapers = self.call('currentDesktopWallpapers')
        self.assertTrue(set(wallpapers).issubset(ids))
        self.assertTrue(all(isinstance(path, str) and Path(path).is_absolute()
                            for path in wallpapers.values()))


if __name__ == '__main__':
    unittest.main()
