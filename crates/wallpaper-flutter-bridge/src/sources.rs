//! Source configuration, activation and execution share one native boundary.
//! Installation, credential ownership and download caching remain separate.
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::Arc;
use wallpaper_core::{PortablePaths, SourceInstance};
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_plugin_sdk::SourcePlugin;
use wallpaper_storage::Database;

mod activation;
#[cfg(test)]
mod admission_tests;
mod commands;
mod configuration;
mod credentials;
mod download_cache;
mod execution;
#[cfg(test)]
mod fixtures;
mod installation;
#[cfg(test)]
mod tests;
mod validation;

pub(super) use activation::plugin_enabled;
pub(super) use commands::Command;
type Config = BTreeMap<String, Value>;

pub(super) fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    if !root.is_absolute() {
        return Err("Portable root must be an absolute path".into());
    }
    let paths = PortablePaths::open_root(root).map_err(validation::message)?;
    paths.ensure_layout().map_err(validation::message)?;
    if matches!(
        command,
        Command::InstallPlugin { .. }
            | Command::UpdatePlugin { .. }
            | Command::UninstallPlugin { .. }
    ) {
        return installation::execute(paths, command);
    }
    let registry = PluginRegistry::discover(&paths.plugins).map_err(validation::message)?;
    let database = Database::open(&paths.database).map_err(validation::message)?;
    database
        .bind_portable_root(&paths.root)
        .map_err(validation::message)?;
    SourceContext {
        paths,
        registry,
        database,
    }
    .execute(command)
}

struct SourceContext {
    paths: PortablePaths,
    registry: PluginRegistry,
    database: Database,
}
impl SourceContext {
    fn plugin(&self, id: &str) -> Result<Arc<dyn SourcePlugin>, String> {
        self.registry
            .find(id)
            .ok_or_else(|| format!("Source plugin is not installed: {id}"))
    }
    fn instance(&self, id: &str) -> Result<SourceInstance, String> {
        self.database
            .source_instance(id)
            .map_err(validation::message)?
            .filter(|instance| instance.deleted_at.is_none())
            .ok_or_else(|| "Source instance no longer exists".to_owned())
    }
    fn execute(&self, command: Command) -> Result<Value, String> {
        match command {
            Command::SetPluginEnabled { plugin_id, enabled } => {
                self.set_plugin_enabled(&plugin_id, enabled)
            }
            Command::ListInstances
            | Command::CreateInstance { .. }
            | Command::SaveInstance { .. }
            | Command::RemoveInstance { .. }
            | Command::SaveContent { .. }
            | Command::RemoveContent { .. } => self.configure(command),
            Command::GetProxy | Command::SaveProxy { .. } => self.proxy_command(command),
            _ => self.execute_source(command),
        }
    }
}

fn utility_plugin(plugin: &dyn SourcePlugin) -> bool {
    plugin.ui().is_some()
        && plugin.capabilities() == wallpaper_plugin_sdk::SourceCapabilities::default()
        && plugin.image_processor().is_none()
        && plugin.content_policy().is_none()
        && plugin.text_processor().is_none()
}

fn is_source_plugin(plugin: &dyn SourcePlugin) -> bool {
    plugin.image_processor().is_none()
        && plugin.content_policy().is_none()
        && plugin.text_processor().is_none()
        && !utility_plugin(plugin)
}
