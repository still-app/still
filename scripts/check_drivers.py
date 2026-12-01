#!/usr/bin/env python3
"""Verify a system-specific runnable driver bundle before shipping Still."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

from package_drivers import DESTINATION, fingerprint


def verify(assets: Path, platform: str | None = None) -> int:
    catalog = json.loads((assets / 'catalog.json').read_text(encoding='utf-8'))
    if catalog.get('schemaVersion') != 1:
        raise ValueError('Unsupported bundled driver catalog')
    systems: set[str] = set()
    identities: set[str] = set()
    expected_paths = {assets / 'catalog.json'}
    for entry in catalog['drivers']:
        identifier = entry['id']
        if identifier in identities or '/' in identifier or '\\' in identifier or identifier in ('.', '..'):
            raise ValueError('Invalid or duplicate bundled driver identity')
        identities.add(identifier)
        actual = {}
        prefix = entry['assetPrefix']
        for name in entry['files']:
            path = assets / (prefix + name)
            if not path.resolve().is_relative_to(assets.resolve()):
                raise ValueError('Bundled resource escapes its directory')
            if path.is_symlink():
                raise ValueError(f'Linked bundled resource: {path}')
            actual[name] = path.read_bytes()
            expected_paths.add(path)
        hashes = {name: hashlib.sha256(data).hexdigest() for name, data in sorted(actual.items())}
        if hashes != entry['files'] or fingerprint(actual) != entry['fingerprint']:
            raise ValueError(f'Bundled driver integrity mismatch: {identifier}')
        manifest = json.loads(actual['driver.json'])
        if manifest['id'] != identifier or manifest['version'] != entry['version']:
            raise ValueError(f'Bundled driver manifest mismatch: {identifier}')
        if manifest['apiVersion'] != 2 or 'probe' not in manifest['commands']:
            raise ValueError(f'Bundled driver has no runtime probe: {identifier}')
        for command in manifest['commands'].values():
            if command['executable'] not in actual:
                raise ValueError(f'Missing runnable driver: {identifier}')
        declared_platforms = manifest['platforms']
        if len(declared_platforms) != 1:
            raise ValueError(f'Expected one platform per official resource package: {identifier}')
        magic = {'windows': b'MZ', 'linux': b'\x7fELF', 'macos': b'#!'}[declared_platforms[0]]
        if not actual[entry['executable']].startswith(magic):
            raise ValueError(f'Driver is not a runnable platform resource: {identifier}')
        systems.update(declared_platforms)
    if len(systems) != 1 or (platform is not None and systems != {platform}):
        raise ValueError('Each application bundle must contain only its own system driver')
    if {path for path in assets.rglob('*') if path.is_file()} != expected_paths:
        raise ValueError('Undeclared or foreign-system files in bundled driver assets')
    return len(identities)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--assets', type=Path, default=DESTINATION)
    parser.add_argument('--platform', choices=['windows', 'macos', 'linux'])
    args = parser.parse_args()
    print(f'Validated {verify(args.assets, args.platform)} system-specific platform driver packages')
