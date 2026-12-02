mod backups;
mod content_policy;
mod dispatch;
mod enhancement;
mod file_hashes;
mod http_client;
mod image_processing;
mod leases;
mod library_metadata;
mod local_tls_identity;
mod plugin_ui;
mod request;
mod sources;
mod story_translation;
mod thumbnails;
mod wallpaper_transactions;
mod widgets;

use std::collections::{BTreeMap, HashSet};
use std::ffi::{CStr, CString, c_char};
use std::path::PathBuf;

use chrono::{DateTime, Datelike, FixedOffset, NaiveTime, Timelike, Utc};
use dispatch::{execute, execute_with_lease};
use request::BridgeRequest;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;
use wallpaper_core::{
    CandidateSource, HistoryEvent, Placement, PortablePaths, RotationRule, RuleTrigger,
    automation::{AutomationConfig, PolicyAdaptation, validate_rotation_rule},
    rules::{choose_candidate, resolve_rule},
};
use wallpaper_storage::{AUTOMATION_SNAPSHOT_KEY, Database};

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct CoreSnapshot {
    assets: Vec<wallpaper_core::Asset>,
    hidden_asset_ids: Vec<Uuid>,
    favorites: Vec<wallpaper_core::Favorite>,
    source_memberships: Vec<wallpaper_storage::SourceMembership>,
    history: Vec<wallpaper_core::HistoryEvent>,
    rules: Vec<RotationRule>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ScanResult {
    discovered: usize,
    asset_ids: Vec<Uuid>,
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum RuleEvent {
    Timer,
    Startup,
    Wake,
    DisplayConnected,
    Manual,
}

#[derive(Debug, Deserialize)]
struct WallpaperResult {
    #[serde(default)]
    rule_id: Option<Uuid>,
    asset_id: Uuid,
    display_id: Option<String>,
    applied_at: String,
    succeeded: bool,
    error_code: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct RulePlanBatch {
    actions: Vec<RuleAction>,
    next_check_seconds: u64,
    decisions: Vec<RuleDecision>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct RuleDecision {
    rule_id: Uuid,
    name: String,
    reason: &'static str,
    display_ids: Vec<String>,
    candidate_count: usize,
    selected_asset_id: Option<Uuid>,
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
struct RuleAction {
    rule_id: Uuid,
    rule_name: String,
    asset_id: Uuid,
    title: String,
    image_path: String,
    source_page_url: Option<String>,
    display_ids: Vec<String>,
    placement: Placement,
    #[serde(skip_serializing_if = "Option::is_none")]
    adaptation: Option<PolicyAdaptation>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct BridgeEnvelope {
    ok: bool,
    value: Option<Value>,
    error: Option<String>,
}

fn default_history_limit() -> usize {
    500
}

fn open_database(root: PathBuf) -> Result<Database, String> {
    if !root.is_absolute() {
        return Err("Portable root must be an absolute path".into());
    }
    let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    paths.ensure_layout().map_err(|error| error.to_string())?;
    let database = Database::open(&paths.database).map_err(|error| error.to_string())?;
    database
        .bind_portable_root(&paths.root)
        .map_err(|error| error.to_string())?;
    Ok(database)
}

fn record_wallpaper_result(root: PathBuf, result: WallpaperResult) -> Result<Uuid, String> {
    let applied_at = DateTime::parse_from_rfc3339(&result.applied_at)
        .map_err(|error| format!("Invalid wallpaper result time: {error}"))?
        .with_timezone(&Utc);
    let id = Uuid::new_v4();
    open_database(root)?
        .record_history(&HistoryEvent {
            id,
            asset_id: result.asset_id,
            display_id: result.display_id,
            rule_id: result.rule_id,
            applied_at,
            succeeded: result.succeeded,
            error_code: result
                .error_code
                .map(|value| value.chars().take(1000).collect()),
        })
        .map_err(|error| error.to_string())?;
    Ok(id)
}

fn has_automation(database: &Database, root: &std::path::Path) -> Result<bool, String> {
    let present = match std::fs::symlink_metadata(root.join("automation.json")) {
        Ok(_) => true,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => false,
        Err(error) => return Err(error.to_string()),
    };
    Ok(present
        || database
            .setting(AUTOMATION_SNAPSHOT_KEY)
            .map_err(|error| error.to_string())?
            .is_some())
}

fn load_existing_automation(
    database: &Database,
    root: &std::path::Path,
) -> Result<Option<wallpaper_storage::AutomationDocument>, String> {
    if !has_automation(database, root)? {
        return Ok(None);
    }
    database
        .load_automation(
            &PortablePaths::open_root(root)
                .map_err(|error| error.to_string())?
                .automation,
            Default::default(),
        )
        .map(Some)
        .map_err(|error| error.to_string())
}

fn plan_rules(
    root: PathBuf,
    event: RuleEvent,
    now: &str,
    display_ids: &[String],
    force_rule_id: Option<Uuid>,
) -> Result<RulePlanBatch, String> {
    let database = open_database(root.clone())?;
    let automation = load_existing_automation(&database, &root)?;
    plan_rules_in_database(
        &database,
        automation.as_ref().map(|document| &document.config),
        event,
        now,
        display_ids,
        force_rule_id,
    )
}

fn plan_rules_in_database(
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
    // Source membership is many-to-many and may deliberately leave an asset's
    // provenance unchanged (notably local folders). Use the same live relation
    // as the library snapshot, including disabled sources' cached images.
    let mut subscription_assets: BTreeMap<String, HashSet<Uuid>> = BTreeMap::new();
    for membership in database
        .source_memberships()
        .map_err(|error| error.to_string())?
    {
        subscription_assets
            .entry(membership.source_instance_id)
            .or_default()
            .insert(membership.asset_id);
    }
    let recent = database
        .recent_asset_ids(1000)
        .map_err(|error| error.to_string())?;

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
        let candidates: Vec<_> = assets
            .iter()
            .filter(|asset| {
                asset.local_path.as_ref().is_some_and(|path| path.is_file())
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
        decision.candidate_count = candidates.len();
        let seed = u64::from_le_bytes(
            rule.id.as_bytes()[..8]
                .try_into()
                .expect("UUID prefix has eight bytes"),
        ) ^ utc_now.timestamp_nanos_opt().unwrap_or_default() as u64;
        let Some(asset) = choose_candidate(rule, &candidates, &recent, seed) else {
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

fn rule_due(
    rule: &RotationRule,
    event: RuleEvent,
    now: DateTime<FixedOffset>,
    last_event: Option<&HistoryEvent>,
) -> (bool, u64) {
    rule_due_with_anchor(rule, event, now, last_event, None)
}

fn rule_due_with_anchor(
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

fn validate_rule(rule: &RotationRule) -> Result<(), String> {
    validate_rotation_rule(rule).map_err(|error| error.to_string())
}

fn validate_setting_key(key: &str) -> Result<(), String> {
    if key.is_empty()
        || key.len() > 160
        || !key
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
    {
        return Err("Invalid setting key".into());
    }
    Ok(())
}

fn response_json(input: &str) -> String {
    let response = (|| {
        let mut value: Value = serde_json::from_str(input)
            .map_err(|error| format!("Invalid bridge request: {error}"))?;
        let token = match value.get("lease_token") {
            Some(Value::String(value)) => Some(value.clone()),
            Some(Value::Null) | None => None,
            _ => return Err("Invalid bridge request: lease_token must be a string".into()),
        };
        // The session capability belongs to the envelope. Do not pass it into
        // strict flattened command schemas; release consumes it as its payload.
        if value.get("operation").and_then(Value::as_str) != Some("release_root_lease")
            && let Some(object) = value.as_object_mut()
        {
            object.remove("lease_token");
        }
        let request: BridgeRequest = serde_json::from_value(value)
            .map_err(|error| format!("Invalid bridge request: {error}"))?;
        if let Some(token) = token {
            execute_with_lease(request, Some(&token))
        } else {
            execute(request)
        }
    })();
    let envelope = match response {
        Ok(value) => BridgeEnvelope {
            ok: true,
            value: Some(value),
            error: None,
        },
        Err(error) => BridgeEnvelope {
            ok: false,
            value: None,
            error: Some(error),
        },
    };
    serde_json::to_string(&envelope).unwrap_or_else(|_| {
        r#"{"ok":false,"value":null,"error":"Bridge serialization failed"}"#.into()
    })
}

/// Executes one bounded core operation. The returned UTF-8 string belongs to
/// the bridge and must be released with [`still_core_string_free`].
///
/// # Safety
///
/// `request` must be null or point to a readable, NUL-terminated string that
/// remains valid for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn still_core_request(request: *const c_char) -> *mut c_char {
    let response = std::panic::catch_unwind(|| {
        if request.is_null() {
            return r#"{"ok":false,"value":null,"error":"Request pointer is null"}"#.into();
        }
        // SAFETY: The caller contract requires a non-null, NUL-terminated
        // UTF-8 request. Invalid UTF-8 is returned as a normal bridge error.
        let input = unsafe { CStr::from_ptr(request) };
        match input.to_str() {
            Ok(value) => response_json(value),
            Err(_) => r#"{"ok":false,"value":null,"error":"Request is not UTF-8"}"#.into(),
        }
    })
    .unwrap_or_else(|_| r#"{"ok":false,"value":null,"error":"Rust core panicked"}"#.into());
    CString::new(response)
        .expect("bridge response cannot contain NUL")
        .into_raw()
}

/// Releases a response allocated by [`still_core_request`].
///
/// # Safety
///
/// `value` must be null or an unmodified pointer returned by
/// [`still_core_request`] that has not already been freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn still_core_string_free(value: *mut c_char) {
    if value.is_null() {
        return;
    }
    // SAFETY: The pointer must come from CString::into_raw in
    // still_core_request and may be released exactly once.
    drop(unsafe { CString::from_raw(value) });
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod policy_membership_tests;
