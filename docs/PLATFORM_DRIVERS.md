# Still Platform Driver Protocol

Platform drivers are standalone native packages (manifest + executable) responsible for display enumeration, wallpaper application, and desktop state snapshots. The Flutter host manages discovery, integrity verification, authorization, probing, selection, and invocation.

Drivers receive prepared local image paths and never read source configurations or credentials. Because drivers execute native OS/desktop APIs, **they run outside the WebAssembly sandbox** and follow an explicit trust boundary.

## Installation, Selection & Trust

- Drivers live in `StillData/drivers/<id>/` with isolated driver data under `StillData/driver-data/<id>/` (managed via **Displays -> Platform Adapter**).
- **Automatic mode** probes only bundled official drivers matching the host OS and process architecture that pass package integrity checks. Runtime `probe` output may narrow — never expand — manifest-declared capabilities.
- **Manual mode** pins a specific driver ID; if it fails, the host reports the error instead of silently falling back.
- Selection is persisted in `permissions/active-platform-driver.json` (schema v2: `automatic`, `manual`, `disabled`).
- **Third-party drivers** require explicit user review and authorization bound to a SHA-256 fingerprint over all package relative paths, file sizes, and contents. Any file modification invalidates authorization. Packages are limited to 512 files, 64 MiB total, 256 KiB manifest, and zero symlinks.

## API 2 Manifest

```json
{
  "apiVersion": 2,
  "id": "org.example.still.desktop",
  "name": "Example desktop driver",
  "version": "1.0.0",
  "platforms": ["linux"],
  "architectures": ["x64", "arm64"],
  "sessionEnvironment": true,
  "capabilities": {
    "desktop": true,
    "lockScreen": false,
    "perDisplay": true,
    "placements": ["fill", "fit"]
  },
  "commands": {
    "probe": { "executable": "driver", "arguments": ["probe"] },
    "listDisplays": { "executable": "driver", "arguments": ["listDisplays"] },
    "currentDesktopWallpapers": { "executable": "driver", "arguments": ["currentDesktopWallpapers"] },
    "currentLockScreenWallpaper": { "executable": "driver", "arguments": ["currentLockScreenWallpaper"] },
    "setDesktop": {
      "executable": "driver",
      "arguments": ["setDesktop", "{image}", "{placement}", "{display}"],
      "timeoutSeconds": 15
    }
  }
}
```

`probe` is required in API 2. Supported platforms: `windows`, `linux`, `macos`. Supported architectures: `x64`, `arm64`, `ia32`, `arm`, `riscv64`. Unknown commands, unknown placeholders, paths escaping the package directory, or out-of-range timeouts invalidate the manifest.

## Invocation & Return Payloads

The host executes binaries directly with argument vectors (never shell interpolation). Placeholders: `{image}` (absolute path), `{placement}` (`fill`, `fit`, `stretch`, `center`, `tile`), `{display}` (stable display ID or empty string for all displays).

Commands write a single JSON value to stdout and diagnostics to stderr; non-zero exit indicates failure. Timeouts are bounded to 1–120 s, stdout to 1 MiB, stderr to 256 KiB.

| Command | JSON Output |
| --- | --- |
| `probe` | `{"adapter": "example-session", "desktop": true, "lockScreen": false, "perDisplay": false, "placements": ["fill"], "limitation": null}` |
| `listDisplays` | `[{"id": "DP-1", "name": "Studio", "width": 5120, "height": 2880, "scale": 2, "isPrimary": true, "legacyIds": []}]` |
| `currentDesktopWallpapers` | `{"DP-1": "/absolute/image.png"}` or `{}` |
| `currentLockScreenWallpaper` | Absolute path string or `null` |
| `setDesktop` / `setLockScreen` | `null` on success |
| `currentDesktopState` *(optional)* | Versioned native state snapshot (below) |
| `restoreDesktopState` *(optional)* | Accepts `{snapshot}` private JSON file path; returns `null` on success |

### Native Desktop Snapshots

```json
{
  "schemaVersion": 1,
  "adapter": "example-session",
  "restoration": "exact",
  "scope": "per_display",
  "displays": [{ "id": "DP-1", "imagePath": "/absolute/image.png", "options": {} }],
  "sharedOptions": {}
}
```

- `scope: "all"` signals that restoring native options affects all monitors (e.g., Windows global wallpaper position and background color); `per_display` allows per-monitor restoration (e.g., macOS AppKit scaling/clipping/color).
- `restoration: "image_only"` explicitly informs the host that native options cannot be restored.
- Snapshots are passed in temporary `0600` files, bound to driver ID and package fingerprint, and verified against live state before undo to avoid overwriting external desktop changes.

## Execution Environment

The host sets `STILL_PLATFORM_DRIVER_API` and `STILL_PLATFORM_DRIVER_DATA` and points temporary directories to the driver's private `tmp/`. Declaring `sessionEnvironment: true` (part of the trust fingerprint) passes the minimal desktop session variables needed to talk to the display server, D-Bus, and XDG configuration without leaking unrelated application credentials.

## Bundled Official Drivers

| Platform | Implementation |
| --- | --- |
| Windows x64 | Standalone C++ `IDesktopWallpaper` COM executable (static CRT, physical pixel dimensions & DPI) |
| Linux x64/arm64 | Standalone C++ GTK/Wayland/X11 driver supporting GNOME, Cinnamon, KDE Plasma, Hyprland, Niri, Sway, COSMIC, Wayfire, Xfce, `awww`/`swww`, `swaybg`, and user-configured commands (see [COMMANDS.md](../platform-drivers/linux/COMMANDS.md)) |
| macOS Universal | System JXA / AppKit driver (`NSWorkspace`, CoreGraphics display UUIDs, exact option restoration) |

## Building & Packaging

Driver sources live under [`platform-drivers/`](../platform-drivers/README.md). Build Windows/Linux drivers with CMake, stage with `scripts/package_drivers.py --platform <windows|linux|macos>`, and verify with `scripts/check_drivers.py --platform <system>`.
