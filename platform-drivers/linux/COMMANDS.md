# Linux Platform Driver and Wallpaper Commands

The Linux `0.4.0` driver selects a backend from the active display protocol, compositor globals, running desktop services, and tool IPC. An installed binary alone does not guarantee an active renderer: `probe` reports currently usable capabilities and limitations, and the set operation determines final success.

## Detection and Capability Boundaries

In automatic mode, desktop-specific routes take precedence:

1. **Desktop environments**: Xfce requires a running `org.xfce.xfdesktop` service; GSettings routes require their matching background schema/key; KDE and COSMIC check active session services or configuration paths.
2. **Wayland routes**: Responding wallpaper daemons (`hyprpaper`, `awww`/`swww`, `wpaperd`), Sway IPC, setters requiring the advertised `zwlr_layer_shell_v1` global, and the XDG Wallpaper Portal. Stopped daemons do not displace usable fallbacks, and native Wayland never falls through to an X11 root-window setter just because XWayland exposes `DISPLAY`.
3. **X11 root-window routes**: Applied only inside native X11 sessions.

### Desktop-Specific Routes

| Adapter / Desktop | Integration | Scope & Snapshot |
| --- | --- | --- |
| `linux-gnome`, `linux-budgie`, `linux-unity`, `linux-pantheon`, `linux-sugar` | GNOME background GSettings schema (including dark URI when the key exists) | Global; exact captured settings |
| `linux-cinnamon` | Cinnamon background GSettings schema | Global; exact captured settings |
| `linux-mate`, `linux-ukui` | MATE background GSettings schema | Global; exact captured settings |
| `linux-kde` | Plasma `evaluateScript` through available `qdbus` variant | Connector-dependent per-display; image-only |
| `linux-xfce` | Running `xfdesktop` + dynamic `xfconf` monitor/workspace properties | Per-display; exact captured image/style properties |
| `linux-lxqt`, `linux-lxde` | `pcmanfm-qt` / `pcmanfm` wallpaper command | Global; image-only when readable |
| `linux-cosmic` | `cosmic-bg` RON configuration in active Light/Dark context (with legacy shared-context compatibility) | Per-output; exact owned-file snapshot with context guard |
| `linux-deepin`, `linux-cutefish` | Desktop appearance D-Bus methods | Deepin connector-dependent; image-only when readable |
| `linux-enlightenment` | `enlightenment_remote`, otherwise an applicable X11 setter | Global; image-only when readable |
| `linux-trinity` | `dcop kdesktop KBackgroundIface` | Global; image-only when readable |
| `linux-lumina` | Lumina configuration and X11 fallback | Global; image-only when readable |

`xfdesktop` still uses `xfconf` monitor/workspace properties under Wayland. When `org.xfce.xfdesktop` is not active, Wayland Xfce sessions fall back to the detected compositor/setter integration.

Lock-screen wallpaper support is checked independently: the matching GNOME, Cinnamon, MATE/UKUI schema key, Plasma configuration tool, or Wallpaper portal must be present.

### Wayland Routes

| Adapter | Readiness & Setting Protocol | Scope, Query & Placements |
| --- | --- | --- |
| `linux-awww`, `linux-swww` | Live daemon query with outputs, then `img` | Per-output; live image query; `fill`/`fit`/`center` |
| `linux-hyprpaper` | Responding `hyprctl hyprpaper listactive`; legacy preload IPC or single-call wallpaper IPC | Per-output (`monitor = path` and `monitor: path`); live query; `fill`/`fit`/`tile` |
| `linux-swaymsg` | Active Sway IPC with outputs; quoted `output … bg …` command (literal `;` filenames rejected by Sway) | Per-output; no current-image query (no Undo); `fill`/`fit`/`stretch`/`center`/`tile` |
| `linux-wpaperd` | Running daemon exposing `wpaperctl set` and `all-wallpapers --json` | Per-output; live image-only query; native `fill` only (user TOML untouched) |
| `linux-swaybg` | Compositor advertises `zwlr_layer_shell_v1`; managed renderer survives startup | Per-output; live managed-process query; `fill`/`fit`/`stretch`/`center`/`tile` |
| `linux-wbg`, `linux-mpvpaper` | `zwlr_layer_shell_v1` + executable + surviving managed renderer | Per-output; live managed-process query; backend placements |
| `linux-xdg-portal` | `org.freedesktop.portal.Wallpaper` via local-file FD (`SetWallpaperFile`) and `Request.Response` | Global; no current-image query; distinguishes success, cancel, reject, timeout |

River, Niri, Labwc, Wayfire, DWL, and Qtile Wayland map to the daemon or `zwlr_layer_shell_v1` routes above. Compositors that do not advertise `zwlr_layer_shell_v1` (such as Weston) require the Wallpaper Portal or Custom Command Mode (`mode: "command"`).

### X11 Root-Window Routes

Useful for standalone X11 window managers (i3, Openbox, bspwm, Awesome, dwm, IceWM). If a desktop renderer draws its own window above the X11 root window, root-window setters will not be visible.

