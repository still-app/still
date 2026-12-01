use chrono::Utc;
use rusqlite::{OptionalExtension, params};
use wallpaper_core::PluginInstallation;

use super::parse_time;

use super::{Database, StorageError};

impl Database {
    pub fn upsert_plugin_installation(
        &self,
        installation: &PluginInstallation,
    ) -> Result<(), StorageError> {
        let config_json = serde_json::to_string(&installation.config)?;
        self.connection.execute(
            "INSERT INTO plugin_installations
             (plugin_id, version, enabled, config_schema_version, config_json, updated_at, deleted_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(plugin_id) DO UPDATE SET version = excluded.version,
                 enabled = excluded.enabled,
                 config_schema_version = excluded.config_schema_version,
                 config_json = excluded.config_json, updated_at = excluded.updated_at,
                 deleted_at = excluded.deleted_at",
            params![
                installation.plugin_id,
                installation.version,
                installation.enabled,
                installation.config_schema_version,
                config_json,
                installation.updated_at.to_rfc3339(),
                installation.deleted_at.map(|value| value.to_rfc3339()),
            ],
        )?;
        Ok(())
    }

    pub fn plugin_installation(
        &self,
        plugin_id: &str,
    ) -> Result<Option<PluginInstallation>, StorageError> {
        let row = self
            .connection
            .query_row(
                "SELECT plugin_id, version, enabled, config_schema_version, config_json,
                        updated_at, deleted_at
                 FROM plugin_installations WHERE plugin_id = ?1",
                [plugin_id],
                read_plugin_installation_row,
            )
            .optional()?;
        row.map(parse_plugin_installation_row).transpose()
    }

    pub fn plugin_installations(&self) -> Result<Vec<PluginInstallation>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT plugin_id, version, enabled, config_schema_version, config_json,
                    updated_at, deleted_at
             FROM plugin_installations
             WHERE deleted_at IS NULL
             ORDER BY plugin_id",
        )?;
        let rows = statement.query_map([], read_plugin_installation_row)?;
        rows.map(|row| parse_plugin_installation_row(row?))
            .collect()
    }

    pub fn set_plugin_credential(
        &self,
        plugin_id: &str,
        field_key: &str,
        secret_value: &str,
    ) -> Result<(), StorageError> {
        self.connection.execute(
            "INSERT INTO plugin_credentials (plugin_id, field_key, secret_value, updated_at)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(plugin_id, field_key) DO UPDATE SET
                 secret_value = excluded.secret_value,
                 updated_at = excluded.updated_at",
            params![plugin_id, field_key, secret_value, Utc::now().to_rfc3339()],
        )?;
        Ok(())
    }

    pub fn plugin_credential(
        &self,
        plugin_id: &str,
        field_key: &str,
    ) -> Result<Option<String>, StorageError> {
        self.connection
            .query_row(
                "SELECT secret_value FROM plugin_credentials
                 WHERE plugin_id = ?1 AND field_key = ?2",
                params![plugin_id, field_key],
                |row| row.get(0),
            )
            .optional()
            .map_err(StorageError::from)
    }

    pub fn delete_plugin_credential(
        &self,
        plugin_id: &str,
        field_key: &str,
    ) -> Result<(), StorageError> {
        self.connection.execute(
            "DELETE FROM plugin_credentials WHERE plugin_id = ?1 AND field_key = ?2",
            params![plugin_id, field_key],
        )?;
        Ok(())
    }

    pub fn delete_all_plugin_credentials(&self, plugin_id: &str) -> Result<(), StorageError> {
        self.connection.execute(
            "DELETE FROM plugin_credentials WHERE plugin_id = ?1",
            [plugin_id],
        )?;
        Ok(())
    }

    pub fn plugin_credential_keys(&self, plugin_id: &str) -> Result<Vec<String>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT field_key FROM plugin_credentials
             WHERE plugin_id = ?1 ORDER BY field_key",
        )?;
        let values = statement.query_map([plugin_id], |row| row.get::<_, String>(0))?;
        values
            .collect::<Result<Vec<_>, _>>()
            .map_err(StorageError::from)
    }
}

type RawPluginInstallationRow = (String, String, bool, u32, String, String, Option<String>);

fn read_plugin_installation_row(
    row: &rusqlite::Row<'_>,
) -> rusqlite::Result<RawPluginInstallationRow> {
    Ok((
        row.get(0)?,
        row.get(1)?,
        row.get(2)?,
        row.get(3)?,
        row.get(4)?,
        row.get(5)?,
        row.get(6)?,
    ))
}

fn parse_plugin_installation_row(
    (
        plugin_id,
        version,
        enabled,
        config_schema_version,
        config_json,
        updated_at,
        deleted_at,
    ): RawPluginInstallationRow,
) -> Result<PluginInstallation, StorageError> {
    Ok(PluginInstallation {
        plugin_id,
        version,
        enabled,
        config_schema_version,
        config: serde_json::from_str(&config_json)?,
        updated_at: parse_time(&updated_at)?,
        deleted_at: deleted_at.map(|value| parse_time(&value)).transpose()?,
    })
}
