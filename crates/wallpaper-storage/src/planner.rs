use std::collections::{BTreeMap, HashSet};
use std::path::Path;

use chrono::{DateTime, Datelike, FixedOffset, NaiveTime, Timelike, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;
use wallpaper_core::{
    CandidateSource, HistoryEvent, Placement, PortablePaths, RotationRule, RuleTrigger,
    automation::{AutomationConfig, PolicyAdaptation},
    rules::{GallerySequence, choose_candidate_with_sequence, resolve_rule},
};

use crate::{AUTOMATION_SNAPSHOT_KEY, AutomationDocument, Database};

const GALLERY_ORDER_SETTING_KEY: &str = "automation.gallery_order";
const GALLERY_CURSOR_SETTING_KEY: &str = "automation.gallery_cursor";

fn load_gallery_order(database: &Database) -> Vec<Uuid> {
    database
        .setting(GALLERY_ORDER_SETTING_KEY)
        .ok()
        .flatten()
        .and_then(|raw| serde_json::from_str::<Vec<String>>(&raw).ok())
        .map(|items| {
            items
                .into_iter()
                .filter_map(|item| Uuid::parse_str(item.trim()).ok())
                .collect()
        })
        .unwrap_or_default()
}

fn load_gallery_cursor(database: &Database) -> Option<usize> {
    database
        .setting(GALLERY_CURSOR_SETTING_KEY)
        .ok()
        .flatten()
        .and_then(|raw| raw.trim().parse::<usize>().ok())
}

#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum RuleEvent {
    Timer,
    Startup,
    Wake,
    DisplayConnected,
    Manual,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RulePlanBatch {
    pub actions: Vec<RuleAction>,
    pub next_check_seconds: u64,
    pub decisions: Vec<RuleDecision>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RuleDecision {
    pub rule_id: Uuid,
    pub name: String,
    pub reason: &'static str,
    pub display_ids: Vec<String>,
    pub candidate_count: usize,
    pub selected_asset_id: Option<Uuid>,
}

impl RuleDecision {
    fn new(rule: &RotationRule, reason: &'static str) -> Self {
        Self {
            rule_id: rule.id,
            name: rule.name.clone(),
            reason,
            display_ids: vec![],
            candidate_count: 0,
            selected_asset_id: None,
        }
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RuleAction {
    pub rule_id: Uuid,
    pub rule_name: String,
    pub asset_id: Uuid,
    pub title: String,
    pub image_path: String,
    pub source_page_url: Option<String>,
    pub display_ids: Vec<String>,
    pub placement: Placement,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sequence_slot: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub adaptation: Option<PolicyAdaptation>,
}

fn file_exists(path: &Path) -> Result<bool, String> {
    match std::fs::symlink_metadata(path) {
        Ok(_) => Ok(true),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error.to_string()),
    }
}

struct DesktopFilter {
    landscape_only: bool,
    min_width: u32,
    min_height: u32,
}

impl DesktopFilter {
    fn load(database: &Database) -> Self {
        let landscape_only = database
            .setting("desktop.filter.landscape_only")
            .ok()
            .flatten()
            .is_some_and(|value| value.trim().eq_ignore_ascii_case("true"));
        let min_width = database
            .setting("desktop.filter.min_width")
            .ok()
            .flatten()
            .and_then(|value| value.trim().parse::<u32>().ok())
            .unwrap_or(0);
        let min_height = database
            .setting("desktop.filter.min_height")
            .ok()
            .flatten()
            .and_then(|value| value.trim().parse::<u32>().ok())
            .unwrap_or(0);
        Self {
            landscape_only,
            min_width,
            min_height,
        }
    }

    fn is_active(&self) -> bool {
        self.landscape_only || self.min_width > 0 || self.min_height > 0
    }

    fn matches(&self, asset: &wallpaper_core::Asset) -> bool {
        if asset.width == 0 || asset.height == 0 {
            return true;
        }
        if self.landscape_only && asset.width <= asset.height {
            return false;
        }
        if self.min_width > 0 && asset.width < self.min_width {
            return false;
        }
        if self.min_height > 0 && asset.height < self.min_height {
            return false;
        }
        true
    }
}

pub fn has_automation(database: &Database, paths: &PortablePaths) -> Result<bool, String> {
    let legacy_path = paths.root.join("automation.json");
    let present = file_exists(&paths.automation)?
        || (legacy_path != paths.automation && file_exists(&legacy_path)?);
    Ok(present
        || database
            .setting(AUTOMATION_SNAPSHOT_KEY)
            .map_err(|error| error.to_string())?
            .is_some())
}

pub fn load_existing_automation(
    database: &Database,
    paths: &PortablePaths,
) -> Result<Option<AutomationDocument>, String> {
    if !has_automation(database, paths)? {
        return Ok(None);
    }
    let legacy_path = paths.root.join("automation.json");
    if !file_exists(&paths.automation)?
        && legacy_path != paths.automation
        && file_exists(&legacy_path)?
    {
        let legacy_doc = database
            .load_automation(&legacy_path, Default::default())
            .map_err(|error| error.to_string())?;
        return database
            .save_automation(&paths.automation, legacy_doc.config, None)
            .map(Some)
            .map_err(|error| error.to_string());
    }
    database
        .load_automation(&paths.automation, Default::default())
        .map(Some)
        .map_err(|error| error.to_string())
}

pub fn plan_rules_in_database(
    database: &Database,
    automation: Option<&AutomationConfig>,
    event: RuleEvent,
    now: &str,
    display_ids: &[String],
    force_rule_id: Option<Uuid>,
) -> Result<RulePlanBatch, String> {
    if matches!(event, RuleEvent::Manual) != force_rule_id.is_some() {
        return Err(
            "Manual planning requires a policy ID; automatic events cannot force a policy".into(),
        );
    }
    let local_now = DateTime::parse_from_rfc3339(now)
        .map_err(|error| format!("Invalid scheduler time: {error}"))?;
    let utc_now = local_now.with_timezone(&Utc);
    let rules = match automation {
        Some(config) => config
            .rules
            .iter()
            .filter(|policy| policy.rule.deleted_at.is_none())
            .map(|policy| policy.rule.clone())
            .collect::<Vec<_>>(),
        None => database.rules().map_err(|error| error.to_string())?,
    };
    if automation
        .as_ref()
        .is_some_and(|document| !document.enabled)
        && force_rule_id.is_none()
    {
        return Ok(RulePlanBatch {
            actions: vec![],
            next_check_seconds: 24 * 60 * 60,
            decisions: rules
                .iter()
                .map(|rule| RuleDecision::new(rule, "automation_paused"))
                .collect(),
        });
    }
    if force_rule_id.is_none()
        && let Some(resume_after) = automation.and_then(|config| config.resume_after)
        && resume_after > utc_now
    {
        let remaining = resume_after - utc_now;
        let whole_seconds = remaining.num_seconds();
        let seconds =
            whole_seconds + i64::from(remaining > chrono::TimeDelta::seconds(whole_seconds));
        return Ok(RulePlanBatch {
            actions: vec![],
            next_check_seconds: seconds.max(1) as u64,
            decisions: rules
                .iter()
                .map(|rule| RuleDecision::new(rule, "resume_deferred"))
                .collect(),
        });
    }
    let mut due_rules = Vec::new();
    let mut decisions = Vec::new();
    let mut next_check_seconds = 24 * 60 * 60;
    if force_rule_id.is_some_and(|id| !rules.iter().any(|rule| rule.id == id)) {
        return Err("The requested policy does not exist".into());
    }
    for mut rule in rules.into_iter() {
        if force_rule_id.is_some_and(|id| rule.id != id) {
            continue;
        }
        if !rule.enabled && force_rule_id.is_none() {
            decisions.push(RuleDecision::new(&rule, "policy_disabled"));
            continue;
        }
        if force_rule_id.is_some() {
            rule.enabled = true;
        }
        let last_event = database
            .last_rule_event(rule.id)
            .map_err(|error| error.to_string())?;
        let is_default = automation
            .as_ref()
            .is_some_and(|document| document.default_policy_id == Some(rule.id));
        let (mut due, next) = if is_default {
            rule_due_with_anchor(
                &rule,
                event,
                local_now,
                last_event.as_ref(),
                Some(rule.updated_at),
            )
        } else {
            rule_due(&rule, event, local_now, last_event.as_ref())
        };
        if force_rule_id.is_some() {
            due = true;
        }
        next_check_seconds = next_check_seconds.min(next);
        decisions.push(RuleDecision::new(
            &rule,
            if due { "pending" } else { "not_due" },
        ));
        if due {
            due_rules.push(rule);
        }
    }

    if due_rules.is_empty() {
        return Ok(RulePlanBatch {
            actions: vec![],
            next_check_seconds: next_check_seconds.clamp(1, 24 * 60 * 60),
            decisions,
        });
    }

    let assets = database
        .list_visible_assets()
        .map_err(|error| error.to_string())?;
    let favorites: HashSet<_> = database
        .favorites()
        .map_err(|error| error.to_string())?
        .into_iter()
        .filter(|favorite| favorite.deleted_at.is_none())
        .map(|favorite| favorite.asset_id)
        .collect();
    let needs_subscriptions = due_rules.iter().any(|rule| {
        rule.sources
            .iter()
            .any(|source| matches!(source, CandidateSource::Subscription(_)))
    });
    // Source membership is many-to-many and may deliberately leave an asset's
    // provenance unchanged (notably local folders). Use the same live relation
    // as the library snapshot, including disabled sources' cached images.
    let mut subscription_assets: BTreeMap<String, HashSet<Uuid>> = BTreeMap::new();
    if needs_subscriptions {
        for membership in database
            .source_memberships()
            .map_err(|error| error.to_string())?
        {
            subscription_assets
                .entry(membership.source_instance_id)
                .or_default()
                .insert(membership.asset_id);
        }
    }
    let recent = database
        .recent_asset_ids(assets.len().max(1000))
        .map_err(|error| error.to_string())?;
    let gallery_order = load_gallery_order(database);
    let gallery_cursor = load_gallery_cursor(database);
    let desktop_filter = DesktopFilter::load(database);

    let target_ids = if display_ids.is_empty() {
        vec![String::new()]
    } else {
        display_ids.to_vec()
    };
    let mut targets_by_rule: BTreeMap<Uuid, Vec<String>> = BTreeMap::new();
    let default_policy_id = automation
        .as_ref()
        .and_then(|document| document.default_policy_id);
    let explicit_rules: Vec<_> = due_rules
        .iter()
        .filter(|rule| Some(rule.id) != default_policy_id)
        .cloned()
        .collect();
    for display_id in &target_ids {
        if let Some(rule) = resolve_rule(&explicit_rules, display_id)
            .or_else(|| resolve_rule(&due_rules, display_id))
        {
            let targets = targets_by_rule.entry(rule.id).or_default();
            if !display_id.is_empty() {
                targets.push(display_id.clone());
            }
        }
    }

    let mut actions = Vec::new();
    for rule in &due_rules {
        let decision = decisions
            .iter_mut()
            .find(|decision| decision.rule_id == rule.id)
            .expect("a due rule has a planning decision");
        let Some(targets) = targets_by_rule.remove(&rule.id) else {
            decision.reason = if target_ids.iter().any(|id| {
                rule.target_display_ids.is_empty() || rule.target_display_ids.contains(id)
            }) {
                "overridden"
            } else {
                "display_not_available"
            };
            continue;
        };
        decision.display_ids = targets.clone();
        let mut candidates: Vec<_> = assets
            .iter()
            .filter(|asset| {
                asset.local_path.is_some()
                    && rule.sources.iter().any(|source| match source {
                        CandidateSource::LocalLibrary => true,
                        CandidateSource::Favorites => favorites.contains(&asset.id),
                        CandidateSource::Subscription(instance_id) => subscription_assets
                            .get(instance_id)
                            .is_some_and(|ids| ids.contains(&asset.id)),
                    })
            })
            .cloned()
            .collect();
        if desktop_filter.is_active() {
            candidates.retain(|asset| {
                favorites.contains(&asset.id)
                    || asset.kind == wallpaper_core::AssetKind::Local
                    || desktop_filter.matches(asset)
            });
        }
        decision.candidate_count = candidates.len();
        let seed = u64::from_le_bytes(
            rule.id.as_bytes()[..8]
                .try_into()
                .expect("UUID prefix has eight bytes"),
        ) ^ utc_now.timestamp_nanos_opt().unwrap_or_default() as u64;
        let Some((asset, sequence_slot)) = choose_candidate_with_sequence(
            rule,
            &candidates,
            &recent,
            &favorites,
            GallerySequence {
                order: &gallery_order,
                cursor: gallery_cursor,
            },
            seed,
            |asset| asset.local_path.as_ref().is_some_and(|path| path.is_file()),
        ) else {
            decision.reason = "no_candidate";
            continue;
        };
        let Some(path) = asset.local_path.as_ref() else {
            decision.reason = "no_candidate";
            continue;
        };
        decision.reason = "selected";
        decision.selected_asset_id = Some(asset.id);
        actions.push(RuleAction {
            rule_id: rule.id,
            rule_name: rule.name.clone(),
            asset_id: asset.id,
            title: asset.title.clone().unwrap_or_else(|| "Untitled".into()),
            image_path: path.to_string_lossy().into_owned(),
            source_page_url: asset.source_page_url.clone(),
            display_ids: targets,
            placement: rule.placement,
            sequence_slot,
            adaptation: automation
                .as_ref()
                .and_then(|document| {
                    document
                        .rules
                        .iter()
                        .find(|policy| policy.rule.id == rule.id)
                })
                .and_then(|policy| policy.adaptation.clone()),
        });
    }

    Ok(RulePlanBatch {
        actions,
        next_check_seconds: next_check_seconds.clamp(1, 24 * 60 * 60),
        decisions,
    })
}

pub fn rule_due(
    rule: &RotationRule,
    event: RuleEvent,
    now: DateTime<FixedOffset>,
    last_event: Option<&HistoryEvent>,
) -> (bool, u64) {
    rule_due_with_anchor(rule, event, now, last_event, None)
}

pub fn rule_due_with_anchor(
    rule: &RotationRule,
    event: RuleEvent,
    now: DateTime<FixedOffset>,
    last_event: Option<&HistoryEvent>,
    activation_anchor: Option<DateTime<Utc>>,
) -> (bool, u64) {
    let mut due = false;
    let mut next = 24 * 60 * 60;
    for trigger in &rule.triggers {
        match (event, trigger) {
            (RuleEvent::Startup, RuleTrigger::OnStartup)
            | (RuleEvent::Wake, RuleTrigger::OnWake)
            | (RuleEvent::DisplayConnected, RuleTrigger::OnDisplayConnected) => due = true,
            (RuleEvent::Timer, RuleTrigger::IntervalSeconds(seconds)) => {
                let seconds = (*seconds).max(5);
                let elapsed = last_event
                    .map(|event| event.applied_at)
                    .or(activation_anchor)
                    .map(|at| (now.with_timezone(&Utc) - at).num_seconds())
                    .unwrap_or(i64::MAX);
                if elapsed >= seconds as i64 {
                    due = true;
                    next = next.min(seconds);
                } else {
                    next = next
                        .min((i128::from(seconds) - i128::from(elapsed)).clamp(1, 86400) as u64);
                }
            }
            (RuleEvent::Timer, RuleTrigger::DailyTime(value)) => {
                let Ok(time) = NaiveTime::parse_from_str(value, "%H:%M") else {
                    continue;
                };
                let seconds_now = now.time().num_seconds_from_midnight();
                let seconds_target = time.num_seconds_from_midnight();
                let already_ran_today = last_event.is_some_and(|event| {
                    let local = event.applied_at.with_timezone(now.offset());
                    (local.year(), local.month(), local.day())
                        == (now.year(), now.month(), now.day())
                });
                if seconds_now >= seconds_target && !already_ran_today {
                    due = true;
                }
                let wait = if seconds_now < seconds_target {
                    seconds_target - seconds_now
                } else {
                    24 * 60 * 60 - seconds_now + seconds_target
                };
                next = next.min(u64::from(wait.max(1)));
            }
            _ => {}
        }
    }
    (due, next)
}
