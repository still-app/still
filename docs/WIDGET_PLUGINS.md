# Widget Plugins (API 1.12.0 / text inputs 1.13.0)

Still's additive widget capability (API `1.12.0`, or `1.13.0` for text inputs) lets official and third-party
Wasm plugins render calm, structured content cards for both in-app views and
native desktop overlays without granting WASI, filesystem, process, or network
access.

## 1. Contract Overview

A widget plugin uses the same portable four-file package format
(`plugin.toml`, `plugin.wasm`, `logo.png`, `README.md`) and JSON wire ABI
(`export_source_plugin!`) as other Still plugins:

- **`plugin.toml`**:
  - `kind = "widget"`
  - `id = "org.wallpaper.widget.<kebab-name>"` (third-party packages may use
    their own reverse-DNS namespace when installed outside official repo checks)
  - `api_version = "1.12.0"` (`wallpaper_plugin_sdk::WIDGET_API_VERSION`)
  - `config_schema_version = 1`
  - `module = "plugin.wasm"`, `logo = "logo.png"`
  - `[compliance]` declaring `access`, `attribution`, and `cache`
- **`Plugin` implementation**:
  - `manifest()` must match `plugin.toml` (`id`, `name`, `version`,
    `api_version = "1.12.0"`) and declare `allowed_hosts = []`.
  - `capabilities()` must return `SourceCapabilities::default()`.
  - `widget()` returns `Some(WidgetDescription)`.
  - `render_widget(&self, request: &WidgetContentRequest)` returns
    `Result<WidgetContentResult, PluginError>`.
  - `config_schema()`, `config_ui_schema()`, and `validate_config()` declare
    and validate widget settings; every field in `config_schema` must appear
    exactly once in `config_ui_schema`.

At runtime, the host compiles `plugin.wasm` for `wasm32-unknown-unknown` with
zero host imports. All context arrives through `WidgetContentRequest`
(`instance_id`, `config`, `binding`, `locale`, `now_unix_seconds`,
`refresh_nonce`, and bounded `wallpaper: Option<WidgetWallpaperContext>` when a
wallpaper binding is declared).

## 2. `WidgetDescription`

`WidgetDescription` declares static widget capabilities during `Describe`:

| Field | Type | Meaning |
| --- | --- | --- |
| `default_title` | `BTreeMap<String, String>` (`UiText`) | Localized default title (`en`, `zh`, etc.). |
| `supported_surfaces` | `Vec<WidgetSurface>` | Allowed display surfaces (`in_app`, `desktop`). |
| `supported_bindings` | `Vec<WidgetBindingKind>` | Context bindings (`none`, `current_wallpaper`, `selected_wallpaper`). |
| `update_policy` | `WidgetUpdatePolicy` | When the host re-evaluates `render_widget`. |
| `default_size` | `WidgetSize` | Suggested width and height in logical pixels. |
| `supports_manual_refresh` | `bool` | Enables user-triggered refresh (`refresh_nonce` increments). |
| `max_blocks` | `u8` | Maximum blocks this widget may emit (`1`–`16`, default `8`). |

## 3. `WidgetBlock` and Honest Empty States

`render_widget` returns `WidgetContentResult`:

```json
{
  "blocks": [
    { "type": "heading", "text": "Aurora Over Kirkjufell" },
    { "type": "body", "text": "Green ribbons of solar wind...", "max_lines": 6 },
    { "type": "caption", "text": "Photo by A. Lindqvist · NASA APOD" }
  ],
  "next_refresh_seconds": null
}
```

Supported `WidgetBlock` variants (`#[serde(tag = "type", rename_all = "snake_case")]`):

- `heading { text }` — primary title line.
- `body { text, max_lines? }` — paragraph text with optional line clamping.
- `quote { text, attribution? }` — emphasized quote with optional author.
- `caption { text }` — secondary credit, source, or section label.
- `metadata { label, value }` — compact key-value pair.
- `divider` — subtle visual separator.

When required context or user content is absent (for example, no wallpaper is
bound, a wallpaper has no story metadata, or a custom quote list is empty),
return `blocks: []` and `empty_state: Some(WidgetEmptyState { title, detail })`
localized to `request.locale`. Never fabricate stories or metadata. Returning
both non-empty `blocks` and `empty_state` is a protocol error.

## 4. `WidgetUpdatePolicy` and Caching

The host schedules `render_widget` strictly according to `update_policy` and
caches outputs by content hash so unchanged results trigger zero background
repaints:

- `static` — re-rendered only on configuration or locale changes.
- `on_wallpaper_change` — re-rendered when the active wallpaper (or active
  translation) changes.
- `on_selection_change` — re-rendered when the library selection changes.
- `interval { min_seconds, default_seconds }` — re-rendered on a bounded
  interval; `render_widget` may return `next_refresh_seconds` (or `None` to
  pause automatic polling, e.g. in manual mode).
- `daily` — re-rendered once per day boundary.

Because Wasm widgets have no system clock or RNG, derive time-based rotation
deterministically from `request.now_unix_seconds`, `request.instance_id`, and
`request.refresh_nonce`.

