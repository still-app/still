#!/usr/bin/env python3
"""Stage only the target system's runnable driver for its application bundle."""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import struct
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DESTINATION = ROOT / 'apps/wallpaper-flutter/assets/bundled-drivers'

SUPPORTED_ARCHS = ('x64', 'arm64', 'ia32', 'arm', 'riscv64')
DRIVER_VERSIONS = {'windows': '0.2.0', 'linux': '0.4.0', 'macos': '0.2.1'}


def detect_binary_arch(platform: str, data: bytes) -> str:
    """Detect the CPU architecture from a PE (Windows) or ELF (Linux) header."""
    if platform == 'windows':
        if len(data) < 0x40 or not data.startswith(b'MZ'):
            raise SystemExit('Expected a valid PE binary for Windows')
        pe_offset = struct.unpack_from('<I', data, 0x3C)[0]
        if pe_offset + 6 > len(data) or data[pe_offset:pe_offset + 4] != b'PE\0\0':
            raise SystemExit('Invalid PE header in Windows driver binary')
        machine = struct.unpack_from('<H', data, pe_offset + 4)[0]
        pe_map = {
            0x8664: 'x64',
            0xAA64: 'arm64',
            0x014C: 'ia32',
            0x01C4: 'arm',
            0x5064: 'riscv64',
        }
        if machine not in pe_map:
            raise SystemExit(f'Unsupported Windows PE machine architecture: 0x{machine:04x}')
        return pe_map[machine]
    if platform == 'linux':
        if len(data) < 20 or not data.startswith(b'\x7fELF'):
            raise SystemExit('Expected a valid ELF binary for Linux')
        endian = '<' if data[5] == 1 else '>'
        e_machine = struct.unpack_from(endian + 'H', data, 18)[0]
        elf_map = {
            62: 'x64',
            183: 'arm64',
            3: 'ia32',
            40: 'arm',
            243: 'riscv64',
        }
        if e_machine not in elf_map:
            raise SystemExit(f'Unsupported Linux ELF machine architecture: {e_machine}')
        return elf_map[e_machine]
    raise SystemExit(f'Cannot detect binary architecture for platform: {platform}')


def fingerprint(files: dict[str, bytes]) -> str:
    digest = hashlib.sha256()
    for name, data in sorted(files.items()):
        digest.update(json.dumps({'path': name, 'size': len(data)},
                                 separators=(',', ':'), ensure_ascii=False).encode())
        digest.update(b'\0' + data + b'\0')
    return digest.hexdigest()


def staging_destination(path: Path) -> Path:
    if path.is_symlink():
        raise SystemExit('Driver output must not be a symbolic link')
    destination = path.resolve()
    if destination == ROOT.resolve() or destination in ROOT.resolve().parents:
        raise SystemExit('Driver output must be a dedicated bundle directory')
    if destination.exists():
        if not destination.is_dir():
            raise SystemExit('Driver output is not a directory')
        if any(destination.iterdir()):
            # Publication may replace only a complete existing driver bundle,
            # never an arbitrary directory supplied through --destination.
            from check_drivers import verify
            try:
                verify(destination)
            except (KeyError, OSError, TypeError, ValueError) as error:
                raise SystemExit(f'Driver output requires inspection: {destination}: {error}') from error
    return destination


