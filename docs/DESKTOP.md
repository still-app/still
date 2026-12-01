# Desktop Behavior & Windowing

## Library & Floating Dock

- **Local Imports**: Supports file picker and drag-and-drop onto the window. Files are staged before commit; identical content hashes are deduplicated, while differing files with matching names receive numbered suffixes. Undecodable files are skipped.
- **Floating Detail Dock**: When idle, the bottom-right dark glass dock displays the full-bleed *Still* wordmark alongside quick transport controls. Selecting an artwork expands the dock with its title, attribution, story text, per-display target selector, and image-fit picker while keeping the gallery full-width underneath. Pressing `Esc` closes the action tray without dismissing the artwork story.
- **Top Chrome & HiDPI**: The top bar occupies an independent layout band so the first gallery row starts cleanly below it. Thumbnails decode from source assets scaled to actual display dimensions and device pixel ratio (`PerMonitorV2` on Windows).
- **Display Identity**: Displays show friendly indices in the UI while persisting stable platform identifiers (Windows device paths, macOS CoreGraphics UUIDs, Linux XRandR / Wayland `xdg-output` connector names) so rearranging monitors preserves per-display preferences.

## Sources & Feed Pagination

- Sources are discovered, installed, and configured from the **Plugins** and **Sources** pages. Connection checks run read-only previews without importing assets or advancing feed cursors.
- Enabled sources interleave into the gallery feed and paginate independently; a failure or rate limit (`HTTP 429` / `Retry-After`) pauses only the affected source while other sources continue loading.
- **Download Controls**: Enabling *Wi-Fi only* pauses online fetches on metered/non-Wi-Fi interfaces without marking sources as failed. Quality preferences (`original`, `balanced` ≥2560 px, `space-saver` ≥1920 px) apply only to newly downloaded items and never re-encode existing local files.

End-to-end source smoke check:

```bash
python scripts/smoke_sources.py --library target/debug/wallpaper_flutter_bridge.dll --root .tools/source-smoke --online
python scripts/smoke_sources.py --library target/debug/wallpaper_flutter_bridge.dll --root .tools/source-smoke --verify
```

## Image Fitting

The bundled **Still Image Fit** WebAssembly plugin declares five modes: *Blurred Backdrop* (default), *Fill*, *Fit*, *Stretch*, and *Original Size*. When no per-display preference is saved, *Blurred Backdrop* centers the sharp subject up to native resolution and fills any remaining area with a soft blurred backdrop of the same image. Derived outputs are stored under `library/processed/` so clearing thumbnail caches never breaks active wallpapers or undo.

## Automation & Triggers

Rotation schedules and multi-condition rules share `automation.json` in the data root. Supported triggers:

| Trigger | Behavior |
| --- | --- |
| Fixed interval | Evaluated from the most recent execution (minimum 5 s) |
| Daily local time | Evaluated against the current local UTC offset (at most once per calendar day) |
| Startup | Fires after state and platform driver initialization |
| Wake | Native sleep/wake hook with 5 s deduplication |
| Display connected | Re-probes displays and fires only for newly attached platform IDs |

Manual desktop changes pause active automation and serialize through the shared execution queue so in-flight native calls settle cleanly before subsequent changes run.

## System Integration & Portable Data

- **Native Runners**: All three platforms provide borderless chrome, system tray integration, single-instance activation, `--background` startup, and absolute-path image forwarding (JPEG, PNG, WebP).
- **Autostart**: Registers a Windows current-user Run entry, macOS LaunchAgent, or Linux XDG autostart entry pinned to the resolved `--portable-root` and `--background`.
- **Data Root Precedence**: Explicit `--portable-root` -> non-empty `STILL_DATA_DIR` -> `StillData/` adjacent to the executable (or `.app` bundle on macOS), or XDG directories in Linux system-install mode.
- **Encrypted Backups**: Backups exclude sessions, device tokens, and source secrets by default. Optional credential inclusion requires a passphrase of at least 12 characters using standard `age` encryption. Restore verifies the archive before replacing files inside an exclusive cross-process lock.
- **Logs**: Rotating JSONL logs (512 KiB × 4 files) under the data root with automatic redaction of tokens, credentials, sensitive query parameters, and user paths.

See [Platform Driver Protocol](PLATFORM_DRIVERS.md) and [Sync Client Protocol](SYNC.md) for lower-level contracts.
