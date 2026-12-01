use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashSet},
    path::PathBuf,
};
use wallpaper_core::PortablePaths;
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_plugin_sdk::{
    ContentCandidate, ContentOrder, ContentOrderRequest, ContentPolicyControl,
    ContentPolicyDescription, ContentPolicyScope, SourcePlugin,
};
use wallpaper_storage::{Database, StorageError};

const SETTING: &str = "content_policy.preferences";
const MAX_STATE: usize = 64 * 1024;

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(super) enum Command {
    List,
    Configure {
        plugin_id: String,
        enabled: Option<bool>,
        config: Option<BTreeMap<String, Value>>,
    },
    Order {
        candidates: Vec<ContentCandidate>,
        limit: u32,
        #[serde(default)]
        state: Value,
    },
}

#[derive(Default, Deserialize, Serialize)]
struct Preferences {
    active_plugin_id: Option<String>,
    #[serde(default)]
    configs: BTreeMap<String, BTreeMap<String, Value>>,
    #[serde(default)]
    revisions: BTreeMap<String, String>,
    #[serde(flatten)]
    extra: BTreeMap<String, Value>,
}

/// A capability-owned view shared by legacy commands and the native UI.
/// UI preferences never contain a second copy of these values.
#[derive(Clone, Debug)]
pub(super) struct PolicyEntry {
    pub enabled: bool,
    pub config: BTreeMap<String, Value>,
    pub revision: String,
}

pub(super) fn entry(database: &Database, id: &str) -> Result<PolicyEntry, String> {
    let preferences = load(database)?;
    Ok(PolicyEntry {
        enabled: preferences.active_plugin_id.as_deref() == Some(id),
        config: preferences.configs.get(id).cloned().unwrap_or_default(),
        revision: preferences
            .revisions
            .get(id)
            .cloned()
            .unwrap_or_else(|| "initial".into()),
    })
}

