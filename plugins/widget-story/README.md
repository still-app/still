# Picture Story Widget

Official Still widget plugin (`org.wallpaper.widget.widget-story`, API `1.12.0`)
that renders the title, story, optional translated story, and attribution of
either the active wallpaper or the currently selected wallpaper.

## Capabilities

- **Surfaces**: In-app cards (`in_app`) and desktop overlays (`desktop`).
- **Bindings**: Current wallpaper (`current_wallpaper`) and selected wallpaper
  (`selected_wallpaper`).
- **Update policy**: `on_wallpaper_change` — re-renders only when the bound
  wallpaper changes, with zero background polling.
- **Permissions**: Pure Wasm with no WASI, network, filesystem, or process
  access.

## Configuration

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `show_title` | Toggle | `true` | Display the wallpaper title as a heading. |
| `show_story` | Toggle | `true` | Display the wallpaper story body. |
| `prefer_translation` | Toggle | `true` | Prefer the active translated story when available. |
| `show_original_with_translation` | Toggle | `false` | Show the original story below the translated text. |
| `show_credit` | Toggle | `true` | Display author, credit, and source attribution. |
| `max_story_lines` | Number | `6` | Maximum visible lines per story block (`1`–`24`). |

When no wallpaper is bound or the wallpaper carries no title, story, or credit,
the widget returns a localized empty state instead of fabricating text.
