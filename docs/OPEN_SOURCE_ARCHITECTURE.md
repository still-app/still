# Repository & Licensing Boundaries

Still keeps local wallpaper management, plugins, and encrypted LAN synchronization free and open source, alongside an optional managed **Still Cloud** service. Splitting the desktop app, self-hostable sync server, and operational tooling keeps licensing and deployment boundaries clear.

## Repositories

| Component | Repository | License |
| --- | --- | --- |
| Desktop app, CLI, drivers, plugins & SDK | [`still-app/still`](https://github.com/still-app/still) | MPL-2.0 |
| Self-hostable Cloud server | [`still-app/still-cloud`](https://github.com/still-app/still-cloud) | AGPL-3.0-only |
| Official plugin update channel | [`still-plugins`](https://github.com/still-app/still-plugins) | MPL-2.0 |
| Website & hosted operations | `still-app/still-ops` (private) | Proprietary / operational |

## Architectural Boundaries

- **Desktop**: Local library management, native platform drivers, WebAssembly plugins, super-resolution, and direct encrypted LAN synchronization work offline without a hosted account.
- **Self-hosted Cloud**: Operators can run the open-source Rust + PostgreSQL sync server on their own infrastructure using the standalone Docker Compose setup in `still-app/still-cloud`.
- **Hosted Still Cloud**: Operated at [still.numolen.com](https://still.numolen.com/) as a one-time Lifetime purchase via Creem (no recurring subscriptions), providing cross-device metadata synchronization and bounded temporary wallpaper relay (`50 MB` quota, `72`-hour TTL).

## Licenses & Trademarks

- **Desktop (`MPL-2.0`)**: See [LICENSE](../LICENSE). File-level copyleft applies to covered source files; see the [MPL 2.0 FAQ](https://www.mozilla.org/en-US/MPL/2.0/FAQ/).
- **Still Cloud (`AGPL-3.0-only`)**: See the `LICENSE` file in `still-app/still-cloud`. Network users of modified versions are entitled to Corresponding Source under Section 13.
- **Trademarks**: Source licenses do not transfer rights to the `Still` name or visual marks; see [TRADEMARKS.md](../TRADEMARKS.md).
