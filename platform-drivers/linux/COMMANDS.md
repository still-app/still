# Linux platform driver and wallpaper commands

The Linux 0.4.0 driver selects an integration from the active display protocol,
compositor globals, desktop service and available tool IPC. A desktop name or an
installed executable alone is not proof that a wallpaper renderer is usable.
`probe` returns the current attemptable capabilities and any limitation; the
result of the setting operation determines whether the change succeeded.

## Detection and capability boundaries

In automatic mode, desktop-specific routes take precedence. Xfce requires a
running `org.xfce.xfdesktop` service. GSettings routes require their actual
background schema/key. A Wayland session then considers responding wallpaper
daemons, Sway IPC, setters requiring the advertised `zwlr_layer_shell_v1` global,
and an available Wallpaper portal. A stopped daemon does not displace a usable
fallback. Native Wayland never falls through to an X11 root-window setter merely
because XWayland exposes `DISPLAY`.

The tables describe implemented routes and their evidence, rather than claiming
that every named desktop or window manager has been tested. **Live** below means
the specified real components/session were exercised. **Contract** means upstream
source plus protocol fixtures. **Unverified** means no new running-session
acceptance in this audit. Per-display flags also depend on real connector IDs;
none of these tests establish physical multi-monitor or mixed-DPI behavior.

### Desktop-specific routes

| Adapter / intended desktop | Implemented integration | Scope / snapshot when available | Evidence as of 2026-11-26 |
| --- | --- | --- | --- |
| `linux-gnome`, `linux-budgie`, `linux-unity`, `linux-pantheon`, `linux-sugar` | GNOME background GSettings schema, including dark URI only when the key exists | Global; exact captured settings | Unverified for these individual desktops; the shared schema does not establish each desktop's behavior |
| `linux-cinnamon` | Cinnamon background GSettings schema | Global; exact captured settings | Unverified |
| `linux-mate`, `linux-ukui` | Current implementation uses MATE background schema; UKUI-specific compatibility still needs confirmation | Global; exact captured settings | Unverified; no blanket UKUI compatibility claim |
| `linux-kde` | Plasma `evaluateScript` through available `qdbus` variant | Connector-dependent per-display; image-only | Unverified for Plasma 5/6 in this audit |
| `linux-xfce` | Running xfdesktop plus dynamic xfconf monitor/workspace properties | Per-display; exact captured image/style properties | **Live:** xfwm4/xfdesktop 4.18.1 on an isolated Xvfb X11 display, set/query/change/exact restore and rendered image. This is a component session, not a full login |
| `linux-lxqt`, `linux-lxde` | `pcmanfm-qt` / `pcmanfm` wallpaper command | Global; image-only where a current image can be read | Unverified; protocol/version-specific desktop behavior remains to be checked |
| `linux-cosmic` | cosmic-bg RON configuration in the active Light/Dark context, with legacy shared-context compatibility | Per-output; exact owned-file snapshot with context guard | **Contract:** upstream schema, Fit RGB tuple, context selection and restore-of-absence fixtures. No running COSMIC session |
| `linux-deepin`, `linux-cutefish` | Desktop appearance DBus methods | Deepin connector-dependent; image-only where query succeeds | Unverified service/version contracts and real desktop behavior |
| `linux-enlightenment` | `enlightenment_remote`, otherwise an applicable X11 setter | Global; image-only where query exists | Unverified |
| `linux-trinity` | `dcop kdesktop KBackgroundIface` | Global; image-only where query succeeds | Unverified |
| `linux-lumina` | Lumina configuration and available X11 fallback | Global; image-only where query succeeds | Unverified |

Xfdesktop's upstream backdrop manager still uses xfconf monitor/workspace
properties on Wayland. The correct distinction is whether xfdesktop is the
active renderer, not whether the desktop token contains `xfce`. Actual xfdesktop
4.20+ Wayland acceptance remains pending; a Wayland Xfce session without that
renderer uses a detected compositor/setter integration instead.

Lock-screen support is independent and conditional: the relevant GNOME,
Cinnamon, MATE or UKUI schema key, Plasma configuration tool, or Wallpaper portal
must exist. Desktop-wallpaper acceptance does not establish a working lock screen.
No new lock-screen session test was performed here.

### Wayland routes

