# Architecture & Maintenance Conventions

## Dependency Direction

Flutter features follow a strict unidirectional layering:

```text
Window Shell -> Page Contributions -> Domain Controllers / Capabilities -> Services, Platform Interfaces & Rust FFI
```

`StillAppState` delegates startup lifecycle, selection side-effects, and cross-domain listeners to dedicated application coordinators (`AppLifecycleCoordinator`, `SelectionEffectsCoordinator`, `CrossDomainWiring`) alongside `ApplicationSnapshots` and `ApplicationDataSession` without duplicating domain-owned state. The CLI (`apps/wallpaper-cli`) and tray daemon (`apps/still-daemon`) reuse the same Rust crates directly. Still Cloud deploys independently and is not coupled to the local desktop workflow.

The desktop client uses the standalone `material_ui` package with registered localization delegates. Localization source strings live in ARB files (`apps/wallpaper-flutter/lib/l10n/`) and generate Dart bindings via `flutter gen-l10n`.

| Rust Crate | Responsibility |
| --- | --- |
| `wallpaper-model` | Serializable domain schemas shared across crates without storage or OS dependencies |
| `wallpaper-core` | Directory scanning, candidate selection, scheduling rules, and portable paths |
| `wallpaper-storage` | SQLite schema migrations and domain-scoped persistence queries |
| `wallpaper-platform` | Platform driver protocol client, trust fingerprints, and native desktop snapshots |
| `wallpaper-plugin-sdk` | Typed source, image-processor, widget, and declarative UI contracts + Wasm ABI |
| `wallpaper-plugin-registry` | Plugin discovery, package verification, installation, and sandbox execution |
| `wallpaper-host-support` | Scoped HTTP client, SHA-256 streaming helpers, thumbnail cache, and image dimension guards |
| `wallpaper-imaging` | Image resizing/cropping, FSR/Lanczos enhancement pipeline, and fast-path desktop rendering |
| `wallpaper-widgets` | Host-side widget runtime, scheduling, and layout projection |
| `wallpaper-sources` | Source runtime orchestration, credential injection, download validation, and feed fetching |
| `wallpaper-flutter-bridge` | Narrow JSON FFI bridge (`TrimMemory`, `AppUpdate`, domain dispatch) for the desktop client |

Source, image-processing, policy, translation, and widget plugins are isolated WebAssembly packages without direct database, shell, or network access. Platform drivers are user-authorized native executables operating under a separate trust boundary.

## Page Contributions & Domain Ownership

`PluginContributionProvider` publishes immutable `PluginPageContribution` snapshots declaring routes, bodies, toolbars, backdrops, and activation callbacks. `PluginContributions` validates ownership and unique keys, providing deterministic ordering and fallback routing when a contribution is disabled or removed.

- **Library (`LibraryWorkspaceController`)**: Owns catalog projections, selection, favorites, view queries, imports, file watching (`watch_coordinator`), and paginated feed loading (`feed_coordinator`). Startup renders cached local entries first and runs background discovery asynchronously so network latency never blocks launch.
- **Wallpaper Session (`WallpaperSession`)**: Owns display enumeration, active driver selection, desktop/lock-screen application, exact undo snapshots, execution history, and image previews. All desktop mutations serialize through a single execution queue.
- **Automation (`AutomationWorkspaceController`)**: Owns `automation.json` editing, wake-event deduplication, sync projection, and the `AutomationController` runtime. Quick rotation edits and full rule editing operate on the same underlying schema and conflict-detection revision.
- **Sources (`SourcesWorkspaceController`)**: Owns source instance selection, per-content configuration inheritance, and read-only connection diagnostics. Credentials are write-only inputs and are never echoed back from the host.
- **Plugins (`PluginsWorkspaceController`)**: Owns plugin inventory, HTTPS channel subscriptions, updates, and installation transactions. Source enablement is stored in `plugin_installations.enabled` independently of per-instance or per-content flags.

All core desktop sections (Library, Favorites, History, Automation, Displays, Sources, Plugins, Account & Sync, Settings, and optional Widgets) render through `PluginContributions`.

## Data Ownership & Concurrency

- **SQLite (`wallpaper-storage`)**: Authoritative store for assets, source instances, favorites, execution history, and rule projections. Schema migrations preserve monotonic version history.
- **`automation.json`**: Human-editable source of truth for automation schedules; SQLite mirrors the last valid snapshot for recovery and history joins.
- **Portable JSON (`state.json`, `settings.json`)**: UI state, client preferences, and sync state, updated atomically via temp-file + backup swap with startup recovery.
- **Cross-Process Lock (`.still-root.lock`)**: Normal bridge and CLI operations acquire shared leases; backup and restore operations hold an exclusive lease for the full transaction. OS process termination releases the lock automatically.
- **Credential Hygiene**: Secrets are never written to plain configs, logs, diagnostics, or sync payloads; absolute local paths are never uploaded.

## Automation & Native Desktop Execution

Basic rotation and advanced rules share schema v1 in `automation.json`. `enabled` pauses all scheduled runs; `defaultPolicyId` designates the fallback rotation policy when no higher-priority rule targets a display. Manual desktop changes immediately supersede pending automated plans and pause rotation.

Platform Driver API 2 provides optional `currentDesktopState` and `restoreDesktopState` snapshots capturing image paths, stable display IDs, and native options (Windows position/background color, macOS AppKit scaling/clipping/color, GNOME/Cinnamon GSettings values). Before undoing, the host verifies the desktop was not modified externally; drivers without exact option capture explicitly report `image_only` restoration.

## Maintenance Guidelines

- Keep domain logic in Rust crates and Flutter services; keep views declarative and free of direct I/O.
- Keep test fixtures isolated under `test/fixtures/` or `tests/fixtures/`; never commit build outputs, local caches, or credentials.
- Run `python scripts/check.py` before opening a pull request.
- Update protocol documentation whenever plugin, driver, or sync contracts change.
