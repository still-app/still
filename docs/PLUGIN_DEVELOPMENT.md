# Plugin Development Guide

Still plugins are standalone WebAssembly packages (`wasm32-unknown-unknown`) compiled without WASI or raw host imports. The same packaging, checksum verification, declarative UI, and sandbox runtime power source, image-processor, content-policy, text-processor, utility, and widget plugins.

## Package Structure

Each plugin lives under `plugins/<kebab-name>/`:

```text
plugins/example/
├── Cargo.toml        # Independent SemVer crate
├── plugin.toml       # Catalog, capability, and schema metadata
├── logo.png          # 64×64 PNG icon (<= 256 KiB)
├── README.md         # Source-specific setup and limits
├── src/lib.rs        # Plugin trait implementation
└── tests/fixtures/   # Deterministic offline response fixtures
```

Scaffold a new source plugin with:

```bash
python3 scripts/new_source_plugin.py <name>
```

Workspace members under `plugins/*` are discovered automatically without adding plugin crates to host dependencies. Validate with `python3 scripts/check_plugins.py` and build installable packages (containing `plugin.toml`, `plugin.wasm`, `logo.png`, and `README.md` with SHA-256 digests) via `python3 scripts/package_plugins.py <name>`.

## Sandbox & Security Boundaries

- Plugins run as pure `wasm32-unknown-unknown` modules with zero WASI imports: no filesystem, sockets, environment variables, clock, or subprocess access. Time and random seeds arrive via `SourceExecutionContext`.
- Outbound requests return typed `HostHttpRequest` descriptors executed by `wallpaper-source-host` with HTTPS enforcement, timeouts, rate limiting, and response-size caps.
- Allowed network scopes: `NetworkScope::DeclaredHost`, `NetworkScope::SubdomainOf`, or `NetworkScope::ConfiguredUrl` (locked to the user-configured HTTPS origin).
- Secrets use `ConfigFieldKind::SecretReference` (`sensitive: true`) and are stored in SQLite `source_credentials`. Plugins receive opaque `db:<instance-id>:<field>` references; the host injects credentials only into declared endpoints.
- Image downloads block loopback/private/non-public IPs, disable redirects, cap payloads at 50 MiB, decode-verify JPEG/PNG/WebP, and write atomically by content hash.

## Configuration Inheritance, UI Schema & Authorization

- **Instance vs. Content Overrides**: Source instances hold shared defaults and credentials; content entries store only overridden fields and merge dynamically on read.
- **Setup Guides & Token Refresh**: Plugins requiring API keys or OAuth implement `setup_guide()` (`SourceSetupGuide` with `credential_groups`) and `authorization()` / `build_authorization_refresh_request()` / `parse_authorization_refresh_response()`.
- **Declarative Card Layout**: `config_ui_schema()` and `content_ui_schema()` declare field ordering and widths (`Full`, `Half`, `Third`) covering every key in `ConfigSchema.fields`:

```rust
fn config_ui_schema(&self) -> ConfigUiSchema {
    ConfigUiSchema {
        card: vec![
            CardConfigItem::new("mode", CardFieldWidth::Half),
            CardConfigItem::new("query", CardFieldWidth::Half),
            CardConfigItem::new("access_key", CardFieldWidth::Full),
        ],
    }
}
```

- **Schema Migrations**: Bump `ConfigSchema.version` on breaking schema changes and implement pure `migrate_config()`. Use `scripts/bump_plugin.py` to bump Cargo and `plugin.toml` versions together. Upgrades execute atomically inside a SQLite transaction and roll back on failure.

## Image Processors & Enhancement (API 1.4 / 1.6)

- Image processor plugins (`kind = "image_processor"`, ID `org.wallpaper.processor.*`) implement `plan_image`, returning a bounded `ImageRenderPlan` (up to 4 layers, 32 MP cap, bounded blur radius). The host validates bounds and performs all pixel composition. See `plugins/image-fit/` for the official implementation.
- On-demand enhancement plugins (API `1.6.0`) declare model catalogs and verified HTTPS runtime packages via `ImageProcessorDescription.enhancement`. Downloads are user-initiated; Wasm still has zero filesystem, network, or GPU access. See [Super-Resolution](../plugins/super-resolution/README.md).

## Declarative Native UI & Regions (API 1.8 – 1.12)

Plugins may declare native host-rendered UI pages (`settings`, `navigation`, `tab`) and named extension regions (`settings`, `sources`, `displays`, `history`, `account_sync`, `widgets`) via `UiExtension`:

```json
{
  "id": "personal-note",
  "title": { "en": "Personal note", "zh": "个人备注" },
  "placement": "region",
  "region": "history",
  "order": 100,
  "body": { "type": "field", "key": "preview", "read_only": true }
}
```

- `visible_when`, `enabled_when`, and `required_when` support bounded equality, presence, and boolean combinators (`all`/`any`/`not`).
- API `1.10` adds `number_map` + `collection_number` (`context: "source_instances"`) for per-source weights without raw JSON editing.
- API `1.11` adds multi-source candidate attribution (`source_instance_ids`) for content-policy plugins (`plugins/source-frequency/`).
- API `1.12` adds `kind = "widget"` plugins (`render_widget`) and binds `text_processor` plugins to unified native UI. See [Widget Plugins](WIDGET_PLUGINS.md), [Wallpaper Notes](../plugins/wallpaper-notes/README.md), and [Wallpaper Sync](../plugins/wallpaper-sync/README.md).

## Update Channels

A plugin channel is a static HTTPS directory containing `catalog.json` and each plugin's four verified files (`plugin.toml`, `plugin.wasm`, `logo.png`, `README.md`):

```json
{
  "schema_version": 1,
  "plugins": [
    {
      "id": "org.wallpaper.source.bing",
      "version": "0.1.1",
      "name": "Bing",
      "kind": "source",
      "files": {
        "plugin.toml": "<sha256>",
        "plugin.wasm": "<sha256>",
        "logo.png": "<sha256>",
        "README.md": "<sha256>"
      }
    }
  ]
}
```

Supported `kind` values: `source`, `image_processor`, `content_policy`, `text_processor`, `utility`, and `widget`. Package a complete channel snapshot with `python scripts/package_plugins.py` and `python scripts/package_channel.py`.

The official channel is hosted at [still-app/still-plugins](https://github.com/still-app/still-plugins). Override the default channel at build time via `--dart-define=STILL_PLUGIN_CHANNEL=<HTTPS catalog.json URL>`. Updates that expand network hosts, local-folder permissions, or secret fields pause for explicit user confirmation rather than auto-installing.

## Testing Checklist

Verify every source plugin offline against deterministic fixtures in `tests/fixtures/`:

1. Standard response parsing (ID, source URL, creator, license/attribution, best image variant)
2. Empty results and pagination cursors/pages
3. Non-2xx status codes, malformed JSON/XML, and response-size limits
4. Source-specific edge cases (videos, deleted items, NSFW filtering)
5. Strict host scoping and credential injection (zero plaintext leaks)