## 5. Display Surface Separation

Widgets generate **content only**; they never supply HTML, CSS, Flutter widgets,
or native window coordinates. The host owns presentation across surfaces:

- **`WidgetSurface::InApp`**: renders semantic blocks inside app cards using the
  host theme, typography, accessibility semantics, and responsive layout.
- **`WidgetSurface::Desktop`**: renders the same validated block payload inside
  the platform desktop overlay with host-owned glass/contrast treatment, bounds
  clamping, and click-through or drag policies across Windows
  (`win32_layered_gdiplus`), Linux (`linux_gtk_cairo`), and macOS
  (`macos_nswindow_appkit`), falling back cleanly to `WidgetSurface::InApp`
  when a desktop overlay backend is unavailable.

Because content generation is pure and surface-agnostic, one Wasm binary works
identically on both surfaces.

The default presentation uses a flat translucent square surface, normal UI
typography and separate credits. It adds no gradients, decorative quotation
marks or forced italics. Explicit user typography, color and geometry settings
remain authoritative.

## 6. Bounds and Validation Limits

The SDK (`WidgetDescription::validate`, `WidgetContentResult::validate`) and
plugin registry enforce these hard bounds at install and render time:

- `default_title`: at least one non-blank locale string; each <= 200 bytes.
- `supported_surfaces` and `supported_bindings`: each must be non-empty.
- `default_size`: width `120..=1920`, height `64..=1200`.
- `max_blocks`: `1..=16`; `blocks.len() <= max_blocks`.
- `WidgetUpdatePolicy::Interval`: `min_seconds >= 60`,
  `min_seconds <= default_seconds <= 86400`.
- `WidgetContentResult`: serialized JSON <= 64 KiB; `blocks` and `empty_state`
  are mutually exclusive.
- `logo.png`: 64x64 PNG <= 256 KiB.
- Network/source permissions: `allowed_hosts` must be empty and
  `SourceCapabilities` must be all `false`.

## 7. Building, Testing, and Packaging a Third-Party Widget

1. **Start from the template**: copy `plugins/_widget-template/` (or inspect
   official widgets in `plugins/widget-story/` and `plugins/widget-quote/`).
2. **Test offline with fixtures**: add a `WidgetContentRequest` JSON file under
   `tests/fixtures/` and verify `widget().unwrap().validate()`,
   `render_widget(&req)`, and `result.validate(desc.max_blocks)` with
   `cargo test`.
3. **Validate in-repo contract** (for workspace widgets):
   ```sh
   python scripts/check_plugins.py
   ```
4. **Compile portable Wasm**:
   ```sh
   cargo build --release --target wasm32-unknown-unknown
   ```
5. **Package**: for workspace plugins run:
   ```sh
   python scripts/package_plugins.py <plugin-dir-name>
   ```
   For standalone third-party widgets, assemble the four files (`plugin.toml`
   with `module_sha256` and `logo_sha256`, `plugin.wasm`, `logo.png`, and
   `README.md`) in a folder named `<plugin-id>/` and install via Still's plugin
   installer.

## 8. Bounded text inputs (API 1.13.0)

Declare `api_version = "1.13.0"` and optional `WidgetDescription.text_inputs`
to consume user-selected public feeds or imported collections. Each
`WidgetTextInputDefinition` declares a unique `key`, localized `label`, allowed
`formats` (`rss`, `atom`, `json`, `text`), `allow_remote`, `allow_import`,
`max_bytes`, `max_entries` and optional `active_when { config_key, values }`.
Use `WIDGET_TEXT_INPUT_API_VERSION` for this version. API 1.12 widgets without
text inputs remain supported.

The host supplies normalized `WidgetContentRequest.inputs`, keyed by the
declaration key. Entries contain `text` and optional `author`, `source` and
`source_url`. Wasm still has no network, filesystem or process access. The host
only resolves active declarations for enabled instances, bounds downloads and
parsing, interleaves multiple collections before truncating, and caches by
source configuration. Manual refresh can request new data. A failed refresh
retains cached content with a visible stale/error status. Public HTTP(S) feeds
are supported; URLs containing credentials or auth query parameters are rejected.

An instance stores `text_sources` per declared key: remote sources contain
`id`, `label`, `url`, `format`, `refresh_seconds`; imported sources contain
`id`, `label`, `entries`. Import copies normalized content, never the original
absolute file path. Each declaration is bounded to 256 KiB and 256 entries;
instance settings have a combined 512 KiB limit. Plugins may tighten these
bounds. See Daily Quote for a complete implementation.

## 9. Account synchronization

Widget configuration, content bindings, appearance, placement, surface, enabled
state, subscriptions and imported content belong to account **preferences**
sync. Explicitly configured plugin master switches synchronize separately.
Uninstalled plugin settings remain pending until that plugin is available;
sync does not install plugins automatically. Download caches and credentials
are excluded. Receiving devices preserve local monitor bindings because
monitor IDs are machine-specific. Account sync and its preferences category
must be enabled.
