mod store;
mod text_inputs;

use std::path::{Path, PathBuf};

use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use wallpaper_core::PortablePaths;
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_plugin_sdk::{WidgetContentRequest, WidgetWallpaperContext};

use store::{WidgetInstance, load, save};
use wallpaper_host_support::open_portable_database as open_database;

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub enum Command {
    List,
    SetPluginEnabled {
        plugin_id: String,
        enabled: bool,
        expected_revision: Option<String>,
    },
    ListInstances,
    UpsertInstance {
        instance: Box<WidgetInstance>,
        expected_revision: Option<String>,
    },
    DeleteInstance {
        instance_id: String,
        expected_revision: Option<String>,
    },
    ImportText {
        plugin_id: String,
        input_key: String,
        path: PathBuf,
        format: String,
    },
    RenderInstance {
        instance_id: String,
        #[serde(default)]
        locale: String,
        #[serde(default)]
        now_unix_seconds: i64,
        #[serde(default)]
        refresh_nonce: u64,
        #[serde(default)]
        wallpaper: Option<WidgetWallpaperContext>,
        #[serde(default)]
        refresh_sources: bool,
    },
}

fn discover_registry(root: &Path) -> Result<PluginRegistry, String> {
    let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    paths.ensure_layout().map_err(|error| error.to_string())?;
    PluginRegistry::discover(&paths.plugins).map_err(|error| error.to_string())
}

