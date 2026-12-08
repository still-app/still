# Changelog

All notable changes to Still Desktop will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.5] - 2026-12-08

### Fixed & Improved

- **Unsplash official API setup (`v0.3.6`)**: Retired the shared relay and disabled Unsplash by default; users who wish to enable Unsplash are guided to enter their own Unsplash Access Key to connect directly via the official `api.unsplash.com` channel, with credentials kept strictly local on-device.
- **Default sources curation**: Enabled Wikimedia Commons Featured 4K Landscapes (`mediarss: wikimedia_featured`) in default zero-setup sources alongside Bing, Wallhaven, Google Earth View, and NASA APOD.
- **Wallhaven metadata resolution & curated photography presets (`v0.2.3`)**: Wired native source `resolve` capability across the plugin SDK, Wasm runtime, source host, and Flutter detail panel so Wallhaven items fetch real uploader attribution, clickable `#tag` chips, and descriptive titles; added curated photography presets (`Humanistic & Film` default, `Monochrome & Street`, `Atmospheric Landscapes`, `Custom`) with built-in server-side exclusions for anime, CGI, neon/cyberpunk, toys/miniatures, military, and sensitive political tags; fixed Flutter library projection dropping `tags`/`location`/`createdAt` and suppressed raw SHA-256 content-hash titles.

## [0.1.4] - 2026-12-06

### Fixed & Improved

- **Windows in-place self-update execution & Inno Setup handoff**: Removed the conflicting `DETACHED_PROCESS` creation flag when spawning `powershell.exe` alongside `CREATE_NO_WINDOW` (which caused PowerShell 5.1 to exit `0` without running `apply-update-*.ps1`), wrote updater scripts with a UTF-8 BOM for non-ASCII profile paths, checked that the exiting app PID stopped cleanly, passed explicit `/CURRENTUSER` or `/ALLUSERS`, `/DIR=`, and `/LOG=` flags to Inno Setup, logged updater steps and exit codes to `state/logs/app-update-apply.log` and `app-update-installer.log`, and retained the installer only cleanly deleting on `ExitCode == 0`.
- **Multi-source update download racing, 4-stream parallel HTTP Range & stall fallback**: Added `fallbackUrls` support in `latest-release.json`, `still-cloud`, and `.github/workflows/release.yml` (racing R2 and GitHub Releases mirrors simultaneously, falling back across sources on errors or `< 64 KB/s` stalls), added 4-stream concurrent HTTP `206` Range downloads with `BufWriter` buffering and throttled progress updates while preserving strict SHA-256 verification.
- **HTTP client throughput & Windows system proxy fallback**: Increased cooperative cancel polling slice from `50ms` to `250ms` to stop Winsock `SO_RCVTIMEO` churn on high-RTT links, doubled streaming file buffer to `128 KB`, and added Windows WinINET system proxy registry detection when `HTTP_PROXY`/`HTTPS_PROXY` env vars are unset.

## [0.1.3] - 2026-12-05

### Fixed & Improved

- **macOS launch, tray icon, Stage Manager visibility, and app title (`#44`, `#45`)**: Removed the invalid `super.applicationDidFinishLaunching(notification)` call that threw `NSInvalidArgumentException` on launch and aborted menu bar tray initialization, switched `MainFlutterWindow` to native `[.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]` with hidden standard buttons, drove `windowVisibilityChanged` from `didMiniaturize` / `didDeminiaturize` / `didChangeOcclusionState` so Stage Manager / Dock reopens never leave a black window, and set `CFBundleDisplayName` / `CFBundleName` to `Still`.
- **Cross-device P2P mesh, NAT traversal, and rotation coordination (`#46`)**: Added active UDP solicitation with rate-limiting, Happy-Eyeballs mTLS probing, RFC 6598 overlay TUN filtering, Cloud-gated RFC 5389 STUN discovery and pin-verified UDP hole-punching, cold-start `/v2/lan/desktop` live desktop catch-up, deterministic leader/follower rotation coordination with 12-locale UI support, bounded transfer history (`20` entries) with empty-target Cloud offload protection, and 5-minute Cloud standby polling with immediate wake on peer disconnect or LAN toggle.

## [0.1.2] - 2026-12-05

### Fixed & Improved

- **Gallery scroll position preservation**: Replaced the third-party `SliverMasonryGrid` with a deterministic native `SliverAspectMasonryGridDelegate` + `SliverGrid` layout, preserved visual scroll anchors across refreshes, reopens, and tab switches, and revealed the initial window upfront to stop unintended jumps back to the top.
- **Unified desktop resolution & orientation filtering**: Added import resolution thresholds (`importMinResolution`, including a `2K+` quick chip) and landscape-only filtering (`importLandscapeOnly`) enforced both at Rust import ingestion (`wallpaper-sources`) and rotation planning (`wallpaper-storage`).
- **Duplicate default sources & assets cleanup**: Switched built-in default source and content IDs to deterministic UUIDs, added structural deduplication in cloud sync, and added SQLite Schema Migration v13 to merge duplicate sources and clean duplicate assets automatically on startup.
- **Unsplash curation quality (`v0.3.4`)**: Defaulted Unsplash browsing to `popular` with config schema migration (`1 -> 2`) and 12-locale labels.
- **Tray "Open source" & Settings polish**: Added a cross-platform native tray `Open source` (`open_source`) action with platform icons on Windows, macOS, and Linux, added the corresponding Settings chip, and added the left-column `for Vespera` monoline vector dedication card with one-shot MG stroke choreography and zero idle CPU overhead.
- **Release manifest variants**: Expanded `latest-release.json` platform keys in `.github/workflows/release.yml` for per-package-type in-app update selection across Windows, macOS, and Linux.

