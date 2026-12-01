use rusqlite::{OptionalExtension, params};
use uuid::Uuid;
use wallpaper_core::HistoryEvent;

use super::{Database, StorageError, parse_time};

impl Database {
    pub fn record_history(&self, event: &HistoryEvent) -> Result<(), StorageError> {
        self.connection.execute(
            "INSERT OR IGNORE INTO history_events
             (id, asset_id, display_id, rule_id, applied_at, succeeded, error_code)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![
                event.id.to_string(),
                event.asset_id.to_string(),
                event.display_id,
                event.rule_id.map(|id| id.to_string()),
                event.applied_at.to_rfc3339(),
                event.succeeded,
                event.error_code,
            ],
        )?;
        Ok(())
    }

    pub fn history(&self, limit: usize) -> Result<Vec<HistoryEvent>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT id, asset_id, display_id, rule_id, applied_at, succeeded, error_code
             FROM history_events ORDER BY applied_at DESC LIMIT ?1",
        )?;
        let rows = statement.query_map([limit as i64], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, Option<String>>(2)?,
                row.get::<_, Option<String>>(3)?,
                row.get::<_, String>(4)?,
                row.get::<_, bool>(5)?,
                row.get::<_, Option<String>>(6)?,
            ))
        })?;
        rows.map(|row| {
            let (id, asset_id, display_id, rule_id, applied_at, succeeded, error_code) = row?;
            Ok(HistoryEvent {
                id: Uuid::parse_str(&id)?,
                asset_id: Uuid::parse_str(&asset_id)?,
                display_id,
                rule_id: rule_id.map(|value| Uuid::parse_str(&value)).transpose()?,
                applied_at: parse_time(&applied_at)?,
                succeeded,
                error_code,
            })
        })
        .collect()
    }

    pub fn last_rule_event(&self, rule_id: Uuid) -> Result<Option<HistoryEvent>, StorageError> {
        let row = self
            .connection
            .query_row(
                "SELECT id, asset_id, display_id, rule_id, applied_at, succeeded, error_code
                 FROM history_events WHERE rule_id = ?1 ORDER BY applied_at DESC LIMIT 1",
                [rule_id.to_string()],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, Option<String>>(2)?,
                        row.get::<_, Option<String>>(3)?,
                        row.get::<_, String>(4)?,
                        row.get::<_, bool>(5)?,
                        row.get::<_, Option<String>>(6)?,
                    ))
                },
            )
            .optional()?;
        row.map(
            |(id, asset_id, display_id, stored_rule_id, applied_at, succeeded, error_code)| {
                Ok(HistoryEvent {
                    id: Uuid::parse_str(&id)?,
                    asset_id: Uuid::parse_str(&asset_id)?,
                    display_id,
                    rule_id: stored_rule_id
                        .map(|value| Uuid::parse_str(&value))
                        .transpose()?,
                    applied_at: parse_time(&applied_at)?,
                    succeeded,
                    error_code,
                })
            },
        )
        .transpose()
    }

    pub fn recent_asset_ids(&self, limit: usize) -> Result<Vec<Uuid>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT asset_id FROM history_events WHERE succeeded = 1
             ORDER BY applied_at DESC LIMIT ?1",
        )?;
        let rows = statement.query_map([limit as i64], |row| row.get::<_, String>(0))?;
        rows.map(|row| Ok(Uuid::parse_str(&row?)?)).collect()
    }

    pub fn clear_history(&self) -> Result<usize, StorageError> {
        self.connection
            .execute("DELETE FROM history_events", [])
            .map_err(StorageError::from)
    }
}
