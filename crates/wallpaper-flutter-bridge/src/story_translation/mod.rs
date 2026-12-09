mod api;
mod managed;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, HashMap},
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        Arc, Condvar, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use wallpaper_core::{
    PortablePaths,
    private_storage::{ensure_private_directory, protect_private_file},
};
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_plugin_sdk::{TextOperation, TextProcessingRequest, TextTransport};

const SETTING: &str = "story_translation.preferences";
pub(super) const CREDENTIAL: &str = "story_translation_api";
#[derive(Clone, Debug)]
pub(super) struct TextEntry {
    pub enabled: bool,
    pub config: BTreeMap<String, Value>,
    pub revision: String,
}

pub(super) fn entry(database: &wallpaper_storage::Database, id: &str) -> Result<TextEntry, String> {
    let preferences = load(database)?;
    let stored = preferences.configs.get(id);
    let mut config = BTreeMap::new();
    let execution = match stored
        .map(|value| value.config.execution)
        .unwrap_or_default()
    {
        Execution::LocalService => "local_service",
        Execution::LocalManaged => "local_managed",
        Execution::Api => "api",
    };
    config.insert("execution".into(), Value::String(execution.into()));
    if let Some(endpoint) = stored
        .map(|value| value.config.endpoint.as_str())
        .filter(|value| !value.is_empty())
    {
        config.insert("endpoint".into(), Value::String(endpoint.into()));
    }
    if let Some(model) = stored
        .map(|value| value.config.model.as_str())
        .filter(|value| !value.is_empty())
    {
        config.insert("model".into(), Value::String(model.into()));
    }
    if database
        .plugin_credential(id, CREDENTIAL)
        .map_err(|e| e.to_string())?
        .is_some()
    {
        config.insert(
            "api_key".into(),
            Value::String(format!("plugin-ui:{id}:api_key")),
        );
    }
    let revision = stored
        .map(|value| value.revision.as_str())
        .filter(|value| !value.is_empty())
        .unwrap_or("initial")
        .to_owned();
    Ok(TextEntry {
        enabled: preferences.active_plugin_id.as_deref() == Some(id),
        config,
        revision,
    })
}

pub(super) fn save_entry(
    database: &wallpaper_storage::Database,
    plugin: &dyn wallpaper_plugin_sdk::SourcePlugin,
    expected: Option<&str>,
    updated: &TextEntry,
) -> Result<(TextEntry, Option<String>), String> {
    let id = plugin.manifest().id;
    let descriptor = plugin
        .text_processor()
        .ok_or("Plugin does not provide text processing")?;
    if !descriptor.operations.contains(&TextOperation::Translate)
        || !descriptor.transports.contains(&TextTransport::OpenaiChat)
    {
        return Err("Plugin does not support story translation with this host transport".into());
    }
    let mut preferences = load(database)?;
    let current_revision = preferences
        .configs
        .get(&id)
        .map(|value| value.revision.as_str())
        .filter(|value| !value.is_empty())
        .unwrap_or("initial");
    if expected.is_some_and(|expected| expected != current_revision) {
        return Err("Plugin configuration changed; reload before saving".into());
    }
    let execution = match updated.config.get("execution").and_then(Value::as_str) {
        Some("api") => Execution::Api,
        Some("local_managed") => Execution::LocalManaged,
        Some("local_service") | None => Execution::LocalService,
        Some(_) => return Err("Unsupported translation execution mode".into()),
    };
    let endpoint = updated
        .config
        .get("endpoint")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .trim()
        .to_owned();
    let model = updated
        .config
        .get("model")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .trim()
        .to_owned();
    let config = Configuration {
        execution,
        endpoint,
        model,
    };
    if updated.enabled {
        config.validate()?;
    } else if !config.endpoint.is_empty() || !config.model.is_empty() {
        config.validate_connection()?;
    }
    let previous = preferences.active_plugin_id.clone();
    let revision = uuid::Uuid::new_v4().to_string();
    let entry = preferences.configs.entry(id.clone()).or_default();
    entry.config = config;
    entry.revision = revision.clone();
    if updated.enabled {
        if let Some(prev) = previous.as_ref().filter(|prev| **prev != id) {
            preferences
                .configs
                .entry(prev.clone())
                .or_default()
                .revision = uuid::Uuid::new_v4().to_string();
        }
        preferences.active_plugin_id = Some(id.clone());
    } else if preferences.active_plugin_id.as_deref() == Some(&id) {
        preferences.active_plugin_id = None;
    }
    if serde_json::to_vec(&preferences)
        .map_err(|e| e.to_string())?
        .len()
        > 512 * 1024
    {
        return Err("Translation settings exceed size limit".into());
    }
    database
        .set_setting(
            SETTING,
            &serde_json::to_string(&preferences).map_err(|e| e.to_string())?,
        )
        .map_err(|e| e.to_string())?;
    let mut saved = updated.clone();
    saved.revision = revision;
    Ok((saved, previous))
}

