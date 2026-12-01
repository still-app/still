use std::collections::BTreeMap;

use serde_json::Value;
use wallpaper_plugin_sdk::*;

const MAX_DEVICE_ALIAS_CHARS: usize = 80;
const MIN_LAN_PORT: i64 = 1024;
const MAX_LAN_PORT: i64 = 65535;
const TARGET_MODES: [&str; 3] = ["all_authorized", "selected_devices", "device_groups"];
const TOGGLE_KEYS: [&str; 5] = [
    "lan_enabled",
    "cloud_enabled",
    "auto_send_desktop",
    "auto_receive_desktop",
    "respect_manual_override",
];

pub struct WallpaperSyncPlugin;

fn field(key: &str, label: &str, kind: ConfigFieldKind) -> ConfigField {
    ConfigField {
        key: key.into(),
        label: label.into(),
        description: None,
        required: false,
        sensitive: false,
        kind,
    }
}

fn invalid(message: &str) -> PluginError {
    PluginError::InvalidConfig(message.into())
}

fn validate_lan_port(value: &Value) -> Result<(), PluginError> {
    if value.is_null() {
        return Ok(());
    }
    let port = if let Some(integer) = value.as_i64() {
        integer
    } else if let Some(number) = value.as_f64() {
        if !number.is_finite() || number.fract() != 0.0 || !(0.0..=65535.0).contains(&number) {
            return Err(invalid(
                "lan_port must be 0 or an integer between 1024 and 65535",
            ));
        }
        number as i64
    } else {
        return Err(invalid("lan_port must be a number"));
    };

    if port == 0 || (MIN_LAN_PORT..=MAX_LAN_PORT).contains(&port) {
        Ok(())
    } else {
        Err(invalid("lan_port must be 0 or between 1024 and 65535"))
    }
}

