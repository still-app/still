#!/usr/bin/env python3
"""Run native overlay regressions on an explicitly selected isolated X11 session."""
import argparse
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--display', required=True, help='Isolated X11 display with a running window manager')
    parser.add_argument('--composited', choices=['0', '1'], required=True)
    parser.add_argument('--overlay', type=Path, required=True, help='Verified Release Flutter Linux overlay')
    args = parser.parse_args()
    overlay = args.overlay.resolve()
    subprocess.run(['python3', str(ROOT / 'scripts/build_linux_flutter.py'),
                    '--verify-overlay', str(overlay)], check=True)
    flags = shlex.split(subprocess.check_output(
        ['pkg-config', '--cflags', '--libs', 'gtk+-3.0', 'x11', 'xext'], text=True))
    with tempfile.TemporaryDirectory(prefix='still-native-widgets-') as temporary:
        executable = Path(temporary) / 'desktop_widgets_test'
        subprocess.run([
            'clang++', '-std=c++14', '-Wall', '-Wextra', '-Wno-unused-parameter', '-Werror',
            str(ROOT / 'apps/wallpaper-flutter/linux/runner/tests/desktop_widgets_test.cc'),
            '-I' + str(overlay), *flags, '-L' + str(overlay / 'lib'),
            '-lflutter_linux_gtk', '-Wl,-rpath,' + str(overlay / 'lib'), '-o', str(executable),
        ], check=True)
        env = dict(os.environ, DISPLAY=args.display, GDK_BACKEND='x11',
                   STILL_TEST_COMPOSITED=args.composited)
        return subprocess.run([str(executable)], env=env, check=False).returncode


if __name__ == '__main__':
    raise SystemExit(main())
