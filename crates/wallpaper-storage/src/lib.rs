mod assets;
mod automation;
mod backup_restore;
mod history;
mod journal;
mod library_metadata;
mod planner;
mod plugins;
mod portable;
mod rules;
mod settings;
mod sources;
#[cfg(windows)]
mod windows_private_vfs;

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};

use chrono::{DateTime, Utc};
use rusqlite::{Connection, TransactionBehavior};
use thiserror::Error;

pub use automation::{AUTOMATION_SNAPSHOT_KEY, AutomationDocument};
pub use journal::{
    WallpaperCompensation, WallpaperFailureResult, WallpaperNativeResult, WallpaperObservation,
    WallpaperObservationKind, WallpaperOperationKind, WallpaperResolution,
    WallpaperTransactionHistoryEntry, WallpaperTransactionIntent, WallpaperTransactionRecord,
    WallpaperTransactionState, WallpaperTransactionTarget,
};
pub use library_metadata::{
    LibraryMetadataDocument, LibraryMetadataField, LibraryMetadataPatch, LibraryMetadataValues,
};
pub use planner::{
    RuleAction, RuleDecision, RuleEvent, RulePlanBatch, has_automation, load_existing_automation,
    plan_rules_in_database, rule_due, rule_due_with_anchor,
};

pub use sources::SourceMembership;

const CURRENT_SCHEMA_VERSION: i64 = 14;

const MIGRATION_001: &str = include_str!("../migrations/001_initial.sql");
const MIGRATION_002: &str = include_str!("../migrations/002_library_folders.sql");
const MIGRATION_003: &str = include_str!("../migrations/003_plugin_credentials.sql");
const MIGRATION_004: &str = include_str!("../migrations/004_source_instances.sql");
const MIGRATION_006: &str = include_str!("../migrations/006_instance_asset_identity.sql");
const MIGRATION_007: &str = include_str!("../migrations/007_pending_favorites.sql");
const MIGRATION_008: &str = include_str!("../migrations/008_wallpaper_transactions.sql");
const MIGRATION_009: &str = include_str!("../migrations/009_wallpaper_history_operations.sql");
const MIGRATION_010: &str = include_str!("../migrations/010_asset_indexes.sql");
const MIGRATION_011: &str = include_str!("../migrations/011_asset_hidden.sql");

