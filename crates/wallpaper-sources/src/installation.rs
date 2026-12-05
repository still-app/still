use super::validation::{message, validate_fields};
use super::{Command, Config, is_source_plugin, utility_plugin};
use chrono::Utc;
use serde_json::{Value, json};
use wallpaper_core::{PluginInstallation, PortablePaths};
use wallpaper_plugin_registry::{
    PluginRegistry, install_package_with_config, package_manifest_id,
    uninstall_package_with_cleanup,
};
use wallpaper_plugin_sdk::SourcePlugin;
use wallpaper_storage::Database;

pub(super) fn execute(paths: PortablePaths, command: Command) -> Result<Value, String> {
    if let Command::UninstallPlugin { id } = command {
        let database = Database::open(&paths.database).map_err(message)?;
        database.bind_portable_root(&paths.root).map_err(message)?;
        let removed =
            uninstall_package_with_cleanup(&id, &paths.plugins, &paths.temporary, |descriptor| {
                cleanup_uninstalled_plugin(&database, &descriptor.manifest.id)
            })
            .map_err(message)?;
        return Ok(json!({
            "uninstalled": true,
            "id": removed.descriptor.manifest.id,
            "version": removed.descriptor.manifest.version,
        }));
    }
    if let Command::UpdatePlugin {
        package,
        id,
        previous_version,
        version,
        allow_new_permissions,
    } = command
    {
        let registry = PluginRegistry::discover_selected(&paths.plugins, &id).map_err(message)?;
        let previous = registry.find(&id).ok_or("Plugin is no longer installed")?;
        let old = previous.manifest();
        if old.version != previous_version {
            return Err("Plugin changed while its update was downloading".into());
        }
        let database = Database::open(&paths.database).map_err(message)?;
        let installed =
            install_package_with_config(&package, &paths.plugins, &paths.temporary, |plugin| {
                validate_update(
                    previous.as_ref(),
                    plugin,
                    &id,
                    &version,
                    allow_new_permissions,
                )?;
                migrate_instances(&database, plugin, false)
            })
            .map_err(message)?;
        return serde_json::to_value(installed).map_err(message);
    }
    if let Command::InstallPlugin {
        package,
        id,
        version,
    } = command
    {
        if id.is_some() != version.is_some() {
            return Err("Expected plugin identity and version must be provided together".into());
        }
        if let Some(id) = &id {
            let registry =
                PluginRegistry::discover_selected(&paths.plugins, id).map_err(message)?;
            if registry.find(id).is_some() {
                return Err("Plugin was already installed; refresh the catalog".into());
            }
        }
        let target_id = id.clone().or_else(|| package_manifest_id(&package));
        let was_installed = match target_id.as_deref() {
            Some(target_id) => PluginRegistry::discover_selected(&paths.plugins, target_id)
                .map_err(message)?
                .find(target_id)
                .is_some(),
            None => false,
        };
        let database = Database::open(&paths.database).map_err(message)?;
        let installed =
            install_package_with_config(&package, &paths.plugins, &paths.temporary, |plugin| {
                if id.as_ref().is_some_and(|id| plugin.manifest().id != *id)
                    || version
                        .as_ref()
                        .is_some_and(|version| plugin.manifest().version != *version)
                {
                    return Err(
                        "Downloaded plugin identity/version differs from its channel".into(),
                    );
                }
                migrate_instances(&database, plugin, !was_installed)
            })
            .map_err(message)?;
        return serde_json::to_value(installed).map_err(message);
    }
    unreachable!("only installation commands are routed here")
}

