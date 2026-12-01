use chrono::Utc;
use rusqlite::{OptionalExtension, params};
use std::path::Path;

use super::{Database, StorageError};

impl Database {
    /// Exports a consistent SQLite snapshot, including committed WAL data.
    /// The caller owns the new destination and its cleanup.
    pub fn export_backup(
        &self,
        target: &Path,
        include_credentials: bool,
    ) -> Result<(), StorageError> {
        let target =
            wallpaper_core::private_storage::canonical_private_path(target).map_err(|error| {
                StorageError::Database(rusqlite::Error::ToSqlConversionFailure(Box::new(error)))
            })?;
        let mut options = std::fs::OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        options.open(&target).map_err(|error| {
            StorageError::Database(rusqlite::Error::ToSqlConversionFailure(Box::new(error)))
        })?;
        wallpaper_core::private_storage::protect_private_file(&target, false).map_err(|error| {
            StorageError::Database(rusqlite::Error::ToSqlConversionFailure(Box::new(error)))
        })?;
        self.connection
            .execute("VACUUM INTO ?1", [target.to_string_lossy()])?;
        if !include_credentials {
            let backup = Self::open(&target)?;
            backup
                .connection
                .pragma_update(None, "journal_mode", "DELETE")?;
            backup
                .connection
                .pragma_update(None, "secure_delete", "ON")?;
            backup.connection.execute_batch(
                "BEGIN; DELETE FROM source_credentials; DELETE FROM plugin_credentials;
                 DELETE FROM settings WHERE key = 'network.proxy_password' OR key LIKE 'source.preview.%'; COMMIT; VACUUM;"
            )?;
        }
        Ok(())
    }
    /// Flushes committed WAL pages into the main database file before a
    /// portable backup is created. Each bridge request owns its connection, so
    /// a truncate checkpoint can run without keeping background handles alive.
    pub fn checkpoint(&self) -> Result<(), StorageError> {
        self.connection
            .execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?;
        Ok(())
    }

    pub fn set_setting(&self, key: &str, value: &str) -> Result<(), StorageError> {
        self.connection.execute(
            "INSERT INTO settings (key, value, updated_at) VALUES (?1, ?2, ?3)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value,
                 updated_at = excluded.updated_at",
            params![key, value, Utc::now().to_rfc3339()],
        )?;
        Ok(())
    }

    pub fn setting(&self, key: &str) -> Result<Option<String>, StorageError> {
        self.connection
            .query_row("SELECT value FROM settings WHERE key = ?1", [key], |row| {
                row.get(0)
            })
            .optional()
            .map_err(StorageError::from)
    }

    pub fn delete_setting(&self, key: &str) -> Result<(), StorageError> {
        self.connection
            .execute("DELETE FROM settings WHERE key = ?1", [key])?;
        Ok(())
    }
}