#[derive(Debug, Error)]
pub enum StorageError {
    #[error("invalid input: {0}")]
    InvalidInput(String),
    #[error("wallpaper transaction: {0}")]
    WallpaperTransaction(String),
    #[error("automation configuration: {0}")]
    Automation(String),
    #[error("database error: {0}")]
    Database(#[from] rusqlite::Error),
    #[error("database file {operation} at {path}: {source}")]
    File {
        operation: &'static str,
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("serialization error: {0}")]
    Serialization(#[from] serde_json::Error),
    #[error("invalid uuid in database: {0}")]
    InvalidUuid(#[from] uuid::Error),
    #[error("invalid timestamp in database: {0}")]
    InvalidTimestamp(#[from] chrono::ParseError),
}

pub struct Database {
    connection: Connection,
}

impl Database {
    /// Commits a group of operations on this connection together, rolling back
    /// all writes if any operation fails. Nested transactions are rejected.
    pub fn with_transaction<T>(
        &self,
        operation: impl FnOnce(&Self) -> Result<T, StorageError>,
    ) -> Result<T, StorageError> {
        let transaction =
            rusqlite::Transaction::new_unchecked(&self.connection, TransactionBehavior::Immediate)?;
        let result = operation(self)?;
        transaction.commit()?;
        Ok(result)
    }

    pub fn open(path: &Path) -> Result<Self, StorageError> {
        install_private_vfs()?;
        if let Some(parent) = path.parent().filter(|value| !value.as_os_str().is_empty()) {
            wallpaper_core::private_storage::ensure_private_directory(parent, false)
                .map_err(|source| file_error("ensure parent", parent, source))?;
        }
        let path = wallpaper_core::private_storage::canonical_private_path(path)
            .map_err(|source| file_error("resolve database", path, source))?;
        // Windows SQLite owns the exact handles and sidecar lifetime. Its VFS
        // protects every newly created or existing file before SQLite uses it.
        // A separate stat/open here races last-close deletion of WAL/SHM.
        #[cfg(not(windows))]
        {
            wallpaper_core::private_storage::protect_private_file(&path, true)
                .map_err(|source| file_error("protect before open", &path, source))?;
            protect_database_sidecars(&path)?;
        }
        let connection = Connection::open_with_flags(
            &path,
            rusqlite::OpenFlags::default() | rusqlite::OpenFlags::SQLITE_OPEN_NOFOLLOW,
        )?;
        #[cfg(not(windows))]
        wallpaper_core::private_storage::protect_private_file(&path, false)
            .map_err(|source| file_error("protect after open", &path, source))?;
        let database = Self::from_connection(connection)?;
        #[cfg(not(windows))]
        protect_database_sidecars(&path)?;
        Ok(database)
    }

    pub fn in_memory() -> Result<Self, StorageError> {
        install_private_vfs()?;
        Self::from_connection(Connection::open_in_memory()?)
    }

    /// Reads an existing initialized library without rebasing paths, running
    /// migrations or changing journal/configuration state. Used by dry runs.
    pub fn open_read_only(path: &Path) -> Result<Self, StorageError> {
        install_private_vfs()?;
        let connection =
            Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        connection.busy_timeout(std::time::Duration::from_secs(10))?;
        connection.pragma_update(None, "query_only", true)?;
        apply_memory_pragmas(&connection)?;
        Ok(Self { connection })
    }

    pub fn shrink_memory(&self) -> Result<(), StorageError> {
        self.connection.execute_batch("PRAGMA shrink_memory;")?;
        Ok(())
    }

    fn from_connection(mut connection: Connection) -> Result<Self, StorageError> {
        connection.busy_timeout(std::time::Duration::from_secs(10))?;
        connection.pragma_update(None, "foreign_keys", "ON")?;
        enable_wal(&connection)?;
        apply_memory_pragmas(&connection)?;
        if schema_version(&connection)? >= CURRENT_SCHEMA_VERSION {
            return Ok(Self { connection });
        }
        // Lock before reading the version: two new preview connections may
        // otherwise both try to upgrade a read snapshot into a writer.
        let transaction = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        transaction.execute_batch(MIGRATION_001)?;
        let version = schema_version(&transaction)?;
        if version < 2 {
            transaction.execute_batch(MIGRATION_002)?;
        }
        if version < 3 {
            transaction.execute_batch(MIGRATION_003)?;
        }
        if version < 4 {
            transaction.execute_batch(MIGRATION_004)?;
        }
        apply_source_proxy_migration(&transaction)?;
        if schema_version(&transaction)? < 6 {
            transaction.execute_batch(MIGRATION_006)?;
        }
        if schema_version(&transaction)? < 7 {
            transaction.execute_batch(MIGRATION_007)?;
        }
        if schema_version(&transaction)? < 8 {
            transaction.execute_batch(MIGRATION_008)?;
        }
        if schema_version(&transaction)? < 9 {
            transaction.execute_batch(MIGRATION_009)?;
        }
        if schema_version(&transaction)? < 10 {
            transaction.execute_batch(MIGRATION_010)?;
        }
        apply_asset_hidden_migration(&transaction)?;
        apply_asset_metadata_cleanup_migration(&transaction)?;
        apply_source_dedup_migration(&transaction)?;
        apply_legacy_metadata_and_kind_cleanup_migration(&transaction)?;
        transaction.commit()?;
        Ok(Self { connection })
    }
}

fn install_private_vfs() -> Result<(), StorageError> {
    #[cfg(windows)]
    windows_private_vfs::install()?;
    Ok(())
}

fn apply_memory_pragmas(connection: &Connection) -> Result<(), rusqlite::Error> {
    connection.pragma_update(None, "cache_size", -1024)?;
    connection.pragma_update(None, "mmap_size", 0)?;
    connection.pragma_update(None, "wal_autocheckpoint", 200)?;
    Ok(())
}

fn enable_wal(connection: &Connection) -> Result<(), rusqlite::Error> {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        match connection.pragma_update(None, "journal_mode", "WAL") {
            Err(rusqlite::Error::SqliteFailure(error, _))
                if error.code == rusqlite::ErrorCode::DatabaseBusy
                    && std::time::Instant::now() < deadline =>
            {
                // Concurrent first opens can fail the read-to-WAL upgrade
                // without invoking SQLite's busy handler. Retry the whole
                // completed pragma rather than holding a read snapshot.
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            result => return result,
        }
    }
}

fn file_error(operation: &'static str, path: &Path, source: std::io::Error) -> StorageError {
    StorageError::File {
        operation,
        path: path.to_path_buf(),
        source,
    }
}

#[cfg(not(windows))]
fn protect_database_sidecars(path: &Path) -> Result<(), StorageError> {
    for suffix in ["-wal", "-shm", "-journal"] {
        let mut name = path.as_os_str().to_os_string();
        name.push(suffix);
        let sidecar = Path::new(&name);
        wallpaper_core::private_storage::protect_private_file(sidecar, true)
            .map_err(|source| file_error("protect sidecar", sidecar, source))?;
    }
    Ok(())
}

fn schema_version(connection: &Connection) -> Result<i64, StorageError> {
    if !connection.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='schema_version')",
        [],
        |row| row.get::<_, bool>(0),
    )? {
        return Ok(0);
    }
    connection
        .query_row(
            "SELECT COALESCE(MAX(version), 0) FROM schema_version",
            [],
            |row| row.get(0),
        )
        .map_err(StorageError::from)
}

fn apply_source_proxy_migration(connection: &Connection) -> Result<(), StorageError> {
    if schema_version(connection)? >= 5 {
        return Ok(());
    }
    let has_column = {
        let mut statement = connection.prepare("PRAGMA table_info(source_instances)")?;
        let columns = statement.query_map([], |row| row.get::<_, String>(1))?;
        columns
            .collect::<Result<Vec<_>, _>>()?
            .iter()
            .any(|column| column == "use_proxy")
    };
    if !has_column {
        connection.execute_batch(
            "ALTER TABLE source_instances
             ADD COLUMN use_proxy INTEGER NOT NULL DEFAULT 0;",
        )?;
    }
    connection.execute(
        "INSERT INTO schema_version (version, applied_at)
         VALUES (5, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))",
        [],
    )?;
    Ok(())
}

fn apply_asset_hidden_migration(connection: &Connection) -> Result<(), StorageError> {
    if schema_version(connection)? >= 11 {
        return Ok(());
    }
    let has_column = {
        let mut statement = connection.prepare("PRAGMA table_info(assets)")?;
        let columns = statement.query_map([], |row| row.get::<_, String>(1))?;
        columns
            .collect::<Result<Vec<_>, _>>()?
            .iter()
            .any(|column| column == "hidden_at")
    };
    if !has_column {
        connection.execute_batch(MIGRATION_011)?;
    } else {
        connection.execute_batch(
            "CREATE INDEX IF NOT EXISTS idx_assets_visible
                 ON assets(updated_at DESC) WHERE deleted_at IS NULL AND hidden_at IS NULL;
             INSERT OR IGNORE INTO schema_version (version, applied_at)
             VALUES (11, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));",
        )?;
    }
    Ok(())
}

