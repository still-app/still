use std::{path::PathBuf, process::Command};

use uuid::Uuid;

#[test]
fn inspecting_explicit_or_environment_paths_does_not_create_a_data_root() {
    for explicit in [false, true] {
        let root = std::env::temp_dir().join(format!("still-paths-read-only-{}", Uuid::new_v4()));
        let mut command = Command::new(env!("CARGO_BIN_EXE_wallpaper-cli"));
        command.env("STILL_DATA_DIR", &root);
        if explicit {
            command.env("STILL_DATA_DIR", root.join("ignored-environment"));
            command.arg("--portable-root").arg(&root);
        }
        let output = command.arg("paths").output().unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        let paths: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
        assert_eq!(PathBuf::from(paths["root"].as_str().unwrap()), root);
        assert!(
            !root.exists(),
            "paths unexpectedly created {}",
            root.display()
        );
    }
}

#[test]
fn previewing_an_uninitialized_source_does_not_create_a_root_or_lock() {
    for operation in ["preview", "diagnose"] {
        let root = std::env::temp_dir().join(format!("still-preview-read-only-{}", Uuid::new_v4()));
        let output = Command::new(env!("CARGO_BIN_EXE_wallpaper-cli"))
            .arg("--portable-root")
            .arg(&root)
            .args(["source", operation, "org.still.source.bing"])
            .output()
            .unwrap();
        assert!(!output.status.success());
        assert!(
            !root.exists(),
            "read-only command created {}",
            root.display()
        );
    }
}
