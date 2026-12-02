# Plugins

Still plugins compile to `wasm32-unknown-unknown` without WASI or direct filesystem, socket, clock, or process access. Each package directory owns its `Cargo.toml`, `plugin.toml`, 64×64 `logo.png`, `i18n/*.json` localizations, `README.md`, and offline `tests/fixtures/`. The host validates package digests and executes declared requests inside isolated sandboxes.

| Directory | Kind | Status | Access / Role |
| --- | --- | --- | --- |
| `local-folders` | `source` | stable | User-selected local folders with hash deduplication |
| `bing` | `source` | experimental | Bing homepage daily image archive |
| `nasa-apod` | `source` | stable | NASA APOD Basic API (`science.nasa.gov`) |
| `wallhaven` | `source` | stable | Wallhaven API v1 (optional API key for NSFW) |
| `mediarss` | `source` | stable | User-supplied HTTPS Media RSS / Atom / image RSS feeds |
| `artstation` | `source` | stable | Public first-party artist `projects.json` feed |
| `google-earth-view` | `source` | compatibility | Community Earth View archive or user-supplied JSON catalog |
| `unsplash` | `source` | experimental | Unsplash API v1 (default curated feed or personal Access Key) |
| `reddit` | `source` | experimental | Arctic Shift archive fallback or approved Reddit OAuth app |
| `image-fit` | `image_processor` | stable | Offline 5-mode per-display composition (bundled) |
| `super-resolution` | `image_processor` | experimental | CPU spatial scaling, optional Real-ESRGAN NCNN, or AUTOMATIC1111 API |
| `story-translation` | `text_processor` | experimental | OpenAI-compatible story translation (local or HTTPS) |
| `source-frequency` | `content_policy` | stable | Weighted round-robin mixing (`1–10`) for Home gallery |
| `widget-story` | `widget` | stable | Displays title, story, translation, and credits |
| `widget-quote` | `widget` | stable | Quotes, stories, RSS/Atom/JSON feeds, and imported text |
| `wallpaper-sync` | `utility` | stable | Configuration schema & UI for LAN TLS 1.3 / Still Cloud wallpaper sync |
| `wallpaper-notes` | `utility` | stable | Developer reference example for declarative UI (API 1.9); excluded from bundled release assets |

Each installed plugin represents a capability from which users can create multiple instances and content definitions. Instance settings, credentials, OAuth state, and save folders are stored per instance in SQLite; source credentials are never read from environment variables or echoed back from the host.

Every package includes its 64×64 `logo.png` hashed alongside `plugin.wasm`; no host-side plugin-name mapping is required for UI branding.

Scaffold and build a plugin:

```bash
python3 scripts/new_source_plugin.py example-source --display-name "Example Source"
python3 scripts/check_plugins.py
cargo test -p wallpaper-plugin-example-source
python3 scripts/package_plugins.py example-source
```

Bump and repackage an existing plugin:

```bash
python3 scripts/bump_plugin.py example-source 0.2.0
cargo check -p wallpaper-plugin-example-source
python3 scripts/package_plugins.py example-source
```

See [Plugin Development](../docs/PLUGIN_DEVELOPMENT.md) and [Widget Plugins](../docs/WIDGET_PLUGINS.md) for contracts, security bounds, fixtures, and schema migrations.
