use std::path::Path;

use chrono::{DateTime, Utc};
use rusqlite::{OptionalExtension, params};
use uuid::Uuid;
use wallpaper_core::{Asset, LibraryFolder, SourceContent, SourceInstance};

use super::parse_time;

use super::{Database, StorageError};

/// An image can be supplied by several instances without rewriting its raw provenance.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceMembership {
    pub asset_id: Uuid,
    pub source_instance_id: String,
}

impl Database {
    /// Includes disabled sources' cached images, but excludes deleted sources/assets.
    pub fn source_memberships(&self) -> Result<Vec<SourceMembership>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT DISTINCT sa.asset_id, sa.source_instance_id
             FROM source_assets sa
             JOIN source_instances si ON si.id = sa.source_instance_id
             JOIN assets a ON a.id = sa.asset_id
             WHERE si.deleted_at IS NULL AND a.deleted_at IS NULL
             ORDER BY sa.asset_id, sa.source_instance_id",
        )?;
        let rows = statement.query_map([], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        rows.map(|row| {
            let (asset_id, source_instance_id) = row?;
            Ok(SourceMembership {
                asset_id: Uuid::parse_str(&asset_id)?,
                source_instance_id,
            })
        })
        .collect()
    }

    pub fn asset_by_source(
        &self,
        plugin_id: &str,
        source_item_id: &str,
    ) -> Result<Option<Asset>, StorageError> {
        let json = self
            .connection
            .query_row(
                "SELECT json FROM assets
                 WHERE source_plugin_id = ?1 AND source_item_id = ?2 AND deleted_at IS NULL
                 ORDER BY updated_at DESC LIMIT 1",
                params![plugin_id, source_item_id],
                |row| row.get::<_, String>(0),
            )
            .optional()?;
        json.map(|value| serde_json::from_str(&value).map_err(StorageError::from))
            .transpose()
    }

    pub fn upsert_source_instance(&self, instance: &SourceInstance) -> Result<(), StorageError> {
        self.connection.execute(
            "INSERT INTO source_instances
             (id, plugin_id, name, plugin_version, enabled, use_proxy, config_schema_version,
              config_json, updated_at, deleted_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
             ON CONFLICT(id) DO UPDATE SET
                 plugin_id = excluded.plugin_id, name = excluded.name,
                 plugin_version = excluded.plugin_version, enabled = excluded.enabled,
                 use_proxy = excluded.use_proxy,
                 config_schema_version = excluded.config_schema_version,
                 config_json = excluded.config_json, updated_at = excluded.updated_at,
                 deleted_at = excluded.deleted_at",
            params![
                instance.id,
                instance.plugin_id,
                instance.name,
                instance.plugin_version,
                instance.enabled,
                instance.use_proxy,
                instance.config_schema_version,
                serde_json::to_string(&instance.config)?,
                instance.updated_at.to_rfc3339(),
                instance.deleted_at.map(|value| value.to_rfc3339()),
            ],
        )?;
        Ok(())
    }

    pub fn source_instance(&self, id: &str) -> Result<Option<SourceInstance>, StorageError> {
        let row = self
            .connection
            .query_row(
                "SELECT id, plugin_id, name, plugin_version, enabled, use_proxy,
                        config_schema_version, config_json, updated_at, deleted_at
                 FROM source_instances WHERE id = ?1",
                [id],
                extract_source_instance_row,
            )
            .optional()?;
        row.map(parse_source_instance_row).transpose()
    }

    pub fn source_instances(
        &self,
        plugin_id: Option<&str>,
    ) -> Result<Vec<SourceInstance>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT id, plugin_id, name, plugin_version, enabled, use_proxy,
                    config_schema_version, config_json, updated_at, deleted_at
             FROM source_instances
             WHERE deleted_at IS NULL AND (?1 IS NULL OR plugin_id = ?1)
             ORDER BY plugin_id, updated_at, id",
        )?;
        let rows = statement.query_map([plugin_id], extract_source_instance_row)?;
        rows.map(|row| parse_source_instance_row(row?)).collect()
    }

    pub fn upsert_source_content(&self, content: &SourceContent) -> Result<(), StorageError> {
        self.connection.execute(
            "INSERT INTO source_contents
             (id, source_instance_id, name, enabled, position, config_json, updated_at, deleted_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
             ON CONFLICT(id) DO UPDATE SET
                 source_instance_id = excluded.source_instance_id, name = excluded.name,
                 enabled = excluded.enabled, position = excluded.position,
                 config_json = excluded.config_json, updated_at = excluded.updated_at,
                 deleted_at = excluded.deleted_at",
            params![
                content.id,
                content.source_instance_id,
                content.name,
                content.enabled,
                content.position,
                serde_json::to_string(&content.config)?,
                content.updated_at.to_rfc3339(),
                content.deleted_at.map(|value| value.to_rfc3339()),
            ],
        )?;
        Ok(())
    }

    pub fn source_contents(
        &self,
        source_instance_id: &str,
    ) -> Result<Vec<SourceContent>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT id, source_instance_id, name, enabled, position, config_json,
                    updated_at, deleted_at
             FROM source_contents
             WHERE source_instance_id = ?1 AND deleted_at IS NULL
             ORDER BY position, updated_at, id",
        )?;
        let rows = statement.query_map([source_instance_id], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, String>(2)?,
                row.get::<_, bool>(3)?,
                row.get::<_, i32>(4)?,
                row.get::<_, String>(5)?,
                row.get::<_, String>(6)?,
                row.get::<_, Option<String>>(7)?,
            ))
        })?;
        rows.map(|row| {
            let row = row?;
            Ok(SourceContent {
                id: row.0,
                source_instance_id: row.1,
                name: row.2,
                enabled: row.3,
                position: row.4,
                config: serde_json::from_str(&row.5)?,
                updated_at: parse_time(&row.6)?,
                deleted_at: row.7.map(|value| parse_time(&value)).transpose()?,
            })
        })
        .collect()
    }

    pub fn set_source_credential(
        &self,
        source_instance_id: &str,
        field_key: &str,
        secret_value: &str,
        expires_at: Option<DateTime<Utc>>,
        refresh: Option<&serde_json::Value>,
    ) -> Result<(), StorageError> {
        self.connection.execute(
            "INSERT INTO source_credentials
             (source_instance_id, field_key, secret_value, expires_at, refresh_json, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(source_instance_id, field_key) DO UPDATE SET
                 secret_value = excluded.secret_value, expires_at = excluded.expires_at,
                 refresh_json = excluded.refresh_json, updated_at = excluded.updated_at",
            params![
                source_instance_id,
                field_key,
                secret_value,
                expires_at.map(|value| value.to_rfc3339()),
                refresh.map(serde_json::to_string).transpose()?,
                Utc::now().to_rfc3339(),
            ],
        )?;
        Ok(())
    }

    pub fn source_credential(
        &self,
        source_instance_id: &str,
        field_key: &str,
    ) -> Result<Option<String>, StorageError> {
        self.connection
            .query_row(
                "SELECT secret_value FROM source_credentials
                 WHERE source_instance_id = ?1 AND field_key = ?2",
                params![source_instance_id, field_key],
                |row| row.get(0),
            )
            .optional()
            .map_err(StorageError::from)
    }

    pub fn source_credential_expires_at(
        &self,
        source_instance_id: &str,
        field_key: &str,
    ) -> Result<Option<DateTime<Utc>>, StorageError> {
        self.connection
            .query_row(
                "SELECT expires_at FROM source_credentials
                 WHERE source_instance_id = ?1 AND field_key = ?2",
                params![source_instance_id, field_key],
                |row| row.get::<_, Option<String>>(0),
            )
            .optional()?
            .flatten()
            .map(|value| parse_time(&value))
            .transpose()
    }

    pub fn update_source_credential(
        &self,
        source_instance_id: &str,
        field_key: &str,
        secret_value: &str,
        expires_at: DateTime<Utc>,
    ) -> Result<(), StorageError> {
        let changed = self.connection.execute(
            "UPDATE source_credentials
             SET secret_value = ?3, expires_at = ?4, updated_at = ?5
             WHERE source_instance_id = ?1 AND field_key = ?2",
            params![
                source_instance_id,
                field_key,
                secret_value,
                expires_at.to_rfc3339(),
                Utc::now().to_rfc3339(),
            ],
        )?;
        if changed == 0 {
            return Err(StorageError::Database(rusqlite::Error::QueryReturnedNoRows));
        }
        Ok(())
    }

    pub fn delete_source_credential(
        &self,
        source_instance_id: &str,
        field_key: &str,
    ) -> Result<(), StorageError> {
        self.connection.execute(
            "DELETE FROM source_credentials WHERE source_instance_id = ?1 AND field_key = ?2",
            params![source_instance_id, field_key],
        )?;
        Ok(())
    }

    pub fn delete_all_source_credentials(
        &self,
        source_instance_id: &str,
    ) -> Result<(), StorageError> {
        self.connection.execute(
            "DELETE FROM source_credentials WHERE source_instance_id = ?1",
            [source_instance_id],
        )?;
        Ok(())
    }

    pub fn link_source_asset(
        &self,
        source_instance_id: &str,
        source_item_id: &str,
        asset_id: Uuid,
    ) -> Result<(), StorageError> {
        self.connection.execute(
            "INSERT INTO source_assets (source_instance_id, source_item_id, asset_id)
             VALUES (?1, ?2, ?3)
             ON CONFLICT(source_instance_id, source_item_id) DO UPDATE SET
                 asset_id = excluded.asset_id",
            params![source_instance_id, source_item_id, asset_id.to_string()],
        )?;
        Ok(())
    }

    pub fn asset_by_source_instance(
        &self,
        source_instance_id: &str,
        source_item_id: &str,
    ) -> Result<Option<Asset>, StorageError> {
        let json = self
            .connection
            .query_row(
                "SELECT a.json
                 FROM source_assets sa
                 JOIN assets a ON a.id = sa.asset_id
                 WHERE sa.source_instance_id = ?1 AND sa.source_item_id = ?2",
                params![source_instance_id, source_item_id],
                |row| row.get::<_, String>(0),
            )
            .optional()?;
        json.map(|value| serde_json::from_str(&value).map_err(StorageError::from))
            .transpose()
    }

    pub fn add_local_source_folder(
        &self,
        source_instance_id: &str,
        path: &Path,
    ) -> Result<LibraryFolder, StorageError> {
        let folder = self.add_library_folder(path)?;
        let position: i32 = self.connection.query_row(
            "SELECT COALESCE(MAX(position) + 1, 0) FROM local_source_folders
             WHERE source_instance_id = ?1",
            [source_instance_id],
            |row| row.get(0),
        )?;
        self.connection.execute(
            "INSERT INTO local_source_folders (source_instance_id, folder_id, position)
             VALUES (?1, ?2, ?3)
             ON CONFLICT(source_instance_id, folder_id) DO UPDATE SET position = excluded.position",
            params![source_instance_id, folder.id.to_string(), position],
        )?;
        Ok(folder)
    }

    pub fn remove_local_source_folder(
        &self,
        source_instance_id: &str,
        folder_id: Uuid,
    ) -> Result<(), StorageError> {
        self.connection.execute(
            "DELETE FROM local_source_folders WHERE source_instance_id = ?1 AND folder_id = ?2",
            params![source_instance_id, folder_id.to_string()],
        )?;
        Ok(())
    }

    pub fn local_source_folders(
        &self,
        source_instance_id: &str,
    ) -> Result<Vec<LibraryFolder>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT f.json
             FROM library_folders f
             JOIN local_source_folders sf ON sf.folder_id = f.id
             WHERE sf.source_instance_id = ?1 AND f.deleted_at IS NULL
             ORDER BY sf.position, f.updated_at",
        )?;
        let rows = statement.query_map([source_instance_id], |row| row.get::<_, String>(0))?;
        rows.map(|row| Ok(serde_json::from_str(&row?)?)).collect()
    }
}

type SourceInstanceRow = (
    String,
    String,
    String,
    String,
    bool,
    bool,
    u32,
    String,
    String,
    Option<String>,
);

fn extract_source_instance_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<SourceInstanceRow> {
    Ok((
        row.get(0)?,
        row.get(1)?,
        row.get(2)?,
        row.get(3)?,
        row.get(4)?,
        row.get(5)?,
        row.get(6)?,
        row.get(7)?,
        row.get(8)?,
        row.get(9)?,
    ))
}

fn parse_source_instance_row(row: SourceInstanceRow) -> Result<SourceInstance, StorageError> {
    Ok(SourceInstance {
        id: row.0,
        plugin_id: row.1,
        name: row.2,
        plugin_version: row.3,
        enabled: row.4,
        use_proxy: row.5,
        config_schema_version: row.6,
        config: serde_json::from_str(&row.7)?,
        updated_at: parse_time(&row.8)?,
        deleted_at: row.9.map(|value| parse_time(&value)).transpose()?,
    })
}
