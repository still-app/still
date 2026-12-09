use std::path::Path;

use chrono::Utc;
use rusqlite::{OptionalExtension, params};
use serde_json::Value;
use uuid::Uuid;
use wallpaper_core::{Asset, Favorite, LibraryFolder, library::PALETTE_METADATA_KEY};

use super::{Database, StorageError, parse_time};

const PALETTE_UNAVAILABLE_METADATA_KEY: &str = "palette_unavailable";

const MISSING_PALETTE_WHERE: &str = "deleted_at IS NULL \
     AND local_path IS NOT NULL \
     AND (json_type(json, '$.metadata.palette') IS NOT 'array' \
          OR json_array_length(json, '$.metadata.palette') = 0) \
     AND COALESCE(json_extract(json, '$.metadata.palette_unavailable'), 0) != 1";

const THUMBNAIL_UNAVAILABLE_METADATA_KEY: &str = "thumbnail_unavailable";

const MISSING_THUMBNAIL_WHERE: &str = "deleted_at IS NULL \
     AND local_path IS NOT NULL \
     AND COALESCE(json_extract(json, '$.metadata.thumbnail_unavailable'), 0) != 1 \
     AND (json_extract(json, '$.metadata.thumbnail_path') IS NULL \
          OR TRIM(CAST(json_extract(json, '$.metadata.thumbnail_path') AS TEXT)) = '')";

impl Database {
    pub fn upsert_asset(&self, asset: &Asset) -> Result<(), StorageError> {
        let mut stored_asset = asset.clone();
        if let Some(existing) = self.asset(asset.id)? {
            stored_asset.created_at = existing.created_at;
            if stored_asset.hidden_at.is_none() {
                stored_asset.hidden_at = existing.hidden_at;
            }
        }
        wallpaper_core::metadata_cleanup::sanitize_asset_metadata(&mut stored_asset);
        let json = serde_json::to_string(&stored_asset)?;
        self.connection.execute(
            "INSERT INTO assets (id, content_hash, local_path, source_plugin_id, source_item_id, updated_at, deleted_at, hidden_at, json)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
             ON CONFLICT(id) DO UPDATE SET
                 content_hash = excluded.content_hash,
                 local_path = excluded.local_path,
                 source_plugin_id = excluded.source_plugin_id,
                 source_item_id = excluded.source_item_id,
                 updated_at = excluded.updated_at,
                 deleted_at = excluded.deleted_at,
                 hidden_at = excluded.hidden_at,
                 json = excluded.json",
            params![
                stored_asset.id.to_string(),
                stored_asset.content_hash,
                stored_asset
                    .local_path
                    .as_ref()
                    .map(|path| path.to_string_lossy()),
                stored_asset.source_plugin_id,
                stored_asset.source_item_id,
                stored_asset.updated_at.to_rfc3339(),
                stored_asset.deleted_at.map(|value| value.to_rfc3339()),
                stored_asset.hidden_at.map(|value| value.to_rfc3339()),
                json,
            ],
        )?;
        if stored_asset.deleted_at.is_none()
            && let Some(path) = &stored_asset.local_path
        {
            // Replacing a file in place creates a new content identity. Retire
            // the old row so rules cannot select stale dimensions/hash data.
            let now = stored_asset.updated_at.to_rfc3339();
            self.connection.execute(
                "UPDATE assets SET deleted_at = ?1, updated_at = ?1,
                 json = json_set(json, '$.deleted_at', ?1, '$.updated_at', ?1)
                 WHERE local_path = ?2 AND id != ?3 AND deleted_at IS NULL",
                params![now, path.to_string_lossy(), stored_asset.id.to_string()],
            )?;
        }
        Ok(())
    }

    pub fn list_assets(&self) -> Result<Vec<Asset>, StorageError> {
        let mut statement = self
            .connection
            .prepare("SELECT json FROM assets WHERE deleted_at IS NULL ORDER BY updated_at DESC")?;
        let values = statement.query_map([], |row| row.get::<_, String>(0))?;
        values
            .map(|value| Ok(serde_json::from_str(&value?)?))
            .collect()
    }

