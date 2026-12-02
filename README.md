<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/system/still-wordmark-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/brand/system/still-wordmark-light.png" />
    <img alt="Still" src="assets/brand/system/still-wordmark-light.png" width="240" />
  </picture>
</p>

<h3 align="center">The last wallpaper app you'll ever need.</h3>

<p align="center">
  <a href="https://still.numolen.com/download/">Download</a>
  ·
  <a href="https://still.numolen.com">Website</a>
  ·
  <a href="https://still.numolen.com/docs/">Documentation</a>
  ·
  <a href="https://still.numolen.com/docs/reference/translations/">Translations</a>
  ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-1E2226?style=flat-square&labelColor=ECE7DC" /></a>
  <img alt="Platforms: Windows, macOS, Linux" src="https://img.shields.io/badge/platforms-Windows%20%7C%20macOS%20%7C%20Linux-785C31?style=flat-square&labelColor=ECE7DC" />
  <a href="https://still.numolen.com/docs/reference/translations/"><img alt="Languages: 12" src="https://img.shields.io/badge/languages-12-1E2226?style=flat-square&labelColor=ECE7DC" /></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hero-desktop-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/hero-desktop-light.png" />
    <img alt="Still desktop library and detail dock" src="assets/readme/hero-desktop-light.png" width="100%" />
  </picture>
</p>

## About

Still is a cross-platform wallpaper engine for Windows, macOS, and Linux written in Rust and Flutter. It aggregates daily photography, editorial feeds, and local directories into one fast, low-footprint library, isolates extensions inside WebAssembly sandboxes, and sets wallpapers through native OS display drivers.

Built-in sources work out of the box without configuration. Optional personal API credentials (such as Unsplash or Reddit keys) are stored locally and never sent to Still sync servers.

## Features

- **Multi-source aggregation**: Interleaves Bing, NASA APOD, Unsplash, Wallhaven, Reddit, Google Earth View, ArtStation, MediaRSS, and local image folders into a single chronological and weighted feed with row-by-row sequential playback.
- **Zero-WASI WebAssembly plugins**: All 16 bundled source, fit, upscaling, story translation, and desktop-widget plugins target `wasm32-unknown-unknown` with zero WASI imports and strict capability manifests, plus updates from [still-plugins](https://github.com/still-app/still-plugins).
- **Per-display fit and rollback**: Native OS backends (`IDesktopWallpaper` COM + lock screen on Windows, `NSWorkspace` + display UUIDs on macOS, Wayland / KDE / GNOME / X11 on Linux) track individual displays and retain file-backed undo snapshots.
- **Hardware super-resolution and schedules**: Real-CUGAN / Real-ESRGAN upscaling integration, interval/daily/startup/wake/hotplug rotation rules, and configurable background update checks.
- **LAN and optional cloud sync**: Direct local-network device pairing via mDNS and TLS 1.3 with 6-digit PINs, plus optional metadata and relay sync via [Still Cloud](https://github.com/still-app/still-cloud).
- **Portable or system install**: Runs from a single `StillData/` folder beside the executable (or XDG directories on Linux) with SQLite state and `age`-encrypted backups.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/showcase-workspace-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/showcase-workspace-light.png" />
    <img alt="Per-display targeting, native OS drivers, and sequential automation" src="assets/readme/showcase-workspace-light.png" width="100%" />
  </picture>
</p>

## Download

Prebuilt packages for Windows, macOS, and Linux are available from [still.numolen.com/download](https://still.numolen.com/download/) and [GitHub Releases](https://github.com/still-app/still/releases). See [CHANGELOG.md](CHANGELOG.md) for release notes. Automatic update checks are built in and can be disabled in Settings.

## Architecture

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/architecture-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/architecture-light.png" />
    <img alt="Still workspace architecture" src="assets/readme/architecture-light.png" width="100%" />
  </picture>
</p>

| Path | Role |
| --- | --- |
| `apps/wallpaper-flutter` | Desktop UI client across Windows, macOS, and Linux ([details](apps/wallpaper-flutter/README.md)) |
| `apps/wallpaper-cli` | Headless CLI for library indexing, display control, and automation |
| `crates/` | Rust workspace (`wallpaper-core`, `wallpaper-storage`, `wallpaper-platform`, `wallpaper-source-host`, `wallpaper-plugin-registry`, `wallpaper-plugin-sdk`, `wallpaper-flutter-bridge`) |
| `plugins/` | 17 official WebAssembly plugins (16 bundled + 1 UI reference example) and starter templates |
| `platform-drivers/` | Native OS wallpaper helper binaries and display integration tests |

Further technical notes: [Architecture](docs/ARCHITECTURE.md) · [Desktop Behavior](docs/DESKTOP.md) · [Platform Drivers](docs/PLATFORM_DRIVERS.md) · [Plugin Development](docs/PLUGIN_DEVELOPMENT.md) · [Sync Protocol](docs/SYNC.md).

## Build from Source

Requires Rust (stable with `wasm32-unknown-unknown`), Python 3.11+, and Flutter (CI pins `3.50.1` with `scripts/prepare_flutter_sdk.py`).

```bash
# 1. Verify contracts, Rust workspace tests, clippy, and formatting
python scripts/check.py contracts
python scripts/check.py rust

# 2. Build the Rust FFI bridge, bundled Wasm plugins, and native drivers
cargo build --locked -p wallpaper-flutter-bridge
python scripts/package_plugins.py
python scripts/package_drivers.py

# 3. Generate localizations and run the desktop client
cd apps/wallpaper-flutter
flutter pub get
flutter gen-l10n
flutter run
```

For headless usage via the CLI:

```bash
cargo run --locked -p wallpaper-cli -- --help
```

## Translations

Still supports 12 languages in the desktop app, CLI, and documentation: English, 简体中文, 繁體中文, 日本語, 한국어, Français, Deutsch, Español, Italiano, Português, Русский, and العربية (RTL).

UI strings live in `apps/wallpaper-flutter/lib/l10n/*.arb`. Improvements and new locale contributions are welcome: see the [translation guide](https://still.numolen.com/docs/reference/translations/) and [CONTRIBUTING.md](CONTRIBUTING.md).

## Contributing & Security

- Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening pull requests.
- Report security issues following [SECURITY.md](SECURITY.md).
- Keep the binary lightweight and avoid adding heavy runtime dependencies without prior discussion.

## License & Trademarks

The desktop application, CLI, core crates, native drivers, and built-in plugins in this repository are licensed under [MPL-2.0](LICENSE). The `Still` name, icon, and wordmark are governed by [TRADEMARKS.md](TRADEMARKS.md).
