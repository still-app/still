mod binding;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashMap},
    path::{Path, PathBuf},
    sync::{Arc, Mutex, OnceLock},
};
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_plugin_sdk::{
    ConfigFieldKind, SourceCapabilities, SourcePlugin, UiActionRequest, UiActionResult,
    UiExtension, ui_action_available, ui_default_config, validate_ui_config, validate_ui_field,
};

const SETTING: &str = "plugin_ui.preferences";
#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(super) enum Command {
    Catalog,
    Validate {
        plugin_id: String,
        expected_revision: String,
    },
    Save {
        plugin_id: String,
        config: BTreeMap<String, Value>,
        #[serde(default)]
        secrets: BTreeMap<String, String>,
        expected_revision: String,
    },
    SetEnabled {
        plugin_id: String,
        enabled: bool,
        expected_revision: String,
    },
    Invoke {
        plugin_id: String,
        action_id: String,
        request_id: String,
        expected_revision: String,
    },
    Cancel {
        request_id: String,
    },
}
#[derive(Debug, Clone, Default, Deserialize, Serialize)]
#[serde(default)]
struct Entry {
    enabled: bool,
    config: BTreeMap<String, Value>,
    revision: String,
    #[serde(flatten)]
    extra: BTreeMap<String, Value>,
}
#[derive(Debug, Default, Deserialize, Serialize)]
#[serde(default)]
struct Preferences {
    plugins: BTreeMap<String, Entry>,
    #[serde(flatten)]
    extra: BTreeMap<String, Value>,
}
fn load(database: &wallpaper_storage::Database) -> Result<Preferences, String> {
    database
        .setting(SETTING)
        .map_err(|e| e.to_string())?
        .map(|value| {
            if value.len() > 1024 * 1024 {
                return Err("Plugin UI preferences exceed 1 MiB".into());
            }
            serde_json::from_str(&value).map_err(|_| "Invalid plugin UI preferences".into())
        })
        .unwrap_or_else(|| Ok(Preferences::default()))
}
fn revision(entry: &Entry) -> &str {
    if entry.revision.is_empty() {
        "initial"
    } else {
        &entry.revision
    }
}
fn require_revision(entry: &Entry, expected: &str) -> Result<(), String> {
    if expected != revision(entry) {
        Err("Plugin configuration changed; reload before saving".into())
    } else {
        Ok(())
    }
}
fn utility(plugin: &dyn SourcePlugin) -> bool {
    plugin.ui().is_some()
        && plugin.capabilities() == SourceCapabilities::default()
        && plugin.image_processor().is_none()
        && plugin.text_processor().is_none()
        && plugin.content_policy().is_none()
        && plugin.widget().is_none()
}
fn installed(root: &Path, id: &str) -> Result<Arc<dyn SourcePlugin>, String> {
    let plugin = PluginRegistry::discover_selected(
        wallpaper_core::PortablePaths::open_root(root)
            .map_err(|error| error.to_string())?
            .plugins,
        id,
    )
    .map_err(|e| e.to_string())?
    .find(id)
    .ok_or("Plugin is not installed")?;
    if plugin.ui().is_none() {
        return Err("Plugin has no native UI contribution".into());
    }
    Ok(plugin)
}
fn require_interactive(plugin: &dyn SourcePlugin) -> Result<(), String> {
    if interactive(plugin) {
        Ok(())
    } else {
        Err("This capability has not been bound to the native UI editor; its existing configuration and master switch remain authoritative".into())
    }
}
fn interactive(plugin: &dyn SourcePlugin) -> bool {
    utility(plugin) || binding::supports(plugin)
}
fn stored_entry(
    database: &wallpaper_storage::Database,
    preferences: &Preferences,
    plugin: &dyn SourcePlugin,
) -> Result<Entry, String> {
    if binding::supports(plugin) {
        binding::load(database, plugin)
    } else {
        Ok(preferences
            .plugins
            .get(&plugin.manifest().id)
            .cloned()
            .unwrap_or_default())
    }
}
fn defaults(plugin: &dyn SourcePlugin, entry: &Entry) -> BTreeMap<String, Value> {
    let mut value = ui_default_config(&plugin.config_schema());
    value.extend(entry.config.clone());
    value
}
fn check(
    plugin: &dyn SourcePlugin,
    extension: &UiExtension,
    config: &BTreeMap<String, Value>,
    complete: bool,
) -> Result<(), String> {
    validate_ui_config(extension, &plugin.config_schema(), config, complete)
        .map_err(|e| e.to_string())?;
    if complete {
        plugin.validate_config(config).map_err(|e| e.to_string())?;
    }
    Ok(())
}
#[derive(Default)]
struct JobState {
    cancelled: bool,
    applied: bool,
}
struct Job {
    root: PathBuf,
    plugin: String,
    state: Mutex<JobState>,
}
type Key = (PathBuf, String);
fn jobs() -> &'static Mutex<HashMap<Key, Arc<Job>>> {
    static JOBS: OnceLock<Mutex<HashMap<Key, Arc<Job>>>> = OnceLock::new();
    JOBS.get_or_init(Default::default)
}
struct Ticket {
    key: Key,
    job: Arc<Job>,
}
impl Ticket {
    fn begin(root: &Path, plugin: &str, id: &str) -> Result<Self, String> {
        if id.is_empty()
            || id.len() > 100
            || !id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        {
            return Err("Invalid UI action identity".into());
        }
        let root = std::fs::canonicalize(root).map_err(|e| e.to_string())?;
        let key = (root.clone(), id.into());
        let mut jobs = jobs().lock().map_err(|_| "Plugin UI task lock failed")?;
        if jobs.len() >= 16
            || jobs.contains_key(&key)
            || jobs
                .values()
                .any(|job| job.root == root && job.plugin == plugin)
        {
            return Err("An action is already running for this plugin".into());
        }
        let job = Arc::new(Job {
            root,
            plugin: plugin.into(),
            state: Mutex::new(JobState::default()),
        });
        jobs.insert(key.clone(), job.clone());
        Ok(Self { key, job })
    }
    fn commit<T>(&self, operation: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
        let mut state = self
            .job
            .state
            .lock()
            .map_err(|_| "Plugin UI action state failed")?;
        if state.cancelled {
            return Err("Plugin UI action cancelled".into());
        }
        let result = operation()?;
        state.applied = true;
        Ok(result)
    }
}
impl Drop for Ticket {
    fn drop(&mut self) {
        if let Ok(mut jobs) = jobs().lock() {
            jobs.remove(&self.key);
        }
    }
}
fn cancel(root: &Path, id: &str) -> Result<Value, String> {
    if id.len() > 100 {
        return Err("Invalid UI action identity".into());
    }
    let root = std::fs::canonicalize(root).map_err(|e| e.to_string())?;
    let job = jobs()
        .lock()
        .map_err(|_| "Plugin UI task lock failed")?
        .get(&(root, id.into()))
        .cloned();
    let cancelled = if let Some(job) = job {
        let mut state = job
            .state
            .lock()
            .map_err(|_| "Plugin UI action state failed")?;
        if state.applied {
            false
        } else {
            state.cancelled = true;
            true
        }
    } else {
        false
    };
    Ok(json!({"cancelled":cancelled}))
}
fn cancel_plugin(root: &Path, id: &str) -> Result<(), String> {
    let root = std::fs::canonicalize(root).map_err(|e| e.to_string())?;
    let pending: Vec<_> = jobs()
        .lock()
        .map_err(|_| "Plugin UI task lock failed")?
        .values()
        .filter(|job| job.root == root && job.plugin == id)
        .cloned()
        .collect();
    for job in pending {
        let mut state = job
            .state
            .lock()
            .map_err(|_| "Plugin UI action state failed")?;
        if !state.applied {
            state.cancelled = true;
        }
    }
    Ok(())
}
fn normalise_credentials(
    database: &wallpaper_storage::Database,
    id: &str,
    plugin: &dyn SourcePlugin,
    entry: &mut Entry,
) -> Result<(), String> {
    for field in
        plugin.config_schema().fields.iter().filter(|field| {
            field.sensitive || matches!(field.kind, ConfigFieldKind::SecretReference)
        })
    {
        if database
            .plugin_credential(id, &binding::credential_key(plugin, &field.key))
            .map_err(|e| e.to_string())?
            .is_none()
        {
            entry.config.remove(&field.key);
        }
    }
    Ok(())
}
fn entry_value(plugin: &dyn SourcePlugin, entry: &Entry) -> Value {
    let schema = plugin.config_schema();
    let mut config = defaults(plugin, entry);
    let has_secrets: Vec<_> = schema
        .fields
        .iter()
        .filter(|field| field.sensitive || matches!(field.kind, ConfigFieldKind::SecretReference))
        .filter_map(|field| {
            config
                .remove(&field.key)
                .filter(|value| value.as_str().is_some_and(|value| !value.is_empty()))
                .map(|_| field.key.clone())
        })
        .collect();
    json!({"config":config,"has_secrets":has_secrets,"enabled":entry.enabled&&interactive(plugin),"revision":revision(entry),"interactive":interactive(plugin),"fingerprint":plugin.module_fingerprint()})
}
fn commit_entry(
    root: &Path,
    id: &str,
    expected: &str,
    operation: impl FnOnce(
        &dyn SourcePlugin,
        &UiExtension,
        &mut Entry,
    ) -> Result<BTreeMap<String, String>, String>,
) -> Result<Value, String> {
    let plugin = installed(root, id)?;
    require_interactive(plugin.as_ref())?;
    let extension = plugin.ui().ok_or("Plugin UI was removed")?;
    let database = super::open_database(root.to_owned())?;
    let (value, previous_text) = database
        .with_transaction(|database| {
            use wallpaper_storage::StorageError::InvalidInput;
            let mut preferences = load(database).map_err(InvalidInput)?;
            let mut entry =
                stored_entry(database, &preferences, plugin.as_ref()).map_err(InvalidInput)?;
            require_revision(&entry, expected).map_err(InvalidInput)?;
            normalise_credentials(database, id, plugin.as_ref(), &mut entry)
                .map_err(InvalidInput)?;
            let secrets =
                operation(plugin.as_ref(), &extension, &mut entry).map_err(InvalidInput)?;
            let previous_text = if binding::supports(plugin.as_ref()) {
                binding::save(database, plugin.as_ref(), expected, &mut entry)
                    .map_err(InvalidInput)?
            } else {
                entry.revision = uuid::Uuid::new_v4().to_string();
                preferences.plugins.insert(id.into(), entry.clone());
                let text = serde_json::to_string(&preferences)?;
                if text.len() > 1024 * 1024 {
                    return Err(InvalidInput("Plugin UI preferences exceed 1 MiB".into()));
                }
                database.set_setting(SETTING, &text)?;
                None
            };
            for (field, secret) in secrets {
                let key = binding::credential_key(plugin.as_ref(), &field);
                if secret.is_empty() {
                    database.delete_plugin_credential(id, &key)?;
                } else {
                    database.set_plugin_credential(id, &key, &secret)?;
                }
            }
            let mut value = entry_value(plugin.as_ref(), &entry);
            value["contexts"] =
                binding::contexts(database, plugin.as_ref()).map_err(InvalidInput)?;
            Ok((value, previous_text))
        })
        .map_err(|error| error.to_string())?;
    if plugin.text_processor().is_some() {
        crate::story_translation::drain_after_save(root, id, previous_text.as_deref())?;
    }
    Ok(value)
}