    pub fn list_visible_assets(&self) -> Result<Vec<Asset>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT json FROM assets
             WHERE deleted_at IS NULL AND hidden_at IS NULL
             ORDER BY updated_at DESC",
        )?;
        let values = statement.query_map([], |row| row.get::<_, String>(0))?;
        values
            .map(|value| Ok(serde_json::from_str(&value?)?))
            .collect()
    }

    pub fn hidden_asset_ids(&self) -> Result<Vec<Uuid>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT id FROM assets
             WHERE deleted_at IS NULL AND hidden_at IS NOT NULL
             ORDER BY hidden_at DESC, id ASC",
        )?;
        let rows = statement.query_map([], |row| row.get::<_, String>(0))?;
        rows.map(|row| Ok(Uuid::parse_str(&row?)?)).collect()
    }

    pub fn set_asset_hidden(&self, id: Uuid, hidden: bool) -> Result<bool, StorageError> {
        let now = Utc::now().to_rfc3339();
        let changed = if hidden {
            self.connection.execute(
                "UPDATE assets
                 SET hidden_at = COALESCE(hidden_at, ?1),
                     updated_at = ?1,
                     json = json_set(json, '$.hidden_at', COALESCE(hidden_at, ?1), '$.updated_at', ?1)
                 WHERE id = ?2 AND deleted_at IS NULL",
                params![now, id.to_string()],
            )?
        } else {
            self.connection.execute(
                "UPDATE assets
                 SET hidden_at = NULL,
                     updated_at = ?1,
                     json = json_set(json, '$.hidden_at', NULL, '$.updated_at', ?1)
                 WHERE id = ?2 AND deleted_at IS NULL",
                params![now, id.to_string()],
            )?
        };
        Ok(changed > 0)
    }

    pub fn clear_hidden_assets(&self) -> Result<usize, StorageError> {
        let now = Utc::now().to_rfc3339();
        let changed = self.connection.execute(
            "UPDATE assets
             SET hidden_at = NULL,
                 updated_at = ?1,
                 json = json_set(json, '$.hidden_at', NULL, '$.updated_at', ?1)
             WHERE deleted_at IS NULL AND hidden_at IS NOT NULL",
            params![now],
        )?;
        Ok(changed)
    }

    pub fn import_hidden_assets(&self, ids: &[Uuid]) -> Result<usize, StorageError> {
        if ids.is_empty() {
            return Ok(0);
        }
        let now = Utc::now().to_rfc3339();
        self.with_transaction(|db| {
            let mut statement = db.connection.prepare(
                "UPDATE assets
                 SET hidden_at = COALESCE(hidden_at, ?1),
                     updated_at = ?1,
                     json = json_set(json, '$.hidden_at', COALESCE(hidden_at, ?1), '$.updated_at', ?1)
                 WHERE id = ?2 AND deleted_at IS NULL AND hidden_at IS NULL",
            )?;
            let mut updated = 0;
            for id in ids {
                updated += statement.execute(params![now, id.to_string()])?;
            }
            Ok(updated)
        })
    }

    pub fn list_assets_missing_palette(&self, limit: usize) -> Result<Vec<Asset>, StorageError> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let sql = format!(
            "SELECT json FROM assets WHERE {MISSING_PALETTE_WHERE} ORDER BY updated_at DESC LIMIT ?1"
        );
        let mut statement = self.connection.prepare(&sql)?;
        let cap = i64::try_from(limit).unwrap_or(i64::MAX);
        let values = statement.query_map([cap], |row| row.get::<_, String>(0))?;
        values
            .map(|value| Ok(serde_json::from_str(&value?)?))
            .collect()
    }

    pub fn count_assets_missing_palette(&self) -> Result<usize, StorageError> {
        let sql = format!("SELECT COUNT(*) FROM assets WHERE {MISSING_PALETTE_WHERE}");
        let count: i64 = self.connection.query_row(&sql, [], |row| row.get(0))?;
        Ok(usize::try_from(count).unwrap_or_default())
    }

    pub fn set_asset_palette(
        &self,
        id: Uuid,
        palette: Option<&[String]>,
    ) -> Result<bool, StorageError> {
        let Some(mut asset) = self.asset(id)? else {
            return Ok(false);
        };
        if asset.deleted_at.is_some() {
            return Ok(false);
        }
        match palette.filter(|colors| !colors.is_empty()) {
            Some(colors) => {
                asset.metadata.insert(
                    PALETTE_METADATA_KEY.into(),
                    Value::Array(colors.iter().cloned().map(Value::String).collect()),
                );
                asset.metadata.remove(PALETTE_UNAVAILABLE_METADATA_KEY);
            }
            None => {
                asset.metadata.remove(PALETTE_METADATA_KEY);
                asset
                    .metadata
                    .insert(PALETTE_UNAVAILABLE_METADATA_KEY.into(), Value::Bool(true));
            }
        }
        let json = serde_json::to_string(&asset)?;
        let changed = self.connection.execute(
            "UPDATE assets SET json = ?1 WHERE id = ?2 AND deleted_at IS NULL",
            params![json, id.to_string()],
        )?;
        Ok(changed > 0)
    }

    pub fn list_assets_missing_thumbnails(&self, limit: usize) -> Result<Vec<Asset>, StorageError> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let sql = format!(
            "SELECT json FROM assets WHERE {MISSING_THUMBNAIL_WHERE} ORDER BY updated_at DESC LIMIT ?1"
        );
        let mut statement = self.connection.prepare(&sql)?;
        let cap = i64::try_from(limit).unwrap_or(i64::MAX);
        let values = statement.query_map([cap], |row| row.get::<_, String>(0))?;
        values
            .map(|value| Ok(serde_json::from_str(&value?)?))
            .collect()
    }

    pub fn count_assets_missing_thumbnails(&self) -> Result<usize, StorageError> {
        let sql = format!("SELECT COUNT(*) FROM assets WHERE {MISSING_THUMBNAIL_WHERE}");
        let count: i64 = self.connection.query_row(&sql, [], |row| row.get(0))?;
        Ok(usize::try_from(count).unwrap_or_default())
    }

    pub fn set_asset_thumbnail_and_palette(
        &self,
        id: Uuid,
        thumbnail_path: Option<&str>,
        palette: Option<&[String]>,
    ) -> Result<bool, StorageError> {
        let Some(mut asset) = self.asset(id)? else {
            return Ok(false);
        };
        if asset.deleted_at.is_some() {
            return Ok(false);
        }
        match thumbnail_path.filter(|path| !path.trim().is_empty()) {
            Some(path) => {
                asset
                    .metadata
                    .insert("thumbnail_path".into(), Value::String(path.to_owned()));
                asset.metadata.remove(THUMBNAIL_UNAVAILABLE_METADATA_KEY);
                if let Some(colors) = palette.filter(|c| !c.is_empty()) {
                    asset.metadata.insert(
                        PALETTE_METADATA_KEY.into(),
                        Value::Array(colors.iter().cloned().map(Value::String).collect()),
                    );
                    asset.metadata.remove(PALETTE_UNAVAILABLE_METADATA_KEY);
                }
            }
            None => {
                asset.metadata.remove("thumbnail_path");
                asset
                    .metadata
                    .insert(THUMBNAIL_UNAVAILABLE_METADATA_KEY.into(), Value::Bool(true));
            }
        }
        let json = serde_json::to_string(&asset)?;
        let changed = self.connection.execute(
            "UPDATE assets SET json = ?1 WHERE id = ?2 AND deleted_at IS NULL",
            params![json, id.to_string()],
        )?;
        Ok(changed > 0)
    }

    pub fn asset(&self, id: Uuid) -> Result<Option<Asset>, StorageError> {
        let json = self
            .connection
            .query_row(
                "SELECT json FROM assets WHERE id = ?1",
                [id.to_string()],
                |row| row.get::<_, String>(0),
            )
            .optional()?;
        json.map(|value| serde_json::from_str(&value).map_err(StorageError::from))
            .transpose()
    }

    pub fn asset_by_local_path(&self, path: &Path) -> Result<Option<Asset>, StorageError> {
        let json = self
            .connection
            .query_row(
                "SELECT json FROM assets WHERE local_path = ?1 AND deleted_at IS NULL LIMIT 1",
                [path.to_string_lossy()],
                |row| row.get::<_, String>(0),
            )
            .optional()?;
        json.map(|value| serde_json::from_str(&value).map_err(StorageError::from))
            .transpose()
    }

    pub fn asset_by_content_hash(&self, content_hash: &str) -> Result<Option<Asset>, StorageError> {
        let normalized = content_hash
            .trim()
            .strip_prefix("sha256:")
            .unwrap_or(content_hash.trim())
            .to_ascii_lowercase();
        let json = self
            .connection
            .query_row(
                "SELECT json FROM assets WHERE LOWER(content_hash) = ?1 AND deleted_at IS NULL LIMIT 1",
                [normalized],
                |row| row.get::<_, String>(0),
            )
            .optional()?;
        json.map(|value| serde_json::from_str(&value).map_err(StorageError::from))
            .transpose()
    }

    pub fn set_favorite(&self, asset_id: Uuid, favorite: bool) -> Result<(), StorageError> {
        let now = Utc::now();
        let deleted_at = (!favorite).then(|| now.to_rfc3339());
        self.connection.execute(
            "INSERT INTO favorites (asset_id, updated_at, deleted_at) VALUES (?1, ?2, ?3)
             ON CONFLICT(asset_id) DO UPDATE SET updated_at = excluded.updated_at, deleted_at = excluded.deleted_at",
            params![asset_id.to_string(), now.to_rfc3339(), deleted_at],
        )?;
        Ok(())
    }

    pub fn favorites(&self) -> Result<Vec<Favorite>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT asset_id, updated_at, deleted_at FROM favorites ORDER BY updated_at DESC",
        )?;
        let rows = statement.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, Option<String>>(2)?,
            ))
        })?;
        rows.map(|row| {
            let (asset_id, updated_at, deleted_at) = row?;
            Ok(Favorite {
                asset_id: Uuid::parse_str(&asset_id)?,
                updated_at: parse_time(&updated_at)?,
                deleted_at: deleted_at.map(|value| parse_time(&value)).transpose()?,
            })
        })
        .collect()
    }

    pub fn mark_missing_local_assets(&self) -> Result<usize, StorageError> {
        let now = Utc::now();
        let missing: Vec<_> = self
            .list_assets()?
            .into_iter()
            .filter(|asset| {
                asset
                    .local_path
                    .as_ref()
                    .is_some_and(|path| !path.is_file())
            })
            .collect();
        for mut asset in missing.iter().cloned() {
            asset.deleted_at = Some(now);
            asset.updated_at = now;
            self.upsert_asset(&asset)?;
        }
        Ok(missing.len())
    }

    pub fn soft_delete_asset(&self, id: Uuid) -> Result<bool, StorageError> {
        let Some(mut asset) = self.asset(id)? else {
            return Ok(false);
        };
        if asset.deleted_at.is_some() {
            return Ok(false);
        }
        let now = Utc::now();
        asset.deleted_at = Some(now);
        asset.updated_at = now;
        self.upsert_asset(&asset)?;
        Ok(true)
    }

    pub fn add_library_folder(&self, path: &Path) -> Result<LibraryFolder, StorageError> {
        let canonical_path =
            wallpaper_core::clean_windows_path(path.canonicalize().map_err(|error| {
                StorageError::Database(rusqlite::Error::ToSqlConversionFailure(Box::new(error)))
            })?);
        let path_text = canonical_path.to_string_lossy();
        let id = Uuid::new_v5(&Uuid::NAMESPACE_URL, path_text.as_bytes());
        let now = Utc::now();
        let existing = self.library_folder(id)?;
        let folder = LibraryFolder {
            id,
            path: canonical_path,
            recursive: true,
            enabled: true,
            added_at: existing.as_ref().map_or(now, |value| value.added_at),
            updated_at: now,
            last_scanned_at: existing.and_then(|value| value.last_scanned_at),
            deleted_at: None,
        };
        self.upsert_library_folder(&folder)?;
        Ok(folder)
    }

    pub fn upsert_library_folder(&self, folder: &LibraryFolder) -> Result<(), StorageError> {
        let json = serde_json::to_string(folder)?;
        self.connection.execute(
            "INSERT INTO library_folders
             (id, path, enabled, recursive, added_at, updated_at, last_scanned_at, deleted_at, json)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
             ON CONFLICT(id) DO UPDATE SET path = excluded.path, enabled = excluded.enabled,
                 recursive = excluded.recursive, updated_at = excluded.updated_at,
                 last_scanned_at = excluded.last_scanned_at, deleted_at = excluded.deleted_at,
                 json = excluded.json",
            params![
                folder.id.to_string(),
                folder.path.to_string_lossy(),
                folder.enabled,
                folder.recursive,
                folder.added_at.to_rfc3339(),
                folder.updated_at.to_rfc3339(),
                folder.last_scanned_at.map(|value| value.to_rfc3339()),
                folder.deleted_at.map(|value| value.to_rfc3339()),
                json,
            ],
        )?;
        Ok(())
    }

    pub fn library_folders(&self) -> Result<Vec<LibraryFolder>, StorageError> {
        let mut statement = self.connection.prepare(
            "SELECT json FROM library_folders WHERE deleted_at IS NULL ORDER BY added_at",
        )?;
        let values = statement.query_map([], |row| row.get::<_, String>(0))?;
        values
            .map(|value| Ok(serde_json::from_str(&value?)?))
            .collect()
    }

    pub fn library_folder(&self, id: Uuid) -> Result<Option<LibraryFolder>, StorageError> {
        let json = self
            .connection
            .query_row(
                "SELECT json FROM library_folders WHERE id = ?1",
                [id.to_string()],
                |row| row.get::<_, String>(0),
            )
            .optional()?;
        json.map(|value| serde_json::from_str(&value).map_err(StorageError::from))
            .transpose()
    }

    pub fn mark_library_folder_scanned(&self, id: Uuid) -> Result<(), StorageError> {
        if let Some(mut folder) = self.library_folder(id)? {
            let now = Utc::now();
            folder.last_scanned_at = Some(now);
            folder.updated_at = now;
            self.upsert_library_folder(&folder)?;
        }
        Ok(())
    }

    pub fn remove_library_folder(&self, id: Uuid) -> Result<bool, StorageError> {
        let Some(mut folder) = self.library_folder(id)? else {
            return Ok(false);
        };
        let now = Utc::now();
        folder.deleted_at = Some(now);
        folder.updated_at = now;
        self.upsert_library_folder(&folder)?;
        Ok(true)
    }
}
