use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet, HashSet, VecDeque};
use wallpaper_plugin_sdk::*;

pub struct SourceFrequencyPlugin;

fn invalid(message: &str) -> PluginError {
    PluginError::InvalidConfig(message.into())
}

impl Plugin for SourceFrequencyPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.policy.source-frequency",
            "Still Source Frequency",
            env!("CARGO_PKG_VERSION"),
            "Still",
            "Choose how often each source appears in the mixed gallery",
            std::iter::empty::<String>(),
        );
        manifest.api_version = CONTENT_MEMBERSHIP_API_VERSION.into();
        manifest
    }
    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 1,
            fields: vec![ConfigField {
                key: "weights".into(),
                label: "Source frequency".into(),
                // Localized reading guidance belongs to the declared UI.
                description: None,
                required: false,
                sensitive: false,
                kind: ConfigFieldKind::NumberMap {
                    minimum: 1,
                    maximum: 10,
                    default: 1,
                },
            }],
        }
    }
    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema::default()
    }
    fn ui(&self) -> Option<UiExtension> {
        Some(
            serde_json::from_str(include_str!("../tests/fixtures/ui.json"))
                .expect("checked frequency UI"),
        )
    }
    fn content_policy(&self) -> Option<ContentPolicyDescription> {
        Some(ContentPolicyDescription {
            scopes: vec![ContentPolicyScope::Gallery],
            controls: vec![ContentPolicyControl::SourceInstanceWeights {
                key: "weights".into(),
                label: BTreeMap::from([
                    ("en".into(), "Source frequency".into()),
                    ("zh".into(), "来源出现频率".into()),
                ]),
                minimum: 1,
                maximum: 10,
                default: 1,
            }],
        })
    }
    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities::default()
    }
    fn validate_config(&self, config: &BTreeMap<String, Value>) -> Result<(), PluginError> {
        if let Some(weights) = config.get("weights") {
            let weights = weights
                .as_object()
                .ok_or_else(|| invalid("weights must be a source-instance map"))?;
            if weights.len() > 4096
                || weights.iter().any(|(key, value)| {
                    key.is_empty()
                        || key.len() > 200
                        || !value
                            .as_u64()
                            .is_some_and(|weight| (1..=10).contains(&weight))
                })
            {
                return Err(invalid("source weights must be integers from 1 to 10"));
            }
        }
        Ok(())
    }
    fn order_content(&self, request: &ContentOrderRequest) -> Result<ContentOrder, PluginError> {
        self.validate_config(&request.config)?;
        if request.candidates.len() > 4096 || request.limit > 256 {
            return Err(invalid("content order exceeds its bounded batch size"));
        }
        let mut credits: BTreeMap<String, i64> = if request.state.is_null() {
            BTreeMap::new()
        } else {
            serde_json::from_value(
                request
                    .state
                    .get("credits")
                    .cloned()
                    .ok_or_else(|| invalid("invalid frequency continuation"))?,
            )
            .map_err(|_| invalid("invalid frequency continuation"))?
        };
        if credits.len() > 4096
            || credits
                .values()
                .any(|value| value.unsigned_abs() > 1_000_000_000)
        {
            return Err(invalid("frequency continuation exceeds its bounds"));
        }
        let mut queues: BTreeMap<String, VecDeque<String>> = BTreeMap::new();
        let mut seen = HashSet::new();
        let mut memberships = 0usize;
        for item in &request.candidates {
            if !seen.insert(&item.id) {
                return Err(invalid("candidate IDs must be unique"));
            }
            // The plural field is authoritative. The single field is only an
            // older-host fallback, so removing a membership cannot restore it
            // accidentally through a stale primary source.
            let sources: BTreeSet<_> = if item.source_instance_ids.is_empty() {
                BTreeSet::from([item.source_instance_id.clone().unwrap_or_default()])
            } else {
                item.source_instance_ids.iter().cloned().collect()
            };
            memberships += sources.len();
            if memberships > 65_536 {
                return Err(invalid(
                    "candidate memberships exceed their bounded batch size",
                ));
            }
            for source in sources {
                queues.entry(source).or_default().push_back(item.id.clone());
            }
            if queues.len() > 4096 {
                return Err(invalid("candidate sources exceed their bounded batch size"));
            }
        }
        let weights = request.config.get("weights").and_then(Value::as_object);
        let mut ordered_ids = Vec::new();
        let mut selected_ids = HashSet::new();
        for _ in 0..request.limit.min(request.candidates.len() as u32) {
            let mut selected: Option<(String, i64)> = None;
            let mut total = 0i64;
            for (source, queue) in &mut queues {
                // Shared images occur in each member's queue, but a consumed
                // image must not spend another source's scheduling turn.
                while queue.front().is_some_and(|id| selected_ids.contains(id)) {
                    queue.pop_front();
                }
                if queue.is_empty() {
                    continue;
                }
                let weight = weights
                    .and_then(|weights| weights.get(source))
                    .and_then(Value::as_i64)
                    .unwrap_or(1);
                total += weight;
                let credit = credits.entry(source.clone()).or_default();
                *credit += weight;
                if selected.as_ref().is_none_or(|(_, best)| *credit > *best) {
                    selected = Some((source.clone(), *credit));
                }
            }
            let Some((source, _)) = selected else {
                break;
            };
            *credits.get_mut(&source).unwrap() -= total;
            let id = queues.get_mut(&source).unwrap().pop_front().unwrap();
            selected_ids.insert(id.clone());
            ordered_ids.push(id);
        }
        // Only buffered sources carry scheduling debt into the next batch.
        // Exhausted/removed sources rejoin without stale credit if new images
        // arrive later; configured weights live in configuration, not state.
        for queue in queues.values_mut() {
            while queue.front().is_some_and(|id| selected_ids.contains(id)) {
                queue.pop_front();
            }
        }
        credits.retain(|source, _| queues.get(source).is_some_and(|queue| !queue.is_empty()));
        Ok(ContentOrder {
            ordered_ids,
            state: json!({"credits":credits}),
        })
    }
}

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(SourceFrequencyPlugin);

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_ui_uses_the_existing_dynamic_weights_and_sources_region() {
        let plugin = SourceFrequencyPlugin;
        let ui = plugin.ui().unwrap();
        ui.validate(&plugin.config_schema()).unwrap();
        assert_eq!(plugin.manifest().api_version, "1.11.0");
        let region = ui
            .pages
            .iter()
            .find(|page| page.id == "source_frequency")
            .unwrap();
        assert_eq!(region.placement, UiPlacement::Region);
        assert_eq!(region.region, Some(UiRegion::Sources));
        let config = BTreeMap::from([(
            "weights".into(),
            json!({"user-created-instance":7,"disabled-instance":2}),
        )]);
        validate_ui_config(&ui, &plugin.config_schema(), &config, true).unwrap();
        plugin.validate_config(&config).unwrap();
    }
    fn candidates() -> Vec<ContentCandidate> {
        (0..40)
            .flat_map(|index| {
                ["a", "b"].map(|source| ContentCandidate {
                    id: format!("{source}-{index}"),
                    source_instance_id: Some(source.into()),
                    source_instance_ids: Vec::new(),
                })
            })
            .collect()
    }
    #[test]
    fn weighted_batches_append_without_repeats_and_continue_the_same_ratio() {
        let mut request = ContentOrderRequest {
            scope: ContentPolicyScope::Gallery,
            candidates: candidates(),
            limit: 5,
            config: BTreeMap::from([("weights".into(), json!({"a":4,"b":1}))]),
            state: Value::Null,
        };
        let mut emitted = std::collections::HashSet::new();
        for _ in 0..5 {
            let result = SourceFrequencyPlugin.order_content(&request).unwrap();
            assert_eq!(
                result
                    .ordered_ids
                    .iter()
                    .filter(|id| id.starts_with("a-"))
                    .count(),
                4
            );
            for id in &result.ordered_ids {
                assert!(emitted.insert(id.clone()));
            }
            request
                .candidates
                .retain(|item| !emitted.contains(&item.id));
            request.state = result.state;
        }
    }
    #[test]
    fn exhausted_sources_do_not_stop_loading_and_invalid_weights_are_rejected() {
        let mut request = ContentOrderRequest {
            scope: ContentPolicyScope::Gallery,
            candidates: candidates()
                .into_iter()
                .filter(|item| item.source_instance_id.as_deref() == Some("b"))
                .collect(),
            limit: 8,
            config: BTreeMap::from([("weights".into(), json!({"a":10,"b":1}))]),
            state: Value::Null,
        };
        assert_eq!(
            SourceFrequencyPlugin
                .order_content(&request)
                .unwrap()
                .ordered_ids
                .len(),
            8
        );
        request.config.insert("weights".into(), json!({"b":0}));
        assert!(SourceFrequencyPlugin.order_content(&request).is_err());
    }

    fn candidate(id: &str, primary: Option<&str>, memberships: &[&str]) -> ContentCandidate {
        ContentCandidate {
            id: id.into(),
            source_instance_id: primary.map(str::to_owned),
            source_instance_ids: memberships.iter().map(|id| (*id).into()).collect(),
        }
    }

    fn shared_request(limit: u32) -> ContentOrderRequest {
        let mut candidates = vec![candidate("shared", Some("a"), &["b", "a", "b"])];
        candidates.extend((0..20).flat_map(|index| {
            ["a", "b"].map(|source| candidate(&format!("{source}-{index}"), None, &[source]))
        }));
        ContentOrderRequest {
            scope: ContentPolicyScope::Gallery,
            candidates,
            limit,
            config: BTreeMap::from([("weights".into(), json!({"a":4,"b":1}))]),
            state: Value::Null,
        }
    }

    #[test]
    fn shared_images_spend_one_turn_and_preserve_the_source_ratio() {
        let request = shared_request(10);
        let result = SourceFrequencyPlugin.order_content(&request).unwrap();
        assert_eq!(result.ordered_ids.len(), 10);
        assert_eq!(result.ordered_ids.iter().collect::<HashSet<_>>().len(), 10);
        assert_eq!(result.ordered_ids[0], "shared");
        assert_eq!(
            result
                .ordered_ids
                .iter()
                .filter(|id| id.starts_with("a-"))
                .count(),
            7
        );
        assert_eq!(
            result
                .ordered_ids
                .iter()
                .filter(|id| id.starts_with("b-"))
                .count(),
            2
        );

        let mut reordered = request.clone();
        reordered.candidates[0].source_instance_ids = vec!["a".into(), "b".into()];
        assert_eq!(
            SourceFrequencyPlugin.order_content(&reordered).unwrap(),
            result
        );
    }

    #[test]
    fn shared_source_exhaustion_and_continuation_match_a_single_batch() {
        let mut request = shared_request(256);
        // This source has no independent images; consuming the shared image
        // must remove it from scheduling instead of causing an empty turn.
        request.candidates[0]
            .source_instance_ids
            .push("shared-only".into());
        request
            .config
            .insert("weights".into(), json!({"a":4,"b":1,"shared-only":10}));
        let full = SourceFrequencyPlugin.order_content(&request).unwrap();
        assert_eq!(full.ordered_ids.len(), request.candidates.len());
        assert_eq!(
            full.ordered_ids.iter().collect::<HashSet<_>>().len(),
            request.candidates.len()
        );
        let mut appended = Vec::new();
        for size in [1, 3, 7, 2, 5, 256] {
            request.limit = size;
            let batch = SourceFrequencyPlugin.order_content(&request).unwrap();
            let consumed: HashSet<_> = batch.ordered_ids.iter().cloned().collect();
            request
                .candidates
                .retain(|candidate| !consumed.contains(&candidate.id));
            appended.extend(batch.ordered_ids);
            request.state = batch.state;
        }
        assert_eq!(appended, full.ordered_ids);
        assert_eq!(request.state, full.state);
        assert!(request.candidates.is_empty());
        assert_eq!(request.state, json!({"credits": {}}));
    }

    #[test]
    fn legacy_single_membership_matches_the_plural_representation() {
        let legacy = ContentOrderRequest {
            scope: ContentPolicyScope::Gallery,
            candidates: serde_json::from_value(json!([
                {"id":"old-a","source_instance_id":"a"},
                {"id":"old-b","source_instance_id":"b"},
                {"id":"unassigned","source_instance_id":null}
            ]))
            .unwrap(),
            limit: 3,
            config: BTreeMap::new(),
            state: Value::Null,
        };
        let mut plural = legacy.clone();
        plural.candidates[0] = candidate("old-a", None, &["a"]);
        plural.candidates[1] = candidate("old-b", None, &["b"]);
        assert_eq!(
            SourceFrequencyPlugin.order_content(&legacy).unwrap(),
            SourceFrequencyPlugin.order_content(&plural).unwrap()
        );
    }

    #[test]
    fn removing_a_membership_does_not_resurrect_the_legacy_primary() {
        let request = ContentOrderRequest {
            scope: ContentPolicyScope::Gallery,
            candidates: vec![
                candidate("formerly-shared", Some("a"), &["b"]),
                candidate("only-a", None, &["a"]),
                candidate("only-b", None, &["b"]),
            ],
            limit: 3,
            config: BTreeMap::from([("weights".into(), json!({"a":10,"b":1}))]),
            state: Value::Null,
        };
        let result = SourceFrequencyPlugin.order_content(&request).unwrap();
        assert_eq!(result.ordered_ids, ["only-a", "formerly-shared", "only-b"]);

        let mut removed = request;
        removed.candidates.remove(1);
        removed.config.clear();
        removed.state = result.state;
        let next = SourceFrequencyPlugin.order_content(&removed).unwrap();
        assert_eq!(next.ordered_ids, ["formerly-shared", "only-b"]);
        assert!(next.state["credits"].get("a").is_none());
    }
}