pub(super) fn drain_after_save(
    root: &Path,
    id: &str,
    previous: Option<&str>,
) -> Result<(), String> {
    cancel_plugin_and_drain(root, id)?;
    if let Some(prev) = previous.filter(|prev| *prev != id) {
        cancel_plugin_and_drain(root, prev)?;
    }
    Ok(())
}
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Execution {
    #[default]
    LocalService,
    LocalManaged,
    Api,
}
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub(super) struct Configuration {
    pub execution: Execution,
    pub endpoint: String,
    pub model: String,
}
impl Configuration {
    fn validate_connection(&self) -> Result<(), String> {
        if self.endpoint.len() > 2048
            || self.model.len() > 200
            || self.model.contains(['\r', '\n', '\0'])
        {
            return Err("Enter a model identifier and a bounded service address".into());
        }
        if self.execution != Execution::LocalManaged {
            api::endpoint(self)?;
        }
        Ok(())
    }
    fn validate(&self) -> Result<(), String> {
        self.validate_connection()?;
        if self.execution != Execution::LocalManaged && self.model.trim().is_empty() {
            return Err("Choose a model before enabling story translation".into());
        }
        Ok(())
    }
}
#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(super) enum Command {
    List,
    Status,
    RemoveRuntime,
    Configure {
        plugin_id: String,
        enabled: Option<bool>,
        config: Option<Configuration>,
        secret: Option<String>,
    },
    Probe {
        plugin_id: String,
        request_id: String,
    },
    Translate {
        plugin_id: Option<String>,
        request_id: String,
        text: String,
        source_language: Option<String>,
        target_language: String,
    },
    Cancel {
        request_id: String,
    },
}
#[derive(Debug, Default, Deserialize, Serialize)]
#[serde(default)]
struct Entry {
    config: Configuration,
    revision: String,
    #[serde(flatten)]
    extra: BTreeMap<String, Value>,
}
#[derive(Debug, Default, Deserialize, Serialize)]
#[serde(default)]
struct Preferences {
    active_plugin_id: Option<String>,
    configs: BTreeMap<String, Entry>,
    #[serde(flatten)]
    extra: BTreeMap<String, Value>,
}
fn load(database: &wallpaper_storage::Database) -> Result<Preferences, String> {
    database
        .setting(SETTING)
        .map_err(|e| e.to_string())?
        .map(|value| {
            if value.len() > 512 * 1024 {
                return Err("Translation settings exceed their size limit".into());
            }
            serde_json::from_str(&value).map_err(|_| "Invalid story translation settings".into())
        })
        .unwrap_or_else(|| Ok(Preferences::default()))
}
fn installed(root: &Path, id: &str) -> Result<Arc<dyn wallpaper_plugin_sdk::SourcePlugin>, String> {
    let registry = PluginRegistry::discover_selected(
        wallpaper_core::PortablePaths::open_root(root)
            .map_err(|error| error.to_string())?
            .plugins,
        id,
    )
    .map_err(|e| e.to_string())?;
    let plugin = registry
        .find(id)
        .ok_or("Translation plugin is not installed")?;
    let descriptor = plugin
        .text_processor()
        .ok_or("Plugin does not provide text processing")?;
    if !descriptor.operations.contains(&TextOperation::Translate)
        || !descriptor.transports.contains(&TextTransport::OpenaiChat)
    {
        return Err("Plugin does not support story translation with this host transport".into());
    }
    Ok(plugin)
}
struct Active {
    plugin: String,
    cancel: Arc<AtomicBool>,
}
type JobKey = (PathBuf, String);
struct Jobs {
    active: Mutex<HashMap<JobKey, Active>>,
    changed: Condvar,
}
fn jobs() -> &'static Jobs {
    static JOBS: OnceLock<Jobs> = OnceLock::new();
    JOBS.get_or_init(|| Jobs {
        active: Mutex::new(HashMap::new()),
        changed: Condvar::new(),
    })
}
struct Ticket {
    key: JobKey,
    cancel: Arc<AtomicBool>,
}
impl Ticket {
    fn begin(root: &Path, id: &str, request_id: &str) -> Result<Self, String> {
        if request_id.is_empty()
            || request_id.len() > 100
            || !request_id
                .bytes()
                .all(|v| v.is_ascii_alphanumeric() || matches!(v, b'-' | b'_'))
        {
            return Err("Invalid translation request identity".into());
        }
        let root = fs::canonicalize(root).map_err(|_| "Translation root is unavailable")?;
        let key = (root.clone(), request_id.to_owned());
        let mut active = jobs()
            .active
            .lock()
            .map_err(|_| "Translation job lock failed")?;
        if active.contains_key(&key)
            || active.len() >= 16
            || active.keys().filter(|(path, _)| path == &root).count() >= 4
        {
            return Err("Too many or duplicate translation requests".into());
        }
        let cancel = Arc::new(AtomicBool::new(false));
        active.insert(
            key.clone(),
            Active {
                plugin: id.into(),
                cancel: cancel.clone(),
            },
        );
        Ok(Self { key, cancel })
    }
}
impl Drop for Ticket {
    fn drop(&mut self) {
        if let Ok(mut active) = jobs().active.lock() {
            active.remove(&self.key);
            jobs().changed.notify_all();
        }
    }
}
fn cancel_one(root: &Path, request_id: &str) -> Value {
    let root = fs::canonicalize(root).unwrap_or_else(|_| root.to_owned());
    let active = jobs().active.lock().unwrap_or_else(|e| e.into_inner());
    let found = active.get(&(root, request_id.to_owned()));
    if let Some(job) = found {
        job.cancel.store(true, Ordering::Relaxed);
    }
    json!({"cancelled":found.is_some()})
}
fn cancel_plugin_and_drain(root: &Path, id: &str) -> Result<(), String> {
    let root = fs::canonicalize(root).map_err(|_| "Translation root unavailable")?;
    let deadline = Instant::now() + Duration::from_secs(15);
    let mut active = jobs()
        .active
        .lock()
        .map_err(|_| "Translation job lock failed")?;
    loop {
        let mut found = false;
        for job in active
            .iter()
            .filter(|((path, _), job)| path == &root && job.plugin == id)
            .map(|(_, job)| job)
        {
            found = true;
            job.cancel.store(true, Ordering::Relaxed);
        }
        if !found {
            return Ok(());
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err("Translation configuration was saved, but an old task has not drained; keep processing paused".into());
        }
        active = jobs()
            .changed
            .wait_timeout(active, remaining)
            .map_err(|_| "Translation job lock failed")?
            .0;
    }
}
fn entry_matches(root: &Path, id: &str, revision: &str) -> Result<(), String> {
    let preferences = load(&super::open_database(root.to_owned())?)?;
    if preferences.active_plugin_id.as_deref() != Some(id)
        || preferences
            .configs
            .get(id)
            .is_none_or(|v| v.revision != revision)
    {
        return Err("Translation plugin was disabled or reconfigured".into());
    }
    Ok(())
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Cached {
    key: String,
    translated: String,
}
fn cache_directory(root: &Path) -> Result<PathBuf, String> {
    let base = PortablePaths::open_root(root)
        .map_err(|error| error.to_string())?
        .layout
        .cache;
    ensure_private_directory(&base, true).map_err(|e| e.to_string())?;
    let path = base.join("story-translations");
    ensure_private_directory(&path, true).map_err(|e| e.to_string())?;
    Ok(path)
}
fn read_cache(path: &Path, key: &str) -> Result<Option<String>, String> {
    let metadata = match fs::symlink_metadata(path) {
        Ok(v) => v,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e.to_string()),
    };
    if !metadata.is_file() {
        return Err("Translation cache must not be a link".into());
    }
    if metadata.len() > 512 * 1024 {
        return Ok(None);
    }
    protect_private_file(path, false).map_err(|e| e.to_string())?;
    let file = fs::File::open(path).map_err(|e| e.to_string())?;
    let mut bytes = Vec::new();
    file.take(512 * 1024 + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    let value = serde_json::from_slice::<Cached>(&bytes).ok().filter(|v| {
        v.key == key && !v.translated.trim().is_empty() && v.translated.len() <= 96 * 1024
    });
    Ok(value.map(|v| v.translated))
}
fn save_cache(path: &Path, key: &str, translated: &str) -> Result<(), String> {
    let mut temporary = tempfile::Builder::new()
        .prefix(".story-")
        .suffix(".tmp")
        .tempfile_in(path.parent().ok_or("Invalid cache directory")?)
        .map_err(|e| e.to_string())?;
    protect_private_file(temporary.path(), false).map_err(|e| e.to_string())?;
    temporary
        .write_all(
            &serde_json::to_vec(&Cached {
                key: key.into(),
                translated: translated.into(),
            })
            .map_err(|e| e.to_string())?,
        )
        .map_err(|e| e.to_string())?;
    temporary.persist(path).map_err(|e| e.to_string())?;
    Ok(())
}
pub(super) fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    if !root.is_absolute() {
        return Err("Absolute portable root required".into());
    }
    if let Command::Cancel { request_id } = command {
        return Ok(cancel_one(&root, &request_id));
    }
    let database = super::open_database(root.clone())?;
    match command {
        Command::List => {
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
                .filter(|v| v.text_processor.is_some())
            {
                let id = &descriptor.manifest.id;
                plugins.push(json!({"descriptor":descriptor,"enabled":preferences.active_plugin_id.as_deref()==Some(id),"config":preferences.configs.get(id).map(|v|v.config.clone()).unwrap_or_default(),"revision":preferences.configs.get(id).map(|v|&v.revision),"has_secret":database.plugin_credential(id,CREDENTIAL).map_err(|e|e.to_string())?.is_some()}));
            }
            Ok(
                json!({"plugins":plugins,"active_plugin_id":preferences.active_plugin_id,"issues":registry.issues()}),
            )
        }
        Command::Status => managed::status(&root),
        Command::RemoveRuntime => managed::remove_runtime(&root),
        Command::Configure {
            plugin_id,
            enabled,
            config,
            secret,
        } => {
            installed(&root, &plugin_id)?;
            if secret
                .as_ref()
                .is_some_and(|v| v.len() > 4096 || v.contains(['\r', '\n', '\0']))
            {
                return Err("Invalid translation API key".into());
            }
            let previous = database
                .with_transaction(|database| {
                    let update = (|| -> Result<(Preferences, Option<String>), String> {
                        let mut preferences = load(database)?;
                        let previous = preferences.active_plugin_id.clone();
                        let entry = preferences.configs.entry(plugin_id.clone()).or_default();
                        let changed = config
                            .as_ref()
                            .is_some_and(|config| config != &entry.config)
                            || secret.is_some();
                        if let Some(config) = config {
                            config.validate_connection()?;
                            entry.config = config;
                        }
                        if enabled == Some(true)
                            || (enabled.is_none() && previous.as_deref() == Some(&plugin_id))
                        {
                            entry.config.validate()?;
                        }
                        if changed {
                            entry.revision = uuid::Uuid::new_v4().to_string();
                        }
                        if enabled == Some(true) {
                            preferences.active_plugin_id = Some(plugin_id.clone());
                        } else if enabled == Some(false)
                            && preferences.active_plugin_id.as_deref() == Some(&plugin_id)
                        {
                            preferences.active_plugin_id = None;
                        }
                        if serde_json::to_vec(&preferences)
                            .map_err(|e| e.to_string())?
                            .len()
                            > 512 * 1024
                        {
                            return Err("Translation settings exceed size limit".into());
                        }
                        Ok((preferences, previous))
                    })();
                    let (preferences, previous) = match update {
                        Ok(v) => v,
                        Err(e) => return Ok(Err(e)),
                    };
                    if let Some(secret) = secret {
                        if secret.is_empty() {
                            database.delete_plugin_credential(&plugin_id, CREDENTIAL)?;
                        } else {
                            database.set_plugin_credential(&plugin_id, CREDENTIAL, &secret)?;
                        }
                    }
                    database.set_setting(SETTING, &serde_json::to_string(&preferences)?)?;
                    Ok(Ok(previous))
                })
                .map_err(|e| e.to_string())??;
            cancel_plugin_and_drain(&root, &plugin_id)?;
            if let Some(previous) = previous.filter(|previous| previous != &plugin_id) {
                cancel_plugin_and_drain(&root, &previous)?;
            }
            Ok(Value::Null)
        }
        Command::Probe {
            plugin_id,
            request_id,
        } => {
            installed(&root, &plugin_id)?;
            let ticket = Ticket::begin(&root, &plugin_id, &request_id)?;
            let preferences = load(&database)?;
            let config = &preferences
                .configs
                .get(&plugin_id)
                .ok_or("Configure the translation service first")?
                .config;
            config.validate_connection()?;
            if config.execution == Execution::LocalManaged {
                return managed::status(&root);
            }
            let secret = database
                .plugin_credential(&plugin_id, CREDENTIAL)
                .map_err(|e| e.to_string())?;
            api::probe(config, secret.as_deref(), &ticket.cancel)
        }
        Command::Translate {
            plugin_id,
            request_id,
            text,
            source_language,
            target_language,
        } => {
            let preferences = load(&database)?;
            let id = preferences
                .active_plugin_id
                .as_deref()
                .ok_or("Story translation is disabled")?;
            if plugin_id.as_ref().is_some_and(|plugin| plugin != id) {
                return Err("Requested translation plugin is not enabled".into());
            }
            let ticket = Ticket::begin(&root, id, &request_id)?;
            let entry = preferences
                .configs
                .get(id)
                .ok_or("Configure the translation service first")?;
            entry.config.validate()?;
            let request = TextProcessingRequest {
                operation: TextOperation::Translate,
                text,
                source_language,
                target_language,
            };
            request.validate().map_err(|e| e.to_string())?;
            let plugin = installed(&root, id)?;
            let plan = plugin.plan_text(&request).map_err(|e| e.to_string())?;
            plan.validate().map_err(|e| e.to_string())?;
            let mut digest = Sha256::new();
            digest.update(b"still-story-translation-v1");
            digest.update(
                plugin
                    .module_fingerprint()
                    .ok_or("Installed text module has no verified fingerprint")?,
            );
            digest.update(
                serde_json::to_vec(&(
                    plugin.manifest(),
                    &request,
                    &plan,
                    &entry.config,
                    &entry.revision,
                ))
                .map_err(|e| e.to_string())?,
            );
            let key = format!("{:x}", digest.finalize());
            let cache = cache_directory(&root)?.join(format!("{key}.json"));
            entry_matches(&root, id, &entry.revision)?;
            api::check(&ticket.cancel)?;
            let cached = read_cache(&cache, &key)?;
            let cache_hit = cached.is_some();
            let translated = match cached {
                Some(text) => text,
                None => {
                    let text = if entry.config.execution == Execution::LocalManaged {
                        let server =
                            managed::start_ephemeral(&root, &entry.config.model, &ticket.cancel)?;
                        let runtime_cfg = Configuration {
                            execution: Execution::LocalService,
                            endpoint: server.endpoint.clone(),
                            model: server.model.clone(),
                        };
                        api::translate(
                            &runtime_cfg,
                            None,
                            &plan.system_message,
                            &plan.user_message,
                            &ticket.cancel,
                        )?
                    } else {
                        let secret = database
                            .plugin_credential(id, CREDENTIAL)
                            .map_err(|e| e.to_string())?;
                        api::translate(
                            &entry.config,
                            secret.as_deref(),
                            &plan.system_message,
                            &plan.user_message,
                            &ticket.cancel,
                        )?
                    };
                    entry_matches(&root, id, &entry.revision)?;
                    api::check(&ticket.cancel)?;
                    save_cache(&cache, &key, &text)?;
                    text
                }
            };
            entry_matches(&root, id, &entry.revision)?;
            api::check(&ticket.cancel)?;
            Ok(
                json!({"original":request.text,"translated":translated,"target_language":request.target_language,"plugin_id":id,"execution":entry.config.execution,"cache_hit":cache_hit}),
            )
        }
        Command::Cancel { .. } => unreachable!(),
    }
}
