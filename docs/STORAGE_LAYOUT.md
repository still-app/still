# Storage profiles

Rust `wallpaper_core::storage_layout` resolves profile paths for the CLI and Flutter. Resolution is read-only. Flutter invokes the core ABI before creating application services; it does not maintain a second XDG resolver.

## Selecting a profile

- Default launches preserve the portable layout: `StillData` beside the executable (`.app` sibling on macOS), or the unique existing legacy `data` directory. Conflicting populated directories require an explicit choice.
- `--portable-root PATH` selects an explicit profile anchor; an existing profile manifest is authoritative. `STILL_DATA_DIR` remains supported for portable launches.
- Linux `--storage-mode=installed` selects XDG storage. The installed desktop-entry template is `packaging/linux/com.still.app.desktop`. `STILL_STORAGE_MODE=installed` is also supported for launchers. An explicit profile anchor takes precedence over this environment default.
- No write failure changes modes or silently creates another profile. A populated portable profile next to the executable blocks a new installed profile until the user explicitly migrates or continues using that profile.

## Classified paths

| Category | Installed Linux | Portable |
| --- | --- | --- |
| Configuration | `$XDG_CONFIG_HOME/still` (default `$HOME/.config/still`) | profile root |
| Persistent data | `$XDG_DATA_HOME/still` (default `$HOME/.local/share/still`) | profile root |
| Rebuildable cache | `$XDG_CACHE_HOME/still` (default `$HOME/.cache/still`) | `cache/` |
| State | `$XDG_STATE_HOME/still` (default `$HOME/.local/state/still`) | profile root |
| Temporary work | cache `temp/` | `temp/` |
| Session resources | valid `$XDG_RUNTIME_DIR/still/<profile identity>` | same session policy |

Relative XDG values are ignored. Configuration includes settings, automation, permissions and sync configuration. Data includes original images, the single SQLite database, plugins, drivers, models and runtime packages. Database history remains in that database with assets and transactions so atomic recovery does not split across databases. Loose UI state and logs use the state category; thumbnails, translations, rendered adaptations and enhanced outputs use cache. Core exposes typed storage categories and validated plugin namespaces for future host capabilities.

The root is always the data anchor. A private `.still-storage.json` pins installed category paths; changing environment variables later does not create a second configuration for that database. Portable manifests contain no absolute paths and survive moving the directory. Installed category ownership markers prevent different data anchors from sharing mutable configuration/state/cache directories. Categories cannot overlap or use symlink redirection. Existing parent permissions are retained; newly owned directories are private.

The runtime base must be a real directory owned by the current user with mode 0700. The profile subdirectory is created privately during preparation; its path is recomputed per session and never pinned in the manifest. If a safe runtime base is missing, resolution returns a warning and no private session-file location; it does not put session files in the persistent data directory. Existing Linux instance IPC uses the session bus. The physical root lock/epoch remains in the data anchor for cross-session data coordination.

Preparation runs under the same root's exclusive lease. CLI, Flutter FFI, sources, image processing, translation and enhancement readers reopen the same pinned profile. Application code does not rewrite global HOME/XDG variables. Linux autostart registrations reopen the fixed data anchor, so they retain its classified layout even when normal environment defaults change.

## Backup, migration and rollback

Backup format 2 records `config/`, `data/` and `state/` logical categories, with no machine-specific category paths. Version 1 portable archives remain readable. Restoring either format targets the current profile's categories; a portable backup can explicitly migrate into an initialized installed profile, or the reverse.

Create and verify a backup before changing modes. Initialize an empty target profile with the intended mode, launch that profile and explicitly restore the backup. Verify the library and settings before retiring the original profile. There is no automatic move or deletion of the old profile. An existing unclassified data directory is rejected rather than treated as a new installed library.

Restore verifies the archive before touching live metadata. Each target category has staging and rollback on its own filesystem, so configuration/state may reside on another disk. SQLite is validated then restored in place, preserving its inode and sidecar paths. Layout/ownership manifests, active-root selection, locks and epoch markers are excluded from archives and remain in place during restore. On failure, metadata rolls back across all categories; failed rollback material is retained with an explicit recovery location. Caches, runtime files, logs, backups and diagnostic outputs are not restored over the current profile.

## Verification boundary

The 2026-11-24 isolated Linux run verified CLI/FFI path agreement, installed preparation and 0700 runtime, plugin installation, real image scan/render into classified cache, and moving a portable root containing spaces and Chinese characters. A native Flutter test put config/state on `/dev/shm` and data/cache under `/tmp`, restored an actual SQLite backup and verified the database inode stayed unchanged. Cross-mode metadata migration and old archive compatibility are also covered.

This does not assert a new Linux full-GUI release, every optional model/backend write, macOS session integration or actual logout/reboot lifecycle verification. Those platform/feature checks remain separate integration work.

Specification: [XDG Base Directory 0.8](https://specifications.freedesktop.org/basedir/latest/).
