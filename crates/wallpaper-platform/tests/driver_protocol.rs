mod common;
use common::{Fixture, ID};
use serde_json::{Value, json};
use std::{
    fs,
    time::{Duration, Instant},
};
use wallpaper_core::Placement;

#[test]
fn fingerprint_matches_dart_including_utf16_non_bmp_sort_order() {
    let scratch = common::Scratch::new();
    let path = &scratch.0;
    let manifest=br#"{"apiVersion":2,"id":"org.example.golden","name":"Golden","version":"1","platforms":["windows","linux","macos"],"commands":{"probe":{"executable":"runner","arguments":["probe"]},"listDisplays":{"executable":"runner","arguments":["listDisplays"]}}}"#;
    fs::write(path.join("driver.json"), manifest).unwrap();
    fs::write(path.join("runner"), b"fixture").unwrap();
    fs::write(path.join("\u{e000}.txt"), b"bmp").unwrap();
    fs::write(path.join("\u{1f600}.txt"), b"non-bmp").unwrap();
    let package = wallpaper_platform::DriverManifest::load(&path.join("driver.json")).unwrap();
    assert_eq!(
        package.fingerprint().unwrap(),
        "60692fbcd4dccc3dc0852fdbb3221004fd2a1c17a1a7096b76649492ab223981"
    );
}

#[test]
fn installation_requires_explicit_fingerprint_trust_and_selection() {
    let fixture = Fixture::new();
    let hash = fixture.install();
    assert!(!fixture.client().installed().unwrap()[0].authorized);
    assert!(fixture.client().select(ID).is_err());
    assert!(fixture.client().authorize(ID, "wrong").is_err());
    fixture.client().authorize(ID, &hash).unwrap();
    assert!(
        fixture.client().active().is_err(),
        "automatic mode cannot trust an ID or profile receipt"
    );
    fixture.client().select(ID).unwrap();
    let session = fixture.client().active().unwrap();
    assert!(session.capabilities().unwrap().desktop);
    assert_eq!(session.list_displays().unwrap().len(), 2);
    fs::write(
        fixture
            .paths
            .root
            .join("drivers")
            .join(ID)
            .join("unreviewed.txt"),
        "new code",
    )
    .unwrap();
    assert!(fixture.client().active().is_err());
}

#[test]
fn gui_v1_selection_and_backup_recovery_share_the_same_contract() {
    let fixture = Fixture::new();
    fixture.enable();
    let path = fixture
        .paths
        .root
        .join("permissions/active-platform-driver.json");
    fs::write(
        &path,
        serde_json::to_vec(&json!({"schemaVersion":1,"activeDriverId":ID})).unwrap(),
    )
    .unwrap();
    assert!(fixture.client().active().is_ok());
    fs::write(
        path.with_file_name("active-platform-driver.json.bak"),
        serde_json::to_vec(&json!({"schemaVersion":2,"mode":"disabled","activeDriverId":null}))
            .unwrap(),
    )
    .unwrap();
    fs::write(&path, "broken").unwrap();
    assert!(
        fixture
            .client()
            .active()
            .unwrap_err()
            .to_string()
            .contains("disabled")
    );
    let recovered: Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
    assert_eq!(recovered["mode"], "disabled");
}

#[test]
fn automatic_selection_needs_bundled_fingerprint_and_never_overrides_manual_failure() {
    let fixture = Fixture::new();
    fixture.enable();
    let hash = fixture.client().installed().unwrap()[0]
        .fingerprint
        .clone()
        .unwrap();
    let catalog = fixture.scratch.0.join("catalog.json");
    fs::write(
        &catalog,
        serde_json::to_vec(&json!({"schemaVersion":1,"drivers":[{"id":ID,"fingerprint":hash}]}))
            .unwrap(),
    )
    .unwrap();
    fixture.client().automatic().unwrap();
    let client =
        wallpaper_platform::DriverClient::with_catalog(&fixture.paths, Some(&catalog)).unwrap();
    assert!(client.active().is_ok());
    fs::write(
        fixture
            .paths
            .root
            .join("permissions/active-platform-driver.json"),
        serde_json::to_vec(
            &json!({"schemaVersion":2,"mode":"manual","activeDriverId":"../invalid"}),
        )
        .unwrap(),
    )
    .unwrap();
    assert!(
        client.active().is_err(),
        "a stale manual choice must not activate the bundled driver"
    );
}

