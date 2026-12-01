//! The host's existing wallpaper actor owns native calls. These commands only
//! persist intent, acknowledgement, reconciliation evidence and history.

use std::path::PathBuf;

use chrono::{DateTime, Utc};
use serde::Deserialize;
use serde_json::Value;
use uuid::Uuid;
use wallpaper_storage::{
    WallpaperFailureResult, WallpaperNativeResult, WallpaperObservation, WallpaperResolution,
    WallpaperTransactionIntent,
};

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Command {
    Prepare {
        intent: WallpaperTransactionIntent,
    },
    MarkNativeApplied {
        operation_id: Uuid,
        result: WallpaperNativeResult,
    },
    Commit {
        operation_id: Uuid,
    },
    RecordFailure {
        operation_id: Uuid,
        failure: WallpaperFailureResult,
    },
    AbortPrepared {
        operation_id: Uuid,
        reason: Option<String>,
    },
    Reconcile {
        operation_id: Uuid,
        driver_identity: String,
        observation: WallpaperObservation,
    },
    Resolve {
        operation_id: Uuid,
        resolution: WallpaperResolution,
        applied_at: Option<DateTime<Utc>>,
    },
    ListPending {},
    History {
        #[serde(default = "default_history_limit")]
        limit: usize,
    },
    ClearHistory {},
    Get {
        operation_id: Uuid,
    },
}

fn default_history_limit() -> usize {
    100
}

pub(super) fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    let database = super::open_database(root)?;
    let record = match command {
        Command::Prepare { intent } => database.prepare_wallpaper_transaction(intent),
        Command::MarkNativeApplied {
            operation_id,
            result,
        } => database.mark_wallpaper_native_applied(operation_id, result),
        Command::Commit { operation_id } => database.commit_wallpaper_transaction(operation_id),
        Command::RecordFailure {
            operation_id,
            failure,
        } => database.record_wallpaper_transaction_failure(operation_id, failure),
        Command::AbortPrepared {
            operation_id,
            reason,
        } => database.abort_prepared_wallpaper_transaction(operation_id, reason),
        Command::Reconcile {
            operation_id,
            driver_identity,
            observation,
        } => database.reconcile_wallpaper_transaction(operation_id, &driver_identity, observation),
        Command::Resolve {
            operation_id,
            resolution,
            applied_at,
        } => database.resolve_wallpaper_transaction(operation_id, resolution, applied_at),
        Command::ListPending {} => {
            return serde_json::to_value(
                database
                    .pending_wallpaper_transactions()
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string());
        }
        Command::History { limit } => {
            return Ok(
                serde_json::json!({"history": database.wallpaper_transaction_history(limit)
                .map_err(|error| error.to_string())?}),
            );
        }
        Command::ClearHistory {} => {
            database
                .clear_wallpaper_transaction_history()
                .map_err(|error| error.to_string())?;
            return Ok(Value::Null);
        }
        Command::Get { operation_id } => {
            return serde_json::to_value(
                database
                    .wallpaper_transaction(operation_id)
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string());
        }
    }
    .map_err(|error| error.to_string())?;
    serde_json::to_value(record).map_err(|error| error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn wire_rejects_unknown_or_incomplete_commands() {
        assert!(
            serde_json::from_value::<Command>(
                json!({"command":"mark_native_applied","operation_id":Uuid::new_v4()})
            )
            .is_err()
        );
        assert!(
            serde_json::from_value::<Command>(json!({"command":"list_pending","unexpected":true}))
                .is_err()
        );
        assert!(
            serde_json::from_value::<Command>(json!({"command":"clear_history","unexpected":true}))
                .is_err()
        );
        assert!(matches!(
            serde_json::from_value::<Command>(json!({"command":"history"})).unwrap(),
            Command::History { limit: 100 }
        ));
        assert!(
            serde_json::from_value::<Command>(
                json!({"command":"prepare","intent":{"operation_id":"invalid"}})
            )
            .is_err()
        );
    }

    #[test]
    fn bridge_journal_roundtrip_and_missing_operation_are_explicit() {
        let root = tempfile::tempdir().unwrap();
        let image = root.path().join("prepared.png");
        std::fs::write(&image, b"fixture").unwrap();
        let id = Uuid::new_v4();
        let intent: WallpaperTransactionIntent = serde_json::from_value(json!({
            "operation_id":id,"kind":"test","driver_identity":"package:configuration",
            "targets":[{"image_path":image,"placement":"fill"}]
        }))
        .unwrap();
        let prepared = execute(root.path().into(), Command::Prepare { intent }).unwrap();
        assert_eq!(prepared["state"], "prepared");
        let pending = execute(root.path().into(), Command::ListPending {}).unwrap();
        assert_eq!(pending.as_array().unwrap().len(), 1);
        assert!(execute(root.path().into(), Command::Commit { operation_id: id }).is_err());
        let result = WallpaperNativeResult {
            applied_at: Utc::now(),
            after_state: None,
        };
        execute(
            root.path().into(),
            Command::MarkNativeApplied {
                operation_id: id,
                result,
            },
        )
        .unwrap();
        let committed = execute(root.path().into(), Command::Commit { operation_id: id }).unwrap();
        assert_eq!(committed["state"], "committed");
        assert_eq!(committed["history_event_ids"], json!([]));
        assert_eq!(
            execute(root.path().into(), Command::Get { operation_id: id }).unwrap(),
            committed
        );
        assert_eq!(
            execute(root.path().into(), Command::ListPending {}).unwrap(),
            json!([])
        );
        assert_eq!(
            execute(
                root.path().into(),
                Command::Get {
                    operation_id: Uuid::new_v4()
                }
            )
            .unwrap(),
            Value::Null
        );
    }
}
