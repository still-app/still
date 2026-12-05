mod client;
pub(super) mod decode;
pub(super) mod model;

use model::WidgetTextSource;
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use wallpaper_core::PortablePaths;
use wallpaper_plugin_sdk::{WidgetTextEntry, WidgetTextInputDefinition};

pub fn validate_sources(
    sources: &BTreeMap<String, Vec<WidgetTextSource>>,
    declarations: Option<&[WidgetTextInputDefinition]>,
) -> Result<(), String> {
    if sources.len() > 4 || sources.values().map(Vec::len).sum::<usize>() > 8 {
        return Err("A widget supports at most eight text sources across four inputs".into());
    }
    if serde_json::to_vec(sources)
        .map_err(|e| e.to_string())?
        .len()
        > 512 * 1024
    {
        return Err("Widget text source settings exceed 512 KiB".into());
    }
    let mut ids = BTreeSet::new();
    for (key, entries) in sources {
        let declaration = declarations.and_then(|ds| ds.iter().find(|d| d.key == *key));
        if declarations.is_some() && declaration.is_none() {
            return Err("Widget did not declare this text input".into());
        }
        if key.is_empty() || key.len() > 80 {
            return Err("Invalid text input identity".into());
        }
        for source in entries {
            source.validate(declaration)?;
            if !ids.insert(source.id()) {
                return Err("Duplicate text source identity".into());
            }
        }
    }
    Ok(())
}

pub struct ResolvedInputs {
    pub inputs: BTreeMap<String, Vec<WidgetTextEntry>>,
    pub statuses: Vec<Value>,
}

pub fn resolve(
    paths: &PortablePaths,
    declarations: &[WidgetTextInputDefinition],
    config: &BTreeMap<String, Value>,
    sources: &BTreeMap<String, Vec<WidgetTextSource>>,
    refresh: bool,
) -> Result<ResolvedInputs, String> {
    validate_sources(sources, Some(declarations))?;
    let mut inputs = BTreeMap::new();
    let mut statuses = Vec::new();
    for definition in declarations.iter().filter(|d| d.active(config)) {
        definition.validate().map_err(|e| e.to_string())?;
        let mut queues = Vec::new();
        for source in sources.get(&definition.key).into_iter().flatten() {
            let resolved = match source {
                WidgetTextSource::Imported { entries, .. } => Ok(client::LoadedText {
                    entries: entries.clone(),
                    stale: false,
                    cache_hit: false,
                    error: None,
                }),
                WidgetTextSource::Remote {
                    url,
                    format,
                    refresh_seconds,
                    ..
                } => client::load(paths, url, format, *refresh_seconds, definition, refresh),
            };
            match resolved {
                Ok(loaded) => {
                    let count = loaded.entries.len();
                    queues.push(VecDeque::from(loaded.entries));
                    let mut status = json!({"id":source.id(),"label":source.label(),"count":count,"stale":loaded.stale,"cache_hit":loaded.cache_hit});
                    if let Some(error) = loaded.error {
                        status["error"] = json!(error);
                    }
                    statuses.push(status);
                }
                Err(error) => {
                    statuses.push(json!({"id":source.id(),"label":source.label(),"error":error}))
                }
            }
        }
        let entries = interleave(
            queues,
            usize::from(definition.max_entries),
            definition.max_bytes as usize,
        )?;
        inputs.insert(definition.key.clone(), entries);
    }
    if serde_json::to_vec(&inputs)
        .map_err(|e| e.to_string())?
        .len()
        > 512 * 1024
    {
        return Err("Widget text inputs exceed the combined size limit".into());
    }
    Ok(ResolvedInputs { inputs, statuses })
}

fn interleave(
    mut queues: Vec<VecDeque<WidgetTextEntry>>,
    max_entries: usize,
    max_bytes: usize,
) -> Result<Vec<WidgetTextEntry>, String> {
    let mut entries = Vec::new();
    let mut seen = BTreeSet::new();
    let mut bytes = 2; // JSON array delimiters; each entry accounts for its comma.
    loop {
        let mut advanced = false;
        for queue in &mut queues {
            if entries.len() == max_entries {
                return Ok(entries);
            }
            let Some(entry) = queue.pop_front() else {
                continue;
            };
            advanced = true;
            let key = (
                entry.text.clone(),
                entry.author.clone(),
                entry.source.clone(),
                entry.source_url.clone(),
            );
            if seen.contains(&key) {
                continue;
            }
            let size = serde_json::to_vec(&entry).map_err(|e| e.to_string())?.len()
                + usize::from(!entries.is_empty());
            if bytes + size > max_bytes {
                continue;
            }
            bytes += size;
            seen.insert(key);
            entries.push(entry);
        }
        if !advanced {
            return Ok(entries);
        }
    }
}

#[cfg(test)]
mod test_support;
#[cfg(test)]
mod tests;
