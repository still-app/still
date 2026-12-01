# Official platform driver packages

These programs own desktop integration. They have no Flutter dependency and use
the same bounded command protocol as installed native drivers. The application
is responsible for package integrity, authorization, runtime selection and calls.

Windows uses IDesktopWallpaper and per-monitor DPI-aware display enumeration.
Linux retains GNOME/Cinnamon, Plasma and running awww/swww support, with GDK plus
X11/Wayland connector identities, plus optional user-configured wallpaper commands.
macOS uses the OS-provided JXA/AppKit runtime; Intel native setting and restoration
have been verified, with arm64 execution and physical multi-screen checks pending.

Each operation receives individual command arguments and writes one JSON value
to standard output; failures use a nonzero exit code and standard error. API 2
adds a runtime `probe`, JSON lock-screen results and explicit session-environment
access. The manifest declares the maximum capabilities; probe results may only
reduce them. Drivers do not download components or start persistent daemons.

Build native programs with CMake in this directory. Each application release
contains only its own system's driver. Prepare resources before Flutter builds:

```sh
cmake -S platform-drivers -B driver-build -DCMAKE_BUILD_TYPE=Release
cmake --build driver-build --config Release
# Windows:
python scripts/package_drivers.py --platform windows --windows driver-build/Release/still-platform-driver.exe
# Linux:
python scripts/package_drivers.py --platform linux --linux driver-build/still-platform-driver
# macOS uses system JXA; neither CMake nor a Swift toolchain is needed:
python scripts/package_drivers.py --platform macos
```

Run `python scripts/check_drivers.py --platform <system>` to verify resources.
On macOS, `python3 platform-drivers/macos/test_driver.py` exercises the real
JXA/AppKit read-only operations and repeated display identity queries. macOS
driver 0.2.1 avoids explicitly releasing the opaque display UUID reference,
which crashed these operations on Intel macOS 15.8.3. Four native placements
and exact restoration were rechecked there; Apple Silicon execution is pending.
See [the public protocol](../docs/PLATFORM_DRIVERS.md) for authorization and
runtime behavior. The Linux configuration UI supports templates, separate
arguments, explicit confirmation and real testing through Still's image pipeline;
see [Linux command configuration](linux/COMMANDS.md) for capability limits and
tested scope. Broader desktop validation and CLI adapter migration remain open.

References: [Microsoft IDesktopWallpaper](https://learn.microsoft.com/en-us/windows/win32/api/shobjidl_core/nn-shobjidl_core-idesktopwallpaper),
[DPI-aware window query](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-getdpiforwindow),
[AppKit wallpaper API](https://developer.apple.com/documentation/appkit/nsworkspace/setdesktopimageurl(_:for:options:)).
