# Still Sync Client Protocol v1

Still remains local-first. Authentication, incremental journals and device
identity are client-side concerns and never enter the wallpaper application
path. Removing the network or signing out does not disable the local library,
history, rules, rotation or platform adapters.

## Provisioning

Official builds provide the public service parameters at build time:

| Dart define | Meaning |
| --- | --- |
| `STILL_CLOUD_BASE_URL` | HTTPS origin serving the Still Cloud `/v1` API |
| `STILL_OIDC_ISSUER` | HTTPS OIDC issuer used for discovery |
| `STILL_OIDC_CLIENT_ID` | Public native-app client ID; never a client secret |

At first use these values are copied into the portable configuration file.
Self-hosted users can enter the same values in Account & Sync without editing a
file. The resulting `StillData/sync/service.json` document has schema version 1 and
the fields `cloudBaseUrl`, `issuer`, `clientId` and `scopes`.

HTTPS is mandatory. Plain HTTP is accepted only for `localhost`, `127.0.0.1`
and `::1`, allowing a developer to run an identity provider and Still Cloud on
the same machine without weakening remote deployments.

## Portable ownership

All mutable sync data stays below Still's own `data` directory:

| Path | Content |
| --- | --- |
| `StillData/sync/service.json` | Public service configuration |
| `StillData/sync/state.json` | Cursor, pending journal, merge baseline and deferred categories |
| `StillData/permissions/sync-session.json` | Remembered access/refresh grant and account summary |
| `StillData/permissions/sync-device.json` | Stable random device UUID |
| `StillData/exports/still-cloud-account-*.json` | User-requested, atomic account export snapshots |

The remembered grant and device identity are excluded from default backups;
including them requires a password-encrypted backup. All sync files are excluded
from diagnostics. Sign-out removes the remembered grant and resets the
account-specific journal so changes from one account cannot leak into another.
Exports are durable user data and are included in verified portable backups.

## Authorization

The desktop app uses OIDC Authorization Code with PKCE (`S256`):

1. Discover authorization and token endpoints from the configured issuer.
2. Bind an ephemeral callback server only to IPv4 loopback.
3. Open the system browser with a random state and PKCE challenge.
4. Validate the exact state returned to the loopback callback.
5. Exchange the code without a native-app client secret.
6. Store the refreshable grant inside `StillData/permissions`.

Expired access tokens are refreshed silently. Temporary network failures never
delete a valid remembered refresh grant and therefore never cause repeated
authorization prompts. An invalid or revoked grant requires a new explicit
sign-in.

## Incremental transport

The client directly implements the Still Cloud endpoints:

- `PUT /v1/devices/{deviceId}` registers the portable installation.
- `GET /v1/devices` returns the actual account device list.
- `DELETE /v1/devices/{deviceId}` revokes another installation.
- `POST /v1/sync/push` accepts at most 100 idempotent client changes.
- `GET /v1/sync/pull?deviceId=…&cursor=…&limit=…` returns ordered changes.
- `GET /v1/account/export?cursor=…&throughCursor=…&limit=…` pages a
  bounded account snapshot into one local JSON document.
- `DELETE /v1/account?confirm=DELETE` permanently removes hosted account data.

Both push and pull are bound to the installation's stable `deviceId`. The
server checks that registration on every transfer, so remote revocation blocks
all later synchronization without waiting for an existing OIDC access token to
expire. A revoked registration cannot reactivate itself. If its user explicitly
signs in again, Still requires an interactive OIDC login, generates a new
installation ID, and registers that as a separately visible device.

The journal is flushed before network access. Accepted pushes are removed only
after their immutable `clientChangeId` values are acknowledged. A pull cursor
advances only after every returned change has been committed to application
storage or durably deferred. The coordinator requires a persistence callback;
failed business-state writes leave the previous cursor available for replay.
Crashes therefore cause safe replay rather than data loss.

Local changes schedule a sync after a short debounce. While signed in with sync
enabled, the desktop also checks for remote changes every minute, including
after a temporary transport failure. Signing out or pausing data operations
cancels the pending check.

Disabled categories are not discarded. Their latest remote entities are kept
in the portable journal and applied when the user enables that category again.

## Synced domains and privacy boundary

