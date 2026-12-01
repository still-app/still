//! The package master never rewrites an instance or content's saved preference.
use std::sync::Arc;

use chrono::Utc;
use serde_json::{Value, json};
use wallpaper_core::PluginInstallation;
use wallpaper_plugin_sdk::SourcePlugin;
use wallpaper_storage::Database;

use super::validation::message;
use super::{Config, SourceContext, is_source_plugin};

/// Missing records belong to installations from before source activation existed.
/// A tombstone is an explicit disabled state, never a legacy default.
pub(crate) fn plugin_enabled(database: &Database, id: &str) -> Result<bool, String> {
    Ok(database
        .plugin_installation(id)
        .map_err(message)?
        .is_none_or(|entry| entry.enabled && entry.deleted_at.is_none()))
}

impl SourceContext {
    pub(super) fn admitted_plugin(
        &self,
        id: &str,
        diagnostic: bool,
    ) -> Result<Arc<dyn SourcePlugin>, String> {
        let plugin = self.plugin(id)?;
        if !is_source_plugin(plugin.as_ref()) {
            return Err("Plugin does not provide wallpaper sources".into());
        }
        if !diagnostic && !plugin_enabled(&self.database, id)? {
            return Err("Source plugin is disabled".into());
        }
        Ok(plugin)
    }

    pub(super) fn set_plugin_enabled(&self, id: &str, enabled: bool) -> Result<Value, String> {
        let plugin = self.plugin(id)?;
        if !is_source_plugin(plugin.as_ref()) {
            return Err("Plugin does not provide wallpaper sources".into());
        }
        self.database
            .with_transaction(|database| {
                let mut entry =
                    database
                        .plugin_installation(id)?
                        .unwrap_or_else(|| PluginInstallation {
                            plugin_id: id.into(),
                            version: plugin.manifest().version,
                            enabled,
                            config_schema_version: plugin.config_schema().version,
                            config: Config::new(),
                            updated_at: Utc::now(),
                            deleted_at: None,
                        });
                entry.enabled = enabled;
                entry.updated_at = Utc::now();
                entry.deleted_at = None;
                database.upsert_plugin_installation(&entry)
            })
            .map_err(message)?;
        Ok(json!({"enabled": enabled}))
    }
}
