//! Durable intent surrounds native work; SQLite cannot commit the OS change.
//! Reconciliation records evidence and never executes or restores wallpaper.

use std::{collections::BTreeMap, path::Path};

use chrono::{DateTime, Utc};
use rusqlite::{OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;
use wallpaper_core::HistoryEvent;

use super::{Database, StorageError, parse_time};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WallpaperOperationKind {
    Desktop,
    LockScreen,
    UndoDesktop,
    UndoLockScreen,
    Test,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WallpaperTransactionTarget {
    #[serde(default)]
    pub display_id: Option<String>,
    pub image_path: String,
    pub placement: String,
    #[serde(default)]
    pub asset_id: Option<Uuid>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WallpaperTransactionIntent {
    pub operation_id: Uuid,
    pub kind: WallpaperOperationKind,
    #[serde(default)]
    pub asset_id: Option<Uuid>,
    #[serde(default)]
    pub rule_id: Option<Uuid>,
    /// Includes the authorized package and configuration revision, not just ID.
    pub driver_identity: String,
    pub targets: Vec<WallpaperTransactionTarget>,
    #[serde(default)]
    pub before_state: Option<Value>,
    #[serde(default)]
    pub expected_state: Option<Value>,
    #[serde(default)]
    pub metadata: Option<Value>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WallpaperNativeResult {
    pub applied_at: DateTime<Utc>,
    #[serde(default)]
    pub after_state: Option<Value>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WallpaperCompensation {
    VerifiedUnchanged,
    VerifiedRestored,
    Unverified,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WallpaperFailureResult {
    pub failed_at: DateTime<Utc>,
    pub error_code: String,
    pub compensation: WallpaperCompensation,
    #[serde(default)]
    pub diagnostic: Option<Value>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WallpaperTransactionState {
    Prepared,
    NativeApplied,
    Committed,
    InDoubt,
    Abandoned,
    Failed,
}

impl WallpaperTransactionState {
    fn as_str(self) -> &'static str {
        match self {
            Self::Prepared => "prepared",
            Self::NativeApplied => "native_applied",
            Self::Committed => "committed",
            Self::InDoubt => "in_doubt",
            Self::Abandoned => "abandoned",
            Self::Failed => "failed",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WallpaperTransactionRecord {
    pub intent: WallpaperTransactionIntent,
    pub state: WallpaperTransactionState,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub result: Option<WallpaperNativeResult>,
    pub failure: Option<WallpaperFailureResult>,
    pub history_event_ids: Vec<Uuid>,
    pub reason: Option<String>,
    pub recovered: bool,
}

/// Read-only projection of the one history ledger, enriched by its operation.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WallpaperTransactionHistoryEntry {
    pub id: Uuid,
    pub operation_id: Uuid,
    pub kind: WallpaperOperationKind,
    pub asset_id: Uuid,
    pub display_id: Option<String>,
    pub rule_id: Option<Uuid>,
    pub applied_at: DateTime<Utc>,
    pub succeeded: bool,
    pub error_code: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WallpaperObservationKind {
    Exact,
    ImageOnly,
    Unavailable,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WallpaperObservation {
    pub kind: WallpaperObservationKind,
    #[serde(default)]
    pub state: Option<Value>,
    #[serde(default)]
    pub images: BTreeMap<String, String>,
    pub observed_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WallpaperResolution {
    ConfirmedApplied,
    Abandoned,
}

fn invalid(message: impl Into<String>) -> StorageError {
    StorageError::WallpaperTransaction(message.into())
}

fn bounded_json(value: &Value, limit: usize) -> Result<(), StorageError> {
    if serde_json::to_vec(value)?.len() > limit {
        return Err(invalid("snapshot or metadata exceeds its size limit"));
    }
    let mut pending = vec![(value, 0)];
    while let Some((value, depth)) = pending.pop() {
        if depth > 32 {
            return Err(invalid("snapshot or metadata exceeds nesting limit"));
        }
        match value {
            Value::Object(items) => pending.extend(items.values().map(|item| (item, depth + 1))),
            Value::Array(items) => pending.extend(items.iter().map(|item| (item, depth + 1))),
            _ => {}
        }
    }
    Ok(())
}

fn canonical(value: &Value) -> Value {
    match value {
        Value::Object(items) => Value::Object(
            items
                .iter()
                .map(|(key, value)| (key.clone(), canonical(value)))
                .collect(),
        ),
        Value::Array(items) => {
            let mut items: Vec<_> = items.iter().map(canonical).collect();
            if items
                .iter()
                .all(|item| item.get("id").is_some_and(Value::is_string))
            {
                items.sort_by(|left, right| left["id"].as_str().cmp(&right["id"].as_str()));
            }
            Value::Array(items)
        }
        value => value.clone(),
    }
}

fn history_targets(
    intent: &WallpaperTransactionIntent,
) -> impl Iterator<Item = (&WallpaperTransactionTarget, Uuid)> {
    intent.targets.iter().filter_map(|target| {
        target
            .asset_id
            .or(intent.asset_id)
            .map(|asset_id| (target, asset_id))
    })
}

fn history_id(operation_id: Uuid, target: &WallpaperTransactionTarget) -> Uuid {
    let mut key = vec![u8::from(target.display_id.is_some())];
    if let Some(display_id) = &target.display_id {
        key.extend_from_slice(display_id.as_bytes());
    }
    Uuid::new_v5(&operation_id, &key)
}

impl WallpaperTransactionIntent {
    fn validate(&self) -> Result<(), StorageError> {
        if self.operation_id.is_nil()
            || self.driver_identity.is_empty()
            || self.driver_identity.len() > 4096
            || self.driver_identity.contains('\0')
        {
            return Err(invalid(
                "operation ID and driver/configuration identity are required",
            ));
        }
        if self.targets.is_empty() || self.targets.len() > 64 {
            return Err(invalid("an operation needs between 1 and 64 targets"));
        }
        let mut ids = std::collections::BTreeSet::new();
        for target in &self.targets {
            if !ids.insert(&target.display_id)
                || target
                    .display_id
                    .as_ref()
                    .is_some_and(|id| id.is_empty() || id.len() > 4096 || id.contains('\0'))
            {
                return Err(invalid("target display IDs must be unique and nonempty"));
            }
            if target.image_path.len() > 32768
                || target.image_path.contains('\0')
                || !Path::new(&target.image_path).is_absolute()
                || !Path::new(&target.image_path).is_file()
            {
                return Err(invalid(
                    "final target images must be existing absolute files",
                ));
            }
            if !["fill", "fit", "stretch", "center", "tile"].contains(&target.placement.as_str()) {
                return Err(invalid("unknown target placement"));
            }
            if self.rule_id.is_some() && target.asset_id.or(self.asset_id).is_none() {
                return Err(invalid(
                    "rule targets need assets for atomic scheduling history",
                ));
            }
        }
        if ids.contains(&None) && self.targets.len() != 1 {
            return Err(invalid(
                "a global target cannot be mixed with individual displays",
            ));
        }
        for state in [&self.before_state, &self.expected_state]
            .into_iter()
            .flatten()
        {
            if !state.is_object() {
                return Err(invalid("native state must be an object"));
            }
            bounded_json(state, 128 * 1024)?;
        }
        if let Some(metadata) = &self.metadata {
            bounded_json(metadata, 16 * 1024)?;
        }
        if serde_json::to_vec(self)?.len() > 512 * 1024 {
            return Err(invalid("operation intent exceeds 512 KiB"));
        }
        Ok(())
    }
}

impl Database {
    /// FULL affects this connection, not the application's other connections.
    /// A successful journal write is synced by SQLite before native execution.
    fn journal_write<T>(
        &self,
        action: impl FnOnce(&Self) -> Result<T, StorageError>,
    ) -> Result<T, StorageError> {
        self.connection.pragma_update(None, "synchronous", "FULL")?;
        self.with_transaction(action)
    }

    pub fn prepare_wallpaper_transaction(
        &self,
        intent: WallpaperTransactionIntent,
    ) -> Result<WallpaperTransactionRecord, StorageError> {
        intent.validate()?;
        self.journal_write(|database| {
            if let Some(existing) = database.wallpaper_transaction(intent.operation_id)? {
                if existing.intent != intent { return Err(invalid("operation ID already belongs to a different intent")); }
                return Ok(existing);
            }
            for (_, id) in history_targets(&intent) {
                if database.asset(id)?.is_none() {
                    return Err(invalid("a target asset does not exist in this library"));
                }
            }
            let now = Utc::now();
            let record = WallpaperTransactionRecord {
                history_event_ids: history_targets(&intent).map(|(target, _)| history_id(intent.operation_id, target)).collect(),
                intent, state: WallpaperTransactionState::Prepared, created_at: now,
                updated_at: now, result: None, failure: None, reason: None, recovered: false,
            };
            database.connection.execute(
                "INSERT INTO wallpaper_transactions (operation_id,state,intent_json,history_ids_json,created_at,updated_at)
                 VALUES (?1,'prepared',?2,?3,?4,?4)",
                params![record.intent.operation_id.to_string(), serde_json::to_string(&record.intent)?,
                    serde_json::to_string(&record.history_event_ids)?, now.to_rfc3339()],
            )?;
            for event_id in &record.history_event_ids {
                database.connection.execute(
                    "INSERT INTO wallpaper_history_operations (event_id,operation_id) VALUES (?1,?2)",
                    params![event_id.to_string(),record.intent.operation_id.to_string()],
                )?;
            }
            Ok(record)
        })
    }

    pub fn wallpaper_transaction(
        &self,
        operation_id: Uuid,
    ) -> Result<Option<WallpaperTransactionRecord>, StorageError> {
        let row = self.connection.query_row(
            "SELECT state,intent_json,native_result_json,history_ids_json,reason,recovered,created_at,updated_at,failure_result_json
             FROM wallpaper_transactions WHERE operation_id=?1", [operation_id.to_string()], |row| {
                Ok((row.get::<_,String>(0)?,row.get::<_,String>(1)?,row.get::<_,Option<String>>(2)?,
                    row.get::<_,String>(3)?,row.get::<_,Option<String>>(4)?,row.get::<_,bool>(5)?,
                    row.get::<_,String>(6)?,row.get::<_,String>(7)?,row.get::<_,Option<String>>(8)?))
            }).optional()?;
        row.map(
            |(state, intent, result, ids, reason, recovered, created, updated, failure)| {
                Ok(WallpaperTransactionRecord {
                    intent: serde_json::from_str(&intent)?,
                    state: serde_json::from_value(Value::String(state))?,
                    result: result.map(|json| serde_json::from_str(&json)).transpose()?,
                    failure: failure
                        .map(|json| serde_json::from_str(&json))
                        .transpose()?,
                    history_event_ids: serde_json::from_str(&ids)?,
                    reason,
                    recovered,
                    created_at: parse_time(&created)?,
                    updated_at: parse_time(&updated)?,
                })
            },
        )
        .transpose()
    }

    pub fn pending_wallpaper_transactions(
        &self,
    ) -> Result<Vec<WallpaperTransactionRecord>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT operation_id FROM wallpaper_transactions WHERE state IN ('prepared','native_applied','in_doubt') ORDER BY created_at,operation_id")?;
        let ids = statement
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<Result<Vec<_>, _>>()?;
        ids.into_iter()
            .map(|id| self.require_wallpaper_transaction(Uuid::parse_str(&id)?))
            .collect()
    }

    pub fn wallpaper_transaction_history(
        &self,
        limit: usize,
    ) -> Result<Vec<WallpaperTransactionHistoryEntry>, StorageError> {
        if !(1..=100).contains(&limit) {
            return Err(invalid("history limit must be between 1 and 100"));
        }
        let mut statement = self.connection.prepare(
            "SELECT h.id,m.operation_id,json_extract(j.intent_json,'$.kind'),
                    h.asset_id,h.display_id,h.rule_id,h.applied_at,h.succeeded,h.error_code
             FROM history_events AS h
             INNER JOIN wallpaper_history_operations AS m ON m.event_id=h.id
             INNER JOIN wallpaper_transactions AS j ON j.operation_id=m.operation_id
             ORDER BY h.applied_at DESC,h.id DESC LIMIT ?1",
        )?;
        let rows = statement.query_map([limit as i64], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, String>(2)?,
                row.get::<_, String>(3)?,
                row.get::<_, Option<String>>(4)?,
                row.get::<_, Option<String>>(5)?,
                row.get::<_, String>(6)?,
                row.get::<_, bool>(7)?,
                row.get::<_, Option<String>>(8)?,
            ))
        })?;
        rows.map(|row| {
            let (
                id,
                operation_id,
                kind,
                asset_id,
                display_id,
                rule_id,
                applied_at,
                succeeded,
                error_code,
            ) = row?;
            Ok(WallpaperTransactionHistoryEntry {
                id: Uuid::parse_str(&id)?,
                operation_id: Uuid::parse_str(&operation_id)?,
                kind: serde_json::from_value(Value::String(kind))?,
                asset_id: Uuid::parse_str(&asset_id)?,
                display_id,
                rule_id: rule_id.map(|id| Uuid::parse_str(&id)).transpose()?,
                applied_at: parse_time(&applied_at)?,
                succeeded,
                error_code,
            })
        })
        .collect()
    }

    pub fn clear_wallpaper_transaction_history(&self) -> Result<(), StorageError> {
        self.journal_write(Self::clear_history).map(|_| ())
    }

    fn require_wallpaper_transaction(
        &self,
        operation_id: Uuid,
    ) -> Result<WallpaperTransactionRecord, StorageError> {
        self.wallpaper_transaction(operation_id)?
            .ok_or_else(|| invalid("operation was not prepared"))
    }

    fn update_wallpaper_transaction(
        &self,
        record: &WallpaperTransactionRecord,
    ) -> Result<(), StorageError> {
        self.connection.execute(
            "UPDATE wallpaper_transactions SET state=?2,native_result_json=?3,reason=?4,recovered=?5,updated_at=?6,failure_result_json=?7 WHERE operation_id=?1",
            params![record.intent.operation_id.to_string(),record.state.as_str(),
                record.result.as_ref().map(serde_json::to_string).transpose()?,record.reason,record.recovered,record.updated_at.to_rfc3339(),
                record.failure.as_ref().map(serde_json::to_string).transpose()?],
        )?;
        Ok(())
    }

    pub fn mark_wallpaper_native_applied(
        &self,
        operation_id: Uuid,
        result: WallpaperNativeResult,
    ) -> Result<WallpaperTransactionRecord, StorageError> {
        if let Some(state) = &result.after_state {
            if !state.is_object() {
                return Err(invalid("native result state must be an object"));
            }
            bounded_json(state, 128 * 1024)?;
        }
        self.journal_write(|database| {
            let mut record = database.require_wallpaper_transaction(operation_id)?;
            match record.state {
                WallpaperTransactionState::NativeApplied | WallpaperTransactionState::Committed => {
                    if record.result.as_ref() != Some(&result) {
                        return Err(invalid(
                            "native acknowledgement conflicts with its durable result",
                        ));
                    }
                    return Ok(record);
                }
                WallpaperTransactionState::Prepared => {}
                _ => {
                    return Err(invalid(
                        "an uncertain or abandoned operation requires explicit resolution",
                    ));
                }
            }
            record.state = WallpaperTransactionState::NativeApplied;
            record.result = Some(result);
            record.updated_at = Utc::now();
            database.update_wallpaper_transaction(&record)?;
            Ok(record)
        })
    }

    pub fn commit_wallpaper_transaction(
        &self,
        operation_id: Uuid,
    ) -> Result<WallpaperTransactionRecord, StorageError> {
        self.journal_write(|database| {
            let mut record = database.require_wallpaper_transaction(operation_id)?;
            if record.state == WallpaperTransactionState::Committed {
                return Ok(record);
            }
            if record.state != WallpaperTransactionState::NativeApplied {
                return Err(invalid("only a durable native acknowledgement can be committed"));
            }
            let result = record.result.as_ref()
                .ok_or_else(|| invalid("native acknowledgement is missing"))?;
            for (target, asset_id) in history_targets(&record.intent) {
                let event = HistoryEvent {
                    id: history_id(operation_id, target),
                    asset_id,
                    display_id: target.display_id.clone(),
                    rule_id: record.intent.rule_id,
                    applied_at: result.applied_at,
                    succeeded: true,
                    error_code: None,
                };
                // Explicit user confirmation may resolve an uncertain failure.
                // Reuse its own event ID; never overwrite an unrelated row.
                let exists = database.connection.query_row(
                    "SELECT EXISTS(SELECT 1 FROM history_events WHERE id=?1)",
                    [event.id.to_string()], |row| row.get::<_, bool>(0),
                )?;
                if let (true, Some(failure)) = (exists, &record.failure) {
                    let changed = database.connection.execute(
                        "UPDATE history_events SET succeeded=1,error_code=NULL,applied_at=?7
                         WHERE id=?1 AND asset_id=?2 AND display_id IS ?3 AND rule_id IS ?4
                         AND applied_at=?5 AND succeeded=0 AND error_code=?6",
                        params![event.id.to_string(), event.asset_id.to_string(), event.display_id,
                            event.rule_id.map(|id| id.to_string()), failure.failed_at.to_rfc3339(),
                            failure.error_code, event.applied_at.to_rfc3339()],
                    )?;
                    if changed != 1 { return Err(invalid("failure history conflicts with its prepared operation")); }
                    continue;
                }
                // Never silently accept a conflicting existing history row.
                database.connection.execute(
                    "INSERT INTO history_events (id,asset_id,display_id,rule_id,applied_at,succeeded,error_code)
                     VALUES (?1,?2,?3,?4,?5,1,NULL)",
                    params![
                        event.id.to_string(), event.asset_id.to_string(), event.display_id,
                        event.rule_id.map(|id| id.to_string()), event.applied_at.to_rfc3339()
                    ],
                )?;
            }
            record.state = WallpaperTransactionState::Committed;
            record.updated_at = Utc::now();
            database.update_wallpaper_transaction(&record)?;
            Ok(record)
        })
    }

    pub fn reconcile_wallpaper_transaction(
        &self,
        operation_id: Uuid,
        driver_identity: &str,
        observation: WallpaperObservation,
    ) -> Result<WallpaperTransactionRecord, StorageError> {
        if let Some(state) = &observation.state {
            bounded_json(state, 128 * 1024)?;
        }
        if observation.images.len() > 64
            || observation.images.iter().any(|(id, path)| {
                id.is_empty()
                    || id.len() > 4096
                    || path.len() > 32768
                    || id.contains('\0')
                    || path.contains('\0')
            })
        {
            return Err(invalid("invalid current-image observation"));
        }
        self.journal_write(|database| {
            let mut record = database.require_wallpaper_transaction(operation_id)?;
            if matches!(
                record.state,
                WallpaperTransactionState::Committed
                    | WallpaperTransactionState::Abandoned
                    | WallpaperTransactionState::Failed
                    | WallpaperTransactionState::InDoubt
            ) {
                return Ok(record);
            }
            let invalid_binding = driver_identity != record.intent.driver_identity;
            let missing_image = record
                .intent
                .targets
                .iter()
                .any(|target| !Path::new(&target.image_path).is_file());
            if !invalid_binding
                && !missing_image
                && record.state == WallpaperTransactionState::NativeApplied
            {
                return Ok(record);
            }
            let reason = if invalid_binding {
                Some("driver_or_configuration_changed")
            } else if missing_image {
                Some("prepared_image_unavailable")
            } else if observation.kind != WallpaperObservationKind::Exact {
                Some("native_outcome_not_exactly_observable")
            } else {
                match (
                    &record.intent.before_state,
                    &record.intent.expected_state,
                    &observation.state,
                ) {
                    (Some(before), Some(expected), Some(observed))
                        if canonical(before) != canonical(expected)
                            && canonical(expected) == canonical(observed) =>
                    {
                        let matches = record.intent.targets.iter().all(|target| {
                            if let Some(id) = &target.display_id {
                                observation
                                    .images
                                    .get(id)
                                    .or_else(|| observation.images.get("all"))
                                    == Some(&target.image_path)
                            } else {
                                !observation.images.is_empty()
                                    && observation
                                        .images
                                        .values()
                                        .all(|path| path == &target.image_path)
                            }
                        });
                        if matches {
                            None
                        } else {
                            Some("only_partial_target_match")
                        }
                    }
                    (Some(before), Some(expected), _)
                        if canonical(before) == canonical(expected) =>
                    {
                        Some("target_was_already_present_before_execution")
                    }
                    _ => Some("exact_expected_state_not_proven"),
                }
            };
            record.updated_at = Utc::now();
            if let Some(reason) = reason {
                record.state = WallpaperTransactionState::InDoubt;
                record.reason = Some(reason.into());
            } else {
                record.state = WallpaperTransactionState::NativeApplied;
                record.result = Some(WallpaperNativeResult {
                    applied_at: observation.observed_at,
                    after_state: observation.state,
                });
                record.reason = Some("recovered_from_exact_observation".into());
                record.recovered = true;
            }
            database.update_wallpaper_transaction(&record)?;
            Ok(record)
        })
    }

    pub fn resolve_wallpaper_transaction(
        &self,
        operation_id: Uuid,
        resolution: WallpaperResolution,
        applied_at: Option<DateTime<Utc>>,
    ) -> Result<WallpaperTransactionRecord, StorageError> {
        self.journal_write(|database| {
            let mut record = database.require_wallpaper_transaction(operation_id)?;
            if record.state == WallpaperTransactionState::Abandoned
                && resolution == WallpaperResolution::Abandoned
            {
                return Ok(record);
            }
            if record.state != WallpaperTransactionState::InDoubt {
                return Err(invalid("only an uncertain operation can be resolved"));
            }
            record.updated_at = Utc::now();
            match resolution {
                WallpaperResolution::ConfirmedApplied => {
                    let applied_at = applied_at
                        .ok_or_else(|| invalid("user confirmation needs an applied time"))?;
                    record.state = WallpaperTransactionState::NativeApplied;
                    record.result = Some(WallpaperNativeResult {
                        applied_at,
                        after_state: None,
                    });
                    record.reason = Some("confirmed_applied_by_user".into());
                    record.recovered = true;
                }
                WallpaperResolution::Abandoned => {
                    record.state = WallpaperTransactionState::Abandoned;
                    record.reason = Some("abandoned_by_user".into());
                }
            }
            database.update_wallpaper_transaction(&record)?;
            Ok(record)
        })
    }

    pub fn abort_prepared_wallpaper_transaction(
        &self,
        operation_id: Uuid,
        reason: Option<String>,
    ) -> Result<WallpaperTransactionRecord, StorageError> {
        self.journal_write(|database| {
            let mut record = database.require_wallpaper_transaction(operation_id)?;
            if record.state == WallpaperTransactionState::Abandoned
                && record
                    .reason
                    .as_deref()
                    .is_some_and(|reason| reason.starts_with("aborted_before_native"))
            {
                return Ok(record);
            }
            if record.state != WallpaperTransactionState::Prepared {
                return Err(invalid(
                    "only an unstarted prepared operation can be aborted",
                ));
            }
            record.state = WallpaperTransactionState::Abandoned;
            record.updated_at = Utc::now();
            record.reason = Some(format!(
                "aborted_before_native{}",
                reason
                    .map(|reason| format!(": {}", reason.chars().take(1000).collect::<String>()))
                    .unwrap_or_default()
            ));
            database.update_wallpaper_transaction(&record)?;
            Ok(record)
        })
    }

    pub fn record_wallpaper_transaction_failure(
        &self,
        operation_id: Uuid,
        failure: WallpaperFailureResult,
    ) -> Result<WallpaperTransactionRecord, StorageError> {
        if failure.error_code.is_empty() || failure.error_code.chars().count() > 1000 {
            return Err(invalid(
                "failure error code must contain 1 to 1000 characters",
            ));
        }
        if let Some(diagnostic) = &failure.diagnostic {
            bounded_json(diagnostic, 32 * 1024)?;
        }
        self.journal_write(|database| {
            let mut record = database.require_wallpaper_transaction(operation_id)?;
            if let Some(existing) = &record.failure {
                if existing != &failure { return Err(invalid("failure conflicts with its durable result")); }
                return Ok(record);
            }
            if !matches!(record.state, WallpaperTransactionState::Prepared | WallpaperTransactionState::InDoubt) {
                return Err(invalid("a native success acknowledgement cannot be replaced by a failure"));
            }
            for (target,asset_id) in history_targets(&record.intent) {
                database.connection.execute(
                    "INSERT INTO history_events (id,asset_id,display_id,rule_id,applied_at,succeeded,error_code)
                     VALUES (?1,?2,?3,?4,?5,0,?6)",
                    params![history_id(operation_id,target).to_string(),asset_id.to_string(),target.display_id,
                        record.intent.rule_id.map(|id|id.to_string()),failure.failed_at.to_rfc3339(),failure.error_code],
                )?;
            }
            record.state = if failure.compensation == WallpaperCompensation::Unverified {
                WallpaperTransactionState::InDoubt
            } else { WallpaperTransactionState::Failed };
            record.updated_at = Utc::now();
            record.reason = Some(if record.state == WallpaperTransactionState::InDoubt {
                "native_failure_with_unverified_compensation"
            } else { "native_failure_with_verified_compensation" }.into());
            record.failure = Some(failure);
            database.update_wallpaper_transaction(&record)?;
            Ok(record)
        })
    }
}

#[cfg(test)]
mod tests;
