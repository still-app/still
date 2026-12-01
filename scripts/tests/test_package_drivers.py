from pathlib import Path
import json
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_drivers
import package_drivers


def _elf_fixture(machine: int = 62) -> bytes:
    return b'\x7fELF\x02\x01\x01' + (b'\x00' * 9) + struct.pack('<HH', 2, machine)


def _pe_fixture(machine: int = 0x8664) -> bytes:
    return b'MZ' + (b'\x00' * 58) + struct.pack('<I', 0x40) + b'PE\0\0' + struct.pack('<H', machine)


class DriverPackageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.default = self.root / 'apps/wallpaper-flutter/assets/bundled-drivers'
        source = package_drivers.ROOT
        (self.root / 'LICENSE').write_bytes((source / 'LICENSE').read_bytes())
        resources = self.root / 'platform-drivers/linux'
        resources.mkdir(parents=True)
        for name in ('configuration.schema.json', 'command-templates.json'):
            (resources / name).write_bytes((source / 'platform-drivers/linux' / name).read_bytes())
        self.linux = self.root / 'driver-linux'
        self.windows = self.root / 'driver-windows.exe'
        self.linux.write_bytes(_elf_fixture(62))
        self.windows.write_bytes(_pe_fixture(0x8664))
        for name, value in (('ROOT', self.root), ('DESTINATION', self.default)):
            setting = patch.object(package_drivers, name, value)
            setting.start()
            self.addCleanup(setting.stop)

    def package(self, platform, destination=None):
        arguments = ['package_drivers.py', '--platform', platform,
                     '--' + platform, str(getattr(self, platform))]
        if destination is not None:
            arguments += ['--destination', str(destination)]
        with patch.object(sys, 'argv', arguments):
            package_drivers.main()
        return destination or self.default

    def files(self, destination):
        return {p.relative_to(destination).as_posix(): p.read_bytes()
                for p in destination.rglob('*') if p.is_file()}

    def test_linux_manifest_timeouts_resources_and_integrity(self):
        destination = self.package('linux', self.root / 'review/bundled-drivers')
        self.assertEqual(check_drivers.verify(destination, 'linux'), 1)
        catalog = json.loads((destination / 'catalog.json').read_text())
        entry, = catalog['drivers']
        self.assertEqual(entry['version'], '0.4.0')
        self.assertEqual(set(entry['files']), {
            'driver', 'driver.json', 'configuration.schema.json', 'command-templates.json', 'LICENSE'})
        manifest = json.loads((destination / (entry['assetPrefix'] + 'driver.json')).read_text())
        self.assertEqual(manifest['platforms'], ['linux'])
        for name in ('setDesktop', 'setLockScreen'):
            self.assertEqual(manifest['commands'][name]['timeoutSeconds'], 45)
        self.assertNotIn('timeoutSeconds', manifest['commands']['probe'])
        self.assertNotIn('timeoutSeconds', manifest['commands']['restoreDesktopState'])

    def test_private_linux_stage_preserves_default_windows_bundle(self):
        self.package('windows')
        before = self.files(self.default)
        private = self.package('linux', self.root / 'review/bundled-drivers')
        self.assertEqual(self.files(self.default), before)
        self.assertEqual(check_drivers.verify(self.default, 'windows'), 1)
        self.assertEqual(check_drivers.verify(private, 'linux'), 1)
        manifest = json.loads(before['packages/org.still.platform.windows__driver.json'])
        self.assertNotIn('setLockScreen', manifest['commands'])
        self.assertNotIn('timeoutSeconds', manifest['commands']['setDesktop'])

    def test_replacement_rolls_back_after_publication_failure(self):
        destination = self.package('linux', self.root / 'review/bundled-drivers')
        before = self.files(destination)
        rename = Path.rename

        def fail_stage(path, target):
            if path.name.startswith('driver-resources-'):
                raise OSError('simulated publication failure')
            return rename(path, target)

        with patch.object(Path, 'rename', fail_stage), self.assertRaises(OSError):
            self.package('linux', destination)
        self.assertEqual(self.files(destination), before)
        self.assertFalse(destination.with_name(destination.name + '.previous').exists())

    def test_foreign_output_is_not_replaced(self):
        destination = self.root / 'personal-files'
        destination.mkdir()
        marker = destination / 'keep.txt'
        marker.write_text('keep')
        with self.assertRaises(SystemExit):
            self.package('linux', destination)
        self.assertEqual(marker.read_text(), 'keep')

    def test_wrong_platform_binary_keeps_existing_package(self):
        destination = self.package('linux', self.root / 'review/bundled-drivers')
        before = self.files(destination)
        self.linux.write_bytes(self.windows.read_bytes())
        with self.assertRaises(SystemExit):
            self.package('linux', destination)
        self.assertEqual(self.files(destination), before)

    def test_detects_arm64_pe_and_elf_architectures(self):
        self.linux.write_bytes(_elf_fixture(183))
        self.windows.write_bytes(_pe_fixture(0xAA64))
        linux_dest = self.package('linux', self.root / 'review/linux-arm64')
        win_dest = self.package('windows', self.root / 'review/windows-arm64')
        linux_manifest = json.loads((linux_dest / 'packages/org.still.platform.linux__driver.json').read_text())
        win_manifest = json.loads((win_dest / 'packages/org.still.platform.windows__driver.json').read_text())
        self.assertEqual(linux_manifest['architectures'], ['arm64'])
        self.assertEqual(win_manifest['architectures'], ['arm64'])


if __name__ == '__main__':
    unittest.main()
