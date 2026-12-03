# Changelog

All notable changes to Still Desktop will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-01

### Added

- **Cross-platform desktop client & CLI**: Flutter desktop UI backed by Rust core crates (`wallpaper-core`, `wallpaper-storage`, `wallpaper-platform`, `wallpaper-source-host`, `wallpaper-plugin-registry`, `wallpaper-plugin-sdk`, `wallpaper-flutter-bridge`) and headless `wallpaper` CLI.
- **Native per-display drivers (API 2)**: Windows `IDesktopWallpaper` COM + lock screen, macOS `NSWorkspace` + CoreGraphics UUIDs, and Linux Wayland / X11 backends (`Hyprland`, `Niri`, `Sway`, `COSMIC`, `GNOME`, `KDE Plasma`, `Xfce`, `Cinnamon`, `awww`/`swww`, `swaybg`, `feh`, `xwallpaper`, XDG Wallpaper Portal, and custom command mode) with file-backed undo snapshots.
- **Zero-WASI WebAssembly plugin system**: 16 bundled official plugins covering online sources (Bing, NASA APOD, Unsplash, Wallhaven, Reddit, Google Earth View, ArtStation, MediaRSS), local folders, 5-mode Image Fit, Super-Resolution, Story Translation, Source Frequency weighting, Desktop Widgets (Picture Story, Daily Quote), and Cross-Device Wallpaper Sync.
- **Automation & portability**: Interval, daily, startup, wake, and display-hotplug rules (`automation.json`), single `StillData/` portable layout (or Linux XDG installed mode), and `age`-encrypted backups.
- **LAN & Still Cloud sync**: Direct LAN pairing over mDNS + TLS 1.3 with 6-digit PINs, plus optional account sync and wallpaper relay via self-hosted or hosted [Still Cloud](https://github.com/still-app/still-cloud).
- **12 UI languages**: English, 简体中文, 繁體中文, 日本語, 한국어, Deutsch, Français, Español, Português, Italiano, Русский, and العربية (RTL).

[Unreleased]: https://github.com/still-app/still/compare/v0.1.0...main
[0.1.0]: https://github.com/still-app/still/releases/tag/v0.1.0