#[test]
fn native_argv_preserves_paths_placement_target_and_exact_private_snapshots() {
    let fixture = Fixture::new();
    fixture.enable();
    let session = fixture.client().active().unwrap();
    let before = session.capture_desktop_state().unwrap().unwrap();
    assert_eq!(
        session
            .set_desktop(&fixture.image(), Placement::Fit, Some("1"))
            .unwrap(),
        Some("screen-2".into())
    );
    let argv: Value =
        serde_json::from_slice(&fs::read(fixture.data().join("last-set.json")).unwrap()).unwrap();
    assert_eq!(
        argv,
        json!([
            "setDesktop",
            fs::canonicalize(fixture.image()).unwrap().to_str().unwrap(),
            "fit",
            "screen-2"
        ])
    );
    session.restore_desktop_state(&before).unwrap();
    assert_eq!(
        session.capture_desktop_state().unwrap().unwrap().state,
        before.state
    );
    assert!(
        fs::read_dir(&fixture.paths.temporary)
            .unwrap()
            .all(|entry| !entry
                .unwrap()
                .file_name()
                .to_string_lossy()
                .starts_with("desktop-snapshot-"))
    );
    let env: Value =
        serde_json::from_slice(&fs::read(fixture.data().join("environment.json")).unwrap())
            .unwrap();
    assert_eq!(
        std::path::Path::new(env["HOME"].as_str().unwrap()),
        fixture.data().join("home")
    );
    assert_eq!(env["STILL_PLATFORM_DRIVER_API"], "2");
}

#[test]
fn invalid_targets_and_escalated_probe_never_reach_native_set() {
    let fixture = Fixture::new();
    fixture.enable();
    let session = fixture.client().active().unwrap();
    assert!(
        session
            .set_desktop(&fixture.image(), Placement::Fill, Some("missing"))
            .is_err()
    );
    assert!(!fixture.data().join("last-set.json").exists());
    fixture.mode("escalate");
    assert!(session.capabilities().is_err());
}

#[test]
fn partial_native_failure_restores_exact_scope_and_returns_failure() {
    let fixture = Fixture::new();
    fixture.enable();
    let session = fixture.client().active().unwrap();
    let before = session.capture_desktop_state().unwrap().unwrap();
    fixture.mode("fail_set");
    assert!(
        session
            .set_desktop(&fixture.image(), Placement::Stretch, None)
            .is_err()
    );
    assert_eq!(
        session.capture_desktop_state().unwrap().unwrap().state,
        before.state
    );
}

#[test]
fn bounded_process_timeout_and_output_fail_without_fallback() {
    let fixture = Fixture::with_probe_timeout(1);
    fixture.enable();
    let session = fixture.client().active().unwrap();
    fixture.mode("timeout");
    let start = Instant::now();
    let error = session.capabilities().unwrap_err().to_string();
    assert!(error.contains("timed out after 1 seconds"), "{error}");
    // Includes package rehash and Windows private-directory ACL work before
    // the command deadline starts; the fixture itself would sleep ten seconds.
    let limit = if cfg!(windows) { 6 } else { 3 };
    assert!(
        start.elapsed() >= Duration::from_millis(900)
            && start.elapsed() < Duration::from_secs(limit),
        "{:?}",
        start.elapsed()
    );
    fixture.mode("oversized");
    assert!(session.capabilities().is_err());
}

#[cfg(unix)]
#[test]
fn linked_package_resources_are_rejected_without_touching_targets() {
    let fixture = Fixture::new();
    let outside = fixture.scratch.0.join("outside");
    fs::write(&outside, "private").unwrap();
    std::os::unix::fs::symlink(&outside, fixture.source.join("escape")).unwrap();
    assert!(fixture.client().install(&fixture.source).is_err());
    assert_eq!(fs::read_to_string(outside).unwrap(), "private");
}
