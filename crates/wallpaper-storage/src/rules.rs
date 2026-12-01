use chrono::Utc;
use rusqlite::params;
use uuid::Uuid;
use wallpaper_core::RotationRule;

use super::{Database, StorageError};

impl Database {
    pub fn upsert_rule(&self, rule: &RotationRule) -> Result<(), StorageError> {
        let json = serde_json::to_string(rule)?;
        self.connection.execute(
            "INSERT INTO rotation_rules (id, enabled, priority, updated_at, deleted_at, json)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(id) DO UPDATE SET enabled = excluded.enabled, priority = excluded.priority,
                 updated_at = excluded.updated_at, deleted_at = excluded.deleted_at, json = excluded.json",
            params![
                rule.id.to_string(),
                rule.enabled,
                rule.priority,
                rule.updated_at.to_rfc3339(),
                rule.deleted_at.map(|value| value.to_rfc3339()),
                json,
            ],
        )?;
        Ok(())
    }

    pub fn rules(&self) -> Result<Vec<RotationRule>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT json FROM rotation_rules WHERE deleted_at IS NULL ORDER BY priority DESC, updated_at DESC",
        )?;
        let values = statement.query_map([], |row| row.get::<_, String>(0))?;
        values
            .map(|value| Ok(serde_json::from_str(&value?)?))
            .collect()
    }

    pub fn remove_rule(&self, id: Uuid) -> Result<bool, StorageError> {
        let Some(mut rule) = self
            .rules()?
            .into_iter()
            .find(|candidate| candidate.id == id)
        else {
            return Ok(false);
        };
        let now = Utc::now();
        rule.enabled = false;
        rule.updated_at = now;
        rule.deleted_at = Some(now);
        self.upsert_rule(&rule)?;
        Ok(true)
    }
}
