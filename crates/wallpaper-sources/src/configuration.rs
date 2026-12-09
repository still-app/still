use super::validation::{defaults, display_name, message, sensitive_field, validate_fields};
use super::{Command, Config, SourceContext};
use chrono::Utc;
use serde_json::{Value, json};
use uuid::Uuid;
use wallpaper_core::{SourceContent, SourceInstance};

impl SourceContext {
    pub(super) fn configure(&self, command: Command) -> Result<Value, String> {
        match command {
            Command::ListInstances => {
                let registry =
                    wallpaper_plugin_registry::PluginRegistry::discover(&self.paths.plugins)
                        .map_err(message)?;
                let mut result = Vec::new();
                for mut instance in self.database.source_instances(None).map_err(message)? {
                    let mut configured_secrets = Vec::new();
                    if let Some(plugin) = registry.find(&instance.plugin_id) {
                        for field in plugin
                            .config_schema()
                            .fields
                            .iter()
                            .filter(|field| field.sensitive)
                        {
                            instance.config.remove(&field.key);
                            if self
                                .database
                                .source_credential(&instance.id, &field.key)
                                .map_err(message)?
                                .is_some()
                            {
                                configured_secrets.push(field.key.clone());
                            }
                        }
                    }
                    // References are internal identifiers, never editable credentials.
                    instance.config.retain(|_, value| {
                        !value.as_str().is_some_and(|value| value.starts_with("db:"))
                    });
                    let contents = self
                        .database
                        .source_contents(&instance.id)
                        .map_err(message)?;
                    let folders = self
                        .database
                        .local_source_folders(&instance.id)
                        .map_err(message)?;
                    result.push(json!({"instance": instance, "contents": contents, "configuredSecrets": configured_secrets, "folders": folders, "pluginEnabled": super::plugin_enabled(&self.database, &instance.plugin_id)?}));
                }
                Ok(json!(result))
            }
            Command::CreateInstance {
                id,
                plugin_id,
                name,
                content_id,
                content_name,
                create_default_content,
            } => {
                let plugin = self.plugin(&plugin_id)?;
                match plugin.kind() {
                    wallpaper_plugin_sdk::PluginKind::ImageProcessor => {
                        return Err("Image processors do not create wallpaper sources".into());
                    }
                    wallpaper_plugin_sdk::PluginKind::ContentPolicy => {
                        return Err("Content policies do not create wallpaper sources".into());
                    }
                    wallpaper_plugin_sdk::PluginKind::TextProcessor => {
                        return Err("Text processors do not create wallpaper sources".into());
                    }
                    wallpaper_plugin_sdk::PluginKind::Widget => {
                        return Err("Widget plugins do not create wallpaper sources".into());
                    }
                    wallpaper_plugin_sdk::PluginKind::Utility => {
                        return Err("Utility plugins do not create wallpaper sources".into());
                    }
                    wallpaper_plugin_sdk::PluginKind::Source => {}
                }
                let now = Utc::now();
                let id = match id.map(|value| value.trim().to_owned()) {
                    Some(explicit) if !explicit.is_empty() && explicit.len() <= 128 => explicit,
                    Some(_) => return Err("Invalid source instance id".into()),
                    None => Uuid::new_v4().to_string(),
                };
                let instance = SourceInstance {
                    id: id.clone(),
                    plugin_id,
                    name: display_name(name, &plugin.manifest().name)?,
                    plugin_version: plugin.manifest().version,
                    enabled: true,
                    use_proxy: false,
                    config_schema_version: plugin.config_schema().version,
                    config: defaults(&plugin.config_schema()),
                    updated_at: now,
                    deleted_at: None,
                };
                let content_id = match content_id.map(|value| value.trim().to_owned()) {
                    Some(explicit) if !explicit.is_empty() && explicit.len() <= 128 => explicit,
                    Some(_) => return Err("Invalid source content id".into()),
                    None => Uuid::new_v4().to_string(),
                };
                let content = SourceContent {
                    id: content_id,
                    source_instance_id: id.clone(),
                    name: display_name(
                        content_name.unwrap_or_else(|| "Content 1".into()),
                        "Content 1",
                    )?,
                    enabled: true,
                    position: 0,
                    // Contents inherit the instance until the user chooses
                    // an override. Copying schema defaults here silently
                    // masks later edits to the source (locale, feed, artist).
                    config: Config::new(),
                    updated_at: now,
                    deleted_at: None,
                };
                let create_default = create_default_content.unwrap_or(true);
                self.database
                    .with_transaction(|database| {
                        database.upsert_source_instance(&instance)?;
                        if create_default && !plugin.capabilities().local_folders {
                            database.upsert_source_content(&content)?;
                        }
                        Ok(())
                    })
                    .map_err(message)?;
                Ok(json!(id))
            }
            Command::SaveInstance {
                id,
                name,
                enabled,
                use_proxy,
                config,
                secret_values,
                cleared_secret_keys,
            } => {
                let mut instance = self.instance(&id)?;
                let plugin = self.plugin(&instance.plugin_id)?;
                let schema = plugin.config_schema();
                validate_fields(&schema, &config)?;
                let mut stored = defaults(&schema);
                stored.extend(instance.config);
                stored.extend(config);
                for (key, secret) in &secret_values {
                    sensitive_field(&schema, key)?;
                    if !secret.is_empty() {
                        stored.insert(key.clone(), json!(format!("db:{id}:{key}")));
                    }
                }
                for key in &cleared_secret_keys {
                    sensitive_field(&schema, key)?;
                    stored.remove(key);
                }
                if instance.config_schema_version != schema.version {
                    stored = plugin
                        .migrate_config(instance.config_schema_version, stored)
                        .map_err(message)?;
                }
                instance.name = display_name(name, &instance.name)?;
                instance.config_schema_version = schema.version;
                instance.plugin_version = plugin.manifest().version;
                instance.enabled = enabled;
                instance.use_proxy = use_proxy;
                instance.config = stored;
                instance.updated_at = Utc::now();
                self.database
                    .with_transaction(|database| {
                        database.upsert_source_instance(&instance)?;
                        for (key, value) in &secret_values {
                            if !value.is_empty() {
                                database.set_source_credential(&id, key, value, None, None)?;
                            }
                        }
                        for key in &cleared_secret_keys {
                            database.delete_source_credential(&id, key)?;
                        }
                        Ok(())
                    })
                    .map_err(message)?;
                Ok(Value::Null)
            }
            Command::RemoveInstance { id } => {
                let mut instance = self.instance(&id)?;
                instance.enabled = false;
                instance.deleted_at = Some(Utc::now());
                instance.updated_at = Utc::now();
                self.database
                    .upsert_source_instance(&instance)
                    .map_err(message)?;
                Ok(Value::Null)
            }
            Command::SaveContent {
                instance_id,
                id,
                name,
                enabled,
                config,
                allow_create,
            } => {
                let instance = self.instance(&instance_id)?;
                let plugin = self.plugin(&instance.plugin_id)?;
                let schema = plugin.content_schema();
                validate_fields(&schema, &config)?;
                let contents = self
                    .database
                    .source_contents(&instance_id)
                    .map_err(message)?;
                let previous = match id.as_deref() {
                    Some(content_id) => {
                        let found = contents.iter().find(|content| content.id == content_id);
                        if found.is_none() && !allow_create {
                            return Err("Source content no longer exists".into());
                        }
                        found
                    }
                    None => None,
                };
                let id = match (previous, id) {
                    (Some(value), _) => value.id.clone(),
                    (None, Some(explicit))
                        if allow_create
                            && !explicit.trim().is_empty()
                            && explicit.trim().len() <= 128 =>
                    {
                        explicit.trim().to_owned()
                    }
                    _ => Uuid::new_v4().to_string(),
                };
                self.database
                    .upsert_source_content(&SourceContent {
                        id: id.clone(),
                        source_instance_id: instance_id,
                        name: display_name(name, "Content")?,
                        enabled,
                        position: previous
                            .map(|value| value.position)
                            .unwrap_or(contents.len() as i32),
                        config,
                        updated_at: Utc::now(),
                        deleted_at: None,
                    })
                    .map_err(message)?;
                Ok(json!(id))
            }
            Command::RemoveContent { instance_id, id } => {
                self.instance(&instance_id)?;
                let mut content = self
                    .database
                    .source_contents(&instance_id)
                    .map_err(message)?
                    .into_iter()
                    .find(|content| content.id == id)
                    .ok_or("Source content no longer exists")?;
                content.enabled = false;
                content.deleted_at = Some(Utc::now());
                content.updated_at = Utc::now();
                self.database
                    .upsert_source_content(&content)
                    .map_err(message)?;
                Ok(Value::Null)
            }
            _ => unreachable!("only configuration commands are routed here"),
        }
    }
}