def remove_staging(path: Path, parent: Path) -> None:
    if path.is_symlink() or path.resolve().parent != parent.resolve():
        raise SystemExit(f'Driver staging path escaped its output parent: {path}')
    shutil.rmtree(path)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', choices=['windows', 'linux', 'macos'],
                        default={'win32': 'windows', 'darwin': 'macos'}.get(sys.platform, 'linux'))
    parser.add_argument('--windows', type=Path,
                        help='Statically linked Windows Release driver')
    parser.add_argument('--linux', type=Path,
                        help='Linux Release driver')
    parser.add_argument('--arch', choices=SUPPORTED_ARCHS, action='append',
                        help='Target architecture(s); defaults to auto-detecting from the PE/ELF binary')
    parser.add_argument('--destination', type=Path, default=DESTINATION,
                        help='Dedicated driver bundle output (defaults to application assets)')
    args = parser.parse_args()
    destination = staging_destination(args.destination)
    if args.platform == 'macos':
        payload = {name: (ROOT / 'platform-drivers/macos' / name).read_bytes()
                   for name in ('driver', 'driver.js')}
        architectures = list(dict.fromkeys(args.arch)) if args.arch else ['x64', 'arm64']
    else:
        binary = getattr(args, args.platform)
        if binary is None:
            parser.error(f'--{args.platform} is required for this target')
        data = binary.read_bytes()
        if not data.startswith(b'MZ' if args.platform == 'windows' else b'\x7fELF'):
            raise SystemExit('Expected a runnable PE or ELF resource for the selected platform')
        detected_arch = detect_binary_arch(args.platform, data)
        if args.arch:
            architectures = list(dict.fromkeys(args.arch))
            if detected_arch not in architectures:
                raise SystemExit(
                    f'Binary architecture ({detected_arch}) does not match --arch ({", ".join(architectures)})'
                )
        else:
            architectures = [detected_arch]
        payload = {'driver.exe' if args.platform == 'windows' else 'driver': data}
        if args.platform == 'linux':
            payload.update({name: (ROOT / 'platform-drivers/linux' / name).read_bytes()
                            for name in ('configuration.schema.json', 'command-templates.json')})
    destination.parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix='driver-resources-', dir=destination.parent))
    entries = []
    for system in [args.platform]:
        identifier = 'org.still.platform.' + system
        executable = 'driver.exe' if system == 'windows' else 'driver'
        operations = {op: {'executable': executable, 'arguments': [op]}
                      for op in ('probe', 'listDisplays', 'currentDesktopWallpapers',
                                 'currentLockScreenWallpaper', 'currentDesktopState')}
        operations['restoreDesktopState'] = {'executable': executable,
                                            'arguments': ['restoreDesktopState', '{snapshot}']}
        operations['setDesktop'] = {'executable': executable,
                                   'arguments': ['setDesktop', '{image}', '{placement}', '{display}']}
        if system == 'linux':
            operations['setDesktop']['timeoutSeconds'] = 45
            operations['setLockScreen'] = {'executable': executable,
                                          'arguments': ['setLockScreen', '{image}'],
                                          'timeoutSeconds': 45}
        manifest = {
            'apiVersion': 2, 'id': identifier,
            'name': 'Still ' + {'windows': 'Windows', 'linux': 'Linux', 'macos': 'macOS'}[system],
            'version': DRIVER_VERSIONS[system], 'platforms': [system], 'architectures': architectures,
            'sessionEnvironment': True,
            'capabilities': {'desktop': True, 'lockScreen': system == 'linux',
                             'perDisplay': True,
                             'placements': ['fill', 'fit', 'stretch', 'center'] +
                             ([] if system == 'macos' else ['tile'])},
            'commands': operations,
        }
        if system == 'linux':
            manifest['configuration'] = {
                'schemaVersion': 1, 'kind': 'command', 'file': 'configuration.json',
                'schemaFile': 'configuration.schema.json', 'templatesFile': 'command-templates.json',
            }
        payload['driver.json'] = (json.dumps(manifest, ensure_ascii=False, indent=2) + '\n').encode()
        payload['LICENSE'] = (ROOT / 'LICENSE').read_bytes()
        directory = stage / 'packages'
        directory.mkdir(parents=True, exist_ok=True)
        for name, data in payload.items():
            (directory / (identifier + '__' + name)).write_bytes(data)
        entries.append({'id': identifier, 'version': manifest['version'],
                        'fingerprint': fingerprint(payload), 'executable': executable,
                        'assetPrefix': 'packages/' + identifier + '__',
                        'files': {name: hashlib.sha256(data).hexdigest()
                                  for name, data in sorted(payload.items())}})
    (stage / 'catalog.json').write_text(
        json.dumps({'schemaVersion': 1, 'drivers': entries}, indent=2) + '\n', encoding='utf-8')
    backup = destination.with_name(destination.name + '.previous')
    if backup.exists():
        raise SystemExit(f'Previous driver staging backup requires inspection: {backup}')
    try:
        if destination.exists():
            destination.rename(backup)
        stage.rename(destination)
    except BaseException:
        if backup.exists() and not destination.exists():
            backup.rename(destination)
        raise
    finally:
        if stage.exists():
            remove_staging(stage, destination.parent)
    if backup.exists():
        remove_staging(backup, destination.parent)
    print(f'Staged {args.platform} driver in {destination} ({sum(p.stat().st_size for p in destination.rglob("*") if p.is_file()):,} bytes); no other system binaries included')


if __name__ == '__main__':
    main()
