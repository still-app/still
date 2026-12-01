# Minimal Widget Plugin Template

Standalone starter template for a third-party Still widget plugin targeting
API `1.12.0`. This directory is intentionally excluded from the root Cargo
workspace so it can be copied into an external repository as-is.

## Quick start

1. Copy `plugins/_widget-template/` to your plugin directory (for an in-repo
   widget, name the folder `plugins/<kebab-name>/` and update `package.name`
   to `wallpaper-plugin-<kebab-name>` and `plugin.toml` `id` to
   `org.wallpaper.widget.<kebab-name>`).
2. Update `Cargo.toml` to point `wallpaper-plugin-sdk` at your checkout or SDK
   dependency, customize `src/lib.rs`, and replace `logo.png` with a 64x64 PNG.
3. Run unit tests against the offline fixture:
   ```sh
   cargo test
   ```
4. Build the portable no-WASI Wasm module:
   ```sh
   cargo build --release --target wasm32-unknown-unknown
   ```

See `docs/WIDGET_PLUGINS.md` for the full API `1.12.0` contract, validation
limits, and four-file packaging instructions.
