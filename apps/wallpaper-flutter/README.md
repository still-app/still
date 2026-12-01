# Still Desktop

Cross-platform Flutter desktop client for Windows, macOS, and Linux. See the [root README](../../README.md) for prerequisites, SDK preparation, and build instructions.

## Directory Layout

- `lib/features/` & `lib/widgets/`: Feature workspaces, pages, and shared UI primitives.
- `lib/state/`: Application state composition, lifecycle draining, and cross-domain coordination.
- `lib/models/`: UI and persisted data models.
- `lib/services/`: Storage, sync, library scanning, encrypted backups, logging, and Rust FFI bindings.
- `lib/platform/`: Platform capabilities, portable storage paths, and native driver management.
- `lib/l10n/`: Localization ARB files (12 languages) and generated Dart delegates (`flutter gen-l10n`).
- `test/`: Unit, contract, and widget tests with isolated fixtures in `test/fixtures/`.

Native runners manage borderless window chrome, system tray integration, single-instance handoff, display events, and autostart registration. Core domain logic is shared with the CLI through the Rust FFI bridge (`crates/wallpaper-flutter-bridge`).