pub fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    if !root.is_absolute() {
        return Err("Absolute portable root required".into());
    }
    let database = open_database(root.clone())?;
    match command {
        Command::List => {
            let registry = discover_registry(&root)?;
            let state = load(&database)?;
            let mut plugins = Vec::new();
            for descriptor in registry.descriptors() {
                if descriptor.widget.is_none() {
                    continue;
                }
                let id = &descriptor.manifest.id;
                let instance_count = state
                    .instances
                    .iter()
                    .filter(|item| item.plugin_id == *id)
                    .count();
                plugins.push(json!({
                    "enabled": state.plugin_enabled(id),
                    "enabled_configured": state.enabled_plugins.contains_key(id),
                    "instance_count": instance_count,
                    "descriptor": descriptor,
                }));
            }
            Ok(json!({
                "revision": state.revision_token(),
                "plugins": plugins,
                "issues": registry.issues().iter().map(|issue| json!({
                    "package": issue.package.file_name().unwrap_or_default().to_string_lossy(),
                    "error": issue.error,
                })).collect::<Vec<_>>(),
            }))
        }
        Command::SetPluginEnabled {
            plugin_id,
            enabled,
            expected_revision,
        } => {
            let paths = PortablePaths::open_root(&root).map_err(|error| error.to_string())?;
            let registry = PluginRegistry::discover_selected(&paths.plugins, &plugin_id)
                .map_err(|error| error.to_string())?;
            let plugin = registry
                .find(&plugin_id)
                .ok_or_else(|| "Widget plugin is not installed".to_string())?;
            if plugin.widget().is_none() {
                return Err("Plugin does not provide widget capability".into());
            }
            let mut state = load(&database)?;
            state.enabled_plugins.insert(plugin_id, enabled);
            let revision = save(&database, expected_revision.as_deref(), &mut state)?;
            Ok(json!({ "enabled": enabled, "revision": revision }))
        }
        Command::ListInstances => {
            let state = load(&database)?;
            Ok(json!({
                "revision": state.revision_token(),
                "instances": state.instances,
            }))
        }
        Command::UpsertInstance {
            instance,
            expected_revision,
        } => {
            let instance = *instance;
            instance.validate()?;
            let paths = PortablePaths::open_root(&root).map_err(|error| error.to_string())?;
            let registry = PluginRegistry::discover_selected(&paths.plugins, &instance.plugin_id)
                .map_err(|error| error.to_string())?;
            let plugin = registry
                .find(&instance.plugin_id)
                .ok_or_else(|| "Widget plugin is not installed".to_string())?;
            let description = plugin
                .widget()
                .ok_or_else(|| "Plugin does not provide widget capability".to_string())?;
            text_inputs::validate_sources(&instance.text_sources, Some(&description.text_inputs))?;
            if !description.supported_bindings.contains(&instance.binding) {
                return Err("Widget does not support the selected content binding".into());
            }
            if !instance.supports_surface(&description.supported_surfaces) {
                return Err("Widget does not support the selected display surface".into());
            }
            plugin
                .validate_config(&instance.config)
                .map_err(|error| error.to_string())?;
            let mut state = load(&database)?;
            if let Some(existing) = state
                .instances
                .iter_mut()
                .find(|item| item.id == instance.id)
            {
                *existing = instance.clone();
            } else {
                state.instances.push(instance.clone());
            }
            let revision = save(&database, expected_revision.as_deref(), &mut state)?;
            Ok(json!({
                "revision": revision,
                "instance": instance,
            }))
        }
        Command::DeleteInstance {
            instance_id,
            expected_revision,
        } => {
            let mut state = load(&database)?;
            state.instances.retain(|item| item.id != instance_id);
            let revision = save(&database, expected_revision.as_deref(), &mut state)?;
            Ok(json!({ "revision": revision }))
        }
        Command::ImportText {
            plugin_id,
            input_key,
            path,
            format,
        } => {
            let paths = PortablePaths::open_root(&root).map_err(|e| e.to_string())?;
            let registry = PluginRegistry::discover_selected(&paths.plugins, &plugin_id)
                .map_err(|e| e.to_string())?;
            let plugin = registry
                .find(&plugin_id)
                .ok_or("Widget plugin is not installed")?;
            let description = plugin.widget().ok_or("Plugin does not provide widgets")?;
            let input = description
                .text_inputs
                .iter()
                .find(|d| d.key == input_key && d.allow_import)
                .ok_or("Widget did not declare file import")?;
            if !path.is_absolute() || !input.formats.contains(&format) {
                return Err("Invalid text collection file or format".into());
            }
            let file = std::fs::File::open(&path).map_err(|e| e.to_string())?;
            if !file.metadata().map_err(|e| e.to_string())?.is_file() {
                return Err("Text collection must be a regular file".into());
            }
            use std::io::Read;
            let mut bytes = Vec::new();
            file.take(u64::from(input.max_bytes) + 1)
                .read_to_end(&mut bytes)
                .map_err(|e| e.to_string())?;
            if bytes.len() > input.max_bytes as usize {
                return Err("Text collection exceeds its declared size limit".into());
            }
            let entries =
                text_inputs::decode::decode(&bytes, &format, None, usize::from(input.max_entries))?;
            Ok(json!({"entries":entries}))
        }
        Command::RenderInstance {
            instance_id,
            locale,
            now_unix_seconds,
            refresh_nonce,
            wallpaper,
            refresh_sources,
        } => {
            let state = load(&database)?;
            let instance = state
                .instances
                .iter()
                .find(|item| item.id == instance_id)
                .ok_or_else(|| "Widget instance not found".to_string())?;
            if !state.plugin_enabled(&instance.plugin_id) {
                return Err("Widget plugin is disabled".into());
            }
            if !instance.enabled {
                return Err("Widget instance is disabled".into());
            }
            let paths = PortablePaths::open_root(&root).map_err(|error| error.to_string())?;
            let registry = PluginRegistry::discover_selected(&paths.plugins, &instance.plugin_id)
                .map_err(|error| error.to_string())?;
            let plugin = registry
                .find(&instance.plugin_id)
                .ok_or_else(|| "Widget plugin is not installed".to_string())?;
            let description = plugin
                .widget()
                .ok_or_else(|| "Plugin does not provide widget capability".to_string())?;
            let resolved = text_inputs::resolve(
                &paths,
                &description.text_inputs,
                &instance.config,
                &instance.text_sources,
                refresh_sources,
            )?;
            let request = WidgetContentRequest {
                instance_id: instance.id.clone(),
                config: instance.config.clone(),
                binding: instance.binding,
                locale: if locale.is_empty() {
                    "en".into()
                } else {
                    locale
                },
                now_unix_seconds,
                refresh_nonce,
                inputs: resolved.inputs,
                wallpaper: if description.supported_bindings.contains(&instance.binding)
                    && instance.binding != wallpaper_plugin_sdk::WidgetBindingKind::None
                {
                    wallpaper
                } else {
                    None
                },
            };
            let result = plugin
                .render_widget(&request)
                .map_err(|error| error.to_string())?;
            let encoded = serde_json::to_vec(&result).map_err(|error| error.to_string())?;
            let content_hash = format!("{:x}", Sha256::digest(&encoded));
            Ok(json!({
                "instance_id": instance.id,
                "content_hash": content_hash,
                "result": result,
                "input_statuses": resolved.statuses,
            }))
        }
    }
}
