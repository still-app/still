# Daily Quote Widget

Official Still widget plugin (`org.wallpaper.widget.widget-quote`, version
`0.2.0`, API `1.13.0`) for quotes and real wallpaper stories, in app or on the
desktop.

## Capabilities

- **Surfaces**: In-app cards (`in_app`) and desktop overlays (`desktop`).
- **Bindings**: Independent, current wallpaper or selected wallpaper.
- **Update policy**: `interval` (`min_seconds = 60`, `default_seconds = 3600`)
  with manual refresh support (`supports_manual_refresh = true`).
- **Permissions**: Pure Wasm with no WASI, network, filesystem, or process
  access.

## Configuration

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `collection` | Select | `curated` | `curated`, `custom`, `both`, `story`, `feed`, `imported`, or `all`. |
| `custom_quotes` | Text | *(empty)* | One quote per line: `Quote — Author \| Source`. |
| `cadence` | Select | `hourly` | Rotation schedule: `manual`, `hourly`, `daily`, or `custom_minutes`. |
| `interval_minutes` | Number | `60` | Interval in minutes (`1`–`1440`) when `cadence` is `custom_minutes`. |
| `show_attribution` | Toggle | `true` | Display author and source attribution when available. |

When `collection` is set to `custom` and no custom quotes have been entered,
the widget returns a localized empty state explaining how to add entries.

## Stories, subscriptions and files

In the widget's Content tab, `story` displays the bound wallpaper's actual
story and credits. Choose current or selected wallpaper as the content binding.
Missing stories produce an explanation rather than generated text.

`feed` accepts public RSS, Atom and compatible JSON endpoints, each with an
editable name and refresh interval. The host downloads bounded content and
retains its author, source and original-page URL. Failed refreshes show the
reason while keeping cached text. Disabled instances and inactive input types
do not fetch. Credential-bearing URLs are rejected.

`imported` accepts UTF-8 text, JSON, RSS and Atom files. Text uses one entry per
line: `Quote — Author | Collection | https://example.org/original` (attribution
is optional). JSON accepts objects with `text`, optional `author`, `source` and
`source_url`; common `quote`, `content`, `hitokoto` and `q` fields are recognized.
Each input is limited to 256 KiB and 128 normalized entries. Multiple sources
are interleaved before truncation. Imports copy content, never the original
absolute file path. `all` combines available collections.

The host provides these inputs through the public API 1.13 text-input contract;
the Wasm plugin retains no direct network or filesystem access.

## Appearance and synchronization

The default is a flat square glass surface with regular UI typography and
separate credits. No gradient, decorative quote marks or forced italics are
added. Existing custom typography, colors and geometry remain configurable.

Account preferences sync includes content, subscriptions, imported entries,
appearance, placement, surface, instance enabled state and explicitly
configured plugin switches. Download caches and credentials are excluded;
receiving devices retain local monitor bindings. Account sync and its
preferences category must be enabled. Existing curated/custom and schedule
settings remain compatible.
