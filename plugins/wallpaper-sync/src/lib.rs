use std::collections::BTreeMap;

use serde_json::Value;
use wallpaper_plugin_sdk::*;

pub struct WallpaperSyncPlugin;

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
        // Runtime sync configuration is single-sourced in host WallpaperSyncController
        // (`wallpaper-sync-state.json`); plugin preferences only govern enablement.
        ConfigSchema::default()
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
        Ok(())
    }
}

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(WallpaperSyncPlugin);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ui_extension_validates_and_declares_settings_without_duplicate_region() {
        let plugin = WallpaperSyncPlugin;
        let schema = plugin.config_schema();
        assert!(schema.fields.is_empty());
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

        let defaults = ui_default_config(&schema);
        plugin.validate_config(&defaults).unwrap();
    }
}
