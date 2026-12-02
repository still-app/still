# Official Platform Driver Packages

Platform drivers own OS-level display enumeration, wallpaper application, and desktop state snapshots. They have no Flutter dependency and speak the same [API 2 command protocol](../docs/PLATFORM_DRIVERS.md) as third-party native drivers. Still handles package integrity, trust authorization, probing, and selection.

- **Windows**: `IDesktopWallpaper` COM interface and per-monitor DPI-aware enumeration.
- **Linux**: GNOME, Cinnamon, MATE, UKUI, KDE Plasma, Xfce, LXQt, LXDE, COSMIC, Deepin, Wayland compositors (`hyprpaper`, `awww`/`swww`, `wpaperd`, Sway IPC, `zwlr_layer_shell_v1`, XDG Wallpaper Portal), X11 root-window tools, and user-configured commands (see [COMMANDS.md](linux/COMMANDS.md)).
- **macOS**: System JXA / AppKit (`NSWorkspace`) with CoreGraphics display UUID tracking and exact option restoration.

Each invocation receives explicit `argv` arguments and writes one JSON value to stdout; failures return a non-zero exit code and write diagnostics to stderr. Manifests declare maximum capabilities, and runtime `probe` may narrow them based on the active desktop session. Drivers do not download components or start background updaters.

## Building & Packaging

Build native Windows/Linux executables with CMake and stage platform assets before building the Flutter client:

```sh
cmake -S platform-drivers -B driver-build -DCMAKE_BUILD_TYPE=Release
cmake --build driver-build --config Release

# Windows:
python scripts/package_drivers.py --platform windows --windows driver-build/Release/still-platform-driver.exe
# Linux:
python scripts/package_drivers.py --platform linux --linux driver-build/still-platform-driver
# macOS (uses system JXA; no CMake or Swift toolchain required):
python scripts/package_drivers.py --platform macos
```

Verify staged packages:

```sh
python scripts/check_drivers.py --platform <windows|linux|macos>
```

On macOS, run `python3 platform-drivers/macos/test_driver.py` to exercise read-only JXA/AppKit display queries.

## References

- [Microsoft `IDesktopWallpaper`](https://learn.microsoft.com/en-us/windows/win32/api/shobjidl_core/nn-shobjidl_core-idesktopwallpaper)
- [Windows `GetDpiForWindow`](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-getdpiforwindow)
- [Apple `NSWorkspace.setDesktopImageURL(_:for:options:)`](https://developer.apple.com/documentation/appkit/nsworkspace/setdesktopimageurl(_:for:options:))
