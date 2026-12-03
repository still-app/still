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

#[cfg(test)]
use std::collections::BTreeMap;
use std::ffi::{CStr, CString, c_char};
use std::path::PathBuf;

use chrono::{DateTime, Utc};
use dispatch::{execute, execute_with_lease};
use request::BridgeRequest;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;
#[cfg(test)]
use wallpaper_core::{CandidateSource, Placement, RuleTrigger, automation::AutomationConfig};
use wallpaper_core::{
    HistoryEvent, PortablePaths, RotationRule, automation::validate_rotation_rule,
};
#[cfg(test)]
use wallpaper_storage::{AUTOMATION_SNAPSHOT_KEY, rule_due, rule_due_with_anchor};
use wallpaper_storage::{
    Database, RuleEvent, RulePlanBatch, has_automation as storage_has_automation,
    load_existing_automation as storage_load_existing_automation, plan_rules_in_database,
};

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
    let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    storage_has_automation(database, &paths)
}

fn load_existing_automation(
    database: &Database,
    root: &std::path::Path,
) -> Result<Option<wallpaper_storage::AutomationDocument>, String> {
    let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    storage_load_existing_automation(database, &paths)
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
