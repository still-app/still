<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/system/still-wordmark-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/brand/system/still-wordmark-light.png" />
    <img alt="Still" src="assets/brand/system/still-wordmark-light.png" width="240" />
  </picture>
</p>

<p align="center">
  <strong>The last wallpaper app you'll ever need — multi-source aggregation, sandboxed Wasm extensibility, native speed, minimal footprint.</strong>
</p>

<p align="center">
  <a href="https://still.numolen.com/">Website</a>
  ·
  <a href="https://still.numolen.com/download">Download</a>
  ·
  <a href="https://still.numolen.com/docs">Documentation</a>
  ·
  <a href="https://still.numolen.com/docs/reference/translations/">Help translate Still</a>
  ·
  <a href="https://github.com/still-app/still-cloud">Still Cloud</a>
  ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MPL_2.0-2d333b?style=flat-square" alt="License: MPL-2.0" /></a>
  <img src="https://img.shields.io/badge/Platforms-Windows_%7C_macOS_%7C_Linux-2d333b?style=flat-square" alt="Platforms: Windows, macOS, Linux" />
  <img src="https://img.shields.io/badge/Built_with-Flutter_%2B_Rust_%2B_Wasm-2d333b?style=flat-square" alt="Built with Flutter, Rust, and WebAssembly" />
</p>

<p align="center">
  English | <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://still.numolen.com/experience">
    <img src="assets/screenshots/library.webp" alt="Still Desktop Gallery" width="100%" />
  </a>
</p>

---

## About

Still is the last wallpaper app you'll ever need — unifying online feeds and local collections in one fast, extensible desktop gallery powered by Flutter, a Rust core, native per-display drivers, and a zero-WASI WebAssembly plugin sandbox.

Built for speed and minimal footprint, Still gives you instant access to Bing Daily, NASA APOD, Unsplash, Wallhaven, Reddit, and local folders, exact rollback on every display, 12 interface languages across desktop and web, and portable data in `StillData/` or standard XDG paths.

## Key Features

- **Multi-Source Aggregation**: Interleave Bing Daily, NASA APOD, Unsplash, Wallhaven, Reddit, Google Earth View, ArtStation, Media RSS, and local folders in one unified gallery.
- **Sandboxed Wasm Extensibility**: 17 built-in plugins run inside a pure `wasm32-unknown-unknown` sandbox without WASI, filesystem, or raw network access — covering sources, Image Fit, Super-Resolution, Story Translation, Source Frequency, Desktop Widgets, and Wallpaper Sync.
- **Fast & Low Footprint**: Lightweight Rust SQLite core, incremental background loading, bounded caches, and exact rollback whenever you change your desktop.
- **Native Per-Display Drivers & Exact Undo**:
  - **Windows 10/11**: Native `IDesktopWallpaper` COM driver with per-monitor targeting, lock-screen support, and PerMonitorV2 DPI handling.
  - **macOS 12+**: Native AppKit `NSWorkspace` driver with CoreGraphics display UUID binding and exact scaling/fill-color restoration.
  - **Linux (Wayland & X11)**: Native driver supporting Hyprland, Niri, Sway, COSMIC, Wayfire, GNOME, KDE Plasma 5/6, Xfce, Cinnamon, MATE, Budgie, LXQt/LXDE, and custom X11/Wayland setters (`awww`/`swww`, `swaybg`, `feh`, `xwallpaper`, `nitrogen`, `wpaperd`, `mpvpaper`).
