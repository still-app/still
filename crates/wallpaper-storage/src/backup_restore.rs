//! Restore through SQLite's destination transaction, preserving the live inode
//! and its WAL/SHM identity for connections held by other processes.

use std::{
    fs, io,
    path::{Path, PathBuf},
    time::Duration,
};

use rusqlite::{
    Connection, OpenFlags,
    backup::{Backup, StepResult},
};
use uuid::Uuid;
use wallpaper_core::private_storage::{
    canonical_private_path, ensure_private_directory, protect_private_file,
};

use super::{Database, StorageError, schema_version};

fn failure(message: impl std::fmt::Display) -> StorageError {
    StorageError::Database(rusqlite::Error::ToSqlConversionFailure(Box::new(
        io::Error::other(message.to_string()),
    )))
}

fn regular_file(path: &Path) -> Result<(), StorageError> {
    if !fs::symlink_metadata(path).map_err(failure)?.is_file() {
        return Err(failure(
            "restore database must be a regular file, not a symbolic link",
        ));
    }
    Ok(())
}

fn open_destination(path: &Path) -> Result<Connection, StorageError> {
    super::install_private_vfs()?;
    if let Some(parent) = path.parent() {
        ensure_private_directory(parent, false).map_err(failure)?;
    }
    match fs::symlink_metadata(path) {
        Ok(metadata) if !metadata.is_file() => {
            return Err(failure(
                "restore destination must be a regular file, not a symbolic link",
            ));
        }
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(failure(error)),
    }
    let resolved = canonical_private_path(path).map_err(failure)?;
    let connection = Connection::open_with_flags(
        &resolved,
        OpenFlags::default() | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    // No raw open/close on an existing database inode: that can release other
    // SQLite connections' POSIX locks in this process. This helper uses chmod.
    protect_private_file(&resolved, false).map_err(failure)?;
    connection.busy_timeout(Duration::from_secs(2))?;
    Ok(connection)
}

fn check_integrity(connection: &Connection) -> Result<(), StorageError> {
    let mut statement = connection.prepare("PRAGMA quick_check")?;
    let results = statement
        .query_map([], |row| row.get::<_, String>(0))?
        .collect::<Result<Vec<_>, _>>()?;
    if results != ["ok"] {
        return Err(failure(
            "backup database failed SQLite integrity validation",
        ));
    }
    if connection
        .prepare("PRAGMA foreign_key_check")?
        .query([])?
        .next()?
        .is_some()
    {
        return Err(failure(
            "backup database contains invalid foreign-key references",
        ));
    }
    Ok(())
}

fn copy_transaction(source: &Connection, destination: &mut Connection) -> Result<(), StorageError> {
    let backup = Backup::new(source, destination)?;
    // One step holds SQLite's destination write transaction until DONE. On
    // BUSY/LOCKED/error the Backup destructor rolls it back, never committing a
    // partially restored database. No unbounded retry or filesystem swapping.
    match backup.step(-1)? {
        StepResult::Done => Ok(()),
        StepResult::Busy | StepResult::Locked => Err(failure(
            "database restore is busy; close other writers and retry; the current database was not replaced",
        )),
        _ => Err(failure(
            "database restore did not complete; the current database was not replaced",
        )),
    }
}

struct PreparedRestore {
    database: Option<Database>,
    path: Option<PathBuf>,
}

impl PreparedRestore {
    fn prepare(target: &Path, source: Option<&Path>) -> Result<Self, StorageError> {
        super::install_private_vfs()?;
        let root = target
            .parent()
            .ok_or_else(|| failure("restore destination needs a parent directory"))?;
        let mut prepared = Self {
            database: None,
            path: None,
        };
        let database = if let Some(source) = source {
            regular_file(source)?;
            let input = Connection::open_with_flags(
                canonical_private_path(source).map_err(failure)?,
                OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NOFOLLOW,
            )?;
            input.busy_timeout(Duration::from_secs(2))?;
            check_integrity(&input)?;
            if !(1..=super::CURRENT_SCHEMA_VERSION).contains(&schema_version(&input)?) {
                return Err(failure(
                    "backup database has an unsupported Still schema version",
                ));
            }
            // Migrations and path rebasing operate on a private SQLite copy,
            // never on the archive member or the live destination. This also
            // prevents a caller-supplied alias/hardlink from mutating live data.
            let temporary = wallpaper_core::storage_layout::StorageLayout::open(root)
                .map(|layout| layout.temporary)
                .map_err(failure)?;
            ensure_private_directory(&temporary, true).map_err(failure)?;
            let clone = temporary.join(format!("restore-database-{}.sqlite", Uuid::new_v4()));
            prepared.path = Some(clone.clone());
            let mut output = open_destination(&clone)?;
            copy_transaction(&input, &mut output)?;
            drop(output);
            Database::open(&clone)?
        } else {
            // A backup made before SQLite was initialized represents an empty
            // library. Clear it through SQLite, rather than deleting live files.
            Database::in_memory()?
        };
        database.bind_portable_root(root)?;
        check_integrity(&database.connection)?;
        prepared.database = Some(database);
        Ok(prepared)
    }
}

impl Drop for PreparedRestore {
    fn drop(&mut self) {
        self.database.take();
        if let Some(path) = &self.path {
            // Only our random private staging database, never a live DB/sidecar.
            for suffix in ["", "-wal", "-shm", "-journal"] {
                let mut artifact = path.as_os_str().to_os_string();
                artifact.push(suffix);
                let _ = fs::remove_file(PathBuf::from(artifact));
            }
        }
    }
}

impl Database {
    /// Fully checks and migrates a private copy before metadata is replaced.
    pub fn validate_restore_backup(
        target: &Path,
        source: Option<&Path>,
    ) -> Result<(), StorageError> {
        PreparedRestore::prepare(target, source)?;
        Ok(())
    }

    /// Atomically replaces the contents of the existing SQLite database using
    /// the online backup API. It never renames/unlinks DB, WAL, SHM or journals.
    /// Idle external connections keep the same file identity; active writers
    /// cause an explicit busy error and leave the destination unchanged.
    pub fn restore_backup_in_place(
        target: &Path,
        source: Option<&Path>,
    ) -> Result<(), StorageError> {
        let prepared = PreparedRestore::prepare(target, source)?;
        let mut destination = open_destination(target)?;
        copy_transaction(
            &prepared
                .database
                .as_ref()
                .expect("prepared source")
                .connection,
            &mut destination,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn restore_allows_parent_aliases_but_rejects_final_database_symlinks() {
        use std::os::unix::fs::symlink;

        let folder = tempfile::tempdir().unwrap();
        let real = folder.path().join("real");
        fs::create_dir_all(real.join("child")).unwrap();
        let alias = folder.path().join("alias");
        symlink(&real, &alias).unwrap();
        let target = real.join("child/wallpaper.db");
        let snapshot = real.join("child/saved.sqlite");
        let database = Database::open(&target).unwrap();
        database.set_setting("marker", "saved").unwrap();
        database.export_backup(&snapshot, true).unwrap();
        database.set_setting("marker", "current").unwrap();

        Database::restore_backup_in_place(
            &alias.join("child/wallpaper.db"),
            Some(&alias.join("child/saved.sqlite")),
        )
        .unwrap();
        assert_eq!(
            database.setting("marker").unwrap().as_deref(),
            Some("saved")
        );

        let linked_source = real.join("child/linked-source.sqlite");
        symlink(&snapshot, &linked_source).unwrap();
        assert!(Database::restore_backup_in_place(&target, Some(&linked_source)).is_err());
        let linked_target = real.join("child/linked-target.sqlite");
        symlink(&target, &linked_target).unwrap();
        assert!(Database::restore_backup_in_place(&linked_target, Some(&snapshot)).is_err());
        assert_eq!(
            database.setting("marker").unwrap().as_deref(),
            Some("saved")
        );
    }

    #[test]
    fn restoring_keeps_existing_connections_on_the_same_live_database() {
        let folder = tempfile::tempdir().unwrap();
        let target = folder.path().join("wallpaper.db");
        let snapshot = folder.path().join("saved.sqlite");
        let database = Database::open(&target).unwrap();
        database.set_setting("marker", "saved").unwrap();
        database.export_backup(&snapshot, true).unwrap();
        database.set_setting("marker", "current").unwrap();
        let external = Connection::open(&target).unwrap();
        external
            .query_row("SELECT COUNT(*) FROM settings", [], |row| {
                row.get::<_, i64>(0)
            })
            .unwrap();
        #[cfg(unix)]
        let inode = {
            use std::os::unix::fs::MetadataExt;
            fs::metadata(&target).unwrap().ino()
        };

        Database::restore_backup_in_place(&target, Some(&snapshot)).unwrap();
        assert_eq!(
            database.setting("marker").unwrap().as_deref(),
            Some("saved")
        );
        assert_eq!(
            external
                .query_row("SELECT value FROM settings WHERE key='marker'", [], |row| {
                    row.get::<_, String>(0)
                })
                .unwrap(),
            "saved"
        );
        external.execute("INSERT INTO settings (key,value,updated_at) VALUES ('external','after restore','2030-01-01')", []).unwrap();
        assert_eq!(
            database.setting("external").unwrap().as_deref(),
            Some("after restore")
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            assert_eq!(fs::metadata(&target).unwrap().ino(), inode);
        }
    }

    #[test]
    fn a_writer_lock_returns_busy_without_replacing_or_partially_restoring_the_database() {
        let folder = tempfile::tempdir().unwrap();
        let target = folder.path().join("wallpaper.db");
        let snapshot = folder.path().join("saved.sqlite");
        let database = Database::open(&target).unwrap();
        database.set_setting("marker", "saved").unwrap();
        database.export_backup(&snapshot, true).unwrap();
        database.set_setting("marker", "current").unwrap();
        let writer = Connection::open(&target).unwrap();
        writer.execute_batch("BEGIN IMMEDIATE; INSERT INTO settings (key,value,updated_at) VALUES ('external','held writer','2030-01-01');").unwrap();

        let error = Database::restore_backup_in_place(&target, Some(&snapshot)).unwrap_err();
        assert!(error.to_string().contains("busy"), "{error}");
        assert_eq!(
            database.setting("marker").unwrap().as_deref(),
            Some("current")
        );
        writer.execute_batch("COMMIT").unwrap();
        assert_eq!(
            database.setting("external").unwrap().as_deref(),
            Some("held writer")
        );
    }

    #[test]
    fn pre_database_backups_clear_through_sqlite_and_bad_sources_leave_live_data_alone() {
        let folder = tempfile::tempdir().unwrap();
        let target = folder.path().join("wallpaper.db");
        let database = Database::open(&target).unwrap();
        database.set_setting("marker", "current").unwrap();
        let invalid = folder.path().join("invalid.sqlite");
        fs::write(&invalid, "not a SQLite database").unwrap();
        assert!(Database::restore_backup_in_place(&target, Some(&invalid)).is_err());
        assert_eq!(
            database.setting("marker").unwrap().as_deref(),
            Some("current")
        );
        Database::restore_backup_in_place(&target, None).unwrap();
        assert_eq!(database.setting("marker").unwrap(), None);
        database.set_setting("new", "same connection").unwrap();
        assert_eq!(
            Database::open(&target)
                .unwrap()
                .setting("new")
                .unwrap()
                .as_deref(),
            Some("same connection")
        );
    }
}