/// Called inside the owner's writer transaction, after credential/UI checks.
/// Both editors use this path, including revision invalidation when another
/// policy takes over the single active capability.
pub(super) fn save_entry(
    database: &Database,
    plugin: &dyn SourcePlugin,
    expected: Option<&str>,
    updated: &PolicyEntry,
) -> Result<PolicyEntry, String> {
    let id = plugin.manifest().id;
    let mut preferences = load(database)?;
    let current_revision = preferences
        .revisions
        .get(&id)
        .map(String::as_str)
        .unwrap_or("initial");
    if expected.is_some_and(|expected| expected != current_revision) {
        return Err("Plugin configuration changed; reload before saving".into());
    }
    let policy = plugin
        .content_policy()
        .ok_or("Plugin does not order gallery content")?;
    bounded(&updated.config, MAX_STATE)?;
    validate_controls(&policy, &updated.config)?;
    // Disabled plugins may save incomplete credentials, but structural controls
    // remain checked. Runtime and activation validate the complete config.
    if updated.enabled {
        plugin
            .validate_config(&updated.config)
            .map_err(|e| e.to_string())?;
    }
    preferences
        .configs
        .insert(id.clone(), updated.config.clone());
    if updated.enabled {
        if let Some(previous) = preferences
            .active_plugin_id
            .as_ref()
            .filter(|previous| **previous != id)
        {
            preferences
                .revisions
                .insert(previous.clone(), uuid::Uuid::new_v4().to_string());
        }
        preferences.active_plugin_id = Some(id.clone());
    } else if preferences.active_plugin_id.as_ref() == Some(&id) {
        preferences.active_plugin_id = None;
    }
    let mut saved = updated.clone();
    saved.revision = uuid::Uuid::new_v4().to_string();
    preferences.revisions.insert(id, saved.revision.clone());
    bounded(&preferences, 512 * 1024)?;
    database
        .set_setting(
            SETTING,
            &serde_json::to_string(&preferences).map_err(|e| e.to_string())?,
        )
        .map_err(|e| e.to_string())?;
    Ok(saved)
}
fn load(database: &Database) -> Result<Preferences, String> {
    database
        .setting(SETTING)
        .map_err(|e| e.to_string())?
        .map(|text| {
            if text.len() > 512 * 1024 {
                return Err("Content policy preferences exceed their size limit".into());
            }
            serde_json::from_str(&text)
                .map_err(|e| format!("Invalid content policy preferences: {e}"))
        })
        .unwrap_or_else(|| Ok(Preferences::default()))
}
fn bounded(value: &impl Serialize, maximum: usize) -> Result<(), String> {
    if serde_json::to_vec(value).map_err(|e| e.to_string())?.len() > maximum {
        return Err("Content policy payload exceeds its size limit".into());
    }
    Ok(())
}
fn validate_candidates(candidates: &[ContentCandidate], limit: u32) -> Result<(), String> {
    if candidates.len() > 4096 || !(1..=256).contains(&limit) {
        return Err(
            "Content policy requires at most 4096 candidates and a batch from 1 to 256".into(),
        );
    }
    if candidates
        .iter()
        .map(|item| item.source_instance_ids.len())
        .sum::<usize>()
        > 65_536
    {
        return Err("Content policy memberships exceed their size limit".into());
    }
    let mut ids = HashSet::new();
    if candidates.iter().any(|item| {
        item.id.is_empty()
            || item.id.len() > 200
            || !ids.insert(&item.id)
            || item
                .source_instance_ids
                .iter()
                .any(|id| id.is_empty() || id.len() > 200)
            || item
                .source_instance_id
                .as_ref()
                .is_some_and(|id| id.is_empty() || id.len() > 200)
    }) {
        return Err("Content policy candidate identities must be unique and bounded".into());
    }
    Ok(())
}
fn validate_order(
    order: &ContentOrder,
    candidates: &[ContentCandidate],
    limit: u32,
) -> Result<(), String> {
    let allowed: HashSet<_> = candidates.iter().map(|item| item.id.as_str()).collect();
    let mut seen = HashSet::new();
    if order.ordered_ids.len() != candidates.len().min(limit as usize)
        || order
            .ordered_ids
            .iter()
            .any(|id| !allowed.contains(id.as_str()) || !seen.insert(id))
    {
        return Err("Content policy must return a unique ordered candidate subset of the requested batch size".into());
    }
    bounded(&order.state, MAX_STATE)
}

fn validate_controls(
    policy: &ContentPolicyDescription,
    config: &BTreeMap<String, Value>,
) -> Result<(), String> {
    for control in &policy.controls {
        let ContentPolicyControl::SourceInstanceWeights {
            key,
            minimum,
            maximum,
            ..
        } = control;
        let Some(value) = config.get(key) else {
            continue;
        };
        let weights = value
            .as_object()
            .ok_or("Source instance weights must be an object")?;
        if weights.len() > 4096
            || weights.iter().any(|(id, value)| {
                id.is_empty()
                    || id.len() > 200
                    || !value.as_u64().is_some_and(|weight| {
                        u64::from(*minimum) <= weight && weight <= u64::from(*maximum)
                    })
            })
        {
            return Err("Source instance weights do not match the plugin control limits".into());
        }
    }
    Ok(())
}

