# Plugins

All online sources implement `wallpaper_plugin_sdk::SourcePlugin`. A plugin only describes
configuration, builds constrained HTTPS requests, and maps a response into `WallpaperItem`; the host
owns credentials, HTTP, retries, downloads, persistence and wallpaper changes.

Every package uses the single current manifest format and owns its 64×64 `logo.png`. The package builder hashes the
logo together with the Wasm module; the host validates it and renders it on capability and instance
cards. Community plugins get the same logo slot from the template—no host-side source-name mapping is
required.

| Directory | Status | Access path |
| --- | --- | --- |
| `mediarss` | stable | user-supplied HTTPS Media RSS |
| `bing` | experimental | Bing homepage image archive |
| `nasa-apod` | stable | official NASA APOD Basic API |
| `wallhaven` | stable | official Wallhaven API v1 |
| `unsplash` | experimental | API adapter only for separately authorized uses; standard guidelines restrict wallpaper apps |
| `reddit` | experimental | registered app + OAuth Data API |
| `artstation` | stable | public first-party artist `projects.json` feed; no page scraping |
| `google-earth-view` | compatibility | community archive or user-supplied authorized JSON catalog |
| `local-folders` | stable | host-scanned folders selected by the user |
| `image-fit` | stable | offline image processing; included with the application |
| `super-resolution` | experimental | optional Real-ESRGAN NCNN models/import or explicitly selected AUTOMATIC1111 API |

`experimental` means the parser and offline contract are implemented but the provider access path,
terms, or production quota still needs release-time verification. `compatibility` means the former
source has no stable public API; Earth View uses a historical community archive by default and
also accepts authorized custom catalogs.

The desktop Sources page treats an installed package as capability only. Users can create multiple
instances of a package and multiple content definitions inside each instance. Instance configuration,
credentials, OAuth lifetime, proxy switch and save directory are isolated by instance in the portable
SQLite database. Plugins declare both instance-card and content-card fields. The CLI reads the same
portable database; environment variables and OS credential stores are not credential backends.

Create a source with:

```bash
python3 scripts/new_source_plugin.py example-source --display-name "Example Source"
python3 scripts/check_plugins.py
cargo test -p wallpaper-plugin-example-source
python3 scripts/package_plugins.py example-source
```

Update one plugin independently with:

```bash
python3 scripts/bump_plugin.py example-source 0.2.0
cargo check -p wallpaper-plugin-example-source
python3 scripts/package_plugins.py example-source
```

See [Plugin development](../docs/PLUGIN_DEVELOPMENT.md) for the protocol, security boundary,
fixtures, review checklist and schema migration rules.