| Adapters | Tool Family | Query & Scope Boundary |
| --- | --- | --- |
| `linux-xwallpaper` | `xwallpaper` | Per-display with stable connectors; no live-image query |
| `linux-feh` | `feh` | Global; reads `.fehbg` |
| `linux-nitrogen` | `nitrogen` | Connector-dependent; reads saved configuration |
| `linux-hsetroot`, `linux-wmsetbg`, `linux-fbsetbg`, `linux-icewmbg`, `linux-esetroot`, `linux-habak` | Root-window utilities | Tool-specific placements; no live-image query |
| `linux-pcmanfm`, `linux-imagemagick` | Desktop/root-window command | Global; no live-image query |

## Building and Isolated Testing

```sh
cmake -S platform-drivers -B /tmp/still-driver-build -DBUILD_TESTING=ON
cmake --build /tmp/still-driver-build
ctest --test-dir /tmp/still-driver-build --output-on-failure
```

Portal regression tests run automatically when `dbus-run-session` and PyGObject (`gi`) are installed. Isolated driver packaging verification:

```sh
python3 scripts/package_drivers.py --platform linux \
  --linux /tmp/still-driver-build/still-platform-driver \
  --destination /tmp/still-driver-review/bundled-drivers
python3 scripts/check_drivers.py --platform linux \
  --assets /tmp/still-driver-review/bundled-drivers
```

Linux setting commands use a 45-second outer timeout so asynchronous XDG Portal dialogs can complete cleanly.

Upstream references:
- [COSMIC `cosmic-bg` config](https://github.com/pop-os/cosmic-bg/blob/54c39c4f387b1bdc3aecd75071342026b7d8aef3/config/src/lib.rs)
- [`xfdesktop` backdrop manager](https://github.com/xfce-mirror/xfdesktop/blob/master/src/xfdesktop-backdrop-manager.c)
- [Current `hyprpaper` IPC](https://github.com/hyprwm/hyprland-wiki/blob/bd104c02d476c726d665e4ee14e861b97c21b67d/content/hypr-ecosystem/user/hyprpaper.md) / [Legacy `hyprpaper` IPC](https://github.com/hyprwm/hyprpaper/blob/v0.7.5/src/ipc/Socket.cpp)
- [`wpaperctl` 1.3.0 CLI](https://github.com/danyspin97/wpaperd/blob/1.3.0/cli/src/opts.rs)
- [XDG Desktop Portal Wallpaper](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.Wallpaper.html)

## Custom Wallpaper Commands (`mode: "command"`)

The driver manifest declares its configuration schema and command templates (covered by the package trust fingerprint). User configuration is stored separately in `STILL_PLATFORM_DRIVER_DATA/configuration.json` (`0600` regular file); draft tests can override the path with `STILL_PLATFORM_DRIVER_CONFIG`.

```json
{
  "schemaVersion": 1,
  "mode": "command",
  "template": "feh",
  "command": {
    "executable": "feh",
    "arguments": ["--no-fehbg", "--bg-fill", "{image}"],
    "timeoutSeconds": 10,
    "perDisplay": false,
    "placements": ["fill"]
  }
}
```

The **Displays → Platform Adapter** UI requires explicit user confirmation of the executable and argument list before saving or testing a command; editing revokes confirmation. Template selection populates a draft only and never installs tools or executes commands automatically.

Each argument row maps to one literal `argv` entry with **no shell invocation**. `executable` must be an absolute path or a program name on `PATH` (relative paths containing `/` are rejected). Supported single-pass placeholders:

| Placeholder | Value |
| --- | --- |
| `{image}` | Prepared image's absolute path (required) |
| `{display}` | Stable connector ID when `perDisplay: true` |
| `{placement}` | Declared placement value (required when multiple placements are listed) |
| `{{` / `}}` | Literal opening / closing brace |

Placeholder expansion is single-pass so braces inside filenames are never re-expanded. Commands with `perDisplay: true` must use `{display}` and run once per active display during all-screen updates.

## Current Image Query and Undo

Without a `query` command, custom command mode returns no current image and disables Undo. To enable `image_only` Undo:

```json
"query": {
  "executable": "/absolute/path/current-wallpaper",
  "arguments": [],
  "timeoutSeconds": 2,
  "format": "path_map"
}
```

- `path_map`: emits one JSON object such as `{"all":"/path/image.png"}` or `{"DP-1":"/path/image.png"}` pointing to existing regular absolute files.
- `path`: global mode emitting a single absolute file path (optional trailing newline).

Query arguments perform no placeholder substitution. Because external commands may change their own scaling or transition state outside Still, `restoreDesktopState` reports `restoration: "image_only"`. Independent lock-screen control is unavailable in command mode.

## Limits and Security Invariants

Native tools and custom commands execute via direct `argv` arrays without an implicit shell (tools with their own internal command language such as `swaymsg` still quote arguments for that tool's parser). Image paths must be existing regular absolute files, display identifiers reject path separators and traversal segments, detached daemon PIDs are checked against `/proc/<pid>/cmdline` before signaling, and config/PID files are written atomically.

Limits: configuration `<= 64 KiB`, `<= 64` arguments, `<= 16 KiB` per argument, `<= 64 KiB` total argument bytes, `1–10 s` total execution timeout across displays, and `<= 64 KiB` each for stdout and stderr.