fn apply_asset_metadata_cleanup_migration(connection: &Connection) -> Result<(), StorageError> {
    if schema_version(connection)? >= 12 {
        return Ok(());
    }
    let rows = {
        let mut statement =
            connection.prepare("SELECT id, json FROM assets WHERE deleted_at IS NULL")?;
        let values = statement.query_map([], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        values.collect::<Result<Vec<_>, _>>()?
    };
    {
        let mut update = connection.prepare("UPDATE assets SET json = ?1 WHERE id = ?2")?;
        for (id, raw_json) in rows {
            if let Ok(mut asset) = serde_json::from_str::<wallpaper_core::Asset>(&raw_json)
                && wallpaper_core::metadata_cleanup::sanitize_asset_metadata(&mut asset)
            {
                let updated_json = serde_json::to_string(&asset)?;
                update.execute(rusqlite::params![updated_json, id])?;
            }
        }
    }
    connection.execute(
        "INSERT OR IGNORE INTO schema_version (version, applied_at)
         VALUES (12, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))",
        [],
    )?;
    Ok(())
}

fn canonicalize_json_value(value: serde_json::Value) -> serde_json::Value {
    match value {
        serde_json::Value::Object(map) => {
            let mut sorted: BTreeMap<String, serde_json::Value> = BTreeMap::new();
            for (k, v) in map {
                sorted.insert(k, canonicalize_json_value(v));
            }
            let mut out = serde_json::Map::new();
            for (k, v) in sorted {
                out.insert(k, v);
            }
            serde_json::Value::Object(out)
        }
        serde_json::Value::Array(items) => {
            serde_json::Value::Array(items.into_iter().map(canonicalize_json_value).collect())
        }
        other => other,
    }
}