pub(super) fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    let database = super::open_database(root.clone())?;
    let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    let preferences = load(&database)?;
    match command {
        Command::List => {
            let registry = PluginRegistry::discover(&paths.plugins).map_err(|e| e.to_string())?;
            let plugins:Vec<_>=registry.descriptors().into_iter().filter(|item|item.content_policy.is_some()).map(|descriptor| {
                let id=&descriptor.manifest.id;
                json!({"enabled":preferences.active_plugin_id.as_ref()==Some(id),"config":preferences.configs.get(id).cloned().unwrap_or_default(),"descriptor":descriptor})
            }).collect();
            Ok(
                json!({"plugins":plugins,"active_plugin_id":preferences.active_plugin_id,"issues":registry.issues()}),
            )
        }
        Command::Configure {
            plugin_id,
            enabled,
            config,
        } => {
            let registry = PluginRegistry::discover_selected(&paths.plugins, &plugin_id)
                .map_err(|e| e.to_string())?;
            let plugin = registry
                .find(&plugin_id)
                .ok_or("Content policy is not installed")?;
            database
                .with_transaction(|database| {
                    // Read inside the writer transaction: two clients editing
                    // different policy configs must not overwrite each other.
                    (|| -> Result<Value, String> {
                        let mut updated = entry(database, &plugin_id)?;
                        if let Some(config) = config {
                            updated.config = config;
                        }
                        if let Some(enabled) = enabled {
                            updated.enabled = enabled;
                        }
                        save_entry(database, plugin.as_ref(), None, &updated)?;
                        Ok(json!({"active_plugin_id": load(database)?.active_plugin_id}))
                    })()
                    .map_err(StorageError::InvalidInput)
                })
                .map_err(|e| e.to_string())
        }
        Command::Order {
            candidates,
            limit,
            state,
        } => {
            validate_candidates(&candidates, limit)?;
            bounded(&state, MAX_STATE)?;
            let Some(plugin_id) = preferences.active_plugin_id else {
                return Ok(
                    json!({"ordered_ids":candidates.iter().take(limit as usize).map(|item|&item.id).collect::<Vec<_>>(),"state":null,"plugin_id":null}),
                );
            };
            let registry = PluginRegistry::discover_selected(&paths.plugins, &plugin_id)
                .map_err(|e| e.to_string())?;
            let plugin = registry
                .find(&plugin_id)
                .ok_or("Enabled content policy is not installed")?;
            let policy = plugin
                .content_policy()
                .ok_or("Enabled plugin does not order gallery content")?;
            if !policy.scopes.contains(&ContentPolicyScope::Gallery) {
                return Err("Content policy does not support the gallery".into());
            }
            let request = ContentOrderRequest {
                scope: ContentPolicyScope::Gallery,
                candidates,
                limit,
                config: preferences
                    .configs
                    .get(&plugin_id)
                    .cloned()
                    .unwrap_or_default(),
                state,
            };
            validate_controls(&policy, &request.config)?;
            bounded(&request.config, MAX_STATE)?;
            plugin
                .validate_config(&request.config)
                .map_err(|e| e.to_string())?;
            let order = plugin.order_content(&request).map_err(|e| e.to_string())?;
            validate_order(&order, &request.candidates, limit)?;
            Ok(json!({"ordered_ids":order.ordered_ids,"state":order.state,"plugin_id":plugin_id}))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wallpaper_plugin_sdk::{
        ConfigSchema, Plugin, PluginError, PluginManifest, SourceCapabilities,
    };

    struct Policy(&'static str);
    impl Plugin for Policy {
        fn manifest(&self) -> PluginManifest {
            PluginManifest::new(
                self.0,
                "Policy",
                "1.0.0",
                "Test",
                "Ordering",
                std::iter::empty::<String>(),
            )
        }
        fn config_schema(&self) -> ConfigSchema {
            ConfigSchema::default()
        }
        fn capabilities(&self) -> SourceCapabilities {
            SourceCapabilities::default()
        }
        fn content_policy(&self) -> Option<ContentPolicyDescription> {
            Some(ContentPolicyDescription {
                scopes: vec![ContentPolicyScope::Gallery],
                controls: vec![ContentPolicyControl::SourceInstanceWeights {
                    key: "weights".into(),
                    label: BTreeMap::from([("en".into(), "Frequency".into())]),
                    minimum: 1,
                    maximum: 10,
                    default: 1,
                }],
            })
        }
        fn validate_config(&self, _: &BTreeMap<String, Value>) -> Result<(), PluginError> {
            Ok(())
        }
    }

    #[test]
    fn legacy_weights_and_master_switch_share_one_revisioned_store_with_native_ui() {
        let temp = tempfile::tempdir().unwrap();
        let database = Database::open(&temp.path().join("library.sqlite3")).unwrap();
        database
            .set_setting(
                SETTING,
                &json!({
                    "active_plugin_id":"community.frequency", "configs":{
                        "community.frequency":{"weights":{"first-instance":4,"disabled-instance":2}}
                    }, "future_setting":{"keep":true}
                })
                .to_string(),
            )
            .unwrap();
        let policy = Policy("community.frequency");
        let old = entry(&database, "community.frequency").unwrap();
        assert!(old.enabled);
        assert_eq!(old.revision, "initial");
        let mut changed = old.clone();
        changed.config.insert(
            "weights".into(),
            json!({"first-instance":7,"disabled-instance":2}),
        );
        let saved = save_entry(&database, &policy, Some("initial"), &changed).unwrap();
        assert_ne!(saved.revision, "initial");
        assert!(
            save_entry(&database, &policy, Some("initial"), &old)
                .unwrap_err()
                .contains("reload")
        );
        let competitor = Policy("community.other");
        let mut other = entry(&database, "community.other").unwrap();
        other.enabled = true;
        save_entry(&database, &competitor, Some("initial"), &other).unwrap();
        let disabled = entry(&database, "community.frequency").unwrap();
        assert!(!disabled.enabled);
        assert_eq!(disabled.config, saved.config);
        assert_ne!(disabled.revision, saved.revision);
        assert!(save_entry(&database, &policy, Some(&saved.revision), &saved).is_err());
        let stored: Value =
            serde_json::from_str(&database.setting(SETTING).unwrap().unwrap()).unwrap();
        assert_eq!(stored["future_setting"]["keep"], true);
        assert!(database.setting("plugin_ui.preferences").unwrap().is_none());
    }

    #[test]
    fn invalid_weight_save_leaves_enabled_policy_and_revision_unchanged() {
        let temp = tempfile::tempdir().unwrap();
        let database = Database::open(&temp.path().join("library.sqlite3")).unwrap();
        let plugin = Policy("community.frequency");
        let mut value = entry(&database, "community.frequency").unwrap();
        value.enabled = true;
        let saved = save_entry(&database, &plugin, Some("initial"), &value).unwrap();
        let before = database.setting(SETTING).unwrap();
        let mut invalid = saved.clone();
        invalid
            .config
            .insert("weights".into(), json!({"actual-instance":0}));
        assert!(save_entry(&database, &plugin, Some(&saved.revision), &invalid).is_err());
        assert_eq!(database.setting(SETTING).unwrap(), before);
    }
    #[test]
    fn descriptor_control_shapes_are_enforced_even_for_a_permissive_third_party_plugin() {
        let policy = ContentPolicyDescription {
            scopes: vec![ContentPolicyScope::Gallery],
            controls: vec![ContentPolicyControl::SourceInstanceWeights {
                key: "w".into(),
                label: BTreeMap::from([("en".into(), "Weight".into())]),
                minimum: 1,
                maximum: 10,
                default: 1,
            }],
        };
        for value in [
            json!(null),
            json!("wrong"),
            json!({"a":0}),
            json!({"a":11}),
            json!({"a":1.5}),
        ] {
            assert!(validate_controls(&policy, &BTreeMap::from([("w".into(), value)])).is_err());
        }
        assert!(
            validate_controls(
                &policy,
                &BTreeMap::from([
                    ("w".into(), json!({"a":4})),
                    ("future".into(), json!({"keep":true}))
                ])
            )
            .is_ok()
        );
    }
    #[test]
    fn host_rejects_duplicate_unknown_or_incomplete_plugin_output() {
        let candidates = vec![
            ContentCandidate {
                id: "a".into(),
                source_instance_id: None,
                source_instance_ids: vec![],
            },
            ContentCandidate {
                id: "b".into(),
                source_instance_id: None,
                source_instance_ids: vec![],
            },
        ];
        for ids in [vec!["a", "a"], vec!["a", "outside"], vec!["a"]] {
            assert!(
                validate_order(
                    &ContentOrder {
                        ordered_ids: ids.into_iter().map(String::from).collect(),
                        state: Value::Null
                    },
                    &candidates,
                    2
                )
                .is_err()
            );
        }
        assert!(validate_candidates(&[candidates[0].clone(), candidates[0].clone()], 2).is_err());
    }
}