pub(super) fn validate_update(
    previous: &dyn SourcePlugin,
    next: &dyn SourcePlugin,
    id: &str,
    version: &str,
    allow_new_permissions: bool,
) -> Result<(), String> {
    let old = previous.manifest();
    let new = next.manifest();
    if new.id != id || new.version != version {
        return Err("Downloaded plugin identity/version differs from its channel".into());
    }
    if old.author != new.author || old.license != new.license {
        return Err("Plugin publisher or license changed; install this package manually".into());
    }
    if utility_plugin(previous) != utility_plugin(next)
        || previous.image_processor().is_some() != next.image_processor().is_some()
        || previous.content_policy().is_some() != next.content_policy().is_some()
        || previous.text_processor().is_some() != next.text_processor().is_some()
        || previous.widget().is_some() != next.widget().is_some()
    {
        return Err("Plugin category changed".into());
    }
    if !allow_new_permissions {
        if new
            .allowed_hosts
            .iter()
            .any(|host| !old.allowed_hosts.contains(host))
            || next.capabilities().local_folders && !previous.capabilities().local_folders
        {
            return Err("Update requests additional access; install this package manually".into());
        }
        let old_schema = previous.config_schema();
        let new_schema = next.config_schema();
        if new_schema.fields.iter().any(|field| {
            field.sensitive
                && !old_schema
                    .fields
                    .iter()
                    .any(|old| old.key == field.key && old.sensitive)
        }) {
            return Err("Update requests a new credential; install this package manually".into());
        }
    }
    Ok(())
}

fn migrate_instances(
    database: &Database,
    plugin: &dyn SourcePlugin,
    first_install: bool,
) -> Result<(), String> {
    let manifest = plugin.manifest();
    let schema = plugin.config_schema();
    let mut updates = Vec::new();
    for mut instance in database
        .source_instances(Some(&manifest.id))
        .map_err(message)?
    {
        if instance.config_schema_version == schema.version
            && instance.plugin_version == manifest.version
        {
            continue;
        }
        let mut contents = database.source_contents(&instance.id).map_err(message)?;
        let mut retired_secrets = Vec::new();
        if instance.config_schema_version != schema.version {
            let old = instance.config.clone();
            instance.config = plugin
                .migrate_config(instance.config_schema_version, old.clone())
                .map_err(message)?;
            plugin.validate_config(&instance.config).map_err(message)?;
            for content in &mut contents {
                content.config = plugin
                    .migrate_config(instance.config_schema_version, content.config.clone())
                    .map_err(message)?;
                validate_fields(&plugin.content_schema(), &content.config)?;
                content.updated_at = Utc::now();
            }
            let prefix = format!("db:{}:", instance.id);
            for value in old.values().filter_map(Value::as_str) {
                if let Some(key) = value.strip_prefix(&prefix)
                    && !instance
                        .config
                        .values()
                        .any(|current| current.as_str() == Some(value))
                {
                    retired_secrets.push(key.to_owned());
                }
            }
        }
        instance.plugin_version = manifest.version.clone();
        instance.config_schema_version = schema.version;
        instance.updated_at = Utc::now();
        updates.push((instance, contents, retired_secrets));
    }
    database
        .with_transaction(|database| {
            if is_source_plugin(plugin) {
                let mut installation =
                    database
                        .plugin_installation(&manifest.id)?
                        .unwrap_or_else(|| PluginInstallation {
                            plugin_id: manifest.id.clone(),
                            version: manifest.version.clone(),
                            enabled: !first_install,
                            config_schema_version: schema.version,
                            config: Config::new(),
                            updated_at: Utc::now(),
                            deleted_at: None,
                        });
                installation.version = manifest.version.clone();
                installation.updated_at = Utc::now();
                database.upsert_plugin_installation(&installation)?;
            }
            for (instance, contents, retired_secrets) in &updates {
                database.upsert_source_instance(instance)?;
                for content in contents {
                    database.upsert_source_content(content)?;
                }
                for key in retired_secrets {
                    database.delete_source_credential(&instance.id, key)?;
                }
            }
            Ok(())
        })
        .map_err(message)
}

