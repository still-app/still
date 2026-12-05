<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/system/still-wordmark-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/brand/system/still-wordmark-light.png" />
    <img alt="Still" src="assets/brand/system/still-wordmark-light.png" width="240" />
  </picture>
</p>

<p align="center">
  Cross-platform desktop wallpaper manager for Windows, macOS, and Linux.
</p>

<p align="center">
  <a href="#download">Download</a>
  ·
  <a href="https://still.numolen.com/docs/">Documentation</a>
  ·
  <a href="CHANGELOG.md">Releases</a>
  ·
  <a href="CONTRIBUTING.md">Contributing</a>
  ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/still-app/still/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/still-app/still?style=flat-square&color=1f2328&labelColor=f6f8fa" /></a>
  <a href="LICENSE"><img alt="License: MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-1f2328?style=flat-square&labelColor=f6f8fa" /></a>
  <img alt="Platforms: Windows, macOS, Linux" src="https://img.shields.io/badge/platforms-Windows%20%7C%20macOS%20%7C%20Linux-1f2328?style=flat-square&labelColor=f6f8fa" />
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hero-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/hero-light.webp" />
    <img alt="Still desktop gallery and floating detail dock" src="assets/readme/hero-light.webp" width="100%" />
  </picture>
</p>

## Overview

Built with Rust and Flutter, Still unifies local image folders, curated online feeds, per-display placement, and scheduled wallpaper rotation in a single desktop application.

Online sources and extensions run inside capability-restricted sandboxes with access limited to their declared configuration and cache directories. Personal API keys remain stored locally on your device.

## Features

### Search & Filtering

Browse local folders alongside curated feeds such as Bing, Unsplash, Wallhaven, NASA APOD, Reddit, Google Earth View, and ArtStation with real-time keyword, resolution, orientation, and color-palette filtering.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/feature-search-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/feature-search-light.webp" />
    <img alt="Still search bar and palette filtering across curated feeds" src="assets/readme/feature-search-light.webp" width="100%" />
  </picture>
</p>

### Per-Display Control

Assign independent wallpapers and placement modes to each connected display, inspect screen dimensions and scale factors, and restore the previous desktop state with one click.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/feature-displays-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/feature-displays-light.webp" />
    <img alt="Still per-display wallpaper targets and placement settings" src="assets/readme/feature-displays-light.webp" width="100%" />
  </picture>
</p>

### Scheduled Rotation

Combine fixed intervals, daily schedules, startup, and wake triggers per display behind one master toggle.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/feature-automation-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/feature-automation-light.webp" />
    <img alt="Still automation rules and rotation interval configuration" src="assets/readme/feature-automation-light.webp" width="100%" />
  </picture>
</p>

### Settings & Portable Data

Manage startup behavior, Wi-Fi download guards, thumbnail cache limits, 12 interface languages, encrypted portable backups, and optional multi-device sync from one unified view.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/feature-settings-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/feature-settings-light.webp" />
    <img alt="Still two-column settings and portable cache controls" src="assets/readme/feature-settings-light.webp" width="100%" />
  </picture>
</p>

## Download

Prebuilt packages for Windows, macOS, and Linux are available from [still.numolen.com/download](https://still.numolen.com/download/) and [GitHub Releases](https://github.com/still-app/still/releases). Release notes are tracked in [CHANGELOG.md](CHANGELOG.md).

| Windows | macOS | Linux |
| --- | --- | --- |
| Windows 10 / 11 (x64)<br />Setup `.exe` & portable `.zip` | macOS 12+ (Apple Silicon & Intel)<br />Universal `.dmg` & `.tar.xz` | x64 Desktop<br />`.AppImage`, `.deb` & portable `.tar.xz` |

---

<details>
<summary>Repository structure &amp; technical documentation</summary>

| Path | Role |
| --- | --- |
| `apps/wallpaper-flutter` | Cross-platform desktop UI client ([details](apps/wallpaper-flutter/README.md)) |
| `apps/wallpaper-cli` | Headless CLI for library indexing, display control, and automation |
| `crates/` | Rust workspace for core library storage, platform drivers, plugin host, and FFI bridge |
| `plugins/` | 17 official plugins and starter templates (16 bundled + 1 UI reference) |
| `platform-drivers/` | Native OS wallpaper helper binaries and display integration tests |

Further notes: [Architecture](docs/ARCHITECTURE.md) · [Desktop Behavior](docs/DESKTOP.md) · [Platform Drivers](docs/PLATFORM_DRIVERS.md) · [Plugin Development](docs/PLUGIN_DEVELOPMENT.md) · [Sync Protocol](docs/SYNC.md).

</details>

<details>
<summary>Building from source</summary>

Requires Rust, Python 3.11+, and Flutter (CI pins `3.50.1` via `scripts/prepare_flutter_sdk.py`).

```bash
# 1. Verify repository contracts and Rust workspace
python scripts/check.py contracts
python scripts/check.py rust

# 2. Build the Rust FFI bridge, bundled plugins, and native drivers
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

</details>

---

<p align="center">
  <a href="CONTRIBUTING.md">Contributing</a>
  ·
  <a href="SECURITY.md">Security</a>
  ·
  <a href="LICENSE">MPL-2.0 License</a>
  ·
  <a href="TRADEMARKS.md">Trademarks</a>
</p>

<p align="center">
  <img alt="for Vespera" src="assets/readme/for-vespera.webp" width="100%" />
</p>