fn canonical_config_json(raw: &str) -> String {
    match serde_json::from_str::<serde_json::Value>(raw) {
        Ok(value) => serde_json::to_string(&canonicalize_json_value(value))
            .unwrap_or_else(|_| raw.trim().to_owned()),
        Err(_) => raw.trim().to_owned(),
    }
}

fn table_exists(connection: &Connection, name: &str) -> Result<bool, StorageError> {
    connection
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",
            [name],
            |row| row.get::<_, bool>(0),
        )
        .map_err(StorageError::from)
}

fn apply_source_dedup_migration(connection: &Connection) -> Result<(), StorageError> {
    if schema_version(connection)? >= 13 {
        return Ok(());
    }
    let now = Utc::now().to_rfc3339();

    // 1. Consolidate duplicate active source_instances sharing (plugin_id, canonical_config_json),
    // skipping instances with per-instance credentials or local folders.
    if table_exists(connection, "source_instances")?
        && table_exists(connection, "source_assets")?
        && table_exists(connection, "source_credentials")?
        && table_exists(connection, "local_source_folders")?
        && table_exists(connection, "source_contents")?
    {
        let instance_rows = {
            let mut statement = connection.prepare(
                "SELECT si.id, si.plugin_id, si.config_json, si.updated_at,
                        (SELECT COUNT(*) FROM source_assets sa WHERE sa.source_instance_id = si.id),
                        (SELECT COUNT(*) FROM source_credentials sc WHERE sc.source_instance_id = si.id),
                        (SELECT COUNT(*) FROM local_source_folders lsf WHERE lsf.source_instance_id = si.id)
                 FROM source_instances si
                 WHERE si.deleted_at IS NULL",
            )?;
            let rows = statement.query_map([], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, String>(3)?,
                    row.get::<_, i64>(4)?,
                    row.get::<_, i64>(5)?,
                    row.get::<_, i64>(6)?,
                ))
            })?;
            rows.collect::<Result<Vec<_>, _>>()?
        };

        struct InstanceCandidate {
            id: String,
            asset_count: i64,
            updated_at: String,
        }
        let mut instance_groups: HashMap<(String, String), Vec<InstanceCandidate>> = HashMap::new();
        for (id, plugin_id, config_json, updated_at, asset_count, cred_count, folder_count) in
            instance_rows
        {
            if cred_count > 0 || folder_count > 0 {
                continue;
            }
            let canonical = canonical_config_json(&config_json);
            instance_groups
                .entry((plugin_id, canonical))
                .or_default()
                .push(InstanceCandidate {
                    id,
                    asset_count,
                    updated_at,
                });
        }

        for mut group in instance_groups.into_values() {
            if group.len() <= 1 {
                continue;
            }
            group.sort_by(|a, b| {
                b.asset_count
                    .cmp(&a.asset_count)
                    .then_with(|| a.updated_at.cmp(&b.updated_at))
                    .then_with(|| a.id.cmp(&b.id))
            });
            let survivor_id = group[0].id.clone();
            for dup in group.into_iter().skip(1) {
                let dup_id = dup.id;
                connection.execute(
                    "INSERT OR IGNORE INTO source_assets (source_instance_id, source_item_id, asset_id)
                     SELECT ?1, source_item_id, asset_id
                     FROM source_assets
                     WHERE source_instance_id = ?2",
                    rusqlite::params![survivor_id, dup_id],
                )?;
                connection.execute(
                    "DELETE FROM source_assets WHERE source_instance_id = ?1",
                    rusqlite::params![dup_id],
                )?;
                connection.execute(
                    "UPDATE source_contents
                     SET enabled = 0, deleted_at = ?1, updated_at = ?1
                     WHERE source_instance_id = ?2 AND deleted_at IS NULL",
                    rusqlite::params![now, dup_id],
                )?;
                connection.execute(
                    "UPDATE source_instances
                     SET enabled = 0, deleted_at = ?1, updated_at = ?1
                     WHERE id = ?2",
                    rusqlite::params![now, dup_id],
                )?;
            }
        }
    }

    // 2. Consolidate duplicate active assets sharing (source_plugin_id, source_item_id).
    if table_exists(connection, "assets")?
        && table_exists(connection, "source_assets")?
        && table_exists(connection, "favorites")?
    {
        let asset_rows = {
            let mut statement = connection.prepare(
                "SELECT id, source_plugin_id, source_item_id, updated_at, json
                 FROM assets
                 WHERE deleted_at IS NULL
                   AND source_plugin_id IS NOT NULL
                   AND source_item_id IS NOT NULL",
            )?;
            let rows = statement.query_map([], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, String>(3)?,
                    row.get::<_, String>(4)?,
                ))
            })?;
            rows.collect::<Result<Vec<_>, _>>()?
        };

        struct AssetCandidate {
            id: String,
            pixels: u64,
            is_preview: bool,
            updated_at: String,
        }
        let mut asset_groups: HashMap<(String, String), Vec<AssetCandidate>> = HashMap::new();
        for (id, plugin_id, item_id, updated_at, raw_json) in asset_rows {
            let (pixels, is_preview) =
                match serde_json::from_str::<wallpaper_core::Asset>(&raw_json) {
                    Ok(asset) => (
                        u64::from(asset.width) * u64::from(asset.height),
                        asset
                            .metadata
                            .get("download.is_preview")
                            .and_then(|v| v.as_bool())
                            == Some(true),
                    ),
                    Err(_) => (0, true),
                };
            asset_groups
                .entry((plugin_id, item_id))
                .or_default()
                .push(AssetCandidate {
                    id,
                    pixels,
                    is_preview,
                    updated_at,
                });
        }

        for mut group in asset_groups.into_values() {
            if group.len() <= 1 {
                continue;
            }
            group.sort_by(|a, b| {
                b.pixels
                    .cmp(&a.pixels)
                    .then_with(|| a.is_preview.cmp(&b.is_preview))
                    .then_with(|| b.updated_at.cmp(&a.updated_at))
                    .then_with(|| a.id.cmp(&b.id))
            });
            let survivor_id = group[0].id.clone();
            for dup in group.into_iter().skip(1) {
                let dup_id = dup.id;
                connection.execute(
                    "INSERT INTO favorites (asset_id, updated_at, deleted_at)
                     SELECT ?1, updated_at, NULL
                     FROM favorites
                     WHERE asset_id = ?2 AND deleted_at IS NULL
                     ON CONFLICT(asset_id) DO UPDATE SET
                         updated_at = excluded.updated_at,
                         deleted_at = NULL
                     WHERE favorites.deleted_at IS NOT NULL",
                    rusqlite::params![survivor_id, dup_id],
                )?;
                connection.execute(
                    "UPDATE favorites
                     SET deleted_at = ?1, updated_at = ?1
                     WHERE asset_id = ?2 AND deleted_at IS NULL",
                    rusqlite::params![now, dup_id],
                )?;
                connection.execute(
                    "UPDATE OR IGNORE source_assets SET asset_id = ?1 WHERE asset_id = ?2",
                    rusqlite::params![survivor_id, dup_id],
                )?;
                connection.execute(
                    "DELETE FROM source_assets WHERE asset_id = ?1",
                    rusqlite::params![dup_id],
                )?;
                connection.execute(
                    "UPDATE assets
                     SET deleted_at = ?1,
                         updated_at = ?1,
                         json = json_set(json, '$.deleted_at', ?1, '$.updated_at', ?1)
                     WHERE id = ?2",
                    rusqlite::params![now, dup_id],
                )?;
            }
        }
    }

    connection.execute(
        "INSERT OR IGNORE INTO schema_version (version, applied_at)
         VALUES (13, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))",
        [],
    )?;
    Ok(())
}