/// Removes active plugin configuration, instances and credentials across
/// capabilities without touching downloaded local assets or favorites.
pub(super) fn cleanup_uninstalled_plugin(database: &Database, id: &str) -> Result<(), String> {
    let now = Utc::now();
    database
        .with_transaction(|db| {
            if let Some(mut installation) = db.plugin_installation(id)? {
                installation.enabled = false;
                installation.updated_at = now;
                installation.deleted_at = Some(now);
                db.upsert_plugin_installation(&installation)?;
            }
            db.delete_all_plugin_credentials(id)?;

            for mut instance in db.source_instances(Some(id))? {
                for mut content in db.source_contents(&instance.id)? {
                    content.enabled = false;
                    content.updated_at = now;
                    content.deleted_at = Some(now);
                    db.upsert_source_content(&content)?;
                }
                db.delete_all_source_credentials(&instance.id)?;
                instance.enabled = false;
                instance.updated_at = now;
                instance.deleted_at = Some(now);
                db.upsert_source_instance(&instance)?;
            }

            prune_json_setting(db, "widgets.state", |value| {
                let mut changed = false;
                if let Some(enabled) = value
                    .get_mut("enabled_plugins")
                    .and_then(Value::as_object_mut)
                    && enabled.remove(id).is_some()
                {
                    changed = true;
                }
                if let Some(instances) = value.get_mut("instances").and_then(Value::as_array_mut) {
                    let before = instances.len();
                    instances
                        .retain(|item| item.get("plugin_id").and_then(Value::as_str) != Some(id));
                    if instances.len() != before {
                        changed = true;
                    }
                }
                changed
            })?;

            prune_json_setting(db, "plugin_ui.preferences", |value| {
                value
                    .get_mut("plugins")
                    .and_then(Value::as_object_mut)
                    .is_some_and(|plugins| plugins.remove(id).is_some())
            })?;

            prune_json_setting(db, "content_policy.preferences", |value| {
                let mut changed = false;
                if value.get("active_plugin_id").and_then(Value::as_str) == Some(id) {
                    value["active_plugin_id"] = Value::Null;
                    changed = true;
                }
                if let Some(configs) = value.get_mut("configs").and_then(Value::as_object_mut)
                    && configs.remove(id).is_some()
                {
                    changed = true;
                }
                if let Some(revisions) = value.get_mut("revisions").and_then(Value::as_object_mut)
                    && revisions.remove(id).is_some()
                {
                    changed = true;
                }
                changed
            })?;

            prune_json_setting(db, "story_translation.preferences", |value| {
                let mut changed = false;
                if value.get("active_plugin_id").and_then(Value::as_str) == Some(id) {
                    value["active_plugin_id"] = Value::Null;
                    changed = true;
                }
                if let Some(configs) = value.get_mut("configs").and_then(Value::as_object_mut)
                    && configs.remove(id).is_some()
                {
                    changed = true;
                }
                changed
            })?;

            prune_json_setting(db, "image_processing.preferences", |value| {
                let mut changed = false;
                for field in ["activated", "disabled"] {
                    if let Some(list) = value.get_mut(field).and_then(Value::as_array_mut) {
                        let before = list.len();
                        list.retain(|entry| entry.as_str() != Some(id));
                        if list.len() != before {
                            changed = true;
                        }
                    }
                }
                changed
            })?;

            db.delete_setting(&format!("image_enhancement.{id}"))?;
            db.delete_setting(&format!("image_enhancement.{id}.probe"))?;
            Ok(())
        })
        .map_err(message)
}

fn prune_json_setting(
    database: &Database,
    key: &str,
    mutate: impl FnOnce(&mut Value) -> bool,
) -> Result<(), wallpaper_storage::StorageError> {
    let Some(raw) = database.setting(key)? else {
        return Ok(());
    };
    let Ok(mut parsed) = serde_json::from_str::<Value>(&raw) else {
        return Ok(());
    };
    if mutate(&mut parsed) {
        database.set_setting(key, &serde_json::to_string(&parsed)?)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use wallpaper_plugin_image_fit::ImageFitPlugin;

    #[test]
    fn source_activation_does_not_take_over_image_processor_authority() {
        let database = Database::in_memory().unwrap();
        migrate_instances(&database, &ImageFitPlugin, true).unwrap();
        assert!(
            database
                .plugin_installation(&ImageFitPlugin.manifest().id)
                .unwrap()
                .is_none()
        );
    }
}