impl Plugin for WallpaperSyncPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.utility.wallpaper-sync",
            "Cross-Device Wallpaper Sync",
            env!("CARGO_PKG_VERSION"),
            "Still",
            "Synchronize desktop wallpapers across authorized devices over LAN or Still Cloud",
            std::iter::empty::<String>(),
        );
        manifest.api_version = WIDGET_API_VERSION.into();
        manifest
    }

    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities::default()
    }

    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 1,
            fields: vec![
                field(
                    "device_alias",
                    "Device alias",
                    ConfigFieldKind::Text { default: None },
                ),
                field(
                    "lan_enabled",
                    "Enable local network sync",
                    ConfigFieldKind::Toggle { default: false },
                ),
                field(
                    "lan_port",
                    "Local network port",
                    ConfigFieldKind::Number { default: Some(0.0) },
                ),
                field(
                    "cloud_enabled",
                    "Enable Still Cloud relay",
                    ConfigFieldKind::Toggle { default: false },
                ),
                field(
                    "auto_send_desktop",
                    "Auto-send desktop wallpaper",
                    ConfigFieldKind::Toggle { default: true },
                ),
                field(
                    "auto_receive_desktop",
                    "Auto-receive desktop wallpaper",
                    ConfigFieldKind::Toggle { default: true },
                ),
                field(
                    "respect_manual_override",
                    "Respect local manual override",
                    ConfigFieldKind::Toggle { default: true },
                ),
                field(
                    "target_mode",
                    "Target devices",
                    ConfigFieldKind::Select {
                        options: vec![
                            SelectOption {
                                value: "all_authorized".into(),
                                label: "All authorized devices".into(),
                            },
                            SelectOption {
                                value: "selected_devices".into(),
                                label: "Selected devices".into(),
                            },
                            SelectOption {
                                value: "device_groups".into(),
                                label: "Device groups".into(),
                            },
                        ],
                    },
                ),
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema::default()
    }

    fn ui(&self) -> Option<UiExtension> {
        Some(
            serde_json::from_str(include_str!("../tests/fixtures/ui.json"))
                .expect("checked wallpaper sync UI"),
        )
    }

    fn validate_config(&self, config: &BTreeMap<String, Value>) -> Result<(), PluginError> {
        let ui = self.ui().ok_or(PluginError::Unsupported)?;
        validate_ui_config(&ui, &self.config_schema(), config, true)?;

        for key in TOGGLE_KEYS {
            if let Some(value) = config.get(key)
                && !value.is_null()
                && !value.is_boolean()
            {
                return Err(invalid(&format!("{key} must be a boolean")));
            }
        }

        if let Some(value) = config.get("device_alias")
            && !value.is_null()
        {
            let alias = value
                .as_str()
                .ok_or_else(|| invalid("device_alias must be a string"))?;
            if alias.chars().count() > MAX_DEVICE_ALIAS_CHARS {
                return Err(invalid("device_alias must be at most 80 characters"));
            }
        }

        if let Some(port) = config.get("lan_port") {
            validate_lan_port(port)?;
        }

        if let Some(value) = config.get("target_mode")
            && !value.is_null()
        {
            let mode = value
                .as_str()
                .ok_or_else(|| invalid("target_mode must be a string"))?;
            if !TARGET_MODES.contains(&mode) {
                return Err(invalid(
                    "target_mode must be all_authorized, selected_devices, or device_groups",
                ));
            }
        }

        Ok(())
    }
}

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(WallpaperSyncPlugin);

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn ui_extension_validates_and_declares_settings_without_duplicate_region() {
        let plugin = WallpaperSyncPlugin;
        let schema = plugin.config_schema();
        let ui = plugin.ui().expect("native UI");
        ui.validate(&schema).unwrap();

        let manifest = plugin.manifest();
        assert_eq!(manifest.id, "org.wallpaper.utility.wallpaper-sync");
        assert_eq!(manifest.api_version, WIDGET_API_VERSION);
        assert!(manifest.allowed_hosts.is_empty());
        assert_eq!(ui.minimum_api_version(&schema), PLUGIN_UI_API_VERSION);

        assert_eq!(ui.pages.len(), 1);
        let setup = ui
            .pages
            .iter()
            .find(|page| page.id == "sync_setup")
            .expect("settings page");
        assert_eq!(setup.placement, UiPlacement::Settings);
        assert_eq!(setup.region, None);
    }

    #[test]
    fn default_config_and_valid_bounds_pass_validation() {
        let plugin = WallpaperSyncPlugin;
        let mut config = ui_default_config(&plugin.config_schema());
        plugin.validate_config(&config).unwrap();

        config.insert("device_alias".into(), json!("Studio Desktop"));
        config.insert("lan_enabled".into(), json!(true));
        config.insert("lan_port".into(), json!(1024));
        config.insert("target_mode".into(), json!("device_groups"));
        plugin.validate_config(&config).unwrap();

        config.insert("lan_port".into(), json!(65535));
        plugin.validate_config(&config).unwrap();

        config.insert("lan_port".into(), json!(0));
        plugin.validate_config(&config).unwrap();
    }

    #[test]
    fn rejects_out_of_bounds_lan_port_alias_and_target_mode() {
        let plugin = WallpaperSyncPlugin;
        let base = ui_default_config(&plugin.config_schema());

        for bad_port in [
            json!(-1),
            json!(1),
            json!(1023),
            json!(65536),
            json!(1024.5),
            json!("8080"),
        ] {
            let mut config = base.clone();
            config.insert("lan_port".into(), bad_port);
            assert!(plugin.validate_config(&config).is_err());
        }

        let mut ok_alias = base.clone();
        ok_alias.insert("device_alias".into(), json!("a".repeat(80)));
        plugin.validate_config(&ok_alias).unwrap();

        let mut long_alias = base.clone();
        long_alias.insert("device_alias".into(), json!("a".repeat(81)));
        assert!(plugin.validate_config(&long_alias).is_err());

        for bad_mode in [json!("everyone"), json!(""), json!(123)] {
            let mut config = base.clone();
            config.insert("target_mode".into(), bad_mode);
            assert!(plugin.validate_config(&config).is_err());
        }
    }
}