| Adapter | Readiness / setting protocol | Snapshot and placement boundary | Current evidence |
| --- | --- | --- | --- |
| `linux-awww`, `linux-swww` | A successful live daemon query with outputs, then `img` | Live image query; fill/fit/center | Unverified running daemon/compositor combinations in this audit |
| `linux-hyprpaper` | Responding `listactive`; legacy preload IPC or current single-call wallpaper IPC | Parses old `monitor = path` and current `monitor: path`; ALL explicitly addresses real outputs, not an empty fallback; fill/fit/tile | **Contract:** upstream old/current API and command fixtures. No running Hyprland |
| `linux-swaymsg` | Active Sway IPC with outputs; quoted `output … bg …` command | No current-image API in this implementation, so an unknown previous wallpaper cannot be reconstructed for Undo; fill/fit/stretch/center/tile | **Live:** Sway 1.7 headless/pixman, actual IPC and a path containing spaces. Sway itself rejects a literal semicolon filename |
| `linux-wpaperd` | Running daemon exposing `wpaperctl set` and `all-wallpapers --json` | Live image-only query; native fill only. User TOML is untouched; image-processing plugins provide image adaptation. Old exact snapshots remain readable for recovery | **Contract:** wpaperd 1.3.0 source and IPC/config-preservation fixtures. No running wpaperd |
| `linux-swaybg` | Connected compositor advertises layer-shell; managed renderer must survive startup | Live managed process image query; fill/fit/stretch/center/tile | **Live:** real layer-shell surface rendered under Sway; screenshot and image query checked |
| `linux-wbg`, `linux-mpvpaper` | Layer-shell plus the corresponding program and a surviving managed renderer | Live managed process query; only each backend's advertised placements | Unverified running sessions |
| `linux-xdg-portal` | Actual Wallpaper interface version, local-file FD via `SetWallpaperFile`, then asynchronous `Request.Response` | Global; no current-image query. Success, cancellation, rejection and timeout are separate outcomes | **Contract:** real isolated DBus exchange checks the PNG FD and delayed success/rejection. No desktop portal backend acceptance |

River, Niri, Labwc, Wayfire, DWL, Qtile Wayland, Hikari and other compositors are
candidates for the protocol routes above, not individually certified support.
Weston does not become a layer-shell compositor because `swaybg` is installed.
**Live:** Weston 10.0.1 headless advertised no layer-shell; the driver correctly
reported unavailable and refused the setting. A usable Wallpaper portal or a
custom command targeting an actual compositor API is required there.

### X11 root-window routes

These routes apply to X11 root-window setters. They can be useful with independent
window managers such as i3 or Openbox, but a desktop renderer can cover the root
window, so installing a setter does not prove that the visible wallpaper changed.
The individual WM combinations were not newly exercised in this audit.

| Adapters | Implemented tool family | Query / scope boundary |
| --- | --- | --- |
| `linux-xwallpaper` | `xwallpaper` output and placement options | Per-display only with stable connectors; no live-image query |
| `linux-feh` | `feh` background options | Global; reads the tool's saved `.fehbg` state |
| `linux-nitrogen` | `nitrogen` output and placement options | Connector-dependent; reads saved configuration |
| `linux-hsetroot`, `linux-wmsetbg`, `linux-fbsetbg`, `linux-icewmbg`, `linux-esetroot`, `linux-habak` | Corresponding root-window utility | Tool-specific placements; no live-image query in this driver |
| `linux-pcmanfm`, `linux-imagemagick` | Desktop/root-window command | Global; no live-image query in this driver |

Saved tool configuration is weaker evidence than a live renderer query; it does
not prove that a later external program left the same wallpaper visible.

## Native regression and isolated packaging

```sh
cmake -S platform-drivers -B /tmp/still-driver-build -DBUILD_TESTING=ON
cmake --build /tmp/still-driver-build
ctest --test-dir /tmp/still-driver-build --output-on-failure
```

Linux includes the backend protocol regression. The portal regression is
registered when `dbus-run-session` and Python's Gio/GLib bindings are available.
These fixtures test API behavior and failure handling; they do not substitute
for the live-session evidence or physical monitor tests above.

```sh
python3 scripts/package_drivers.py --platform linux \
  --linux /tmp/still-driver-build/still-platform-driver \
  --destination /tmp/still-driver-review/bundled-drivers
python3 scripts/check_drivers.py --platform linux \
  --assets /tmp/still-driver-review/bundled-drivers
```

