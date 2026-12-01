#![cfg(unix)]

use super::*;
use std::{
    fs,
    os::unix::fs::{PermissionsExt, symlink},
};

fn mode(path: impl AsRef<std::path::Path>) -> u32 {
    fs::metadata(path).unwrap().permissions().mode() & 0o7777
}

#[test]
fn legitimate_parent_aliases_work_but_leaf_database_links_remain_rejected() {
    let root = tempfile::tempdir().unwrap();
    let real = root.path().join("real");
    fs::create_dir(&real).unwrap();
    let alias = root.path().join("alias");
    symlink(&real, &alias).unwrap();
    let path = alias.join("wallpaper.db");
    let database = Database::open(&path).unwrap();
    database.set_setting("alias", "works").unwrap();
    assert_eq!(mode(real.join("wallpaper.db")), 0o600);
    database
        .export_backup(&alias.join("snapshot.db"), true)
        .unwrap();
    assert_eq!(mode(real.join("snapshot.db")), 0o600);
    symlink(real.join("wallpaper.db"), root.path().join("linked.db")).unwrap();
    assert!(Database::open(&root.path().join("linked.db")).is_err());
}

#[test]
fn new_database_and_sidecars_are_private_without_changing_existing_parent() {
    let root = tempfile::tempdir().unwrap();
    fs::set_permissions(root.path(), fs::Permissions::from_mode(0o755)).unwrap();
    let path = root.path().join("wallpaper.db");
    let database = Database::open(&path).unwrap();
    database
        .set_plugin_credential("test", "api_key", "FAKE-PRIVATE-MARKER")
        .unwrap();
    assert_eq!(mode(root.path()), 0o755);
    for suffix in ["", "-wal", "-shm"] {
        assert_eq!(
            mode(root.path().join(format!("wallpaper.db{suffix}"))),
            0o600
        );
    }
}

#[test]
fn existing_database_and_sidecars_are_tightened_before_use() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("wallpaper.db");
    let first = Database::open(&path).unwrap();
    first.set_setting("test", "value").unwrap();
    for suffix in ["", "-wal", "-shm"] {
        fs::set_permissions(
            root.path().join(format!("wallpaper.db{suffix}")),
            fs::Permissions::from_mode(0o644),
        )
        .unwrap();
    }
    let _second = Database::open(&path).unwrap();
    for suffix in ["", "-wal", "-shm"] {
        assert_eq!(
            mode(root.path().join(format!("wallpaper.db{suffix}"))),
            0o600
        );
    }
}

#[test]
fn sensitive_database_links_never_modify_the_external_target() {
    let root = tempfile::tempdir().unwrap();
    let outside = root.path().join("outside.db");
    drop(Database::open(&outside).unwrap());
    fs::set_permissions(&outside, fs::Permissions::from_mode(0o644)).unwrap();
    let path = root.path().join("wallpaper.db");
    symlink(&outside, &path).unwrap();
    assert!(Database::open(&path).is_err());
    assert_eq!(mode(&outside), 0o644);
    fs::remove_file(&path).unwrap();
    drop(Database::open(&path).unwrap());
    symlink(&outside, root.path().join("wallpaper.db-wal")).unwrap();
    assert!(Database::open(&path).is_err());
    assert_eq!(mode(&outside), 0o644);
}

#[test]
fn private_database_snapshot_keeps_credential_export_owner_only() {
    let root = tempfile::tempdir().unwrap();
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    database
        .set_plugin_credential("test", "api_key", "FAKE-PRIVATE-MARKER")
        .unwrap();
    let backup = root.path().join("snapshot.db");
    database.export_backup(&backup, true).unwrap();
    assert_eq!(mode(&backup), 0o600);
}