pub(super) fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    if !root.is_absolute() {
        return Err("Absolute portable root required".into());
    }
    if let Command::Cancel { request_id } = command {
        return cancel(&root, &request_id);
    }
    match command {
        Command::Catalog => {
            let database = super::open_database(root.clone())?;
            let preferences = load(&database)?;
            let registry = PluginRegistry::discover(
                wallpaper_core::PortablePaths::open_root(root)
                    .map_err(|error| error.to_string())?
                    .plugins,
            )
            .map_err(|e| e.to_string())?;
            let mut plugins = Vec::new();
            for descriptor in registry
                .descriptors()
                .into_iter()
                .filter(|value| value.ui.is_some())
            {
                let id = &descriptor.manifest.id;
                let plugin = registry.find(id).ok_or("Plugin disappeared")?;
                let mut entry = stored_entry(&database, &preferences, plugin.as_ref())?;
                normalise_credentials(&database, id, plugin.as_ref(), &mut entry)?;
                let mut value = entry_value(plugin.as_ref(), &entry);
                value["contexts"] = binding::contexts(&database, plugin.as_ref())?;
                value["descriptor"] =
                    serde_json::to_value(descriptor).map_err(|e| e.to_string())?;
                plugins.push(value);
            }
            Ok(json!({"plugins":plugins,"issues":registry.issues()}))
        }
        Command::Validate {
            plugin_id,
            expected_revision,
        } => {
            let plugin = installed(&root, &plugin_id)?;
            require_interactive(plugin.as_ref())?;
            let database = super::open_database(root)?;
            let preferences = load(&database)?;
            let mut entry = stored_entry(&database, &preferences, plugin.as_ref())?;
            normalise_credentials(&database, &plugin_id, plugin.as_ref(), &mut entry)?;
            require_revision(&entry, &expected_revision)?;
            check(
                plugin.as_ref(),
                &plugin.ui().ok_or("Plugin UI removed")?,
                &defaults(plugin.as_ref(), &entry),
                true,
            )?;
            Ok(json!({"message":"Configuration is ready"}))
        }
        Command::Save {
            plugin_id,
            config,
            secrets,
            expected_revision,
        } => {
            cancel_plugin(&root, &plugin_id)?;
            commit_entry(
                &root,
                &plugin_id,
                &expected_revision,
                |plugin, extension, entry| {
                    let schema = plugin.config_schema();
                    let mut values = config;
                    if secrets.len() > 128 || secrets.values().any(|v| v.len() > 4096) {
                        return Err("Plugin UI credentials exceed limits".into());
                    }
                    for key in secrets.keys() {
                        if !schema.fields.iter().any(|field| {
                            field.key == *key
                                && (field.sensitive
                                    || matches!(field.kind, ConfigFieldKind::SecretReference))
                        }) {
                            return Err("Credential input references a non-secret field".into());
                        }
                    }
                    // A plain config map cannot introduce or replace a credential.
                    for field in schema.fields.iter().filter(|field| {
                        field.sensitive || matches!(field.kind, ConfigFieldKind::SecretReference)
                    }) {
                        values.remove(&field.key);
                        if let Some(secret) = secrets.get(&field.key) {
                            if !secret.is_empty() {
                                values.insert(
                                    field.key.clone(),
                                    Value::String(format!("plugin-ui:{}:{}", plugin_id, field.key)),
                                );
                            }
                        } else if let Some(value) = entry.config.get(&field.key) {
                            values.insert(field.key.clone(), value.clone());
                        }
                    }
                    check(plugin, extension, &values, entry.enabled)?;
                    entry.config = values;
                    Ok(secrets)
                },
            )
        }
        Command::SetEnabled {
            plugin_id,
            enabled,
            expected_revision,
        } => {
            cancel_plugin(&root, &plugin_id)?;
            commit_entry(
                &root,
                &plugin_id,
                &expected_revision,
                |plugin, extension, entry| {
                    if enabled {
                        check(plugin, extension, &defaults(plugin, entry), true)?;
                    }
                    entry.enabled = enabled;
                    Ok(BTreeMap::new())
                },
            )
        }
        Command::Invoke {
            plugin_id,
            action_id,
            request_id,
            expected_revision,
        } => {
            let ticket = Ticket::begin(&root, &plugin_id, &request_id)?;
            let plugin = installed(&root, &plugin_id)?;
            require_interactive(plugin.as_ref())?;
            let extension = plugin.ui().ok_or("Plugin UI was removed")?;
            if !extension
                .actions
                .iter()
                .any(|action| action.id == action_id)
            {
                return Err("UI action is not declared".into());
            }
            let database = super::open_database(root.clone())?;
            let preferences = load(&database)?;
            let mut entry = stored_entry(&database, &preferences, plugin.as_ref())?;
            normalise_credentials(&database, &plugin_id, plugin.as_ref(), &mut entry)?;
            require_revision(&entry, &expected_revision)?;
            let config = defaults(plugin.as_ref(), &entry);
            if !entry.enabled || !ui_action_available(&extension, &action_id, &config) {
                return Err("This plugin action is disabled or hidden".into());
            }
            check(plugin.as_ref(), &extension, &config, true)?;
            let fingerprint = plugin
                .module_fingerprint()
                .ok_or("Installed plugin has no verified module fingerprint")?;
            let result = plugin
                .run_ui_action(&UiActionRequest { action_id, config })
                .map_err(|e| e.to_string())?;
            validate_result(&result, &plugin.config_schema())?;
            ticket.commit(|| {
                let current = installed(&root, &plugin_id)?;
                if current.module_fingerprint().as_deref() != Some(&fingerprint) {
                    return Err("Plugin changed while its action was running; try again".into());
                }
                let mut value = commit_entry(
                    &root,
                    &plugin_id,
                    &expected_revision,
                    |plugin, extension, entry| {
                        if !entry.enabled {
                            return Err("Plugin was disabled".into());
                        }
                        let mut values = defaults(plugin, entry);
                        values.extend(result.config_patch.clone());
                        check(plugin, extension, &values, true)?;
                        entry.config = values;
                        Ok(BTreeMap::new())
                    },
                )?;
                value["message"] = Value::String(result.message);
                Ok(value)
            })
        }
        Command::Cancel { .. } => unreachable!(),
    }
}
fn validate_result(
    result: &UiActionResult,
    schema: &wallpaper_plugin_sdk::ConfigSchema,
) -> Result<(), String> {
    if result.message.len() > 8192
        || serde_json::to_vec(&result.config_patch)
            .map_err(|e| e.to_string())?
            .len()
            > 64 * 1024
    {
        return Err("Plugin UI action result exceeds limits".into());
    }
    for (key, value) in &result.config_patch {
        let field = schema
            .fields
            .iter()
            .find(|field| field.key == *key)
            .ok_or("Plugin UI action patched an undeclared field")?;
        if field.sensitive || matches!(field.kind, ConfigFieldKind::SecretReference) {
            return Err("Plugin UI actions cannot patch credentials".into());
        }
        validate_ui_field(field, value).map_err(|e| e.to_string())?;
    }
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn acknowledged_cancel_prevents_the_commit_closure_and_releases_task() {
        let root = tempfile::tempdir().unwrap();
        let ticket = Ticket::begin(root.path(), "community.utility", "cancel-test").unwrap();
        assert_eq!(
            cancel(root.path(), "cancel-test").unwrap()["cancelled"],
            true
        );
        let mut written = false;
        let result = ticket.commit(|| {
            written = true;
            Ok(())
        });
        assert!(result.unwrap_err().contains("cancelled"));
        assert!(!written);
        drop(ticket);
        assert_eq!(
            cancel(root.path(), "cancel-test").unwrap()["cancelled"],
            false
        );
    }
    #[test]
    fn action_patch_cannot_write_a_secret_or_undeclared_field() {
        let schema = wallpaper_plugin_sdk::ConfigSchema {
            version: 1,
            fields: vec![wallpaper_plugin_sdk::ConfigField {
                key: "secret".into(),
                label: "Secret".into(),
                description: None,
                required: false,
                sensitive: true,
                kind: ConfigFieldKind::SecretReference,
            }],
        };
        for key in ["secret", "undeclared"] {
            assert!(
                validate_result(
                    &UiActionResult {
                        message: "Changed".into(),
                        config_patch: BTreeMap::from([(
                            key.into(),
                            Value::String("forbidden".into())
                        )])
                    },
                    &schema
                )
                .is_err()
            );
        }
    }
}
