//! Capability adapters bind native UI to the capability's authoritative store.
//! A capability never becomes a UI-only utility and never acquires a second
//! config/master switch in plugin_ui.preferences.
use super::Entry;
use crate::{content_policy, story_translation};
use serde_json::{Value, json};
use wallpaper_plugin_sdk::{SourcePlugin, UiCollectionContext, UiNode, UiNodeKind};
use wallpaper_storage::Database;

pub(super) fn supports(plugin: &dyn SourcePlugin) -> bool {
    plugin.content_policy().is_some() || plugin.text_processor().is_some()
}

pub(super) fn credential_key(plugin: &dyn SourcePlugin, field: &str) -> String {
    if plugin.text_processor().is_some() && field == "api_key" {
        story_translation::CREDENTIAL.into()
    } else {
        format!("ui.{field}")
    }
}

pub(super) fn load(database: &Database, plugin: &dyn SourcePlugin) -> Result<Entry, String> {
    if plugin.content_policy().is_some() {
        let value = content_policy::entry(database, &plugin.manifest().id)?;
        return Ok(Entry {
            enabled: value.enabled,
            config: value.config,
            revision: value.revision,
            ..Entry::default()
        });
    }
    if plugin.text_processor().is_some() {
        let value = story_translation::entry(database, &plugin.manifest().id)?;
        return Ok(Entry {
            enabled: value.enabled,
            config: value.config,
            revision: value.revision,
            ..Entry::default()
        });
    }
    Err("Capability has no native UI binding".into())
}

/// Must run in the same transaction as the UI's validated credential writes.
/// expected is compared to the capability store, including changes performed
/// by legacy capability commands or by enabling a competing policy.
pub(super) fn save(
    database: &Database,
    plugin: &dyn SourcePlugin,
    expected: &str,
    entry: &mut Entry,
) -> Result<Option<String>, String> {
    if plugin.content_policy().is_some() {
        let saved = content_policy::save_entry(
            database,
            plugin,
            Some(expected),
            &content_policy::PolicyEntry {
                enabled: entry.enabled,
                config: entry.config.clone(),
                revision: entry.revision.clone(),
            },
        )?;
        entry.revision = saved.revision;
        return Ok(None);
    }
    if plugin.text_processor().is_some() {
        let (saved, previous) = story_translation::save_entry(
            database,
            plugin,
            Some(expected),
            &story_translation::TextEntry {
                enabled: entry.enabled,
                config: entry.config.clone(),
                revision: entry.revision.clone(),
            },
        )?;
        entry.revision = saved.revision;
        return Ok(previous);
    }
    Err("Capability has no native UI binding".into())
}

/// Bounded host-owned display context. Deleted instances disappear, disabled
/// instances remain visible with their saved weight. No configuration or
/// credentials are exposed and no instance data is sent to plugin execution.
pub(super) fn contexts(database: &Database, plugin: &dyn SourcePlugin) -> Result<Value, String> {
    fn uses_sources(node: &UiNode) -> bool {
        match &node.kind {
            UiNodeKind::CollectionNumber {
                context: UiCollectionContext::SourceInstances,
                ..
            } => true,
            UiNodeKind::Row { children }
            | UiNodeKind::Column { children }
            | UiNodeKind::Group { children, .. } => children.iter().any(uses_sources),
            _ => false,
        }
    }
    if !plugin
        .ui()
        .is_some_and(|ui| ui.pages.iter().any(|page| uses_sources(&page.body)))
    {
        return Ok(json!({}));
    }
    let sources = database.source_instances(None).map_err(|e| e.to_string())?;
    if sources.len() > 4096 {
        return Err("Source context exceeds its item limit".into());
    }
    Ok(
        json!({"source_instances": sources.into_iter().map(|source| json!({
        "id": source.id,
        "label": source.name,
        "enabled": source.enabled,
        "detail": source.plugin_id,
    })).collect::<Vec<_>>()}),
    )
}