- **Sandboxed WebAssembly Plugins**: 17 built-in plugins run inside a pure `wasm32-unknown-unknown` sandbox without WASI, filesystem, or raw network access — covering Bing Daily, NASA APOD, Google Earth View, Unsplash, Wallhaven, Reddit, ArtStation, Media RSS, Local Folders, Image Fit, Super-Resolution, Story Translation, Source Frequency, Desktop Widgets, and Wallpaper Sync.
- **Per-Display Fitting & Super-Resolution**: Five image-fit modes (including adaptive blurred backdrop that preserves low-resolution subjects cleanly on 4K/5K displays) plus optional CPU SIMD, Vulkan/DirectML GPU, and Apple Silicon CoreML/Metal super-resolution.
- **Encrypted LAN & Optional Cloud Sync**: Sync across devices over your local network with mDNS discovery, 6-digit pairing, and TLS 1.3 transfer — or connect to self-hosted [Still Cloud](https://github.com/still-app/still-cloud) (`AGPL-3.0-only`).
- **12 Interface Languages**: English, 简体中文, 繁體中文, 日本語, 한국어, Deutsch, Français, Español, Português, Italiano, Русский, and العربية. Contributions welcome via the [Translation Guide](https://still.numolen.com/docs/reference/translations/).

## Screenshots

<table>
  <tr>
    <td width="50%">
      <img src="assets/screenshots/picture.webp" alt="Artwork Detail and Story Dock" />
      <p align="center"><sub>Floating detail dock with artwork attribution and per-display actions</sub></p>
    </td>
    <td width="50%">
      <img src="assets/screenshots/displays.webp" alt="Per-Display Configuration" />
      <p align="center"><sub>Independent per-display fit and native driver management</sub></p>
    </td>
  </tr>
</table>

## Download

Prebuilt packages for **Windows (x64)**, **macOS (Universal Apple Silicon & Intel)**, and **Linux (x64)** are available on the [download page](https://still.numolen.com/download) and GitHub Releases.

## Ecosystem

| Repository | Description | License |
| --- | --- | --- |
| [**`still-app/still`**](https://github.com/still-app/still) | Desktop application, Rust core, CLI, native platform drivers, Wasm SDK & built-in plugins | MPL-2.0 |
| [**`still-app/still-cloud`**](https://github.com/still-app/still-cloud) | Self-hostable Rust + PostgreSQL sync server | AGPL-3.0-only |
| [**`still-plugins`**](https://github.com/zjhv4/still-plugins) | Official HTTPS plugin update channel (`catalog.json`) with SHA-256 verification | MPL-2.0 |

## Architecture

```text
apps/
├── wallpaper-flutter/   # Flutter desktop client, native runners & workspaces
├── wallpaper-cli/       # CLI for library, displays, schedules, and plugins
└── docs/                # Bilingual documentation site (Astro Starlight)
crates/
├── wallpaper-core/            # Domain models, scanner, scheduler & rules
├── wallpaper-storage/         # SQLite migrations, queries & encrypted backups
├── wallpaper-flutter-bridge/  # FFI bridge, image fit, SR, widgets & LAN TLS
├── wallpaper-platform/        # Driver protocol client & native snapshots
├── wallpaper-plugin-sdk/      # Public Wasm plugin SDK & declarative UI schema
├── wallpaper-plugin-registry/ # Discovery, verification, installation & runtime
└── wallpaper-source-host/     # Scoped HTTPS transport & credential injection
platform-drivers/        # Native C++ (Windows/Linux) and AppKit/JXA (macOS) drivers
plugins/                 # Built-in Wasm plugins and developer templates
```

## Building from Source

### Prerequisites

- **Rust** 1.88+ (`rustup target add wasm32-unknown-unknown` to package plugins)
- **Flutter** 3.50.1 (Dart 3.14) and your platform desktop toolchain
- **Python** 3.11+ and **CMake** 3.16+
- **Linux packages** (Debian/Ubuntu): `clang cmake ninja-build pkg-config libgtk-3-dev libxrandr-dev libwayland-dev wayland-protocols`

### 1. Prepare the Pinned Flutter SDK

Generate an isolated SDK copy with the pinned semantics patch (your upstream SDK is never modified):

```bash
python scripts/prepare_flutter_sdk.py --sdk /path/to/flutter --output /path/to/still-flutter
```

Prepend `/path/to/still-flutter/bin` to your `PATH`.

### 2. Build & Stage the Platform Driver

```bash
# Windows
cmake -S platform-drivers -B driver-build -DCMAKE_BUILD_TYPE=Release
cmake --build driver-build --config Release
python scripts/package_drivers.py --platform windows --windows driver-build/Release/still-platform-driver.exe

# Linux
cmake -S platform-drivers -B driver-build -DCMAKE_BUILD_TYPE=Release
cmake --build driver-build --config Release
python scripts/package_drivers.py --platform linux --linux driver-build/still-platform-driver

# macOS
python scripts/package_drivers.py --platform macos
```

### 3. Run Still Desktop

```bash
cd apps/wallpaper-flutter
flutter pub get --enforce-lockfile
flutter run -d windows   # or -d macos
```

On **Linux**, build the pinned single-engine Release overlay first (see [dependencies/flutter-linux/README.md](dependencies/flutter-linux/README.md)):

```bash
python scripts/build_linux_flutter.py --sdk "$FLUTTER_ROOT" --output /path/to/engine-build
STILL_FLUTTER_LINUX_OVERLAY=/path/to/engine-build/overlay flutter build linux --release
```

### 4. Run Verification Checks

```bash
python scripts/check.py             # Full CI verification suite
python scripts/check.py contracts   # Docs links, plugin/driver contracts & packaging tests
python scripts/check.py rust        # rustfmt, cargo test --locked, clippy -D warnings
python scripts/check.py flutter     # pub get, gen-l10n, dart format, analyze & test
```

## Documentation

- [Documentation Site](apps/docs/README.md) — User & developer documentation (English & 简体中文)
- [Architecture Overview](docs/ARCHITECTURE.md)
- [Desktop Behavior & Windowing](docs/DESKTOP.md)
- [Storage Layout & Backups](docs/STORAGE_LAYOUT.md)
- [Plugin Development Guide](docs/PLUGIN_DEVELOPMENT.md) & [Widget Plugins](docs/WIDGET_PLUGINS.md)
- [Platform Driver Protocol](docs/PLATFORM_DRIVERS.md)
- [Sync Client Protocol](docs/SYNC.md)
- [Linux Container Testing](docs/LINUX_DOCKER_TESTING.md)
- [Licensing & Repository Boundaries](docs/OPEN_SOURCE_ARCHITECTURE.md)

## Contributing, Security & License

- **Contributing**: See [CONTRIBUTING.md](CONTRIBUTING.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- **Security**: Report vulnerabilities privately per [SECURITY.md](SECURITY.md).
- **Trademarks**: See [TRADEMARKS.md](TRADEMARKS.md) before distributing forks or store packages.
- **License**: Still Desktop, SDK, platform drivers, and built-in plugins are licensed under the [Mozilla Public License 2.0](LICENSE).
