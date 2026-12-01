# Contributing to Still

Thank you for your interest in contributing to **Still**. Whether you are fixing a Linux Wayland compositor quirk, adding a curated artwork source plugin, improving desktop ergonomics, or reporting a bug, we appreciate your help.

## Repositories

| Repository | Scope | License |
| --- | --- | --- |
| [`still-app/still`](https://github.com/still-app/still) | Desktop app (Flutter + Rust), CLI, native platform drivers, built-in plugins & SDK | MPL-2.0 |
| [`still-app/still-cloud`](https://github.com/still-app/still-cloud) | Self-hostable Rust + PostgreSQL sync server | AGPL-3.0-only |
| [`still-plugins`](https://github.com/zjhv4/still-plugins) | Official HTTPS plugin update channel (`catalog.json`) | MPL-2.0 |

## Before Opening a Pull Request

1. **Search existing issues and pull requests** to avoid duplicate work.
2. **Open an issue first** for architectural changes, new plugin API fields, or new dependencies so we can align on design before implementation.
3. **Keep boundaries clean**:
   - Express plugin behavior through SDK contracts and declarative UI schemas rather than host-side special cases.
   - Never introduce telemetry, tracking, or unprompted network requests.
   - Keep changes focused, modular, and well-tested.

## Local Verification

Run the shared verification suite from the repository root before submitting a PR:

```bash
python scripts/check.py contracts   # Documentation links, plugin & driver contracts, script tests
python scripts/check.py rust        # cargo fmt, cargo test --locked --workspace, clippy -D warnings
python scripts/check.py flutter     # pub get, gen-l10n, dart format, flutter analyze, flutter test
```

See [README.md](README.md#building-from-source) for SDK setup, [docs/PLUGIN_DEVELOPMENT.md](docs/PLUGIN_DEVELOPMENT.md) for Wasm plugins, and [docs/PLATFORM_DRIVERS.md](docs/PLATFORM_DRIVERS.md) for platform drivers.

## Commit Sign-Off & Licensing

- **DCO**: Sign off commits (`git commit -s`) to certify that you have the right to contribute the work under the repository's license.
- **Licenses**:
  - Contributions to **`still-app/still`** are licensed under **MPL-2.0**.
  - Contributions to **`still-app/still-cloud`** are licensed under **AGPL-3.0-only**.
- **Trademarks**: Contributing code does not transfer trademark rights; see [TRADEMARKS.md](TRADEMARKS.md).

## Pull Request Checklist

- [ ] Code is formatted (`cargo fmt` / `dart format`) and passes `python scripts/check.py`.
- [ ] User-facing changes update localization strings where applicable.
- [ ] Platform-driver or desktop UI changes note the OS, desktop environment, or compositor tested.
- [ ] No credentials, personal paths, local `StillData/`, or build artifacts are included.