| Entity type | Synced content | Explicitly excluded |
| --- | --- | --- |
| `favorite` | Stable wallpaper reference and non-local source metadata | Local image path and `file:` URI |
| `history` | Stable event ID, action, time, result and safe source URL | Local image path, platform error details and display topology |
| `rotation_rule` | Known portable rule fields, stable ID and update timestamp | Platform-only absolute paths and opaque policy extensions |
| `source` | Plugin ID and plugin master enabled state | Instance/content enabled choices, generic settings and all secret references unless the plugin explicitly declares a safe sync payload |
| `preference` | Locale, download policy and shared rotation preferences | Cache size, display layout, adapter selection and launch-at-startup |

Scalar conflicts use changed-time last-write-wins. Favorites are stable set
entities with explicit tombstones; history is append-only and deduplicated by
event ID. Rule documents retain their own stable IDs and update timestamps.

Local basic and form edits preserve opaque policy fields in the canonical
configuration. This is separate from synchronization: unknown extensions are
not automatically added to an outbound payload. A safe public sync contract is
required before a plugin can share additional data.

Applying a `source` change updates the plugin master switch through the source
workspace. It does not overwrite instance or content switches. Disabling a
plugin preserves those local choices, credentials and already downloaded images;
enabling it restores participation according to the preserved child settings.

No wallpaper binary, thumbnail, source credential or platform-driver grant is
sent to Still Cloud.

## Account data lifecycle

The Account & Sync page can export a complete hosted snapshot without loading
the full change history into memory. The first response fixes a
`throughCursor`; later pages must return the same cursor boundary. Still
validates every returned change, streams the result to a temporary file below
`StillData/exports`, flushes it, and renames it atomically. Invalid or interrupted
exports leave no partial target file.

Permanent deletion requires the user to type `DELETE`. After the server returns
success, Still removes the remembered session, resets the account-specific
local sync journal and returns to the signed-out state. Local wallpapers,
favorites, history, rotation rules, source configuration and device settings
are deliberately preserved. Signing in again creates a clean hosted account;
it does not restore the deleted server snapshot.

## Optional cross-device wallpaper sync plugin

Default account sync remains strictly metadata-only: no wallpaper binary or
thumbnail is uploaded unless the user explicitly installs and enables the
optional `org.wallpaper.utility.wallpaper-sync` plugin and activates a
transport.

### Transports and privacy boundary

- **LAN sync (zero cloud dependency)**: Uses local IPv4 discovery or explicit
  `host:port` entry, receiver-approved 6-digit pairing with HKDF-SHA256 shared
  secrets, and HMAC-SHA256 signed requests (`±60s` timestamp window and nonce
  replay cache). Peer secrets live in `StillData/permissions/wallpaper-sync-peers.json`,
  which is excluded from default unencrypted backups alongside `sync-session.json`.
- **Same-account cloud relay**: Reuses the existing Still Cloud OIDC session
  and active `deviceId` (`X-Still-Device-Id`) without storing duplicate tokens.
  Still Cloud exposes bounded endpoints scoped strictly to the authenticated
  user and active devices:
  - `HEAD /v1/wallpaper-sync/blobs/{sha256}` — content-hash deduplication probe
  - `PUT /v1/wallpaper-sync/blobs/{sha256}` — authenticated upload (25 MiB max
    per image, `image/jpeg|image/png|image/webp`, `50 MB` / `72h` hosted relay
    default or `4096 MiB` self-hosted default per-user quota)
  - `GET /v1/wallpaper-sync/blobs/{sha256}` — authenticated download
  - `POST /v1/wallpaper-sync/events`, `GET /v1/wallpaper-sync/events`,
    `POST /v1/wallpaper-sync/events/{eventId}/ack` — targeted wallpaper sync
    events (`all_authorized`, `selected_devices`, or `device_groups`) and
    delivery receipts
  - `GET /v1/wallpaper-sync/groups`, `PUT /v1/wallpaper-sync/groups/{groupId}`,
    `DELETE /v1/wallpaper-sync/groups/{groupId}` — user device group management
- **Deletion and local autonomy**: `DELETE /v1/account?confirm=DELETE` removes
  all hosted wallpaper-sync metadata rows and stored blobs for that account.
  Receivers verify SHA-256 and image headers, reuse identical local files
  without re-downloading, strip local file paths, and apply live wallpaper
  events on their own local displays/default fit through `WallpaperExecutionKind.remoteSync`
  without re-broadcasting. Disabling the plugin immediately stops LAN servers,
  discovery, and cloud polling while preserving paired peers, groups, and local
  wallpapers.
