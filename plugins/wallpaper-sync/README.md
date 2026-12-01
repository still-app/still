# Cross-Device Wallpaper Sync

Keep desktop wallpapers synchronized across your authorized Still devices over
your local network (LAN) or through Still Cloud relay.

## How it works

- **Explicit opt-in**: Both local network sync (`lan_enabled`) and Still Cloud
  relay (`cloud_enabled`) are disabled by default until you enable them.
- **Target control**: Choose whether changes sync to `all_authorized` devices,
  `selected_devices`, or `device_groups`.
- **Manual override protection**: When `respect_manual_override` is enabled,
  manually picking a local wallpaper prevents background sync updates from
  immediately overwriting your choice.
- **Host-enforced security**: This utility plugin runs in isolated Wasm with no
  network, filesystem, or process permissions. It declares only the
  configuration schema, validation rules, and native UI surfaces mounted in the
  Plugin Center and Account & Sync. All peer discovery, encryption, Still Cloud
  authentication, and wallpaper transfers are performed by the Still host.

## Configuration

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `device_alias` | Text | empty | Friendly label for this device (up to 80 characters) |
| `lan_enabled` | Toggle | `false` | Enable peer-to-peer wallpaper sync on your local network |
| `lan_port` | Number | `0` | LAN listener port (`0` for automatic, or `1024..=65535`) |
| `cloud_enabled` | Toggle | `false` | Enable cross-network sync via Still Cloud |
| `auto_send_desktop` | Toggle | `true` | Automatically publish desktop wallpaper changes |
| `auto_receive_desktop` | Toggle | `true` | Automatically apply incoming synced desktop wallpapers |
| `respect_manual_override` | Toggle | `true` | Respect local manual wallpaper overrides |
| `target_mode` | Select | `all_authorized` | `all_authorized`, `selected_devices`, or `device_groups` |

Package: `plugin.toml`, `plugin.wasm`, `logo.png`, `README.md`; API 1.12.0.
