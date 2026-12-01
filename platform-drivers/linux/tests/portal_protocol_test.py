#!/usr/bin/env python3
"""Run inside dbus-run-session; this checks the portal protocol, not a DE backend."""
from pathlib import Path
import base64
import json
import os
import subprocess
import sys


def main():
    driver, image, root = map(Path, sys.argv[1:])
    root.mkdir(parents=True, exist_ok=True)
    root.chmod(0o700)
    if not image.exists():
        image.write_bytes(base64.b64decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a5yoAAAAASUVORK5CYII='))
    environment = dict(os.environ, XDG_SESSION_TYPE='wayland',
                       XDG_CURRENT_DESKTOP='still-portal-protocol-test',
                       XDG_RUNTIME_DIR=str(root), WAYLAND_DISPLAY='unavailable')
    for name in ('DISPLAY', 'SWAYSOCK', 'HYPRLAND_INSTANCE_SIGNATURE'):
        environment.pop(name, None)
    for code in (0, 2):
        report = root / f'portal-{code}.json'
        server = subprocess.Popen([sys.executable, str(Path(__file__).with_name('portal_fixture.py')),
                                   str(code), str(report)], stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True, env=environment)
        try:
            assert server.stdout.readline().strip() == 'READY'
            result = subprocess.run([str(driver), 'setDesktop', str(image), 'fill', 'all'],
                                    capture_output=True, text=True, env=environment, timeout=8)
            assert (result.returncode == 0) == (code == 0), result.stderr
            evidence = json.loads(report.read_text())
            assert evidence == dict(method='SetWallpaperFile', fd_png=True,
                                    response=code, set_on='background'), evidence
        finally:
            server.terminate()
            server.communicate(timeout=3)
    print('Portal local-file FD and delayed success/rejection response regressions passed')


if __name__ == '__main__':
    main()
