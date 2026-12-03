//! Versioned automation document shared by the basic controls and JSON editor.

use std::collections::{BTreeMap, HashSet};

use chrono::{DateTime, NaiveTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use thiserror::Error;
use uuid::Uuid;

use crate::{CandidateSource, Placement, RotationRule, RuleTrigger, SelectionMode};

pub const AUTOMATION_SCHEMA_VERSION: u32 = 1;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutomationConfig {
    pub schema_version: u32,
    pub enabled: bool,
    pub default_policy_id: Option<Uuid>,
    /// Durable grace period after restoring a manual wallpaper. Explicit manual
    /// steps may still run; automatic lifecycle/timer events wait until here.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resume_after: Option<DateTime<Utc>>,
    pub rules: Vec<AutomationPolicy>,
    /// Preserve plugin and advanced metadata when a basic control is edited.
    #[serde(flatten)]
    pub extensions: BTreeMap<String, Value>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AutomationPolicy {
    #[serde(flatten)]
    pub rule: RotationRule,
    /// Absence preserves the explicit placement of pre-document rules.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub adaptation: Option<PolicyAdaptation>,
    #[serde(flatten)]
    pub extensions: BTreeMap<String, Value>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum PolicyAdaptation {
    DisplayDefault,
    Processor {
        plugin_id: String,
        option_id: String,
    },
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct LegacyRotationPreferences {
    pub enabled: bool,
    pub interval_seconds: u64,
    pub favorites_only: bool,
    pub shuffle: bool,
}

impl Default for LegacyRotationPreferences {
    fn default() -> Self {
        Self {
            enabled: false,
            interval_seconds: 30,
            favorites_only: false,
            shuffle: false,
        }
    }
}

#[derive(Debug, Error, PartialEq, Eq)]
#[error("{path}: {message}")]
pub struct AutomationConfigError {
    pub path: String,
    pub message: String,
}

impl AutomationConfigError {
    fn at(path: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            path: path.into(),
            message: message.into(),
        }
    }
}

impl AutomationConfig {
    pub fn migrate(rules: Vec<RotationRule>, legacy: LegacyRotationPreferences) -> Self {
        let other_policies_enabled = rules.iter().any(|rule| rule.enabled);
        let enabled = legacy.enabled || other_policies_enabled;
        let default_policy_id = Uuid::new_v4();
        let mut policies: Vec<_> = rules
            .into_iter()
            .map(|mut rule| {
                // Preserve the effective timing accepted by the older scheduler.
                for trigger in &mut rule.triggers {
                    match trigger {
                        RuleTrigger::IntervalSeconds(seconds) => *seconds = (*seconds).max(5),
                        RuleTrigger::DailyTime(value) => {
                            if let Ok(time) = NaiveTime::parse_from_str(value, "%H:%M") {
                                *value = time.format("%H:%M").to_string();
                            }
                        }
                        _ => {}
                    }
                }
                AutomationPolicy::from(rule)
            })
            .collect();
        policies.push(AutomationPolicy {
            rule: RotationRule {
                id: default_policy_id,
                name: "Default rotation".into(),
                // With no active advanced policy, the master pause represents
                // the old stopped rotation. Play can then enable this baseline.
                // Existing advanced schedules must never gain extra rotation.
                enabled: legacy.enabled || !other_policies_enabled,
                priority: i32::MIN,
                target_display_ids: vec![],
                triggers: vec![RuleTrigger::IntervalSeconds(legacy.interval_seconds.max(5))],
                sources: vec![if legacy.favorites_only {
                    CandidateSource::Favorites
                } else {
                    CandidateSource::LocalLibrary
                }],
                selection_mode: if legacy.shuffle {
                    SelectionMode::Random
                } else {
                    SelectionMode::Sequential
                },
                avoid_recent_count: usize::from(legacy.shuffle),
                favorite_weight: 1,
                placement: Placement::Fill,
                updated_at: Utc::now(),
                deleted_at: None,
            },
            adaptation: Some(PolicyAdaptation::DisplayDefault),
            extensions: BTreeMap::new(),
        });
        Self {
            schema_version: AUTOMATION_SCHEMA_VERSION,
            enabled,
            default_policy_id: Some(default_policy_id),
            resume_after: None,
            rules: policies,
            extensions: BTreeMap::new(),
        }
    }

    pub fn validate(&self) -> Result<(), AutomationConfigError> {
        if self.schema_version != AUTOMATION_SCHEMA_VERSION {
            return Err(AutomationConfigError::at(
                "schemaVersion",
                "unsupported configuration version",
            ));
        }
        let mut ids = HashSet::new();
        for (index, policy) in self.rules.iter().enumerate() {
            let prefix = format!("rules[{index}]");
            if !ids.insert(policy.rule.id) {
                return Err(AutomationConfigError::at(
                    format!("{prefix}.id"),
                    "duplicate policy ID",
                ));
            }
            validate_rotation_rule(&policy.rule).map_err(|mut error| {
                error.path = format!("{prefix}.{}", error.path);
                error
            })?;
            if let Some(PolicyAdaptation::Processor {
                plugin_id,
                option_id,
            }) = &policy.adaptation
            {
                for (field, value) in [("plugin_id", plugin_id), ("option_id", option_id)] {
                    if value.trim().is_empty() || value.contains('\0') {
                        return Err(AutomationConfigError::at(
                            format!("{prefix}.adaptation.{field}"),
                            "a nonempty capability reference is required",
                        ));
                    }
                }
            }
        }
        if self.default_policy_id.is_some_and(|id| !ids.contains(&id)) {
            return Err(AutomationConfigError::at(
                "defaultPolicyId",
                "referenced policy does not exist",
            ));
        }
        Ok(())
    }
}

impl From<RotationRule> for AutomationPolicy {
    fn from(rule: RotationRule) -> Self {
        Self {
            rule,
            adaptation: None,
            extensions: BTreeMap::new(),
        }
    }
}

pub fn validate_rotation_rule(rule: &RotationRule) -> Result<(), AutomationConfigError> {
    let fail = |path, message| Err(AutomationConfigError::at(path, message));
    if rule.name.trim().is_empty() || rule.name.chars().count() > 120 {
        return fail("name", "use a name containing 1–120 characters");
    }
    if rule.triggers.is_empty() {
        return fail("triggers", "at least one trigger is required");
    }
    if rule.sources.is_empty() {
        return fail("sources", "at least one candidate source is required");
    }
    if !(1..=10).contains(&rule.favorite_weight) {
        return fail(
            "favorite_weight",
            "favorite weight must be between 1 and 10",
        );
    }
    for (index, trigger) in rule.triggers.iter().enumerate() {
        match trigger {
            RuleTrigger::IntervalSeconds(value) if *value < 5 || *value > i64::MAX as u64 => {
                return Err(AutomationConfigError::at(
                    format!("triggers[{index}].value"),
                    "interval must be at least 5 seconds and fit a signed 64-bit duration",
                ));
            }
            RuleTrigger::DailyTime(value)
                if value.len() != 5 || NaiveTime::parse_from_str(value, "%H:%M").is_err() =>
            {
                return Err(AutomationConfigError::at(
                    format!("triggers[{index}].value"),
                    "use a local time in HH:MM format",
                ));
            }
            _ => {}
        }
    }
    for (index, source) in rule.sources.iter().enumerate() {
        if let CandidateSource::Subscription(id) = source
            && (id.trim().is_empty() || id.contains('\0'))
        {
            return Err(AutomationConfigError::at(
                format!("sources[{index}].value"),
                "source instance reference is required",
            ));
        }
    }
    let mut targets = HashSet::new();
    for (index, target) in rule.target_display_ids.iter().enumerate() {
        if target.is_empty() || target.contains('\0') || !targets.insert(target) {
            return Err(AutomationConfigError::at(
                format!("target_display_ids[{index}]"),
                "display IDs must be nonempty and unique",
            ));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn migration_keeps_advanced_rules_running_without_enabling_old_paused_rotation() {
        let legacy = LegacyRotationPreferences {
            enabled: true,
            ..Default::default()
        };
        let advanced = AutomationConfig::migrate(vec![], legacy)
            .rules
            .remove(0)
            .rule;
        let migrated = AutomationConfig::migrate(vec![advanced.clone()], Default::default());
        migrated.validate().unwrap();
        assert!(migrated.enabled);
        assert_eq!(migrated.rules[0].rule, advanced);
        assert!(!migrated.rules[1].rule.enabled);
        assert_eq!(
            migrated.rules[1].adaptation,
            Some(PolicyAdaptation::DisplayDefault)
        );
    }

    #[test]
    fn paused_baseline_can_play_without_enabling_disabled_advanced_policies() {
        let fresh = AutomationConfig::migrate(vec![], Default::default());
        assert!(!fresh.enabled);
        assert!(fresh.rules[0].rule.enabled);
        let mut disabled = fresh.rules[0].rule.clone();
        disabled.enabled = false;
        let migrated = AutomationConfig::migrate(vec![disabled.clone()], Default::default());
        assert!(!migrated.enabled);
        assert_eq!(migrated.rules[0].rule, disabled);
        assert!(migrated.rules[1].rule.enabled);
        disabled.enabled = true;
        let migrated = AutomationConfig::migrate(vec![disabled.clone()], Default::default());
        assert!(migrated.enabled);
        assert!(!migrated.rules[1].rule.enabled);
        let running = AutomationConfig::migrate(
            vec![disabled],
            LegacyRotationPreferences {
                enabled: true,
                ..Default::default()
            },
        );
        assert!(running.enabled);
        assert!(running.rules.iter().all(|policy| policy.rule.enabled));
    }

    #[test]
    fn basic_edits_preserve_unknown_advanced_and_plugin_fields() {
        let initial = AutomationConfig::migrate(vec![], Default::default());
        let mut document = serde_json::to_value(initial).unwrap();
        document["pluginOptions"] = json!({"org.example.policy": {"weight": 4}});
        document["rules"][0]["futureSelection"] = json!({"type": "weighted"});
        let mut config: AutomationConfig = serde_json::from_value(document.clone()).unwrap();
        config.rules[0].rule.name = "Edited".into();
        config.validate().unwrap();
        let saved = serde_json::to_value(config).unwrap();
        assert_eq!(saved["pluginOptions"], document["pluginOptions"]);
        assert_eq!(
            saved["rules"][0]["futureSelection"],
            document["rules"][0]["futureSelection"]
        );
        assert_eq!(saved["rules"][0]["adaptation"]["type"], "display_default");
    }

    #[test]
    fn invalid_document_reports_the_actual_field_and_never_replaces_it_with_defaults() {
        let mut config = AutomationConfig::migrate(vec![], Default::default());
        config.rules[0].rule.triggers = vec![RuleTrigger::DailyTime("25:99".into())];
        assert_eq!(
            config.validate().unwrap_err().path,
            "rules[0].triggers[0].value"
        );
        config.rules[0].rule.triggers = vec![RuleTrigger::IntervalSeconds(30)];
        config.default_policy_id = Some(Uuid::new_v4());
        assert_eq!(config.validate().unwrap_err().path, "defaultPolicyId");
        config.default_policy_id = Some(config.rules[0].rule.id);
        config.rules.push(config.rules[0].clone());
        assert_eq!(config.validate().unwrap_err().path, "rules[1].id");
    }

    #[test]
    fn legacy_timing_is_normalized_to_its_previous_effective_behavior() {
        let mut old = AutomationConfig::migrate(vec![], Default::default())
            .rules
            .remove(0)
            .rule;
        old.triggers = vec![
            RuleTrigger::IntervalSeconds(2),
            RuleTrigger::DailyTime("7:05".into()),
        ];
        let config = AutomationConfig::migrate(vec![old.clone()], Default::default());
        config.validate().unwrap();
        assert_eq!(config.rules[0].rule.id, old.id);
        assert_eq!(config.rules[0].rule.updated_at, old.updated_at);
        assert_eq!(
            config.rules[0].rule.triggers,
            vec![
                RuleTrigger::IntervalSeconds(5),
                RuleTrigger::DailyTime("07:05".into())
            ]
        );
    }
}