## [0.1.1] - 2026-12-04

### Fixed & Improved

- **Gallery clarity, resolution separation & memory bounds (`#15`, `#20`, `#21`, `#26`, `#34`)**: Added `urls.raw`/`urls.full` and 2560px/1920px Unsplash renditions, separated preview vs. full-resolution apply upgrades (`ensure_original_asset`), raised thumbnail bounds (`THUMBNAIL_MAX_EDGE = 1280` with guarded decode allocation limits), and switched masonry tiles (`WallpaperImage`) to size-bucketed decoding.
- **Browsing, search, top bar & dock UX (`#16`, `#17`, `#18`, `#19`, `#24`, `#25`, `#27`, `#35`)**: Added unified keyword/tag/color/resolution search (`LibrarySearchStrip`), tile size options, earlier bottom prefetching, bidirectional infinite scroll (`prependEarlier`), persistent seen-history deprioritization & scroll restoration, polished frosted-glass top chrome, reworked `DockImageFitPanel` preview/save UX, and eliminated the startup dock expand-collapse flash.
- **P2P sync & distributed feeds (`#22`, `#28`, `#29`)**: Fixed macOS/Windows LAN adapter filtering, concurrent LAN receive & clock-skew handling, cloud `p2pMetadata` failover, P2P `PeerFeedHydrator` manifest/blob caching, and open `still-feed/v1` + JSON Feed 1.1 + MediaRSS/Atom relay feed support (`docs/DISTRIBUTED_FEED_PROTOCOL.md`).
- **Rotation weighting, history & recovery reconciliation (`#23`, `#31`, `#32`, `#33`)**: Added favorite weighting (`favorite_weight` `1..10`) in rotation planning, automated transaction reconciliation without manual confirmation prompts, and fixed false "Disconnected display" / "Original image unavailable" projections across local and synced history.
- **Architecture & incremental build profiles (`#30`)**: Extracted `wallpaper-model` from `wallpaper-core` and added `release-fast` / `wasm-release-fast` / `package_plugins.py --fast` build profiles.

## [0.1.0] - 2026-12-01

### Added

- **Cross-platform desktop client & CLI**: Flutter desktop UI backed by Rust core crates (`wallpaper-core`, `wallpaper-storage`, `wallpaper-platform`, `wallpaper-source-host`, `wallpaper-plugin-registry`, `wallpaper-plugin-sdk`, `wallpaper-flutter-bridge`) and headless `wallpaper` CLI.
- **Native per-display drivers (API 2)**: Windows `IDesktopWallpaper` COM + lock screen, macOS `NSWorkspace` + CoreGraphics UUIDs, and Linux Wayland / X11 backends (`Hyprland`, `Niri`, `Sway`, `COSMIC`, `GNOME`, `KDE Plasma`, `Xfce`, `Cinnamon`, `awww`/`swww`, `swaybg`, `feh`, `xwallpaper`, XDG Wallpaper Portal, and custom command mode) with file-backed undo snapshots.
- **Zero-WASI WebAssembly plugin system**: 16 bundled official plugins covering online sources (Bing, NASA APOD, Unsplash, Wallhaven, Reddit, Google Earth View, ArtStation, MediaRSS), local folders, 5-mode Image Fit, Super-Resolution, Story Translation, Source Frequency weighting, Desktop Widgets (Picture Story, Daily Quote), and Cross-Device Wallpaper Sync.
- **Automation & portability**: Interval, daily, startup, wake, and display-hotplug rules (`automation.json`), single `StillData/` portable layout (or Linux XDG installed mode), and `age`-encrypted backups.
- **LAN & Still Cloud sync**: Direct LAN pairing over mDNS + TLS 1.3 with 6-digit PINs, plus optional account sync and wallpaper relay via self-hosted or hosted [Still Cloud](https://github.com/still-app/still-cloud).
- **12 UI languages**: English, 简体中文, 繁體中文, 日本語, 한국어, Deutsch, Français, Español, Português, Italiano, Русский, and العربية (RTL).

[Unreleased]: https://github.com/still-app/still/compare/v0.1.5...main
[0.1.5]: https://github.com/still-app/still/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/still-app/still/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/still-app/still/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/still-app/still/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/still-app/still/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/still-app/still/releases/tag/v0.1.0
