use std::{fs, process::Command, time::Duration};

use uuid::Uuid;
use wallpaper_core::root_lease::{LeaseMode, ROOT_LEASE_FILE, RootLease};

#[test]
fn cli_mutations_obey_another_process_lease_but_path_inspection_stays_read_only() {
    let root = std::env::temp_dir().join(format!("still-cli-lease-{}", Uuid::new_v4()));
    let lease = RootLease::acquire(&root, LeaseMode::Exclusive, Duration::ZERO).unwrap();
    let before: std::collections::BTreeSet<_> = fs::read_dir(&root)
        .unwrap()
        .map(|entry| entry.unwrap().file_name())
        .collect();
    let output = Command::new(env!("CARGO_BIN_EXE_wallpaper-cli"))
        .arg("--portable-root")
        .arg(&root)
        .arg("init")
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("busy"));
    let paths = Command::new(env!("CARGO_BIN_EXE_wallpaper-cli"))
        .arg("--portable-root")
        .arg(&root)
        .arg("paths")
        .output()
        .unwrap();
    assert!(paths.status.success());
    let after: std::collections::BTreeSet<_> = fs::read_dir(&root)
        .unwrap()
        .map(|entry| entry.unwrap().file_name())
        .collect();
    assert_eq!(
        after, before,
        "busy init and read-only paths created persistent data"
    );
    lease.verify_identity().unwrap();
    drop(lease);
    let output = Command::new(env!("CARGO_BIN_EXE_wallpaper-cli"))
        .arg("--portable-root")
        .arg(&root)
        .arg("init")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(root.join(ROOT_LEASE_FILE).is_file());
    assert!(root.join("wallpaper.db").is_file());
    fs::remove_dir_all(&root).unwrap();
}

#[test]
fn existing_root_preview_creates_only_a_coordination_file_without_initializing_sqlite() {
    let root = std::env::temp_dir().join(format!("still-cli-preview-lease-{}", Uuid::new_v4()));
    fs::create_dir_all(root.join("plugins")).unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_wallpaper-cli"))
        .arg("--portable-root")
        .arg(&root)
        .args(["source", "preview", "org.still.source.bing"])
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert_eq!(fs::read_dir(&root).unwrap().count(), 2);
    assert!(root.join(ROOT_LEASE_FILE).is_file());
    assert!(!root.join("wallpaper.db").exists());
    fs::remove_dir_all(&root).unwrap();
}