fn apply_legacy_metadata_and_kind_cleanup_migration(
    connection: &Connection,
) -> Result<(), StorageError> {
    if schema_version(connection)? >= 14 {
        return Ok(());
    }
    let rows = {
        let mut statement = connection.prepare("SELECT id, source_plugin_id, json FROM assets")?;
        let values = statement.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, Option<String>>(1)?,
                row.get::<_, String>(2)?,
            ))
        })?;
        values.collect::<Result<Vec<_>, _>>()?
    };
    {
        let mut update = connection.prepare("UPDATE assets SET json = ?1 WHERE id = ?2")?;
        for (id, source_plugin_id, raw_json) in rows {
            let Ok(mut asset) = serde_json::from_str::<wallpaper_core::Asset>(&raw_json) else {
                continue;
            };
            let mut changed = false;
            if let Some(pid) = source_plugin_id.as_deref()
                && pid != "org.wallpaper.source.local-folders"
                && asset.kind != wallpaper_core::AssetKind::Remote
            {
                asset.kind = wallpaper_core::AssetKind::Remote;
                changed = true;
            }
            if source_plugin_id.as_deref() == Some("org.wallpaper.source.wallhaven") {
                if asset
                    .description
                    .as_deref()
                    .is_some_and(|desc| matches!(desc.trim(), "general" | "anime" | "people"))
                {
                    asset.description = None;
                    changed = true;
                }
                if asset.attribution.as_ref().is_some_and(|attr| {
                    attr.author.is_none()
                        && attr.license.is_none()
                        && attr.text.as_deref() == Some("Source: Wallhaven")
                }) {
                    asset.attribution = None;
                    changed = true;
                }
            }
            if changed {
                let updated_json = serde_json::to_string(&asset)?;
                update.execute(rusqlite::params![updated_json, id])?;
            }
        }
    }
    connection.execute(
        "INSERT OR IGNORE INTO schema_version (version, applied_at)
         VALUES (14, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))",
        [],
    )?;
    Ok(())
}

fn parse_time(value: &str) -> Result<DateTime<Utc>, StorageError> {
    Ok(DateTime::parse_from_rfc3339(value)?.with_timezone(&Utc))
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod private_storage_tests;

#[cfg(test)]
mod source_membership_tests;

#[cfg(test)]
mod short_connection_tests;