The isolated destination leaves the application's other-platform assets alone.
The Linux package contains the executable, manifest, configuration schema and
command templates, plus LICENSE and a hashed catalog. Linux setting commands
have a 45-second outer deadline so the portal can finish or close its bounded
asynchronous request. Other native commands keep their normal deadline.

Upstream contracts used for this revision: [COSMIC schema](https://github.com/pop-os/cosmic-bg/blob/54c39c4f387b1bdc3aecd75071342026b7d8aef3/config/src/lib.rs),
[xfdesktop backdrop manager](https://github.com/xfce-mirror/xfdesktop/blob/master/src/xfdesktop-backdrop-manager.c),
[current hyprpaper IPC](https://github.com/hyprwm/hyprland-wiki/blob/bd104c02d476c726d665e4ee14e861b97c21b67d/content/hypr-ecosystem/user/hyprpaper.md),
[legacy hyprpaper IPC](https://github.com/hyprwm/hyprpaper/blob/v0.7.5/src/ipc/Socket.cpp),
[wpaperctl 1.3.0](https://github.com/danyspin97/wpaperd/blob/1.3.0/cli/src/opts.rs),
and [Wallpaper portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.Wallpaper.html).

## Custom wallpaper commands (`mode: "command"`)

The driver's `configuration` manifest descriptor declares its schema and template
resources. Both are included in the authorized package fingerprint. The user's
configuration is separate: `STILL_PLATFORM_DRIVER_DATA/configuration.json`, an
owned regular file with mode `0600` in the driver's private directory. A draft
test can supply another private absolute path through
`STILL_PLATFORM_DRIVER_CONFIG`. Missing configuration and `mode: "auto"` use
desktop detection. Merely installing the driver does not enable a command.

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

The configuration panel requires confirmation of the selected program and
arguments before saving or testing a new command. Editing it revokes that
confirmation. Testing really changes the desktop and uses the current selected
wallpaper through the same application pipeline as ordinary setting. Template
selection only fills a draft. It does not install a missing tool or run anything.

Each argument row is exactly one argument. Spaces, quotes and empty arguments
remain literal. There is no implicit shell. The executable must be an absolute
path or a program name on `PATH`; a relative executable path containing `/` is
rejected. The placeholders are:

| Placeholder | Value |
| --- | --- |
| `{image}` | Final prepared image's absolute path; required |
| `{display}` | Stable connector ID for an individual-display command |
| `{placement}` | One of the placements explicitly declared by the command |
| `{{` / `}}` | Literal opening / closing brace |

Replacement is a single pass: braces in an inserted filename are never treated
as more placeholders. A command declaring `perDisplay: true` must use
`{display}`, and the active graphical session must expose stable IDs. An all-screen
request then invokes the command once per actual display. Commands that support
multiple placements must use `{placement}`. A global command only accepts the
all-screen target.

## Current image and Undo

Without a query command in custom mode, the driver returns no current image. It
does not invent state from the last command it ran, so reliable Undo is
unavailable. A compatible program or wrapper can provide a query:

```json
"query": {
  "executable": "/absolute/path/current-wallpaper",
  "arguments": [],
  "timeoutSeconds": 2,
  "format": "path_map"
}
```

`path_map` writes one JSON object, for example `{"all":"/path/image.png"}`
for a global command, or `{"DP-1":"/path/image.png"}` for individual displays.
Only actual current IDs and existing absolute regular files are accepted. An
empty object means unknown. A global query may instead choose `format: "path"`
and write a single absolute path, optionally followed by a newline. Query
arguments have no image/display/placement substitution.

Query-supported snapshots declare `restoration: "image_only"`: restoring a file
path does not restore external desktop scaling, background colors, transitions
or other program settings. `restoreDesktopState` does not claim exact native
restoration for command mode. Independent lock-screen control is unavailable.

## Limits and security invariants

Still invokes native tools and configured commands with explicit `argv` arrays;
it does not implicitly introduce a shell. A tool with its own command language,
such as `swaymsg`, still needs values quoted for that language. A user-selected
wrapper follows the selected program's own semantics. Image paths are
validated as existing regular absolute files, display identifiers reject path
separators and traversal segments, detached daemon PIDs are verified against
`/proc/<pid>/cmdline` before signaling, and config/PID files are written
atomically.

Custom command configuration is bounded to 64 KiB, at most 64 arguments, 16 KiB
per argument, and 64 KiB total argument data. The timeout is 1–10 seconds for
the whole set operation, including all displays; stdout and stderr are
independently bounded to 64 KiB.
